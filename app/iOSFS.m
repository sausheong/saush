//
//  iOSFS.m
//  iSH
//
//  Created by Noah Peeters on 26.10.19.
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#include <sys/stat.h>
#include "SceneDelegate.h"
#include "iOSFS.h"
#include "kernel/fs.h"
#include "kernel/task.h"
#include "kernel/errno.h"
#include "fs/path.h"
#include "fs/proc/ish.h"
#include <fcntl.h>
#include <unistd.h>
#include "fs/real.h"

const NSFileCoordinatorWritingOptions NSFileCoordinatorWritingForCreating = NSFileCoordinatorWritingForMerging;

@interface DirectoryPicker : NSObject <UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate>

@property NSArray<NSURL *> *urls;
@property BOOL pickFile;
@property lock_t lock;
@property cond_t cond;

@end

@implementation DirectoryPicker

- (instancetype)init {
    if (self = [super init]) {
        lock_init(&_lock);
        cond_init(&_cond);
    }
    return self;
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    [self documentPicker:controller didPickDocumentsAtURLs:@[]];
}

- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController {
    [self documentPickerWasCancelled:(UIDocumentPickerViewController *)presentationController];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    lock(&_lock);
    self.urls = urls;
    notify(&_cond);
    unlock(&_lock);
}

- (int)askForURL:(NSURL **)url {
    TerminalViewController *terminalViewController = currentTerminalViewController;
    if (!terminalViewController)
        return _ENODEV;

    dispatch_async(dispatch_get_main_queue(), ^(void) {
        UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initWithDocumentTypes:@[self.pickFile ? @"public.data" : @"public.folder"] inMode:self.pickFile ? UIDocumentPickerModeImport : UIDocumentPickerModeOpen];
        if (!terminalViewController.view.window || terminalViewController.presentedViewController) {
            [self documentPickerWasCancelled:picker];
            return;
        }
        picker.delegate = self;
        if (@available(iOS 13, *)) {
        } else {
            picker.allowsMultipleSelection = YES;
        }
        picker.presentationController.delegate = self;
        [terminalViewController presentViewController:picker animated:true completion:nil];
    });

    lock(&_lock);
    while (_urls == nil) {
        int err = wait_for(&_cond, &_lock, NULL);
        if (err < 0) {
            unlock(&_lock);
            return err;
        }
    }
    NSArray<NSURL *> *urls = _urls;
    _urls = nil;
    unlock(&_lock);
    
    if (@available(iOS 13, *)) {
        assert(urls.count <= 1);
    }
    if (urls.count == 0)
        return _ECANCELED;
    *url = urls[0];
    return 0;
}

- (void)dealloc {
    cond_destroy(&_cond);
}

@end

// Stream between the guest filesystem and a private iOS file on the guest thread.
static int copyTransferFile(struct fd *guest, int host, bool importing) {
    char buf[16384];
    for (;;) {
        ssize_t n = importing ? read(host, buf, sizeof(buf)) : guest->ops->read(guest, buf, sizeof(buf));
        if (n <= 0)
            return n < 0 && importing ? errno_map() : (int)n;
        for (ssize_t off = 0; off < n;) {
            ssize_t count = importing ? guest->ops->write(guest, buf + off, n - off) : write(host, buf + off, n - off);
            if (count <= 0)
                return count == 0 ? _EIO : importing ? (int)count : errno_map();
            off += count;
        }
    }
}

