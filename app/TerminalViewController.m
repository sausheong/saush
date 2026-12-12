//
//  ViewController.m
//  iSH
//
//  Created by Theodore Dubois on 10/17/17.
//

#import "TerminalViewController.h"
#import "AppDelegate.h"
#import "TerminalView.h"
#import <WebKit/WebKit.h>
#import "BarButton.h"
#import "iOSFS.h"
#import "HandSettings.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "ArrowBarButton.h"
#import "UserPreferences.h"
#import "AboutViewController.h"
#import "CurrentRoot.h"
#import "NSObject+SaneKVO.h"
#import "LinuxInterop.h"
#include "kernel/init.h"
#include "kernel/task.h"
#include "kernel/signal.h"
#include "kernel/calls.h"
#include "fs/devices.h"

@interface SaushSessionTab : NSObject
@property Terminal *terminal;
@property int pid;
@property NSString *label;
@property NSArray<NSString *> *command;
@property NSString *host;
@property BOOL closesOnSuccess;
@property NSString *target;
@property NSString *endingTarget;
@property NSDate *visited;
@property BOOL failed;
@property BOOL hostEntry;
@end
@implementation SaushSessionTab
@end

@interface SaushSessionsList : UITableViewController <UISearchBarDelegate>
@property (nonatomic, copy) NSArray<SaushSessionTab *> *sessions;
@property Terminal *selectedTerminal;
@property NSArray<NSString *> *sections;
@property NSDictionary<NSString *, NSArray *> *rows;
@property (copy) void (^selectSession)(SaushSessionTab *);
@property (copy) void (^closeSession)(SaushSessionTab *);
@property (copy) UIMenu *(^hostMenu)(NSString *);
@property BOOL sidebar;
@property UISearchBar *filter;
@end

@implementation SaushSessionsList
- (void)viewDidLoad {
    [super viewDidLoad];
    self.filter = [[UISearchBar alloc] initWithFrame:CGRectMake(0,0,1,52)];
    self.filter.searchBarStyle = UISearchBarStyleMinimal;
    self.filter.placeholder = @"Host or session";
    self.filter.delegate = self;
    self.tableView.tableHeaderView = self.filter;
    [self rebuildSections];
}
- (void)setSessions:(NSArray *)sessions {
    _sessions = sessions;
    if (self.isViewLoaded) [self rebuildSections];
}
- (void)searchBar:(UISearchBar *)bar textDidChange:(NSString *)text { [self rebuildSections]; }
- (void)rebuildSections {
    NSString *query = self.filter.text;
    NSMutableDictionary *groups = [NSMutableDictionary new];
    NSMutableArray *recent = [NSMutableArray new];
    for (SaushSessionTab *tab in self.sessions) {
        if (query.length && ![tab.label localizedCaseInsensitiveContainsString:query] &&
                ![tab.host localizedCaseInsensitiveContainsString:query]) continue;
        NSString *section = tab.host ? [@"host:" stringByAppendingString:tab.host] : @"On This Device";
        if (!groups[section]) groups[section] = [NSMutableArray new];
        [groups[section] addObject:tab];
        if (tab.visited && !query.length) [recent addObject:tab];
    }
    NSMutableArray *keys = [[groups.allKeys sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)] mutableCopy];
    if (recent.count) {
        [recent sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"visited" ascending:NO]]];
        groups[@"Recent"] = [recent subarrayWithRange:NSMakeRange(0, MIN(3, recent.count))];
        [keys insertObject:@"Recent" atIndex:0];
    }
    self.rows = groups;
    self.sections = keys;
    [self.tableView reloadData];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)table { return self.sections.count; }
- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section { return self.rows[self.sections[section]].count; }
- (NSString *)tableView:(UITableView *)table titleForHeaderInSection:(NSInteger)section { NSString *key = self.sections[section]; return [key hasPrefix:@"host:"] ? [key substringFromIndex:5] : key; }
- (SaushSessionTab *)tabAt:(NSIndexPath *)path { return self.rows[self.sections[path.section]][path.row]; }
- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path {
    SaushSessionTab *tab = [self tabAt:path];
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    cell.textLabel.text = tab.label;
    cell.textLabel.numberOfLines = 0;
    cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    cell.detailTextLabel.text = tab.hostEntry ? @"SSH host" : !tab.terminal ? @"Saved tmux session" :
        !tab.pid ? (tab.failed ? @"Exited with error" : @"Ended") : (tab.terminal.programStatus ?: (tab.host ? @"SSH client running" : @"Running"));
    cell.imageView.image = [UIImage systemImageNamed:tab.hostEntry ? @"server.rack" : tab.target ? @"square.stack" : @"terminal"];
    if (tab.hostEntry) {
        UIButton *actions = [UIButton buttonWithType:UIButtonTypeSystem];
        [actions setImage:[UIImage systemImageNamed:@"ellipsis.circle"] forState:UIControlStateNormal];
        actions.frame = CGRectMake(0,0,44,44);
        actions.menu = self.hostMenu(tab.host);
        actions.showsMenuAsPrimaryAction = YES;
        actions.accessibilityLabel = [@"Actions for " stringByAppendingString:tab.host];
        cell.accessoryView = actions;
    } else if (tab.terminal && tab.terminal == self.selectedTerminal) cell.accessoryType = UITableViewCellAccessoryCheckmark;
    return cell;
}
- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)path {
    SaushSessionTab *tab = [self tabAt:path];
    if (self.sidebar) self.selectSession(tab);
    else [self.navigationController.presentingViewController dismissViewControllerAnimated:YES completion:^{ self.selectSession(tab); }];
}
- (BOOL)tableView:(UITableView *)table canEditRowAtIndexPath:(NSIndexPath *)path { return [self tabAt:path].terminal != nil; }
- (void)tableView:(UITableView *)table commitEditingStyle:(UITableViewCellEditingStyle)style forRowAtIndexPath:(NSIndexPath *)path {
    if (style == UITableViewCellEditingStyleDelete) self.closeSession([self tabAt:path]);
}
@end

// Each page owns its navigation history. Never give web pages the terminal's
// script message handlers, preferences or persistent website data.
@interface SaushPage : WKWebView
@property NSURL *requestedURL;
@property NSString *failure;
@property UIImage *preview;
@end

@implementation SaushPage
- (NSString *)pageName {
    if (!self.failure && self.title.length) return self.title;
    if (self.requestedURL.port) return [NSString stringWithFormat:@"%@:%@", self.requestedURL.host, self.requestedURL.port];
    return self.requestedURL.host ?: @"New Tab";
}
- (void)capturePreview {
    if (!self.URL || !self.window || self.failure || CGRectIsEmpty(self.bounds)) return;
    WKSnapshotConfiguration *config = [WKSnapshotConfiguration new];
    config.snapshotWidth = @180;
    config.rect = CGRectMake(0, 0, self.bounds.size.width, MIN(self.bounds.size.height, self.bounds.size.width * 1.2));
    NSURL *url = self.URL;
    __weak typeof(self) weakSelf = self;
    [self takeSnapshotWithConfiguration:config completionHandler:^(UIImage *image, NSError *error) {
        if (image && [weakSelf.URL isEqual:url]) weakSelf.preview = image;
    }];
}
@end

@interface SaushBrowser : UIViewController <WKNavigationDelegate, UITextFieldDelegate, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout>
@property NSMutableArray<SaushPage *> *pages;
@property WKWebsiteDataStore *store;
@property SaushPage *web;
@property UIView *content;
@property UITextField *address;
@property UIButton *backButton;
@property UIButton *forwardButton;
@property UIButton *reloadButton;
@property UIButton *addTabButton;
@property UIButton *tabsButton;
@property UIButton *closeButton;
@property UIButton *shareButton;
@property UIProgressView *progress;
@property UILabel *failure;
@property (weak) UICollectionView *grid;
@property (weak) TerminalView *returnPane;
@end

@implementation SaushBrowser

