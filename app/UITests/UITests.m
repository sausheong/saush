//
//  UITests.m
//  UITests
//
//  Created by Theodore Dubois on 11/13/20.
//

#import <XCTest/XCTest.h>

@interface UITests : XCTestCase
@end

@implementation UITests

- (void)setUp {
    self.continueAfterFailure = NO;
}

- (void)testEmbeddedBrowser {
    XCUIApplication *app = [XCUIApplication new];
    // Serve a changing page from inside the Debian guest, including while
    // the terminal is covered by the browser.
    NSString *server = @"use IO::Socket::INET; my $s=IO::Socket::INET->new(LocalAddr=>'127.0.0.1',LocalPort=>8080,Listen=>5,ReuseAddr=>1) or die $!; "
        @"my $n=0; while(my $c=$s->accept){my $request=<$c>; while(<$c>){last if /^\\r?$/} "
        @"$n++ if $request =~ m{^GET / }; print $c \"HTTP/1.1 200 OK\\r\\nContent-Type: text/html\\r\\nCache-Control: no-store\\r\\nConnection: close\\r\\n\\r\\n<h1>Debian preview $n</h1>\"; close $c;}";
    NSString *script = [[server dataUsingEncoding:NSUTF8StringEncoding] base64EncodedStringWithOptions:0];
    app.launchArguments = @[@"-Init Command", [NSString stringWithFormat:@"(\"/bin/sh\",\"-c\",\"echo %@ | /usr/bin/base64 -d | /usr/bin/perl; exec /bin/sh -i\")", script]];
    [app launch];
    XCUIElement *browser = app.buttons[@"Browser"];
    XCTAssertTrue([browser waitForExistenceWithTimeout:20]);
    [browser tap];
    XCUIElement *address = app.textFields[@"Web address"];
    XCTAssertTrue([address waitForExistenceWithTimeout:5]);
    XCTAssertEqualObjects(address.value, @"Enter address");
    [address tap];
    [address typeText:@"127.0.0.1:8080\n"];
    // The keyboard may be visible before Perl has bound the guest socket.
    XCUIElement *error = [app.staticTexts matchingPredicate:[NSPredicate predicateWithFormat:@"label CONTAINS 'Check the server'"]].firstMatch;
    if ([error waitForExistenceWithTimeout:2])
        [app.buttons[@"Reload"] tap];
    XCTAssertTrue([app.staticTexts[@"Debian preview 1"] waitForExistenceWithTimeout:12]);
    [app.buttons[@"Reload"] tap];
    XCTAssertTrue([app.staticTexts[@"Debian preview 2"] waitForExistenceWithTimeout:10]);
    [app.buttons[@"New tab"] tap];
    XCTAssertEqualObjects(address.value, @"Enter address");
    [app.buttons[@"Show tabs"] tap];
    [app.cells[@"Browser tab 1"] tap];
    XCTAssertTrue([app.staticTexts[@"Debian preview 2"] waitForExistenceWithTimeout:5]);
    [app.buttons[@"Show tabs"] tap];
    [app.buttons[@"Close tab, New Tab"] tap];
    [app.buttons[@"Done"] tap];
    [app.buttons[@"Close browser"] tap];
    [browser tap];
    XCTAssertTrue([app.staticTexts[@"Debian preview 2"] waitForExistenceWithTimeout:5]);
    [app.buttons[@"Show tabs"] tap];
    [app.buttons[@"Close tab, 127.0.0.1:8080"] tap];
    XCTAssertTrue([address waitForExistenceWithTimeout:5]);
    XCTAssertEqualObjects(address.value, @"Enter address");
    XCTAssertFalse(app.staticTexts[@"Debian preview 2"].exists);
    [app.buttons[@"Close browser"] tap];
    [app.buttons[@"Terminal actions"] tap];
    [app.buttons[@"Sessions"] tap];
    XCTAssertTrue([app.searchFields.firstMatch waitForExistenceWithTimeout:5]);
}