static int importPickedFile(NSURL *url, NSString *directory) {
    int err = 0;
    NSString *name = url.lastPathComponent;
    NSString *dst = [directory stringByAppendingPathComponent:name];
    int host = open(url.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
    if (host < 0)
        return errno_map();
    struct stat st;
    if (fstat(host, &st) || !S_ISREG(st.st_mode)) {
        close(host);
        return _EINVAL;
    }
    struct fd *guest = generic_open(dst.fileSystemRepresentation, O_WRONLY_|O_CREAT_|O_EXCL_, 0600);
    if (IS_ERR(guest)) {
        err = PTR_ERR(guest);
    } else {
        err = copyTransferFile(guest, host, true);
        int closeError = fd_close(guest);
        if (!err) err = closeError;
        if (err < 0) generic_unlinkat(AT_PWD, dst.fileSystemRepresentation);
    }
    close(host);
    return err;
}

static int importTransferFile(NSString *directory) {
    DirectoryPicker *picker = [DirectoryPicker new];
    picker.pickFile = YES;
    NSURL *url = nil;
    int err = [picker askForURL:&url];
    if (err < 0)
        return err;
    err = importPickedFile(url, directory);
    [NSFileManager.defaultManager removeItemAtURL:url error:nil];
    return err;
}

static int transferFileFrom(bool pick, const char *path, UIViewController *presenter) {
    NSString *guestPath = [NSString stringWithUTF8String:path];
    if (!guestPath.isAbsolutePath)
        return _EINVAL;
    if (pick)
        return importTransferFile(guestPath);
    struct fd *guest = generic_open(path, O_RDONLY_|O_NONBLOCK_, 0);
    if (IS_ERR(guest))
        return PTR_ERR(guest);
    if (guest->type != S_IFREG || !guest->ops->read) {
        fd_close(guest);
        return _EINVAL;
    }
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *dir = [fm.temporaryDirectory URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
    NSURL *file = [dir URLByAppendingPathComponent:guestPath.lastPathComponent];
    if (![fm createDirectoryAtURL:dir withIntermediateDirectories:NO attributes:nil error:nil]) {
        fd_close(guest);
        return _EIO;
    }
    int host = open(file.fileSystemRepresentation, O_WRONLY|O_CREAT|O_EXCL, 0600);
    __block int err = host < 0 ? errno_map() : copyTransferFile(guest, host, false);
    if (host >= 0 && close(host) && !err) err = errno_map();
    fd_close(guest);
    if (!err) dispatch_sync(dispatch_get_main_queue(), ^{
        UIViewController *vc = presenter ?: currentTerminalViewController;
        if (!vc.view.window || vc.presentedViewController) {
            err = _EBUSY;
            return;
        }
        UIActivityViewController *sheet = [[UIActivityViewController alloc] initWithActivityItems:@[file] applicationActivities:nil];
        sheet.popoverPresentationController.sourceView = vc.view;
        sheet.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(vc.view.bounds), CGRectGetMidY(vc.view.bounds), 1, 1);
        sheet.completionWithItemsHandler = ^(UIActivityType activity, BOOL completed, NSArray *items, NSError *error) {
            [fm removeItemAtURL:dir error:nil];
        };
        [vc presentViewController:sheet animated:YES completion:nil];
    });
    if (err) [fm removeItemAtURL:dir error:nil];
    return err;
}

static int transferFile(bool pick, const char *path) {
    return transferFileFrom(pick, path, nil);
}

// Use the same guest filesystem APIs as shell transfers, including fakefs metadata.
static void withGuestFilesystem(void (^work)(BOOL ready)) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        struct task *previous = current;
        current = pid_get_task(1);
        work(current != NULL);
        current = previous;
    });
}

static BOOL hostFieldMatches(NSString *value, NSString *pattern) {
    return value.length <= 255 && [value rangeOfString:pattern options:NSRegularExpressionSearch].length == value.length && value.length > 0;
}