- (UIButton *)control:(NSString *)symbol label:(NSString *)label action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setImage:[UIImage systemImageNamed:symbol] forState:UIControlStateNormal];
    button.accessibilityLabel = label;
    NSLayoutConstraint *width = [button.widthAnchor constraintEqualToConstant:44];
    width.priority = 999; // Let UIStackView collapse hidden controls when editing.
    width.active = YES;
    [button.heightAnchor constraintEqualToConstant:44].active = YES;
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.pages = [NSMutableArray array];
    self.store = WKWebsiteDataStore.nonPersistentDataStore;
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.address = [UITextField new];
    self.address.font = [UIFont systemFontOfSize:15];
    self.address.textAlignment = NSTextAlignmentCenter;
    self.address.accessibilityLabel = @"Web address";
    self.address.placeholder = @"Enter address";
    self.address.keyboardType = UIKeyboardTypeURL;
    self.address.returnKeyType = UIReturnKeyGo;
    self.address.autocorrectionType = UITextAutocorrectionTypeNo;
    self.address.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.address.smartQuotesType = UITextSmartQuotesTypeNo;
    self.address.smartDashesType = UITextSmartDashesTypeNo;
    self.address.clearButtonMode = UITextFieldViewModeWhileEditing;
    self.address.delegate = self;
    [self.address setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];

    self.backButton = [self control:@"chevron.left" label:@"Back" action:@selector(back)];
    self.forwardButton = [self control:@"chevron.right" label:@"Forward" action:@selector(forward)];
    self.reloadButton = [self control:@"arrow.clockwise" label:@"Reload" action:@selector(refreshPage)];
    self.addTabButton = [self control:@"plus" label:@"New tab" action:@selector(newTab)];
    self.tabsButton = [self control:@"square.on.square" label:@"Show tabs" action:@selector(showTabs)];
    self.closeButton = [self control:@"xmark" label:@"Close browser" action:@selector(closeBrowser)];
    self.shareButton = [self control:@"square.and.arrow.up" label:@"Share page" action:@selector(sharePage)];
    self.address.rightView = self.reloadButton;
    self.address.rightViewMode = UITextFieldViewModeUnlessEditing;
    self.address.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 12, 1)];
    self.address.leftViewMode = UITextFieldViewModeAlways;
    self.address.backgroundColor = UIColor.tertiarySystemFillColor;
    self.address.layer.cornerRadius = 21;
    self.address.clipsToBounds = YES;
    [self.address.heightAnchor constraintEqualToConstant:42].active = YES;
    UIStackView *bar = [[UIStackView alloc] initWithArrangedSubviews:@[self.backButton, self.forwardButton, self.address,
        self.shareButton, self.addTabButton, self.tabsButton, self.closeButton]];
    bar.alignment = UIStackViewAlignmentCenter;
    bar.translatesAutoresizingMaskIntoConstraints = NO;
    UIVisualEffectView *chrome = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterial]];
    chrome.translatesAutoresizingMaskIntoConstraints = NO;
    [chrome.contentView addSubview:bar];
    [self.view addSubview:chrome];
    self.progress = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleBar];
    self.progress.translatesAutoresizingMaskIntoConstraints = NO;
    [chrome.contentView addSubview:self.progress];
    self.content = [UIView new];
    self.content.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.content];
    self.failure = [UILabel new];
    self.failure.numberOfLines = 0;
    self.failure.textAlignment = NSTextAlignmentCenter;
    self.failure.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    self.failure.textColor = UIColor.secondaryLabelColor;
    self.failure.translatesAutoresizingMaskIntoConstraints = NO;
    [self.content addSubview:self.failure];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [chrome.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [chrome.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [chrome.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [bar.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:4],
        [bar.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-4],
        [bar.topAnchor constraintEqualToAnchor:safe.topAnchor constant:5],
        [bar.heightAnchor constraintEqualToConstant:44],
        [chrome.bottomAnchor constraintEqualToAnchor:bar.bottomAnchor constant:6],
        [self.progress.bottomAnchor constraintEqualToAnchor:chrome.bottomAnchor],
        [self.progress.leadingAnchor constraintEqualToAnchor:chrome.leadingAnchor],
        [self.progress.trailingAnchor constraintEqualToAnchor:chrome.trailingAnchor],
        [self.content.topAnchor constraintEqualToAnchor:chrome.bottomAnchor],
        [self.content.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [self.content.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [self.content.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
        [self.failure.centerYAnchor constraintEqualToAnchor:self.content.centerYAnchor],
        [self.failure.leadingAnchor constraintEqualToAnchor:self.content.leadingAnchor constant:24],
        [self.failure.trailingAnchor constraintEqualToAnchor:self.content.trailingAnchor constant:-24],
    ]];
    [self newTab];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self layoutControls];
}

- (void)layoutControls {
    BOOL editing = self.address.editing;
    CGFloat width = self.view.safeAreaLayoutGuide.layoutFrame.size.width;
    self.backButton.hidden = editing;
    self.forwardButton.hidden = editing || width < 370;
    self.shareButton.hidden = editing || width < 580;
    self.addTabButton.hidden = editing;
    self.tabsButton.hidden = editing;
    self.closeButton.accessibilityLabel = editing ? @"Cancel editing" : @"Close browser";
}

- (void)observePage:(SaushPage *)page enabled:(BOOL)enabled {
    for (NSString *key in @[@"URL", @"canGoBack", @"canGoForward", @"loading", @"estimatedProgress"]) {
        if (enabled) [page addObserver:self forKeyPath:key options:0 context:NULL];
        else [page removeObserver:self forKeyPath:key];
    }
}
- (void)dealloc { [self observePage:_web enabled:NO]; }

- (void)observeValueForKeyPath:(NSString *)key ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (object != self.web) {
        [super observeValueForKeyPath:key ofObject:object change:change context:context];
        return;
    }
    [self updateControls];
}

- (void)updateControls {
    self.backButton.enabled = self.web.canGoBack;
    self.forwardButton.enabled = self.web.canGoForward;
    self.shareButton.enabled = self.web.URL && !self.web.failure;
    self.tabsButton.accessibilityValue = @(self.pages.count).stringValue;
    self.progress.hidden = !self.web.loading;
    self.progress.progress = self.web.estimatedProgress;
    self.reloadButton.enabled = self.web.requestedURL != nil;
    self.reloadButton.accessibilityLabel = self.web.loading ? @"Stop loading" : @"Reload";
    [self.reloadButton setImage:[UIImage systemImageNamed:self.web.loading ? @"xmark" : @"arrow.clockwise"] forState:UIControlStateNormal];
    self.address.rightView = self.web.requestedURL ? self.reloadButton : nil;
    self.address.rightViewMode = UITextFieldViewModeUnlessEditing;
    self.failure.text = self.web.failure;
    self.failure.hidden = !self.web.failure;
    self.web.hidden = self.web.failure != nil;
    if (!self.address.editing) {
        NSURL *url = self.web.failure ? self.web.requestedURL : (self.web.URL ?: self.web.requestedURL);
        self.address.text = url.port ? [NSString stringWithFormat:@"%@:%@", url.host, url.port] : url.host;
    }
}

- (void)selectPage:(SaushPage *)page {
    [self.address resignFirstResponder];
    if (self.web != page) {
        [self.web capturePreview];
        [self observePage:self.web enabled:NO];
        [self.web removeFromSuperview];
        self.web = page;
        page.frame = self.content.bounds;
        page.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self.content insertSubview:page atIndex:0];
        [self observePage:page enabled:YES];
    }
    [self updateControls];
}

- (void)newTab {
    WKWebViewConfiguration *config = [WKWebViewConfiguration new];
    config.websiteDataStore = self.store;
    SaushPage *page = [[SaushPage alloc] initWithFrame:CGRectZero configuration:config];
    page.navigationDelegate = self;
    page.allowsBackForwardNavigationGestures = YES;
    [self.pages addObject:page];
    [self selectPage:page];
}

- (void)loadURL:(NSURL *)url {
    self.web.requestedURL = url;
    self.web.failure = nil;
    [self.web loadRequest:[NSURLRequest requestWithURL:url]];
    [self updateControls];
}

- (void)textFieldDidBeginEditing:(UITextField *)field {
    field.placeholder = @"Enter address";
    field.textAlignment = NSTextAlignmentLeft;
    field.text = (self.web.failure ? self.web.requestedURL : (self.web.URL ?: self.web.requestedURL)).absoluteString;
    [self layoutControls];
    dispatch_async(dispatch_get_main_queue(), ^{ if (field.editing) [field selectAll:nil]; });
}
- (void)textFieldDidEndEditing:(UITextField *)field {
    field.textAlignment = NSTextAlignmentCenter;
    [self layoutControls];
    [self updateControls];
}
- (BOOL)textFieldShouldReturn:(UITextField *)field {
    NSString *text = [field.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!text.length) { [field resignFirstResponder]; return YES; }
    if (![text containsString:@"://"]) {
        NSString *lower = text.lowercaseString;
        BOOL local = [lower hasPrefix:@"localhost:"] || [lower isEqual:@"localhost"] ||
            [lower hasPrefix:@"localhost/"] || [lower hasPrefix:@"127."] || [lower hasPrefix:@"[::1]"];
        text = [(local ? @"http://" : @"https://") stringByAppendingString:text];
    }
    NSURL *url = [NSURL URLWithString:text];
    if (!url.host.length || ![@[@"http", @"https"] containsObject:url.scheme.lowercaseString]) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Invalid address" message:@"Enter an HTTP or HTTPS address." preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return NO;
    }
    [field resignFirstResponder];
    [self loadURL:url];
    return YES;
}

- (void)back { [self.web goBack]; }
- (void)forward { [self.web goForward]; }
- (void)refreshPage {
    if (self.web.loading) [self.web stopLoading];
    else if (self.web.failure || !self.web.URL) [self loadURL:self.web.requestedURL];
    else [self.web reload];
}
- (void)sharePage {
    if (!self.web.URL) return;
    UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[self.web.URL] applicationActivities:nil];
    share.popoverPresentationController.sourceView = self.shareButton;
    share.popoverPresentationController.sourceRect = self.shareButton.bounds;
    [self presentViewController:share animated:YES completion:nil];
}

- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)action decisionHandler:(void (^)(WKNavigationActionPolicy))decision {
    NSURL *url = action.request.URL;
    BOOL allowed = [@[@"http", @"https"] containsObject:url.scheme.lowercaseString];
    if (!action.targetFrame) {
        decision(WKNavigationActionPolicyCancel);
        if (allowed && action.navigationType == WKNavigationTypeLinkActivated && webView == self.web) {
            [self newTab];
            [self.web loadRequest:action.request];
        }
        return;
    }
    if (action.targetFrame.mainFrame && allowed) {
        SaushPage *page = (SaushPage *)webView;
        page.requestedURL = url;
        page.failure = nil;
        page.preview = nil;
        if (page == self.web) [self updateControls];
    }
    decision(!action.targetFrame.mainFrame || allowed ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}

- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    if (error.code == NSURLErrorCancelled) return;
    SaushPage *page = (SaushPage *)webView;
    page.failure = [NSString stringWithFormat:@"%@\n\nCheck the server and port, then tap Reload.", error.localizedDescription];
    if (page == self.web) [self updateControls];
}
- (void)webView:(WKWebView *)webView didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    [self webView:webView didFailProvisionalNavigation:navigation withError:error];
}

- (void)closeBrowser {
    if (self.address.editing) { [self.address resignFirstResponder]; return; }
    [self dismissViewControllerAnimated:YES completion:^{ [self.returnPane becomeFirstResponder]; }];
}

#pragma mark Browser tabs

- (void)showTabs {
    [self.view endEditing:YES];
    [self.web capturePreview];
    UIViewController *overview = [UIViewController new];
    UICollectionViewFlowLayout *layout = [UICollectionViewFlowLayout new];
    layout.sectionInset = UIEdgeInsetsMake(16, 16, 16, 16);
    layout.minimumInteritemSpacing = 14;
    layout.minimumLineSpacing = 18;
    UICollectionView *grid = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:layout];
    self.grid = grid;
    grid.backgroundColor = UIColor.systemGroupedBackgroundColor;
    grid.dataSource = self;
    grid.delegate = self;
    [grid registerClass:UICollectionViewCell.class forCellWithReuseIdentifier:@"Page"];
    overview.view = grid;
    overview.title = [self tabCountTitle];
    overview.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd target:self action:@selector(addFromOverview)];
    overview.navigationItem.leftBarButtonItem.accessibilityLabel = @"New tab";
    overview.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(hideTabs)];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:overview];
    nav.sheetPresentationController.prefersGrabberVisible = YES;
    [self presentViewController:nav animated:YES completion:^{
        NSUInteger index = [self.pages indexOfObject:self.web];
        [grid reloadData];
        [grid scrollToItemAtIndexPath:[NSIndexPath indexPathForItem:index inSection:0] atScrollPosition:UICollectionViewScrollPositionCenteredVertically animated:NO];
    }];
}
- (NSString *)tabCountTitle {
    return self.pages.count == 1 ? @"1 Tab" : [NSString stringWithFormat:@"%lu Tabs", (unsigned long)self.pages.count];
}
- (void)hideTabs { [self dismissViewControllerAnimated:YES completion:nil]; }
- (void)addFromOverview { [self newTab]; [self hideTabs]; }