- (void)testHandControls {
    XCUIApplication *app = [XCUIApplication new];
    app.launchArguments = @[@"-Init Command", @"(\"/bin/sh\",\"-c\",\"export HOME=/root PATH=/usr/local/bin:/usr/bin:/bin TERM=xterm-256color; mkdir -p /root/project && cd /root/project && hand --model local/fixture --base-url http://127.0.0.1:45678/v1; exec /bin/bash -i\")"];
    [app launch];
    XCUIElement *commands = app.buttons[@"Commands"];
    XCTAssertTrue([commands waitForExistenceWithTimeout:25]);
    XCTAssertTrue(app.buttons[@"Attach workspace file"].exists);
    XCTAssertTrue(app.buttons[@"Reference file"].exists);
    XCTAssertTrue(app.buttons[@"Previous prompt"].exists);
    [commands tap];
    XCTAttachment *sheet = [XCTAttachment attachmentWithScreenshot:app.screenshot];
    sheet.lifetime = XCTAttachmentLifetimeKeepAlways;
    [self addAttachment:sheet];
    [app typeText:@"saush"];
    [app.buttons[@"Send"] tap];
    [commands tap];
    [app typeText:@"exit"];
    [app.buttons[@"Send"] tap];
    XCTAssertTrue([commands waitForNonExistenceWithTimeout:10]);
    [app.buttons[@"Terminal actions"] tap];
    XCTAssertTrue([app.buttons[@"Sessions"] waitForExistenceWithTimeout:10]);
}

- (void)testScrollbackSearch {
    XCUIApplication *app = [XCUIApplication new]; [app launch];
    [app.buttons[@"Terminal actions"] tap];
    [app.buttons[@"Find in Scrollback…"] tap];
    XCUIElement *field = app.textFields[@"Find in scrollback"];
    XCTAssertTrue([field waitForExistenceWithTimeout:10]);
    [field typeText:@"Saush"];
    [app.buttons[@"Next match"] tap];
    [app.buttons[@"Previous match"] tap];
    [app.buttons[@"Close find"] tap];
    XCTAssertFalse(field.exists);
    [app.buttons[@"Terminal actions"] tap];
    [app.buttons[@"Back to Live Output"] tap];
}

- (void)testWideLayout {
    XCUIApplication *app = [XCUIApplication new]; [app launch];
    if (CGRectGetWidth(app.frame) < 760) { XCTSkip(@"Requires a wide iPad"); }
    [app.buttons[@"Terminal actions"] tap];
    [app.buttons[@"Sessions"] tap];
    XCTAssertTrue([app.searchFields.firstMatch waitForExistenceWithTimeout:10]);
    XCTAssertGreaterThan(CGRectGetMinX(app.searchFields.firstMatch.frame), CGRectGetMidX(app.frame));
    [app.buttons[@"Terminal actions"] tap];
    [app.buttons[@"Split Terminal"] tap];
    XCUIElement *divider = app.buttons[@"Pane divider"];
    XCTAssertTrue([divider waitForExistenceWithTimeout:10]);
    XCTAssertLessThan(CGRectGetMaxX(divider.frame), CGRectGetMinX(app.searchFields.firstMatch.frame));
    [app.buttons[@"Done"] tap];
    [divider tap];
    XCTAssertFalse(divider.exists);
}

- (void)testFileTransferMenu {
    XCUIApplication *app = [XCUIApplication new];
    [app launch];
    XCUIElement *files = app.buttons[@"Terminal actions"];
    XCTAssertTrue([files waitForExistenceWithTimeout:20]);
    for (NSString *action in @[@"Import from Files…", @"Export a File…"]) {
        [files tap];
        [app.buttons[action] tap];
        XCUIElement *cancel = app.buttons[@"Cancel"].firstMatch;
        XCTAssertTrue([cancel waitForExistenceWithTimeout:15]);
        [cancel tap];
        XCTAssertTrue([files waitForExistenceWithTimeout:10]);
    }
}

- (void)addLoopbackHost:(NSString *)alias app:(XCUIApplication *)app {
    [app.buttons[@"Terminal actions"] tap];
    [app.buttons[@"Sessions"] tap];
    XCTAssertTrue([app.buttons[@"Add Host"] waitForExistenceWithTimeout:10]);
    [app.buttons[@"Add Host"] tap];
    XCUIElement *form = app.alerts[@"Add SSH Host"];
    [[form.textFields elementBoundByIndex:0] tap];
    [[form.textFields elementBoundByIndex:0] typeText:alias];
    XCUIElement *host = [form.textFields elementBoundByIndex:1];
    [host tap];
    [host typeText:@"localhost"];
    XCUIElement *port = [form.textFields elementBoundByIndex:3];
    [port tap];
    [port typeText:@"1"];
    [form.buttons[@"Save"] tap];
}

- (void)openActionsForHost:(NSString *)alias app:(XCUIApplication *)app {
    [app.buttons[@"Terminal actions"] tap];
    [app.buttons[@"Sessions"] tap];
    XCUIElement *search = app.searchFields.firstMatch;
    [search tap];
    [search typeText:alias];
    XCUIElement *actions = app.buttons[[@"Actions for " stringByAppendingString:alias]].firstMatch;
    XCTAssertTrue([actions waitForExistenceWithTimeout:10]);
    [actions tap];
}