static NSArray *readHostAliases(NSString **error) {
    struct fd *fd = generic_open("/root/.ssh/config", O_RDONLY_|O_NONBLOCK_, 0);
    if (IS_ERR(fd) && PTR_ERR(fd) == _ENOENT) return @[];
    NSMutableData *data = [NSMutableData data];
    if (!IS_ERR(fd)) {
        char buffer[4096];
        ssize_t count = -1;
        while (fd->type == S_IFREG && data.length <= 1024 * 1024 &&
               (count = fd->ops->read(fd, buffer, sizeof(buffer))) > 0)
            [data appendBytes:buffer length:count];
        fd_close(fd);
        if (count == 0) {
            NSString *config = [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
            NSMutableOrderedSet *hosts = [NSMutableOrderedSet orderedSet];
            for (NSString *line in [config componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
                NSString *text = [[line componentsSeparatedByString:@"#"].firstObject stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
                NSArray *words = [text componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" \t="]];
                if ([words.firstObject caseInsensitiveCompare:@"Host"] != NSOrderedSame) continue;
                for (NSUInteger i = 1; i < words.count; i++) {
                    NSString *alias = [words[i] stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\""]];
                    if (hostFieldMatches(alias, @"^[A-Za-z0-9_][A-Za-z0-9_.-]*$"))
                        [hosts addObject:alias];
                }
            }
            return hosts.array;
        }
    }
    *error = @"Couldn’t read /root/.ssh/config.";
    return @[];
}

void SaushReadHosts(void (^done)(NSArray *, NSString *)) {
    withGuestFilesystem(^(BOOL ready) {
        NSString *error = ready ? nil : @"The local filesystem is unavailable.";
        NSArray *hosts = ready ? readHostAliases(&error) : @[];
        dispatch_async(dispatch_get_main_queue(), ^{ done(hosts, error); });
    });
}

void SaushSaveHost(NSArray *fields, void (^done)(NSString *)) {
    NSString *alias = fields[0], *host = fields[1], *user = fields[2], *port = fields[3], *key = fields[4];
    if (!hostFieldMatches(alias, @"^[A-Za-z0-9_][A-Za-z0-9_.-]*$") ||
        !hostFieldMatches(host, @"^[A-Za-z0-9:][A-Za-z0-9:.%-]*$") ||
        (user.length && !hostFieldMatches(user, @"^[A-Za-z0-9_][A-Za-z0-9_.-]*$")) ||
        (port.length && (!hostFieldMatches(port, @"^[0-9]{1,5}$") || port.integerValue < 1 || port.integerValue > 65535)) ||
        (key.length && !hostFieldMatches(key, @"^(~/|/)[A-Za-z0-9_./ -]+$"))) {
        done(@"Enter an alias and hostname. Use a port from 1 to 65535 and an absolute or ~/ identity file path.");
        return;
    }
    NSMutableString *block = [NSMutableString stringWithFormat:@"\nHost %@\n    HostName %@\n", alias, host];
    if (user.length) [block appendFormat:@"    User %@\n", user];
    if (port.length) [block appendFormat:@"    Port %@\n", port];
    if (key.length) [block appendFormat:@"    IdentityFile \"%@\"\n", key];
    NSData *bytes = [block dataUsingEncoding:NSUTF8StringEncoding];
    withGuestFilesystem(^(BOOL ready) {
        NSString *error = ready ? nil : @"The local filesystem is unavailable.";
        @synchronized ([Terminal class]) {
            for (NSString *existing in ready ? readHostAliases(&error) : @[]) {
                if ([existing caseInsensitiveCompare:alias] == NSOrderedSame) error = @"That alias already exists.";
            }
            if (!error) {
                int err = generic_mkdirat(AT_PWD, "/root/.ssh", 0700);
                if (!err || err == _EEXIST) {
                    struct fd *fd = generic_open("/root/.ssh/config", O_CREAT_|O_APPEND_|O_WRONLY_|O_NONBLOCK_, 0600);
                    if (!IS_ERR(fd)) {
                        BOOL wrote = fd->type == S_IFREG && fd->ops->write(fd, bytes.bytes, bytes.length) == (ssize_t)bytes.length;
                        err = fd_close(fd);
                        if (!wrote) err = _EIO;
                    } else err = (int)PTR_ERR(fd);
                }
                if (err < 0) error = @"Couldn’t save /root/.ssh/config.";
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{ done(error); });
    });
}

static void transferNotice(UIViewController *controller, NSString *title, NSString *message) {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [controller presentViewController:alert animated:YES completion:nil];
}

void SaushImportFiles(UIViewController *controller, NSArray *urls) {
    if (!urls.count) return;
    withGuestFilesystem(^(BOOL ready) {
        NSString *destination = @"/root/Imports";
        int mkdirError = ready ? generic_mkdirat(AT_PWD, destination.UTF8String, 0700) : _EIO;
        NSMutableArray *lines = [NSMutableArray arrayWithObject:destination];
        BOOL failed = NO;
        for (NSURL *url in urls) {
            int err = mkdirError < 0 && mkdirError != _EEXIST ? mkdirError : importPickedFile(url, destination);
            NSString *name = url.lastPathComponent;
            if (err < 0) {
                failed = YES;
                name = [name stringByAppendingString:err == _EEXIST ? @" (already exists, skipped)" : @" (copy failed)"];
            }
            [lines addObject:name];
            [NSFileManager.defaultManager removeItemAtURL:url error:nil];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            transferNotice(controller, failed ? @"Import Results" : @"Imported into Saush", [lines componentsJoinedByString:@"\n"]);
        });
    });
}

@interface SaushExportBrowser : UITableViewController
@property (copy) void (^chooseFolder)(NSString *);
@property (copy) NSString *path;
@property (weak) UIViewController *presenter;
@property NSArray<NSString *> *names;
@property NSSet<NSString *> *folders;
@end

@implementation SaushExportBrowser
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = self.path;
    if (self.chooseFolder) {
        self.toolbarItems = @[[[UIBarButtonItem alloc] initWithTitle:@"Open This Folder in Hand" style:UIBarButtonItemStylePlain target:self action:@selector(openFolder)]];
        self.navigationController.toolbarHidden = NO;
    }
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel
        target:self action:@selector(cancel)];
    withGuestFilesystem(^(BOOL ready) {
        NSMutableArray *names = [NSMutableArray array];
        NSMutableSet *folders = [NSMutableSet set];
        if (![self.path isEqual:@"/"]) {
            [names addObject:@".."];
            [folders addObject:@".."];
        }
        struct fd *dir = ready ? generic_open(self.path.UTF8String, O_RDONLY_|O_DIRECTORY_, 0) : ERR_PTR(_EIO);
        int err = IS_ERR(dir) ? (int)PTR_ERR(dir) : 0;
        if (!err) {
            struct dir_entry entry;
            while ((err = dir->ops->readdir ? dir->ops->readdir(dir, &entry) : _ENOTDIR) > 0) {
                NSString *name = [NSString stringWithUTF8String:entry.name];
                if (!name || [name isEqual:@"."] || [name isEqual:@".."]) continue;
                struct statbuf st;
                if (generic_statat(dir, entry.name, &st, false) < 0) continue;
                if (S_ISDIR(st.mode)) [folders addObject:name];
                else if (self.chooseFolder || !S_ISREG(st.mode)) continue;
                [names addObject:name];
            }
            fd_close(dir);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            self.names = [names sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
            self.folders = folders;
            [self.tableView reloadData];
            if (err < 0 && self.view.window) transferNotice(self, @"Couldn’t open folder", self.path);
        });
    });
}
- (void)openFolder {
    [self dismissViewControllerAnimated:YES completion:^{ self.chooseFolder(self.path); }];
}
- (void)cancel { [self dismissViewControllerAnimated:YES completion:nil]; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return self.names.count; }
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"file"];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"file"];
    NSString *name = self.names[indexPath.row];
    BOOL folder = [self.folders containsObject:name];
    cell.textLabel.text = [name isEqual:@".."] ? @"Parent Folder" : name;
    cell.imageView.image = [UIImage systemImageNamed:folder ? @"folder" : @"doc"];
    cell.accessoryType = folder ? UITableViewCellAccessoryDisclosureIndicator : UITableViewCellAccessoryNone;
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    NSString *name = self.names[indexPath.row];
    NSString *path = [name isEqual:@".."] ? self.path.stringByDeletingLastPathComponent : [self.path stringByAppendingPathComponent:name];
    if ([self.folders containsObject:name]) {
        SaushExportBrowser *next = [SaushExportBrowser new];
        next.path = path;
        next.chooseFolder = self.chooseFolder;
        next.presenter = self.presenter;
        [self.navigationController pushViewController:next animated:YES];
        return;
    }
    UIViewController *presenter = self.presenter;
    [self dismissViewControllerAnimated:YES completion:^{
        withGuestFilesystem(^(BOOL ready) {
            int err = ready ? transferFileFrom(false, path.UTF8String, presenter) : _EIO;
            if (err < 0) dispatch_async(dispatch_get_main_queue(), ^{
                transferNotice(presenter, @"Couldn’t export file", path);
            });
        });
    }];
}
@end