- (NSInteger)collectionView:(UICollectionView *)grid numberOfItemsInSection:(NSInteger)section {
    return self.pages.count;
}
- (CGSize)collectionView:(UICollectionView *)grid layout:(UICollectionViewLayout *)layout sizeForItemAtIndexPath:(NSIndexPath *)indexPath {
    CGFloat width = grid.bounds.size.width - grid.adjustedContentInset.left - grid.adjustedContentInset.right - 32;
    NSInteger columns = MAX(2, floor((width + 14) / 190));
    CGFloat item = floor((width - (columns-1) * 14) / columns);
    return CGSizeMake(item, item * 1.2 + 32);
}
- (UICollectionViewCell *)collectionView:(UICollectionView *)grid cellForItemAtIndexPath:(NSIndexPath *)path {
    UICollectionViewCell *cell = [grid dequeueReusableCellWithReuseIdentifier:@"Page" forIndexPath:path];
    SaushPage *page = self.pages[path.item];
    cell.accessibilityIdentifier = [NSString stringWithFormat:@"Browser tab %ld", (long)path.item+1];
    for (UIView *child in cell.contentView.subviews) [child removeFromSuperview];
    UIView *card = cell.contentView;
    CGRect previewFrame = card.bounds;
    previewFrame.size.height -= 32;
    UIImageView *image = [[UIImageView alloc] initWithFrame:previewFrame];
    image.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    image.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    image.layer.cornerRadius = 16;
    image.clipsToBounds = YES;
    image.layer.borderWidth = page == self.web ? 2.5 : 0.5;
    image.layer.borderColor = (page == self.web ? self.view.tintColor : UIColor.separatorColor).CGColor;
    [card addSubview:image];
    if (page.preview) {
        // Keep the top edge of short pages clear of the active-tab border.
        UIImageView *snapshot = [[UIImageView alloc] initWithImage:page.preview];
        snapshot.frame = CGRectInset(image.bounds, 6, 8);
        snapshot.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        snapshot.contentMode = UIViewContentModeScaleAspectFit;
        [image addSubview:snapshot];
    } else {
        UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:page.failure ? @"exclamationmark.circle" : @"globe"]];
        icon.tintColor = UIColor.tertiaryLabelColor;
        icon.contentMode = UIViewContentModeScaleAspectFit;
        icon.bounds = CGRectMake(0, 0, 36, 36);
        icon.center = image.center;
        icon.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
        [card addSubview:icon];
    }
    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(0, CGRectGetMaxY(previewFrame), previewFrame.size.width, 32)];
    title.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleTopMargin;
    title.text = page.pageName;
    title.textAlignment = NSTextAlignmentCenter;
    title.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    title.textColor = page == self.web ? self.view.tintColor : UIColor.labelColor;
    [card addSubview:title];
    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    close.frame = CGRectMake(CGRectGetWidth(card.bounds)-44, 0, 44, 44);
    close.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
    close.accessibilityLabel = [@"Close tab, " stringByAppendingString:page.pageName];
    [close setImage:[[UIImage systemImageNamed:@"xmark.circle.fill"] imageByApplyingSymbolConfiguration:
        [UIImageSymbolConfiguration configurationWithPaletteColors:@[UIColor.whiteColor, [UIColor.blackColor colorWithAlphaComponent:0.55]]]] forState:UIControlStateNormal];
    __weak typeof(self) weakSelf = self;
    [close addAction:[UIAction actionWithHandler:^(UIAction *action) { [weakSelf closePage:page]; }] forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:close];
    return cell;
}

- (void)collectionView:(UICollectionView *)grid didSelectItemAtIndexPath:(NSIndexPath *)path {
    [self selectPage:self.pages[path.item]];
    [self hideTabs];
}

- (void)closePage:(SaushPage *)page {
    NSUInteger index = [self.pages indexOfObject:page];
    if (index == NSNotFound) return;
    page.navigationDelegate = nil;
    [page stopLoading];
    [self.pages removeObjectAtIndex:index];
    if (!self.pages.count) {
        [self newTab];
        [self hideTabs];
        return;
    }
    if (self.web == page) [self selectPage:self.pages[MIN(index, self.pages.count-1)]];
    [self updateControls];
    [(UINavigationController *)self.presentedViewController topViewController].title = [self tabCountTitle];
    [self.grid reloadData];
}
@end

@interface TerminalViewController () <UIGestureRecognizerDelegate, UIDocumentPickerDelegate>

@property UITapGestureRecognizer *tapRecognizer;
@property (weak, nonatomic) IBOutlet TerminalView *termView;
@property (weak, nonatomic) IBOutlet NSLayoutConstraint *bottomConstraint;

@property (weak, nonatomic) IBOutlet UIButton *tabKey;
@property (weak, nonatomic) IBOutlet UIButton *controlKey;
@property (weak, nonatomic) IBOutlet UIButton *escapeKey;
@property (strong, nonatomic) IBOutletCollection(id) NSArray *barButtons;
@property (strong, nonatomic) IBOutletCollection(id) NSArray *barControls;

@property (weak, nonatomic) IBOutlet UIInputView *barView;
@property (weak, nonatomic) IBOutlet UIStackView *bar;
@property (weak, nonatomic) IBOutlet NSLayoutConstraint *barTop;
@property (weak, nonatomic) IBOutlet NSLayoutConstraint *barBottom;
@property (weak, nonatomic) IBOutlet NSLayoutConstraint *barLeading;
@property (weak, nonatomic) IBOutlet NSLayoutConstraint *barTrailing;
@property (weak, nonatomic) IBOutlet NSLayoutConstraint *barButtonWidth;
@property (weak, nonatomic) IBOutlet NSLayoutConstraint *barHeight;
@property (weak, nonatomic) IBOutlet UIView *settingsBadge;

@property (weak, nonatomic) IBOutlet UIButton *infoButton;
@property (weak, nonatomic) IBOutlet UIButton *pasteButton;
@property (weak, nonatomic) IBOutlet UIButton *hideKeyboardButton;

@property UIStackView *handBar;
@property UIButton *handSubmit;
@property UIButton *filesButton;
@property UIButton *browserButton;
@property SaushBrowser *browser;
@property NSMutableArray<SaushSessionTab *> *tabs;
@property UIScrollView *tabStrip;
@property UIStackView *tabActions;
@property UIButton *sessionsButton;
@property (weak) SaushSessionsList *sessionsList;
@property UIStackView *tabButtons;
@property NSArray *hostAliases;
@property UITextField *findField;
@property UIStackView *findBar;
@property (weak) Terminal *findTerminal;
@property UINavigationController *sidebarNavigation;
@property TerminalView *secondaryPane;
@property CGFloat paneFraction;
@property UIButton *divider;
@property UIButton *primaryTitle;
@property UIButton *secondaryTitle;
@property (weak) IBOutlet NSLayoutConstraint *terminalTrailing;
@property (weak, nonatomic) IBOutlet NSLayoutConstraint *terminalTop;
@property int sessionPid;
@property (nonatomic) Terminal *sessionTerminal;

@property BOOL ignoreKeyboardMotion;
@property (nonatomic) BOOL hasExternalKeyboard;

@end

@implementation TerminalViewController

- (void)viewDidLoad {
    [super viewDidLoad];

#if !ISH_LINUX
    int bootError = [AppDelegate bootError];
    if (bootError < 0) {
        NSString *message = [NSString stringWithFormat:@"could not boot"];
        NSString *subtitle = [NSString stringWithFormat:@"error code %d", bootError];
        if (bootError == _EINVAL)
            subtitle = [subtitle stringByAppendingString:@"\n(try reinstalling the app, see release notes for details)"];
        [self showMessage:message subtitle:subtitle];
        NSLog(@"boot failed with code %d", bootError);
    }
#endif

    self.terminal = self.terminal;
    [self.termView becomeFirstResponder];

    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self
               selector:@selector(keyboardDidSomething:)
                   name:UIKeyboardWillChangeFrameNotification
                 object:nil];
    [center addObserver:self
               selector:@selector(keyboardDidSomething:)
                   name:UIKeyboardDidChangeFrameNotification
                 object:nil];
    [center addObserver:self
               selector:@selector(_updateBadge)
                   name:FsUpdatedNotification
                 object:nil];


#if !ISH_LINUX
    self.tabStrip = [UIScrollView new];
    self.tabStrip.translatesAutoresizingMaskIntoConstraints = NO;
    self.tabStrip.showsHorizontalScrollIndicator = NO;
    [self.view addSubview:self.tabStrip];
    self.tabActions = [UIStackView new];
    self.tabActions.translatesAutoresizingMaskIntoConstraints = NO;
    self.tabActions.backgroundColor = UIColor.systemBackgroundColor;
    [self.view addSubview:self.tabActions];
    self.sessionsButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.sessionsButton setImage:[UIImage systemImageNamed:@"square.on.square"] forState:UIControlStateNormal];
    [self.sessionsButton addTarget:self action:@selector(showSessions) forControlEvents:UIControlEventTouchUpInside];
    [self.tabActions addArrangedSubview:self.sessionsButton];
    NSLayoutConstraint *sessionsWidth = [self.sessionsButton.widthAnchor constraintGreaterThanOrEqualToConstant:44];
    sessionsWidth.priority = UILayoutPriorityRequired - 1;
    sessionsWidth.active = YES;
    self.tabButtons = [UIStackView new];
    self.tabStrip.backgroundColor = UIColor.systemBackgroundColor;
    self.tabButtons.alignment = UIStackViewAlignmentCenter;
    self.tabButtons.spacing = 6;
    self.tabButtons.layoutMarginsRelativeArrangement = YES;
    self.tabButtons.layoutMargins = UIEdgeInsetsMake(2, 6, 2, 6);
    self.tabButtons.translatesAutoresizingMaskIntoConstraints = NO;
    [self.tabStrip addSubview:self.tabButtons];
    [NSLayoutConstraint activateConstraints:@[
        [self.tabStrip.leadingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor],
        [self.tabStrip.trailingAnchor constraintEqualToAnchor:self.tabActions.leadingAnchor],
        [self.tabActions.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor],
        [self.tabActions.topAnchor constraintEqualToAnchor:self.tabStrip.topAnchor],
        [self.tabActions.bottomAnchor constraintEqualToAnchor:self.tabStrip.bottomAnchor],
        [self.tabStrip.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [self.tabStrip.heightAnchor constraintEqualToConstant:48],
        [self.tabButtons.leadingAnchor constraintEqualToAnchor:self.tabStrip.contentLayoutGuide.leadingAnchor],
        [self.tabButtons.trailingAnchor constraintEqualToAnchor:self.tabStrip.contentLayoutGuide.trailingAnchor],
        [self.tabButtons.topAnchor constraintEqualToAnchor:self.tabStrip.contentLayoutGuide.topAnchor],
        [self.tabButtons.bottomAnchor constraintEqualToAnchor:self.tabStrip.contentLayoutGuide.bottomAnchor],
        [self.tabButtons.heightAnchor constraintEqualToAnchor:self.tabStrip.frameLayoutGuide.heightAnchor]
    ]];
    [self refreshTabs];
    self.filesButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.filesButton.accessibilityLabel = @"Terminal actions";
    [self.filesButton setImage:[UIImage systemImageNamed:@"ellipsis.circle"] forState:UIControlStateNormal];
    __weak typeof(self) weakSelf = self;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(programStatusChanged:) name:@"SaushProgramStatus" object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(handPaneChanged:) name:@"SaushPaneFocus" object:nil];
    self.filesButton.menu = [UIMenu menuWithTitle:@"" children:@[
        [UIAction actionWithTitle:@"Sessions" image:[UIImage systemImageNamed:@"sidebar.right"] identifier:nil handler:^(UIAction *action) { [weakSelf showSessions]; }],
        [UIAction actionWithTitle:@"Find in Scrollback…" image:[UIImage systemImageNamed:@"magnifyingglass"] identifier:nil handler:^(UIAction *action) { [weakSelf findInTerminal]; }],
        [UIAction actionWithTitle:@"Back to Live Output" image:[UIImage systemImageNamed:@"arrow.down.to.line"] identifier:nil handler:^(UIAction *action) { [[weakSelf focusedView].terminal.webView evaluateJavaScript:@"exports.scrollToBottom()" completionHandler:nil]; }],
        [UIDeferredMenuElement elementWithUncachedProvider:^(void (^completion)(NSArray<UIMenuElement *> *)) {
            if (weakSelf.view.safeAreaLayoutGuide.layoutFrame.size.width < 700) { completion(@[]); return; }
            completion(@[[UIAction actionWithTitle:weakSelf.secondaryPane ? @"Maximize Pane" : @"Split Terminal" image:[UIImage systemImageNamed:@"rectangle.split.2x1"] identifier:nil handler:^(UIAction *action) { [weakSelf splitPane]; }]]);
        }],
        [UIAction actionWithTitle:@"Import from Files…" image:[UIImage systemImageNamed:@"square.and.arrow.down"]
                       identifier:nil handler:^(__kindof UIAction *action) { [weakSelf chooseFilesToImport]; }],
        [UIAction actionWithTitle:@"Open Folder in Hand…" image:[UIImage systemImageNamed:@"terminal"]
                       identifier:nil handler:^(__kindof UIAction *action) { [weakSelf chooseHandFolder]; }],
        [UIAction actionWithTitle:@"Export a File…" image:[UIImage systemImageNamed:@"square.and.arrow.up"]
                       identifier:nil handler:^(__kindof UIAction *action) { SaushChooseFileToExport(weakSelf); }],
    ]];
    self.filesButton.menu = [UIMenu menuWithTitle:@"" children:[self.filesButton.menu.children arrayByAddingObjectsFromArray:@[
        [UIAction actionWithTitle:@"Paste" image:[UIImage systemImageNamed:@"doc.on.clipboard"] identifier:nil handler:^(UIAction *action) { [weakSelf.focusedView paste:nil]; }],
        [UIAction actionWithTitle:@"Settings" image:[UIImage systemImageNamed:@"gearshape"] identifier:nil handler:^(UIAction *action) { [weakSelf showAbout:nil]; }]
    ]]];
    self.filesButton.showsMenuAsPrimaryAction = YES;
    NSUInteger settingsIndex = [self.bar.arrangedSubviews indexOfObject:self.infoButton.superview];
    [self.bar insertArrangedSubview:self.filesButton atIndex:settingsIndex];
    [self.filesButton.widthAnchor constraintEqualToAnchor:self.infoButton.widthAnchor].active = YES;

    self.browserButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.browserButton setImage:[UIImage systemImageNamed:@"globe"] forState:UIControlStateNormal];
    self.browserButton.accessibilityLabel = @"Browser";
    [self.browserButton addTarget:self action:@selector(showBrowser) forControlEvents:UIControlEventTouchUpInside];
    [self.bar insertArrangedSubview:self.browserButton atIndex:settingsIndex];
    [self.browserButton.widthAnchor constraintEqualToAnchor:self.infoButton.widthAnchor].active = YES;
    self.infoButton.superview.hidden = YES;
    self.pasteButton.hidden = YES;