- (void)testSavedTmuxTargetAfterRelaunch {
    XCUIApplication *app = [XCUIApplication new];
    [app launch];
    NSString *alias = [@"mux-" stringByAppendingString:NSUUID.UUID.UUIDString.lowercaseString];
    [self addLoopbackHost:alias app:app];
    [self openActionsForHost:alias app:app];
    [app.buttons[@"Resume with tmux"] tap];
    XCUIElement *form = app.alerts[@"Resume or create session"];
    [form.textFields.firstMatch tap];
    [form.textFields.firstMatch typeText:@"build-log"];
    [form.buttons[@"Open"] tap];
    XCTAssertTrue([app.buttons[@"Detach build-log"] waitForExistenceWithTimeout:10]);
    [app terminate]; [app launch];
    [app.buttons[@"Terminal actions"] tap];
    [app.buttons[@"Sessions"] tap];
    [app.searchFields.firstMatch tap]; [app.searchFields.firstMatch typeText:alias];
    XCUIElement *row = [app.tables.cells containingType:XCUIElementTypeStaticText identifier:@"build-log"].firstMatch;
    XCTAssertTrue([row waitForExistenceWithTimeout:10]);
    [row tap];
    XCTAssertTrue([app.buttons[@"Detach build-log"] waitForExistenceWithTimeout:10]);
}

- (void)testSavedHostIsListedForSSHAndSFTP {
    XCUIApplication *app = [XCUIApplication new];
    [app launch];
    NSString *alias = [@"test-" stringByAppendingString:NSUUID.UUID.UUIDString.lowercaseString];
    [self addLoopbackHost:alias app:app];
    [self openActionsForHost:alias app:app];
    XCTAssertTrue(app.buttons[@"Connect with SSH"].exists);
    XCTAssertTrue(app.buttons[@"Open SFTP"].exists);
    XCTAssertTrue(app.buttons[@"Browse Files"].exists);
    XCTAssertTrue(app.buttons[@"Resume with tmux"].exists);
    [app.buttons[@"Set Up SSH Key…"] tap];
    XCUIElement *local = [app.buttons matchingPredicate:[NSPredicate predicateWithFormat:@"label MATCHES %@", @" *Local *"]].firstMatch;
    XCTAssertTrue([local waitForExistenceWithTimeout:10]);
    XCUIElement *closeKey = app.buttons[[@"Close " stringByAppendingFormat:@"%@ · Key", alias]];
    CGRect keyCloseFrame = closeKey.frame;
    [local tap];
    XCTAssertEqualWithAccuracy(CGRectGetMinX(keyCloseFrame), CGRectGetMinX(app.buttons[@"Close Local"].frame), 1);
    [self openActionsForHost:alias app:app];
    [app.buttons[@"Connect with SSH"] tap];
    XCUIElement *sessions = app.buttons[@"Sessions (3)"];
    XCTAssertTrue([sessions waitForExistenceWithTimeout:10]);
    [sessions tap];
    XCUIElement *keyRow = [app.tables.cells containingType:XCUIElementTypeStaticText identifier:[alias stringByAppendingString:@" · Key"]].firstMatch;
    [keyRow tap];
    [closeKey tap];
    XCTAssertFalse(closeKey.exists);
    XCTAssertTrue(local.isSelected);
    XCUIElement *ended = app.buttons[[alias stringByAppendingString:@" · ssh · Ended"]];
    XCTAssertTrue([ended waitForExistenceWithTimeout:10]);
    [ended tap];
    [app.buttons[[@"Close " stringByAppendingFormat:@"%@ · ssh", alias]] tap];
    [app.buttons[@"Terminal actions"] tap];
    [app.buttons[@"Open Folder in Hand…"] tap];
    [app.buttons[@"Open This Folder in Hand"] tap];
    XCTAssertTrue([app.alerts[@"Open in Hand"] waitForExistenceWithTimeout:10]);
    [app.alerts.buttons[@"Cancel"] tap];
    [self openActionsForHost:alias app:app];
    [app.buttons[@"Connect with SSH"] tap];
    XCUIElement *reconnect = [app.buttons matchingPredicate:[NSPredicate predicateWithFormat:@"label MATCHES %@", @" *Reconnect *"]].firstMatch;
    XCTAssertTrue([reconnect waitForExistenceWithTimeout:15]);
    [reconnect tap];
    XCTAssertTrue([reconnect waitForExistenceWithTimeout:15]);
    [app.buttons[[@"Close " stringByAppendingFormat:@"%@ · ssh", alias]] tap];
    XCTAssertFalse(reconnect.exists);
    XCTAssertFalse(local.exists);
}

@end