void SaushChooseFileToExport(UIViewController *controller) {
    SaushExportBrowser *browser = [SaushExportBrowser new];
    browser.path = @"/root";
    browser.presenter = controller;
    [controller presentViewController:[[UINavigationController alloc] initWithRootViewController:browser] animated:YES completion:nil];
}

void SaushChooseFolder(UIViewController *controller, void (^chosen)(NSString *)) {
    SaushExportBrowser *browser = [SaushExportBrowser new];
    browser.path = @"/root";
    browser.chooseFolder = chosen;
    [controller presentViewController:[[UINavigationController alloc] initWithRootViewController:browser] animated:YES completion:nil];
}

static NSURL *url_for_mount(struct mount *mount) {
    return (__bridge NSURL *) mount->data;
}

static NSString *const kMountBookmarks = @"iOS Mount Bookmarks";
#define BOOKMARK_PATH_ENCODING NSISOLatin1StringEncoding
// To avoid locking issues, only access from the main thread
static NSMutableDictionary<NSString *, NSData *> *ios_mount_bookmarks;
static bool mount_from_bookmarks = false; // This is a hack because I am bad at parameter passing
static void sync_bookmarks(void) {
    [NSUserDefaults.standardUserDefaults setObject:ios_mount_bookmarks forKey:kMountBookmarks];
}
void iosfs_init(void) {
    transfer_ios_file = transferFile;
    ios_mount_bookmarks = [NSUserDefaults.standardUserDefaults dictionaryForKey:kMountBookmarks].mutableCopy;
    if (ios_mount_bookmarks == nil)
        ios_mount_bookmarks = [NSMutableDictionary new];

    mount_from_bookmarks = true;
    for (NSString *path in ios_mount_bookmarks.allKeys) {
        const char *point = [path cStringUsingEncoding:BOOKMARK_PATH_ENCODING];
        int err = do_mount(&iosfs, point, point, "", 0);
        if (err < 0) {
            NSLog(@"restoring bookmark %@ failed with error %d", path, err);
            [ios_mount_bookmarks removeObjectForKey:path];
        }
    }
    mount_from_bookmarks = false;
    sync_bookmarks();
}