#endif
    [self _updateStyleFromPreferences:NO];
    
    if (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad) {
        [self.bar removeArrangedSubview:self.hideKeyboardButton];
        [self.hideKeyboardButton removeFromSuperview];
    }
    if (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPhone) {
        self.barHeight.constant = 36;
    } else {
        self.barHeight.constant = 43;
    }
    
    // SF Symbols is cool
    if (@available(iOS 13, *)) {
        [self.infoButton setImage:[UIImage systemImageNamed:@"gear"] forState:UIControlStateNormal];
        [self.pasteButton setImage:[UIImage systemImageNamed:@"doc.on.clipboard"] forState:UIControlStateNormal];
        [self.hideKeyboardButton setImage:[UIImage systemImageNamed:@"keyboard.chevron.compact.down"] forState:UIControlStateNormal];
        
        [self.tabKey setTitle:nil forState:UIControlStateNormal];
        [self.tabKey setImage:[UIImage systemImageNamed:@"arrow.right.to.line.alt"] forState:UIControlStateNormal];
        [self.controlKey setTitle:nil forState:UIControlStateNormal];
        [self.controlKey setImage:[UIImage systemImageNamed:@"control"] forState:UIControlStateNormal];
        [self.escapeKey setTitle:nil forState:UIControlStateNormal];
        [self.escapeKey setImage:[UIImage systemImageNamed:@"escape"] forState:UIControlStateNormal];
    }
    
    [UserPreferences.shared observe:@[@"hideStatusBar"] options:0 owner:self usingBlock:^(typeof(self) self) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self setNeedsStatusBarAppearanceUpdate];
        });
    }];
    [UserPreferences.shared observe:@[@"colorScheme", @"theme", @"hideExtraKeysWithExternalKeyboard"]
                            options:0 owner:self usingBlock:^(typeof(self) self) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self _updateStyleFromPreferences:YES];
        });
    }];
    [self _updateBadge];
}

- (void)awakeFromNib {
    [super awakeFromNib];
#if !ISH_LINUX
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(processExited:)
                                               name:ProcessExitedNotification
                                             object:nil];
#else
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(kernelPanicked:)
                                               name:KernelPanicNotification
                                             object:nil];
#endif
}

- (void)viewDidAppear:(BOOL)animated {
    [AppDelegate maybePresentStartupMessageOnViewController:self];
    [super viewDidAppear:animated];
}

- (void)startNewSession {
    int err = [self startSession];
    if (err < 0) {
        [self showMessage:@"could not start session"
                 subtitle:[NSString stringWithFormat:@"error code %d", err]];
    }
}

- (void)reconnectSessionFromTerminalUUID:(NSUUID *)uuid {
    self.sessionTerminal = [Terminal terminalWithUUID:uuid];
    if (self.sessionTerminal == nil)
        [self startNewSession];
}

- (NSUUID *)sessionTerminalUUID {
    return self.terminal.uuid;
}

- (int)startSession {
    return [self startSessionWithCommand:UserPreferences.shared.launchCommand];
}

- (int)startSessionWithCommand:(NSArray<NSString *> *)command {

#if !ISH_LINUX
    int err = become_new_init_child();
    if (err < 0)
        return err;
    struct tty *tty;
    Terminal *terminal = [Terminal createPseudoTerminal:&tty];
    if (terminal == nil) {
        NSAssert(IS_ERR(tty), @"tty should be error");
        return (int) PTR_ERR(tty);
    }
    NSString *stdioFile = [NSString stringWithFormat:@"/dev/pts/%d", tty->num];
    err = create_stdio(stdioFile.fileSystemRepresentation, TTY_PSEUDO_SLAVE_MAJOR, tty->num);
    if (err < 0)
        return err;
    tty_release(tty);

    char argv[4096];
    [Terminal convertCommand:command toArgs:argv limitSize:sizeof(argv)];
    const char *envp = "TERM=xterm-256color\0";
    err = do_execve(command[0].UTF8String, command.count, argv, envp);
    if (err < 0)
        return err;
    self.sessionTerminal = terminal;
    self.sessionPid = current->pid;
    task_start(current);
#else
    const char *argv_arr[command.count + 1];
    for (NSUInteger i = 0; i < command.count; i++)
        argv_arr[i] = command[i].UTF8String;
    argv_arr[command.count] = NULL;
    const char *envp_arr[] = {
        "TERM=xterm-256color",
        NULL,
    };
    const char *const *argv = argv_arr;
    const char *const *envp = envp_arr;
    __block Terminal *terminal = nil;
    __block int sessionPid = 0;
    __block int err = 1;
    sync_do_in_workqueue(^(void (^done)(void)) {
        linux_start_session(argv[0], argv, envp, ^(int retval, int pid, nsobj_t term) {
            err = retval;
            if (term)
                terminal = CFBridgingRelease(term);
            sessionPid = pid;
            done();
        });
    });
    NSAssert(err <= 0, @"session start did not finish??");
    if (err < 0)
        return err;
    self.sessionTerminal = terminal;
    self.sessionPid = sessionPid;
#endif
    return 0;
}

#if !ISH_LINUX
- (void)processExited:(NSNotification *)notif {
    int pid = [notif.userInfo[@"pid"] intValue];
    for (SaushSessionTab *tab in self.tabs) {
        if (pid != tab.pid) continue;
        tab.failed = [notif.userInfo[@"code"] intValue] != 0;
        tab.pid = 0;
        if (tab.endingTarget && !tab.failed) {
            NSMutableDictionary *saved = [[NSUserDefaults.standardUserDefaults dictionaryForKey:@"NamedTmuxSessions"] mutableCopy];
            NSMutableDictionary *names = [saved[tab.host] mutableCopy];
            [names removeObjectForKey:tab.endingTarget];
            if (names) saved[tab.host] = names;
            if (saved) [NSUserDefaults.standardUserDefaults setObject:saved forKey:@"NamedTmuxSessions"];
            for (SaushSessionTab *open in self.tabs.copy)
                if ([open.host isEqual:tab.host] && [open.target isEqual:tab.endingTarget]) [self closeTab:open];
        }
        [tab.terminal destroy];
        if (self.terminal == tab.terminal) self.sessionPid = 0;
        if (tab.closesOnSuccess && [notif.userInfo[@"code"] intValue] == 0)
            [self removeTab:tab];
        else
            [self refreshTabs];
        return;
    }
    if (pid != self.sessionPid) return;
    [self.sessionTerminal destroy];
    // On iOS 13, there are multiple windows, so just close this one.
    if (@available(iOS 13, *)) {
        // On iPhone, destroying scenes will fail, but the error doesn't actually go to the error handler, which is really stupid. Apple doesn't fix bugs, so I'm forced to just add a check here.
        if (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad && self.sceneSession != nil) {
            [UIApplication.sharedApplication requestSceneSessionDestruction:self.sceneSession options:nil errorHandler:^(NSError *error) {
                NSLog(@"scene destruction error %@", error);
                self.sceneSession = nil;
                [self processExited:notif];
            }];
            return;
        }
    }
    current = NULL; // it's been freed
    [self startNewSession];
}
#endif

#if ISH_LINUX
- (void)kernelPanicked:(NSNotification *)notif {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"panik" message:notif.userInfo[@"message"] preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"k" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}
#endif

- (void)showMessage:(NSString *)message subtitle:(NSString *)subtitle {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:message message:subtitle preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"k"
                                                  style:UIAlertActionStyleDefault
                                                handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
    });
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (object == [UserPreferences shared]) {
        [self _updateStyleFromPreferences:YES];
    } else {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
    }
}

