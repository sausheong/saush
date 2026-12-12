//
//  iOSFS.h
//  iSH
//
//  Created by Noah Peeters on 26.10.19.
//

extern const struct fs_ops iosfs;
extern const struct fs_ops iosfs_unsafe;

void iosfs_init(void);
void iosfs_clear_all_bookmarks(void); // for recovery

#ifdef __OBJC__
@class UIViewController, NSArray, NSURL, NSString;
void SaushReadHosts(void (^done)(NSArray *hosts, NSString *error));
void SaushSaveHost(NSArray *fields, void (^done)(NSString *error));
void SaushImportFiles(UIViewController *controller, NSArray *urls);
void SaushChooseFolder(UIViewController *controller, void (^chosen)(NSString *));
void SaushChooseFileToExport(UIViewController *controller);
#endif