void iosfs_clear_all_bookmarks(void) {
    [ios_mount_bookmarks removeAllObjects];
    sync_bookmarks();
}

static int iosfs_mount(struct mount *mount) {
    NSURL *url = nil;
    if (mount_from_bookmarks) {
        NSString *bookmarkName = [NSString stringWithCString:mount->source encoding:BOOKMARK_PATH_ENCODING];
        url = [NSURL URLByResolvingBookmarkData:ios_mount_bookmarks[bookmarkName]
                                        options:0
                                  relativeToURL:nil
                            bookmarkDataIsStale:NULL
                                          error:nil];
        if (url != nil && ![url startAccessingSecurityScopedResource]) {
            return _EPERM;
        }
    }

    if (url == nil) {
        DirectoryPicker *picker = [DirectoryPicker new];
        int err = [picker askForURL:&url];
        if (err)
            return err;
        if (![url startAccessingSecurityScopedResource])
            return _EPERM;
    }

    // Overwrite url & base path
    mount->data = (void *) CFBridgingRetain(url);
    free((void *) mount->source);
    mount->source = strdup([[url path] UTF8String]);

    if (mount_param_flag(mount->info, "unsafe")) {
        mount->fs = &iosfs_unsafe;
    }

    if (!mount_from_bookmarks) {
        NSData *bookmark = [url bookmarkDataWithOptions:0 includingResourceValuesForKeys:nil relativeToURL:nil error:nil];
        NSString *path = [NSString stringWithCString:mount->point encoding:BOOKMARK_PATH_ENCODING];
        if (bookmark != nil) {
            dispatch_async(dispatch_get_main_queue(), ^{
                ios_mount_bookmarks[path] = bookmark;
                sync_bookmarks();
            });
        }
    }

    return realfs.mount(mount);
}

static int iosfs_umount(struct mount *mount) {
    NSString *path = [NSString stringWithCString:mount->point encoding:BOOKMARK_PATH_ENCODING];
    dispatch_async(dispatch_get_main_queue(), ^{
        [ios_mount_bookmarks removeObjectForKey:path];
        sync_bookmarks();
    });
    NSURL *url = url_for_mount(mount);
    [url stopAccessingSecurityScopedResource];
    CFBridgingRelease(mount->data);
    return 0;
}