- (void)_updateStyleFromPreferences:(BOOL)animated {
    NSAssert(NSThread.isMainThread, @"This method needs to be called on the main thread");
    NSTimeInterval duration = animated ? 0.1 : 0;
    [UIView animateWithDuration:duration animations:^{
        self.view.backgroundColor = [[UIColor alloc] ish_initWithHexString:UserPreferences.shared.palette.backgroundColor];
        UIKeyboardAppearance keyAppearance = UserPreferences.shared.keyboardAppearance;
        self.termView.keyboardAppearance = keyAppearance;
        for (BarButton *button in self.barButtons) {
            button.keyAppearance = keyAppearance;
        }
        UIColor *tintColor = keyAppearance == UIKeyboardAppearanceLight ? UIColor.blackColor : UIColor.whiteColor;
        self.filesButton.tintColor = tintColor;
        self.browserButton.tintColor = tintColor;
        self.handBar.tintColor = tintColor;
        for (UIControl *control in self.barControls) {
            control.tintColor = tintColor;
        }
    }];
    UIView *oldBarView = self.termView.inputAccessoryView;
    if (UserPreferences.shared.hideExtraKeysWithExternalKeyboard && self.hasExternalKeyboard) {
        self.termView.inputAccessoryView = nil;
    } else {
        self.termView.inputAccessoryView = self.barView;
    }
    if (self.termView.inputAccessoryView != oldBarView && self.termView.isFirstResponder) {
        dispatch_async(dispatch_get_main_queue(), ^{
            self.ignoreKeyboardMotion = YES; // avoid infinite recursion
            [self.termView reloadInputViews];
            self.ignoreKeyboardMotion = NO;
        });
    }
}
- (void)_updateStyleAnimated {
    [self _updateStyleFromPreferences:YES];
}

- (void)_updateBadge {
    self.settingsBadge.hidden = !FsNeedsRepositoryUpdate();
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return UserPreferences.shared.statusBarStyle;
}

- (BOOL)prefersStatusBarHidden {
    return UserPreferences.shared.hideStatusBar;
}

- (void)keyboardDidSomething:(NSNotification *)notification {
    if (self.ignoreKeyboardMotion)
        return;

    CGRect screenKeyboardFrame = [notification.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    UIScreen *screen = UIScreen.mainScreen;
    // notification.object is nil before iOS 16.1 and the correct UIScreen after iOS 16.1
    if (notification.object != nil)
        screen = notification.object;
    CGRect keyboardFrame = [self.view convertRect:screenKeyboardFrame fromCoordinateSpace:screen.coordinateSpace];
    if (CGRectEqualToRect(keyboardFrame, CGRectZero))
        return;
    CGRect intersection = CGRectIntersection(keyboardFrame, self.view.bounds);
    keyboardFrame = intersection;
    NSLog(@"%@ %@", notification.name, @(keyboardFrame));
    self.hasExternalKeyboard = keyboardFrame.size.height < 100;
    CGFloat pad = CGRectGetMaxY(self.view.bounds) - CGRectGetMinY(keyboardFrame);
    // The keyboard appears to be undocked. This means it can either be split or
    // truly floating. In the former case we want to keep the pad, but in the
    // latter we should fall back to the input accessory view instead of the
    // keyboard.
    if (pad != keyboardFrame.size.height && keyboardFrame.size.width != UIScreen.mainScreen.bounds.size.width) {
        pad = MAX(self.view.safeAreaInsets.bottom, self.termView.inputAccessoryView.frame.size.height);
    }
    // NSLog(@"pad %f", pad);
    self.bottomConstraint.constant = pad;

    BOOL initialLayout = self.termView.needsUpdateConstraints;
    [self.view setNeedsUpdateConstraints];
    if (!initialLayout) {
        // if initial layout hasn't happened yet, the terminal view is going to be at a really weird place, so animating it is going to look really bad
        NSNumber *interval = notification.userInfo[UIKeyboardAnimationDurationUserInfoKey];
        NSNumber *curve = notification.userInfo[UIKeyboardAnimationCurveUserInfoKey];
        [UIView animateWithDuration:interval.doubleValue
                              delay:0
                            options:curve.integerValue << 16
                         animations:^{
                             [self.view layoutIfNeeded];
                         }
                         completion:nil];
    }
}

- (void)setHasExternalKeyboard:(BOOL)hasExternalKeyboard {
    _hasExternalKeyboard = hasExternalKeyboard;
    [self _updateStyleFromPreferences:YES];
}

- (void)prepareForSegue:(UIStoryboardSegue *)segue sender:(id)sender {
    if ([segue.identifier isEqualToString:@"embed"]) {
        // You might want to check if this is your embed segue here
        // in case there are other segues triggered from this view controller.
        segue.destinationViewController.view.translatesAutoresizingMaskIntoConstraints = NO;
    }
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    // Hack to resolve a layering mismatch between the UI and preferences.
    if (@available(iOS 12.0, *)) {
        if (previousTraitCollection.userInterfaceStyle != self.traitCollection.userInterfaceStyle) {
            // Ensure that the relevant things listening for this will update.
            UserPreferences.shared.colorScheme = UserPreferences.shared.colorScheme;
#if !ISH_LINUX
            if (self.tabStrip) [self refreshTabs];
#endif
        }
    }
}

#pragma mark Bar

#if !ISH_LINUX
- (TerminalView *)focusedView { return self.secondaryPane.isFirstResponder ? self.secondaryPane : self.termView; }
- (void)handPaneChanged:(NSNotification *)note {
    if (note.object == self.focusedView.terminal) [self updateHandBar];
}

- (void)updateHandBar {
    Terminal *terminal = self.focusedView.terminal;
    if (!self.barView || (!terminal.handControls && !self.handBar)) return;
    if (!self.handBar) {
        UIStackView *stack = [UIStackView new];
        self.handBar = stack;
        stack.distribution = UIStackViewDistributionFillEqually;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        stack.tintColor = self.browserButton.tintColor;
        [self.barView addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[
            [stack.leadingAnchor constraintEqualToAnchor:self.barView.safeAreaLayoutGuide.leadingAnchor],
            [stack.trailingAnchor constraintEqualToAnchor:self.barView.safeAreaLayoutGuide.trailingAnchor],
            [stack.topAnchor constraintEqualToAnchor:self.barView.topAnchor],
            [stack.bottomAnchor constraintEqualToAnchor:self.barView.bottomAnchor]
        ]];
        NSArray *symbols = @[@"plus", @"slash.circle", @"at", @"arrow.uturn.backward", @"globe", @"ellipsis.circle", @"keyboard.chevron.compact.down", @"arrow.up.circle.fill"];
        NSArray *labels = @[@"Attach workspace file", @"Commands", @"Reference file", @"Previous prompt", @"Browser", @"Terminal actions", @"Hide keyboard", @"Send"];
        for (NSUInteger i = 0; i < symbols.count; i++) {
            UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
            button.tag = i;
            button.accessibilityLabel = labels[i];
            if (i == 1) {
                [button setTitle:@"/" forState:UIControlStateNormal];
                button.titleLabel.font = [UIFont systemFontOfSize:22 weight:UIFontWeightMedium];
            } else [button setImage:[UIImage systemImageNamed:symbols[i]] forState:UIControlStateNormal];
            if (i == 4) {
                [button addTarget:self action:@selector(showBrowser) forControlEvents:UIControlEventTouchUpInside];
            } else if (i == 5) {
                button.menu = self.filesButton.menu;
                button.showsMenuAsPrimaryAction = YES;
            } else [button addTarget:self action:@selector(handButtonPressed:) forControlEvents:UIControlEventTouchUpInside];
            [stack addArrangedSubview:button];
        }
        self.handSubmit = stack.arrangedSubviews.lastObject;
    }
    self.bar.hidden = terminal.handControls;
    self.handBar.hidden = !terminal.handControls;
    self.barHeight.constant = terminal.handControls ? 44 : (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPhone ? 36 : 43);
    BOOL busy = [terminal.programStatus isEqual:@"Working"];
    self.handSubmit.tag = busy ? 8 : 7;
    self.handSubmit.accessibilityLabel = busy ? @"Stop" : @"Send";
    self.handSubmit.tintColor = busy ? UIColor.systemRedColor : UIColor.systemBlueColor;
    UIImageSymbolConfiguration *size = [UIImageSymbolConfiguration configurationWithPointSize:24 weight:UIImageSymbolWeightMedium];
    [self.handSubmit setImage:[UIImage systemImageNamed:busy ? @"stop.circle.fill" : @"arrow.up.circle.fill" withConfiguration:size] forState:UIControlStateNormal];
}

- (void)handButtonPressed:(UIButton *)button {
    TerminalView *pane = self.focusedView;
    if (!pane.terminal.handControls) return;
    if (button.tag == 6) { [pane resignFirstResponder]; return; }
    // F13 through F18 are decoded as actions only in Hand's compact interface.
    NSArray *codes = @[@25, @26, @28, @29, @0, @0, @0, @31, @32];
    NSString *key = [NSString stringWithFormat:@"\x1b[%@~", codes[button.tag]];
    [pane.terminal sendInput:[key dataUsingEncoding:NSUTF8StringEncoding]];
}

- (void)programStatusChanged:(NSNotification *)note {
    [self handPaneChanged:note];
    for (SaushSessionTab *tab in self.tabs) if (tab.terminal == note.object) { [self refreshTabs]; break; }
}
- (void)closeFind {
    [self.findTerminal.webView evaluateJavaScript:@"exports.clearFind()" completionHandler:nil];
    [self.findBar removeFromSuperview]; self.findBar = nil; self.findField = nil; self.findTerminal = nil;
}
- (void)findRowInDirection:(NSInteger)step {
    if (!self.findField.text.length) return;
    UITextField *field = self.findField;
    NSString *query = field.text;
    [self.findTerminal.webView callAsyncJavaScript:@"return exports.findRow(query, direction)"
        arguments:@{@"query":query,@"direction":@(step)} inFrame:nil inContentWorld:WKContentWorld.pageWorld completionHandler:^(id row, NSError *error) {
        if (self.findField != field || ![field.text isEqual:query]) return;
        field.textColor = [row integerValue] ? UIColor.labelColor : UIColor.systemRedColor;
        UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, [row integerValue] ? [NSString stringWithFormat:@"Line %@",row] : @"No matches");
    }];
}
- (void)findInTerminal {
    if (self.findBar) { [self.findField becomeFirstResponder]; return; }
    TerminalView *pane = self.focusedView;
    self.findTerminal = pane.terminal;
    self.findField = [UITextField new]; self.findField.placeholder = @"Find in scrollback";
    self.findField.clearButtonMode = UITextFieldViewModeWhileEditing;
    self.findField.autocorrectionType = UITextAutocorrectionTypeNo;
    self.findField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.findField.returnKeyType = UIReturnKeySearch;
    [self.findField addAction:[UIAction actionWithHandler:^(UIAction *action) { [self findRowInDirection:1]; }] forControlEvents:UIControlEventEditingDidEndOnExit];
    self.findBar = [[UIStackView alloc] initWithArrangedSubviews:@[self.findField]];
    self.findBar.backgroundColor = UIColor.secondarySystemBackgroundColor;
    self.findBar.layoutMarginsRelativeArrangement = YES;
    self.findBar.layoutMargins = UIEdgeInsetsMake(0,10,0,4);
    self.findBar.layer.cornerRadius = 10;
    for (NSString *symbol in @[@"chevron.up",@"chevron.down",@"xmark"]) {
        UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
        [button.widthAnchor constraintEqualToConstant:44].active = YES;
        [button setImage:[UIImage systemImageNamed:symbol] forState:UIControlStateNormal];
        BOOL close = [symbol isEqual:@"xmark"], prev = [symbol isEqual:@"chevron.up"];
        button.accessibilityLabel = close ? @"Close find" : prev ? @"Previous match" : @"Next match";
        [button addAction:[UIAction actionWithHandler:^(UIAction *action) {
            if (close) { [self closeFind]; [pane becomeFirstResponder]; } else [self findRowInDirection:prev ? -1 : 1];
        }] forControlEvents:UIControlEventTouchUpInside];
        [self.findBar addArrangedSubview:button];
    }
    [self.view addSubview:self.findBar]; self.findBar.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[
        [self.findBar.topAnchor constraintEqualToAnchor:pane.topAnchor constant:4],
        [self.findBar.leadingAnchor constraintEqualToAnchor:pane.leadingAnchor constant:4],
        [self.findBar.trailingAnchor constraintEqualToAnchor:pane.trailingAnchor constant:-4],
        [self.findBar.heightAnchor constraintEqualToConstant:44]]];
    [self.findField becomeFirstResponder];
}
- (void)selectTab:(SaushSessionTab *)tab {
    [self closeFind];
    if (self.secondaryPane && self.secondaryPane.terminal == tab.terminal) [self hideSecondPane];
    tab.visited = NSDate.date;
    self.sessionTerminal = tab.terminal;
    self.sessionPid = tab.pid;
    self.terminal = tab.terminal;
    [self refreshTabs];
    [self.termView becomeFirstResponder];
}

- (void)removeTab:(SaushSessionTab *)tab {
    NSUInteger index = [self.tabs indexOfObjectIdenticalTo:tab];
    if (index == NSNotFound) return;
    BOOL active = self.terminal == tab.terminal;
    if (self.secondaryPane && self.secondaryPane.terminal == tab.terminal) [self hideSecondPane];
    [self.tabs removeObjectAtIndex:index];
    if (active && self.tabs.count) {
        [self selectTab:self.tabs[index > 0 ? index - 1 : 0]];
    } else {
        if (active) [self startNewSession];
        [self refreshTabs];
    }
}

- (void)closeTab:(SaushSessionTab *)tab {
    if (tab.pid > 1) {
        // Each terminal starts its own guest session. Include foreground jobs
        // and SSH transport children even if the shell enabled job control.
        lock(&pids_lock);
        // The UI thread can still have the last launched task in its TLS.
        // Deliver as init so a sleeping session leader gets woken.
        struct task *previous = current;
        current = pid_get_task(1);
        struct pid *session = pid_get(tab.pid);
        if (session) {
            struct tgroup *group;
            list_for_each_entry(&session->session, group, session)
                send_signal(group->leader, SIGKILL_, SIGINFO_NIL);
        }
        current = previous;
        unlock(&pids_lock);
        [tab.terminal destroy];
    }
    [self removeTab:tab];
}

- (void)trackLocal {
    if (self.tabs.count || !self.sessionTerminal) return;
    SaushSessionTab *local = [SaushSessionTab new];
    local.label = @"Local";
    local.terminal = self.sessionTerminal;
    local.pid = self.sessionPid;
    local.command = UserPreferences.shared.launchCommand;
    self.tabs = [NSMutableArray arrayWithObject:local];
}

- (NSArray *)sessionRows {
    NSMutableArray *rows = [self.tabs mutableCopy] ?: [NSMutableArray new];
    NSDictionary *saved = [NSUserDefaults.standardUserDefaults dictionaryForKey:@"NamedTmuxSessions"];
    for (NSString *alias in self.hostAliases) {
        SaushSessionTab *host = [SaushSessionTab new];
        host.hostEntry = YES; host.label = alias; host.host = alias;
        [rows addObject:host];
        for (NSString *name in saved[alias]) {
            BOOL open = NO;
            for (SaushSessionTab *tab in self.tabs)
                if ([tab.host isEqual:alias] && [tab.target isEqual:name]) open = YES;
            if (open) continue;
            SaushSessionTab *tab = [SaushSessionTab new];
            tab.host = alias; tab.target = name; tab.label = name;
            tab.visited = saved[alias][name];
            [rows addObject:tab];
        }
    }
    return rows;
}

- (void)afterPicker:(void (^)(void))action {
    if (self.sessionsList && !self.sessionsList.sidebar)
        [self dismissViewControllerAnimated:YES completion:action];
    else action();
}

- (void)showBrowser {
    if (self.presentedViewController) return;
    if (!self.browser) {
        self.browser = [SaushBrowser new];
        self.browser.modalPresentationStyle = UIModalPresentationFullScreen;
    }
    self.browser.returnPane = self.focusedView;
    [self.browser.returnPane resignFirstResponder];
    [self presentViewController:self.browser animated:YES completion:nil];
}

- (void)showSessions {
    if (self.sessionsList) { [self dismissSessions]; return; }
    if (self.presentedViewController) return;
    [self trackLocal];
    SaushSessionsList *list = [[SaushSessionsList alloc] initWithStyle:UITableViewStyleInsetGrouped];
    list.title = @"Sessions";
    list.sessions = [self sessionRows];
    list.selectedTerminal = self.terminal;
    __weak typeof(self) weakSelf = self;
    list.hostMenu = ^UIMenu *(NSString *alias) { return [weakSelf menuForHost:alias]; };
    list.selectSession = ^(SaushSessionTab *tab) {
        if (tab.hostEntry) [weakSelf openHost:tab.host withClient:@"ssh"];
        else if (tab.target && !tab.pid) [weakSelf resumeHost:tab.host name:tab.target];
        else [weakSelf selectTab:tab];
    };
    list.closeSession = ^(SaushSessionTab *tab) { [weakSelf closeTab:tab]; };
    list.navigationItem.leftBarButtonItem = list.editButtonItem;
    list.navigationItem.rightBarButtonItems = @[
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(dismissSessions)],
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd target:self action:@selector(addHostFromList)]];
    list.navigationItem.rightBarButtonItems.lastObject.accessibilityLabel = @"Add Host";
    self.sessionsList = list;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:list];
    list.sidebar = self.view.bounds.size.width >= 760;
    if (list.sidebar) {
        list.navigationItem.leftBarButtonItem = nil;
        self.sidebarNavigation = nav;
        [self addChildViewController:nav]; [self.view addSubview:nav.view]; [nav didMoveToParentViewController:self];
        [self.view setNeedsLayout];
    } else [self presentViewController:nav animated:YES completion:nil];
    SaushReadHosts(^(NSArray *hosts, NSString *error) {
        self.hostAliases = hosts;
        list.sessions = [self sessionRows];
        if (error && self.sessionsList == list) list.navigationItem.prompt = error;
    });
}
- (void)addHostFromList {
    [self afterPicker:^{ [self editNewHost:@[] message:nil]; }];
}
- (void)dismissSessions {
    if (self.sidebarNavigation) {
        UINavigationController *nav = self.sidebarNavigation;
        [nav willMoveToParentViewController:nil]; [nav.view removeFromSuperview]; [nav removeFromParentViewController];
        self.sidebarNavigation = nil; self.sessionsList = nil; [self.view setNeedsLayout];
    } else [self.sessionsList dismissViewControllerAnimated:YES completion:nil];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect area = self.view.safeAreaLayoutGuide.layoutFrame;
    if (area.size.width < 700 && self.sidebarNavigation) [self dismissSessions];
    if (area.size.width < 700 && self.secondaryPane) [self hideSecondPane];
    CGFloat sidebar = self.sidebarNavigation ? MIN(288, floor(area.size.width * 0.30)) : 0;
    CGFloat terminalRight = CGRectGetMaxX(area) - sidebar;
    self.sidebarNavigation.view.frame = CGRectMake(terminalRight, area.origin.y + self.terminalTop.constant, sidebar, MAX(0,CGRectGetMaxY(self.termView.frame)-area.origin.y-self.terminalTop.constant));
    CGFloat width = self.secondaryPane ? floor((area.size.width-sidebar)*self.paneFraction) : 0;
    self.terminalTrailing.constant = -(sidebar + width);
    CGRect second = CGRectMake(terminalRight-width+6, self.termView.frame.origin.y, MAX(0,width-6), self.termView.bounds.size.height);
    self.secondaryPane.frame = second;
    if (self.secondaryPane) {
        self.primaryTitle.frame = CGRectMake(self.termView.frame.origin.x, self.termView.frame.origin.y-32, self.termView.bounds.size.width, 32);
        self.secondaryTitle.frame = CGRectMake(second.origin.x, second.origin.y-32, second.size.width, 32);
    }
    self.divider.frame = CGRectMake(CGRectGetMinX(second)-14,second.origin.y,24,second.size.height);
    CGFloat available = self.tabStrip.bounds.size.width + (self.sessionsButton.hidden ? 0 : self.sessionsButton.bounds.size.width);
    self.sessionsButton.hidden = self.tabButtons.bounds.size.width <= available + 0.5;
}

- (void)hideSecondPane {
    if (self.secondaryPane && self.findTerminal == self.secondaryPane.terminal) [self closeFind];
    [self.primaryTitle removeFromSuperview]; self.primaryTitle = nil;
    [self.secondaryTitle removeFromSuperview]; self.secondaryTitle = nil;
    if (self.secondaryPane) self.terminalTop.constant -= 32;
    self.secondaryPane.terminal = nil;
    [self.secondaryPane removeFromSuperview]; self.secondaryPane = nil;
    [self.divider removeFromSuperview]; self.divider = nil;
    [self.view setNeedsLayout];
}
- (void)maximizeFocusedPane {
    Terminal *focus = self.focusedView.terminal;
    [self hideSecondPane];
    for (SaushSessionTab *tab in self.tabs) if (tab.terminal == focus) { [self selectTab:tab]; break; }
}
- (void)splitPane {
    if (self.secondaryPane) { [self maximizeFocusedPane]; return; }
    [self trackLocal];
    Terminal *previous = self.terminal;
    [self openTab:@"Local shell" host:nil arguments:UserPreferences.shared.launchCommand];
    if (previous == self.terminal) return;
    [self showBeside:previous];
}
- (void)showBeside:(Terminal *)previous {
    if (!previous || previous == self.terminal) return;
    [self hideSecondPane];
    self.secondaryPane = [[TerminalView alloc] initWithFrame:CGRectZero];
    self.secondaryPane.canBecomeFirstResponder = YES;
    self.secondaryPane.inputAccessoryView = self.barView;
    self.secondaryPane.controlKey = self.controlKey;
    self.secondaryPane.terminal = previous;
    [self.view addSubview:self.secondaryPane];
    self.paneFraction = 0.5;
    self.terminalTop.constant += 32;
    self.primaryTitle = [self paneTitle];
    self.secondaryTitle = [self paneTitle];
    [self refreshPaneTitles];

    self.divider = [UIButton buttonWithType:UIButtonTypeSystem];
    self.divider.accessibilityLabel = @"Pane divider";
    self.divider.accessibilityHint = @"Drag to resize, or tap to maximize the focused pane.";
    [self.divider setImage:[UIImage systemImageNamed:@"line.3.horizontal"] forState:UIControlStateNormal];
    [self.divider addTarget:self action:@selector(maximizeFocusedPane) forControlEvents:UIControlEventTouchUpInside];
    [self.divider addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(resizePane:)]];
    [self.view addSubview:self.divider]; [self.view setNeedsLayout];
}
- (UIButton *)paneTitle {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    button.backgroundColor = UIColor.secondarySystemBackgroundColor;
    [button setImage:[UIImage systemImageNamed:@"arrow.up.left.and.arrow.down.right"] forState:UIControlStateNormal];
    [button addTarget:self action:@selector(maximizeTitle:) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:button];
    return button;
}
- (void)refreshPaneTitles {
    if (!self.secondaryPane) return;
    for (SaushSessionTab *tab in self.tabs) {
        UIButton *title = tab.terminal == self.terminal ? self.primaryTitle :
            tab.terminal == self.secondaryPane.terminal ? self.secondaryTitle : nil;
        [title setTitle:[@"  " stringByAppendingString:tab.label] forState:UIControlStateNormal];
        title.accessibilityLabel = [@"Maximize " stringByAppendingString:tab.label];
    }
}
- (void)maximizeTitle:(UIButton *)sender {
    Terminal *chosen = sender == self.secondaryTitle ? self.secondaryPane.terminal : self.terminal;
    [self hideSecondPane];
    for (SaushSessionTab *tab in self.tabs) if (tab.terminal == chosen) { [self selectTab:tab]; break; }
}
- (void)resizePane:(UIPanGestureRecognizer *)gesture {
    CGFloat width = self.view.safeAreaLayoutGuide.layoutFrame.size.width - self.sidebarNavigation.view.bounds.size.width;
    self.paneFraction = MIN(0.7, MAX(0.3, self.paneFraction - [gesture translationInView:self.view].x / MAX(width,1)));
    [gesture setTranslation:CGPointZero inView:self.view]; [self.view setNeedsLayout];
}