static NSURL *url_for_path_in_mount(struct mount *mount, const char *path) {
    if (path[0] == '/')
        path++;
    return [url_for_mount(mount) URLByAppendingPathComponent:[NSString stringWithUTF8String:path] isDirectory:NO];
}

const char *path_for_url_in_mount(struct mount *mount, NSURL *url, const char *fallback) {
    NSString *mount_path = url_for_mount(mount).path;
    NSString *url_path = url.path;

    // The `/private` prefix is a special case as described in the documentation of `URLByStandardizingPath`.
    if ([mount_path hasPrefix:@"/private/"]) mount_path = [mount_path substringFromIndex:8];
    if ([url_path   hasPrefix:@"/private/"]) url_path   = [url_path   substringFromIndex:8];

    if (![url_path hasPrefix:mount_path])
        return fallback;

    return [url_path substringFromIndex:[mount_path length]].UTF8String;
}

static int iosfs_stat(struct mount *mount, const char *path, struct statbuf *fake_stat);
extern const struct fd_ops iosfs_fdops;

static int posixErrorFromNSError(NSError *error) {
    if (error == nil)
        return 0;
    while (error != nil) {
        if ([error.domain isEqualToString:NSPOSIXErrorDomain]) {
            return err_map((int) error.code);
        }
        error = error.userInfo[NSUnderlyingErrorKey];
    }
    return _EINVAL;
}

static int combine_error(NSError *coordinatorError, int err) {
    int posix_error = posixErrorFromNSError(coordinatorError);
    return posix_error ? posix_error : err;
}

static struct fd *iosfs_open(struct mount *mount, const char *path, int flags, int mode) {
    NSURL *url = url_for_path_in_mount(mount, path);

    // FIXME: this does a redundant file coordination operation
    struct statbuf stats;
    int err = iosfs_stat(mount, path, &stats);

    if (err == 0 && S_ISREG(stats.mode)) {
        NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];

        __block NSError *error = nil;
        __block struct fd *fd;
        __block dispatch_semaphore_t file_opened = dispatch_semaphore_create(0);

        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^(void){
            void (^operation)(NSURL *url) = ^(NSURL *url) {
                fd = realfs_open(mount, path_for_url_in_mount(mount, url, path), flags, mode);

                if (IS_ERR(fd)) {
                    dispatch_semaphore_signal(file_opened);
                } else {
                    fd->ops = &iosfs_fdops;
                    dispatch_semaphore_t file_closed = dispatch_semaphore_create(0);
                    fd->data = (__bridge void *) file_closed;
                    dispatch_semaphore_signal(file_opened);
                    dispatch_semaphore_wait(file_closed, DISPATCH_TIME_FOREVER);
                }
            };

            int options;
            if (!(flags & O_WRONLY_) && !(flags & O_RDWR_)) {
                options = NSFileCoordinatorReadingWithoutChanges;
            } else if (flags & O_CREAT_) {
                options = NSFileCoordinatorWritingForCreating;
            } else {
                options = NSFileCoordinatorWritingForMerging;
            }
            [coordinator coordinateReadingItemAtURL:url options:options error:&error byAccessor:operation];
        });
        
        dispatch_semaphore_wait(file_opened, DISPATCH_TIME_FOREVER);

        int posix_error = posixErrorFromNSError(error);
        return posix_error ? ERR_PTR(posix_error) : fd;
    }
        
    struct fd *fd = realfs_open(mount, path, flags, mode);
    if (!IS_ERR(fd))
        fd->ops = &iosfs_fdops;
    return fd;
}

int iosfs_close(struct fd *fd) {
    int err = realfs.close(fd);
    if (fd->data != NULL) {
        dispatch_semaphore_t file_closed = (__bridge dispatch_semaphore_t) fd->data;
        dispatch_semaphore_signal(file_closed);
    }
    return err;
}