- (void)refreshTabs {
    __weak typeof(self) weakSelf = self;
    UIView *selected = nil;
    BOOL collapsed = !self.tabs.count || (self.tabs.count == 1 && [self.tabs.firstObject.label isEqual:@"Local"] && self.tabs.firstObject.pid);
    self.tabStrip.hidden = self.tabActions.hidden = collapsed;
    self.sessionsList.sessions = [self sessionRows];
    self.sessionsList.selectedTerminal = self.terminal;
    [self.sessionsList.tableView reloadData];
    if (!self.tabs.count && self.sessionsList) [self trackLocal];
    for (UIView *v in self.tabActions.arrangedSubviews)
        if (v != self.sessionsButton) [v removeFromSuperview];
    [self.sessionsButton setTitle:[NSString stringWithFormat:@" %lu", (unsigned long)self.tabs.count] forState:UIControlStateNormal];
    self.sessionsButton.accessibilityLabel = [NSString stringWithFormat:@"Sessions (%lu)", (unsigned long)self.tabs.count];
    self.terminalTop.constant = (collapsed ? 0 : 48) + (self.secondaryPane ? 32 : 0);
    [self refreshPaneTitles];
    for (UIView *v in self.tabButtons.arrangedSubviews) [v removeFromSuperview];
    for (SaushSessionTab *tab in self.tabs) {
        BOOL active = self.terminal == tab.terminal;
        UIStackView *item = [UIStackView new];
        item.layer.cornerRadius = 8;
        item.layer.cornerCurve = kCACornerCurveContinuous;
        item.backgroundColor = active ? [self.view.tintColor colorWithAlphaComponent:0.09] : UIColor.clearColor;
        item.layer.borderWidth = active ? 1 : 0.5;
        item.layer.borderColor = (active ? self.view.tintColor : UIColor.separatorColor).CGColor;
        [self.tabButtons addArrangedSubview:item];

        UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
        NSString *state = tab.pid ? tab.terminal.programStatus : @"Ended";
        NSString *title = state ? [NSString stringWithFormat:@"%@ · %@",tab.label,state] : tab.label;
        [button setTitle:title forState:UIControlStateNormal];
        button.contentEdgeInsets = UIEdgeInsetsMake(0, 12, 0, 12);
        button.titleLabel.font = [UIFont systemFontOfSize:15 weight:active ? UIFontWeightSemibold : UIFontWeightRegular];
        button.titleLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
        CGFloat textWidth = [title sizeWithAttributes:@{NSFontAttributeName:[UIFont systemFontOfSize:15 weight:UIFontWeightSemibold]}].width;
        [button.widthAnchor constraintEqualToConstant:MIN(190, ceil(textWidth) + 26)].active = YES;
        [button.heightAnchor constraintEqualToConstant:44].active = YES;
        [button setTitleColor:active ? self.view.tintColor : UIColor.secondaryLabelColor forState:UIControlStateNormal];
        [button addAction:[UIAction actionWithHandler:^(UIAction *action) { [weakSelf selectTab:tab]; }]
             forControlEvents:UIControlEventTouchUpInside];
        if (!active && self.view.bounds.size.width >= 700) {
            button.menu = [UIMenu menuWithTitle:@"" children:@[[UIAction actionWithTitle:@"Show Beside Current Session" image:[UIImage systemImageNamed:@"rectangle.split.2x1"] identifier:nil handler:^(UIAction *action) { [weakSelf showBeside:tab.terminal]; }]]];
        }
        [item addArrangedSubview:button];
        if (!active) continue;
        selected = item;
        button.accessibilityTraits |= UIAccessibilityTraitSelected;
        if (!tab.pid) {
            UIButton *restart = [UIButton buttonWithType:UIButtonTypeSystem];
            restart.accessibilityLabel = tab.host ? @"Reconnect" : @"Restart";
            [restart setImage:[UIImage systemImageNamed:@"arrow.clockwise"] forState:UIControlStateNormal];
            [restart.widthAnchor constraintEqualToConstant:44].active = YES;
            [restart addAction:[UIAction actionWithHandler:^(UIAction *action) { [weakSelf startTab:tab replacing:YES]; }]
              forControlEvents:UIControlEventTouchUpInside];
            [self.tabActions addArrangedSubview:restart];
        }
        UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
        close.accessibilityLabel = [(tab.target ? @"Detach " : @"Close ") stringByAppendingString:tab.label];
        [close setImage:[UIImage systemImageNamed:tab.target ? @"rectangle.portrait.and.arrow.right" : @"xmark"] forState:UIControlStateNormal];
        [close.widthAnchor constraintEqualToConstant:44].active = YES;
        [close addAction:[UIAction actionWithHandler:^(UIAction *action) { [weakSelf closeTab:tab]; }]
            forControlEvents:UIControlEventTouchUpInside];
        if (tab.target) {
            close.menu = [UIMenu menuWithTitle:tab.target children:@[
                [UIAction actionWithTitle:@"Detach" image:nil identifier:nil handler:^(UIAction *action) { [weakSelf closeTab:tab]; }],
                [UIAction actionWithTitle:@"End Remote Session…" image:nil identifier:nil handler:^(UIAction *action) { [weakSelf confirmEnd:tab]; }]
            ]];
            close.showsMenuAsPrimaryAction = YES;
        }
        [self.tabActions addArrangedSubview:close];
    }
    if (selected) {
        [self.view layoutIfNeeded];
        [self.tabStrip scrollRectToVisible:[selected convertRect:selected.bounds toView:self.tabStrip] animated:NO];
    }
}

- (void)startTab:(SaushSessionTab *)tab replacing:(BOOL)replacing {
    NSUInteger size = 1;
    for (NSString *arg in tab.command) size += strlen(arg.UTF8String) + 1;
    if (size >= 4096) { [self showMessage:@"Path too long" subtitle:tab.label]; return; }
    [self trackLocal];
    if (!self.tabs) self.tabs = [NSMutableArray new];
    int err = [self startSessionWithCommand:tab.command];
    if (err < 0) { [self showMessage:@"Couldn’t start session" subtitle:tab.label]; return; }
    tab.terminal = self.sessionTerminal;
    tab.pid = self.sessionPid;
    if (!replacing) [self.tabs addObject:tab];
    [self selectTab:tab];
}

- (void)openTab:(NSString *)label host:(NSString *)host arguments:(NSArray *)arguments {
    SaushSessionTab *tab = [SaushSessionTab new];
    tab.label = label;
    tab.host = host;
    if ([arguments.lastObject hasPrefix:@"tmux new-session -A -s "]) tab.target = label;
    if ([arguments.lastObject hasPrefix:@"tmux kill-session -t ="]) {
        tab.endingTarget = [arguments.lastObject substringFromIndex:[@"tmux kill-session -t =" length]];
        tab.closesOnSuccess = YES;
    }
    tab.closesOnSuccess |= [arguments.firstObject isEqual:@"/opt/saush-hand/sftp-browser"];
    tab.command = [@[@"/bin/sh", @"-c",
        @"export HOME=/root PATH=/usr/local/bin:/usr/bin:/bin GOMAXPROCS=1 GODEBUG=asyncpreemptoff=1; cd /root && exec \"$@\"", @"saush"] arrayByAddingObjectsFromArray:arguments];
    [self startTab:tab replacing:NO];
}

- (void)openHost:(NSString *)alias withClient:(NSString *)client {
    [self openTab:[NSString stringWithFormat:@"%@ · %@",alias,client] host:alias arguments:@[client, @"--", alias]];
}

- (void)chooseHandFolder {
    SaushChooseFolder(self, ^(NSString *folder) {
        NSString *workspace = [folder isEqual:@"/root"] ? @"/root/project" : folder;
        NSString *message = [NSString stringWithFormat:@"Workspace: %@\nModel endpoint: %@\nHand automatically approves tool calls.", workspace, SaushHandEndpoint()];
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Open in Hand" message:message preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
        [alert addAction:[UIAlertAction actionWithTitle:@"Open" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [self openTab:[@"Hand · " stringByAppendingString:workspace.lastPathComponent] host:nil arguments:@[@"/bin/sh", @"-c", @"cd \"$1\" && exec hand", @"saush", folder]];
        }]];
        [self presentViewController:alert animated:YES completion:nil];
    });
}

- (void)confirmEnd:(SaushSessionTab *)tab {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"End remote session?" message:[NSString stringWithFormat:@"This stops the programs in %@ on %@.", tab.target, tab.host] preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"End Session" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        [self openTab:[@"End · " stringByAppendingString:tab.target] host:tab.host arguments:@[@"ssh", @"--", tab.host, [@"tmux kill-session -t =" stringByAppendingString:tab.target]]];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)promptTarget:(NSString *)alias {
    UIAlertController *form = [UIAlertController alertControllerWithTitle:@"Resume or create session" message:alias preferredStyle:UIAlertControllerStyleAlert];
    [form addTextFieldWithConfigurationHandler:^(UITextField *f) { f.placeholder = @"saush"; f.autocapitalizationType = UITextAutocapitalizationTypeNone; f.autocorrectionType = UITextAutocorrectionTypeNo; }];
    [form addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [form addAction:[UIAlertAction actionWithTitle:@"Open" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *name = form.textFields.firstObject.text;
        [self resumeHost:alias name:name.length ? name : @"saush"];
    }]];
    [self presentViewController:form animated:YES completion:nil];
}
- (void)resumeHost:(NSString *)alias name:(NSString *)name {
    NSPredicate *valid = [NSPredicate predicateWithFormat:@"SELF MATCHES %@", @"[A-Za-z0-9_][A-Za-z0-9_-]{0,63}"];
    if (![valid evaluateWithObject:name]) {
        [self showMessage:@"Invalid session name" subtitle:@"Use letters, numbers, underscores or hyphens, up to 64 characters."]; return;
    }
    for (SaushSessionTab *tab in self.tabs) {
        if ([tab.host isEqual:alias] && [tab.target isEqual:name]) {
            if (tab.pid) [self selectTab:tab]; else [self startTab:tab replacing:YES];
            return;
        }
    }
    NSMutableDictionary *saved = [[NSUserDefaults.standardUserDefaults dictionaryForKey:@"NamedTmuxSessions"] mutableCopy] ?: [NSMutableDictionary new];
    NSMutableDictionary *names = [saved[alias] mutableCopy] ?: [NSMutableDictionary new];
    names[name] = NSDate.date; saved[alias] = names;
    [NSUserDefaults.standardUserDefaults setObject:saved forKey:@"NamedTmuxSessions"];
    [self openTab:name host:alias arguments:@[@"ssh",@"-t",@"--",alias,[@"tmux new-session -A -s " stringByAppendingString:name]]];
}
- (UIMenu *)menuForHost:(NSString *)alias {
            return [UIMenu menuWithTitle:alias children:@[
                [UIAction actionWithTitle:@"Connect with SSH" image:nil identifier:nil handler:^(__kindof UIAction *action) {
                    [self afterPicker:^{ [self openHost:alias withClient:@"ssh"]; }];
                }],
                [UIAction actionWithTitle:@"Resume with tmux" image:nil identifier:nil handler:^(__kindof UIAction *action) {
                    [self afterPicker:^{ [self promptTarget:alias]; }];
                }],
                [UIAction actionWithTitle:@"Choose Remote Session…" image:nil identifier:nil handler:^(__kindof UIAction *action) {
                    [self afterPicker:^{ [self openTab:[alias stringByAppendingString:@" · Sessions"] host:alias arguments:@[@"ssh",@"-t",@"--",alias,@"tmux attach-session \\; choose-tree -s"]]; }];
                }],
                [UIAction actionWithTitle:@"Browse Files" image:nil identifier:nil handler:^(__kindof UIAction *action) {
                    [self afterPicker:^{ [self openTab:[alias stringByAppendingString:@" · Files"] host:alias arguments:@[@"/opt/saush-hand/sftp-browser",alias]]; }];
                }],
                [UIAction actionWithTitle:@"Set Up SSH Key…" image:nil identifier:nil handler:^(__kindof UIAction *action) {
                    [self afterPicker:^{ [self openTab:[alias stringByAppendingString:@" · Key"] host:nil arguments:@[@"/bin/sh",@"/opt/saush-hand/host-key",alias]]; }];
                }],
                [UIAction actionWithTitle:@"Open SFTP" image:nil identifier:nil handler:^(__kindof UIAction *action) {
                    [self afterPicker:^{ [self openHost:alias withClient:@"sftp"]; }];
                }]
            ]];
}
- (void)editNewHost:(NSArray *)values message:(NSString *)message {
    UIAlertController *form = [UIAlertController alertControllerWithTitle:@"Add SSH Host"
        message:message ?: @"Saved in ~/.ssh/config for SSH and SFTP." preferredStyle:UIAlertControllerStyleAlert];
    for (NSString *label in @[@"Alias (macstudio)", @"Hostname or IP address", @"Username (optional)", @"Port (default 22)", @"Identity file (optional)"]) {
        NSUInteger index = form.textFields.count;
        [form addTextFieldWithConfigurationHandler:^(UITextField *field) {
            field.placeholder = label;
            field.accessibilityLabel = label;
            field.autocapitalizationType = UITextAutocapitalizationTypeNone;
            field.autocorrectionType = UITextAutocorrectionTypeNo;
            field.smartQuotesType = UITextSmartQuotesTypeNo;
            field.smartDashesType = UITextSmartDashesTypeNo;
            if (index == 3) field.keyboardType = UIKeyboardTypeNumberPad;
            if (index < values.count) field.text = values[index];
        }];
    }
    [form addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [form addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSMutableArray *fields = [NSMutableArray array];
        for (UITextField *field in form.textFields) [fields addObject:field.text ?: @""];
        [form dismissViewControllerAnimated:YES completion:^{
            SaushSaveHost(fields, ^(NSString *error) {
                if (error) [self editNewHost:fields message:error];
                else if (self.sidebarNavigation) SaushReadHosts(^(NSArray *hosts, NSString *readError) {
                    self.hostAliases = hosts; self.sessionsList.sessions = [self sessionRows];
                });
            });
        }];
    }]];
    [self presentViewController:form animated:YES completion:nil];
}

- (void)chooseFilesToImport {
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
        initForOpeningContentTypes:@[UTTypeData] asCopy:YES];
    picker.allowsMultipleSelection = YES;
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)picker didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    [picker dismissViewControllerAnimated:YES completion:nil];
    SaushImportFiles(self, urls);
}
#endif

- (IBAction)showAbout:(id)sender {
    UINavigationController *navigationController = [[UIStoryboard storyboardWithName:@"About" bundle:nil] instantiateInitialViewController];
    if ([sender isKindOfClass:[UIGestureRecognizer class]]) {
        UIGestureRecognizer *recognizer = sender;
        if (recognizer.state == UIGestureRecognizerStateBegan) {
            AboutViewController *aboutViewController = (AboutViewController *) navigationController.topViewController;
            aboutViewController.includeDebugPanel = YES;
        } else {
            return;
        }
    }
    [self presentViewController:navigationController animated:YES completion:nil];
    [self.termView resignFirstResponder];
}

- (void)resizeBar {
    CGSize bar = self.barView.bounds.size;
    // set sizing parameters on bar
    // numbers stolen from iVim and modified somewhat
    if (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPhone) {
        // phone
        [self setBarHorizontalPadding:6 verticalPadding:6 buttonWidth:32];
    } else if (bar.width >= 450) {
        // wide ipad
        [self setBarHorizontalPadding:15 verticalPadding:8 buttonWidth:43];
    } else {
        // narrow ipad (slide over)
        [self setBarHorizontalPadding:10 verticalPadding:8 buttonWidth:36];
    }
    [UIView performWithoutAnimation:^{
        [self.barView layoutIfNeeded];
    }];
}

- (void)setBarHorizontalPadding:(CGFloat)horizontal verticalPadding:(CGFloat)vertical buttonWidth:(CGFloat)buttonWidth {
    self.barLeading.constant = self.barTrailing.constant = horizontal;
    self.barTop.constant = self.barBottom.constant = vertical;
    self.barButtonWidth.constant = buttonWidth;
}

- (IBAction)pressEscape:(id)sender {
    [self pressKey:@"\x1b"];
}
- (IBAction)pressTab:(id)sender {
    [self pressKey:@"\t"];
}
- (void)pressKey:(NSString *)key {
    #if !ISH_LINUX
    [self.focusedView insertText:key];
#else
    [self.termView insertText:key];
#endif
}

- (IBAction)pressControl:(id)sender {
    self.controlKey.selected = !self.controlKey.selected;
}
    
- (IBAction)pressArrow:(ArrowBarButton *)sender {
    Terminal *terminal = self.secondaryPane.isFirstResponder ? self.secondaryPane.terminal : self.terminal;
    switch (sender.direction) {
        case ArrowUp: [self pressKey:[terminal arrow:'A']]; break;
        case ArrowDown: [self pressKey:[terminal arrow:'B']]; break;
        case ArrowLeft: [self pressKey:[terminal arrow:'D']]; break;
        case ArrowRight: [self pressKey:[terminal arrow:'C']]; break;
        case ArrowNone: break;
    }
}

- (void)switchTerminal:(UIKeyCommand *)sender {
    unsigned i = (unsigned) sender.input.integerValue;
    if (i == 7)
        self.terminal = self.sessionTerminal;
    else
        self.terminal = [Terminal terminalWithType:TTY_CONSOLE_MAJOR number:i];
}

- (void)increaseFontSize:(UIKeyCommand *)command {
    self.termView.overrideFontSize = self.termView.effectiveFontSize + 1;
}
- (void)decreaseFontSize:(UIKeyCommand *)command {
    self.termView.overrideFontSize = self.termView.effectiveFontSize - 1;
}
- (void)resetFontSize:(UIKeyCommand *)command {
    self.termView.overrideFontSize = 0;
}

- (NSArray<UIKeyCommand *> *)keyCommands {
    static NSMutableArray<UIKeyCommand *> *commands = nil;
    if (commands == nil) {
        commands = [NSMutableArray new];
#if !ISH_LINUX
        [commands addObject:[UIKeyCommand keyCommandWithInput:@"k" modifierFlags:UIKeyModifierCommand action:@selector(showSessions) discoverabilityTitle:@"Sessions"]];
        [commands addObject:[UIKeyCommand keyCommandWithInput:@"f" modifierFlags:UIKeyModifierCommand action:@selector(findInTerminal) discoverabilityTitle:@"Find in Scrollback"]];
#endif
        for (unsigned i = 1; i <= 7; i++) {
            [commands addObject:
             [UIKeyCommand keyCommandWithInput:[NSString stringWithFormat:@"%d", i]
                                 modifierFlags:UIKeyModifierCommand|UIKeyModifierAlternate|UIKeyModifierShift
                                        action:@selector(switchTerminal:)]];
        }
        [commands addObject:
         [UIKeyCommand keyCommandWithInput:@"+"
                             modifierFlags:UIKeyModifierCommand
                                    action:@selector(increaseFontSize:)
                      discoverabilityTitle:@"Increase Font Size"]];
        [commands addObject:
         [UIKeyCommand keyCommandWithInput:@"="
                             modifierFlags:UIKeyModifierCommand
                                    action:@selector(increaseFontSize:)]];
        [commands addObject:
         [UIKeyCommand keyCommandWithInput:@"-"
                             modifierFlags:UIKeyModifierCommand
                                    action:@selector(decreaseFontSize:)
                      discoverabilityTitle:@"Decrease Font Size"]];
        [commands addObject:
         [UIKeyCommand keyCommandWithInput:@"0"
                             modifierFlags:UIKeyModifierCommand
                                    action:@selector(resetFontSize:)
                      discoverabilityTitle:@"Reset Font Size"]];
        [commands addObject:
         [UIKeyCommand keyCommandWithInput:@","
                             modifierFlags:UIKeyModifierCommand
                                    action:@selector(showAbout:)
                      discoverabilityTitle:@"Settings"]];
    }
    return commands;
}

- (void)setTerminal:(Terminal *)terminal {
    _terminal = terminal;
    self.termView.terminal = self.terminal;
#if !ISH_LINUX
    [self updateHandBar];
#endif
}

- (void)setSessionTerminal:(Terminal *)sessionTerminal {
    if (_terminal == _sessionTerminal)
        self.terminal = sessionTerminal;
    _sessionTerminal = sessionTerminal;
}

@end

@interface BarView : UIInputView
@property (weak) IBOutlet TerminalViewController *terminalViewController;
@property (nonatomic) IBInspectable BOOL allowsSelfSizing;
@end
@implementation BarView
@dynamic allowsSelfSizing;

- (void)layoutSubviews {
    [self.terminalViewController resizeBar];
}

@end