static int iosfs_rename(struct mount *mount, const char *src, const char *dst) {
    NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
    NSURL *src_url = url_for_path_in_mount(mount, src);
    NSURL *dst_url = url_for_path_in_mount(mount, dst);

    NSError *error;
    __block int err;

    [coordinator coordinateWritingItemAtURL:src_url options:NSFileCoordinatorWritingForMoving error:&error byAccessor:^(NSURL *url) {
        [coordinator itemAtURL:url willMoveToURL:dst_url];
        err = realfs.rename(mount, path_for_url_in_mount(mount, url, src), dst);
        [coordinator itemAtURL:url didMoveToURL:dst_url];
    }];

    return combine_error(error, err);
}

static int iosfs_symlink(struct mount *mount, const char *target, const char *link) {
    NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
    NSURL *dst_url = url_for_path_in_mount(mount, link);

    NSError *error;
    __block int err;

    [coordinator coordinateWritingItemAtURL:dst_url options:NSFileCoordinatorWritingForCreating error:&error byAccessor:^(NSURL *url) {
        err = realfs.symlink(mount, path_for_url_in_mount(mount, url, target), link);
    }];

    return combine_error(error, err);
}

static int iosfs_mknod(struct mount *mount, const char *path, mode_t_ mode, dev_t_ dev) {
    NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
    NSURL *in_url = url_for_path_in_mount(mount, path);

    NSError *error;
    __block int err;

    [coordinator coordinateWritingItemAtURL:in_url options:NSFileCoordinatorWritingForCreating error:&error byAccessor:^(NSURL *url) {
        err = realfs.mknod(mount, path_for_url_in_mount(mount, url, path), mode, dev);
    }];

    return combine_error(error, err);
}

static int iosfs_setattr(struct mount *mount, const char *path, struct attr attr) {
    NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
    NSURL *in_url = url_for_path_in_mount(mount, path);

    NSError *error;
    __block int err;

    [coordinator coordinateWritingItemAtURL:in_url options:NSFileCoordinatorWritingContentIndependentMetadataOnly error:&error byAccessor:^(NSURL *url) {
        err = realfs.setattr(mount, path_for_url_in_mount(mount, url, path), attr);
    }];

    return combine_error(error, err);
}

static int iosfs_fsetattr(struct fd *fd, struct attr attr) {
    return realfs.fsetattr(fd, attr);
}

static ssize_t iosfs_readlink(struct mount *mount, const char *path, char *buf, size_t bufsize) {
    NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
    NSURL *in_url = url_for_path_in_mount(mount, path);

    NSError *error;
    __block ssize_t size;

    [coordinator coordinateReadingItemAtURL:in_url options:NSFileCoordinatorReadingWithoutChanges error:&error byAccessor:^(NSURL *url) {
        size = realfs.readlink(mount, path_for_url_in_mount(mount, url, path), buf, bufsize);
    }];

    int posix_error = posixErrorFromNSError(error);
    return posix_error ? posix_error : size;
}

static int iosfs_getpath(struct fd *fd, char *buf) {
    return realfs.getpath(fd, buf);
}

static int iosfs_link(struct mount *mount, const char *src, const char *dst) {
    NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
    NSURL *dst_url = url_for_path_in_mount(mount, dst);

    NSError *error;
    __block int err;

    [coordinator coordinateWritingItemAtURL:dst_url options:NSFileCoordinatorWritingForCreating error:&error byAccessor:^(NSURL *url) {
        err = realfs.link(mount, src, path_for_url_in_mount(mount, url, dst));
    }];

    return combine_error(error, err);
}

static int iosfs_unlink(struct mount *mount, const char *path) {
    NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
    NSURL *in_url = url_for_path_in_mount(mount, path);

    NSError *error;
    __block int err;

    [coordinator coordinateWritingItemAtURL:in_url options:NSFileCoordinatorWritingForDeleting error:&error byAccessor:^(NSURL *url) {
        err = realfs.unlink(mount, path_for_url_in_mount(mount, url, path));
    }];

    return combine_error(error, err);
}

static int iosfs_rmdir(struct mount *mount, const char *path) {
    NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
    NSURL *in_url = url_for_path_in_mount(mount, path);

    NSError *error;
    __block int err;

    [coordinator coordinateWritingItemAtURL:in_url options:NSFileCoordinatorWritingForDeleting error:&error byAccessor:^(NSURL *url) {
        err = realfs.rmdir(mount, path_for_url_in_mount(mount, url, path));
    }];

    return combine_error(error, err);
}

static int iosfs_stat(struct mount *mount, const char *path, struct statbuf *fake_stat) {
    NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
    NSURL *in_url = url_for_path_in_mount(mount, path);

    NSError *error;
    __block int err;

    [coordinator coordinateReadingItemAtURL:in_url options:NSFileCoordinatorReadingWithoutChanges error:&error byAccessor:^(NSURL *url) {
        err = realfs.stat(mount, path_for_url_in_mount(mount, url, path), fake_stat);
    }];

    return combine_error(error, err);
}

static int iosfs_fstat(struct fd *fd, struct statbuf *fake_stat) {
    int err = realfs.fstat(fd, fake_stat);
    return err;
}

static int iosfs_utime(struct mount *mount, const char *path, struct timespec atime, struct timespec mtime) {
    NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
    NSURL *in_url = url_for_path_in_mount(mount, path);

    NSError *error;
    __block int err;

    [coordinator coordinateWritingItemAtURL:in_url options:NSFileCoordinatorWritingContentIndependentMetadataOnly error:&error byAccessor:^(NSURL *url) {
        err = realfs.utime(mount, path_for_url_in_mount(mount, url, path), atime, mtime);
    }];

    return combine_error(error, err);
}

static int iosfs_mkdir(struct mount *mount, const char *path, mode_t_ mode) {
    NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
    NSURL *in_url = url_for_path_in_mount(mount, path);

    NSError *error;
    __block int err;

    [coordinator coordinateWritingItemAtURL:in_url options:NSFileCoordinatorWritingForCreating error:&error byAccessor:^(NSURL *url) {
        err = realfs.mkdir(mount, path_for_url_in_mount(mount, url, path), mode);
    }];

    return combine_error(error, err);
}

static int iosfs_flock(struct fd *fd, int operation) {
    return realfs.flock(fd, operation);
}

const struct fs_ops iosfs = {
    .name = "ios", .magic = 0x694f5320,
    .mount = iosfs_mount,
    .umount = iosfs_umount,
    .statfs = realfs_statfs,

    .open = iosfs_open,
    .readlink = iosfs_readlink,
    .link = iosfs_link,
    .unlink = iosfs_unlink,
    .rmdir = iosfs_rmdir,
    .rename = iosfs_rename,
    .symlink = iosfs_symlink,
    .mknod = iosfs_mknod,

    .close = iosfs_close,
    .stat = iosfs_stat,
    .fstat = iosfs_fstat,
    .setattr = iosfs_setattr,
    .fsetattr = iosfs_fsetattr,
    .utime = iosfs_utime,
    .getpath = iosfs_getpath,
    .flock = iosfs_flock,

    .mkdir = iosfs_mkdir,
};

const struct fs_ops iosfs_unsafe = {
    .name = "ios-unsafe", .magic = 0x694f5321,
    .mount = iosfs_mount,
    .umount = iosfs_umount,
    .statfs = realfs_statfs,

    .open = realfs_open,
    .readlink = realfs_readlink,
    .link = realfs_link,
    .unlink = realfs_unlink,
    .rmdir = realfs_rmdir,
    .rename = realfs_rename,
    .symlink = realfs_symlink,
    .mknod = realfs_mknod,

    .close = realfs_close,
    .stat = realfs_stat,
    .fstat = realfs_fstat,
    .setattr = realfs_setattr,
    .fsetattr = realfs_fsetattr,
    .utime = realfs_utime,
    .getpath = realfs_getpath,
    .flock = realfs_flock,

    .mkdir = realfs_mkdir,
};

const struct fd_ops iosfs_fdops = {
    .read = realfs_read,
    .write = realfs_write,
    .readdir = realfs_readdir,
    .telldir = realfs_telldir,
    .seekdir = realfs_seekdir,
    .lseek = realfs_lseek,
    .mmap = realfs_mmap,
    .poll = realfs_poll,
    .fsync = realfs_fsync,
    .close = iosfs_close,
    .getflags = realfs_getflags,
    .setflags = realfs_setflags,
};
