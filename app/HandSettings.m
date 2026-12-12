#import "HandSettings.h"
#import <Security/Security.h>

#if !ISH_LINUX
#include "fs/proc/ish.h"
#include "fs/real.h"
#include "kernel/task.h"
#include "kernel/mm.h"
#include "kernel/errno.h"
#include <sys/stat.h>
#endif

// Store the endpoint and its credential in one item so edits are atomic.
static NSDictionary *itemQuery(void) {
    return @{(__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
             (__bridge id)kSecAttrService: NSBundle.mainBundle.bundleIdentifier,
             (__bridge id)kSecAttrAccount: @"Hand endpoint"};
}

static OSStatus readSettings(NSData **value) {
    NSMutableDictionary *query = [itemQuery() mutableCopy];
    query[(__bridge id)kSecReturnData] = @YES;
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    *value = CFBridgingRelease(result);
    return status;
}

static OSStatus saveSettings(NSDictionary *settings) {
    NSDictionary *query = itemQuery();
    if (!settings) {
        OSStatus status = SecItemDelete((__bridge CFDictionaryRef)query);
        return status == errSecItemNotFound ? errSecSuccess : status;
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:settings options:0 error:nil];
    NSDictionary *attributes = @{(__bridge id)kSecValueData: data,
        (__bridge id)kSecAttrAccessible: (__bridge id)kSecAttrAccessibleWhenUnlockedThisDeviceOnly};
    OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)query, (__bridge CFDictionaryRef)attributes);
    if (status == errSecItemNotFound) {
        NSMutableDictionary *item = [query mutableCopy];
        [item addEntriesFromDictionary:attributes];
        status = SecItemAdd((__bridge CFDictionaryRef)item, NULL);
    }
    return status;
}

static void showError(UIViewController *controller, NSString *message) {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Hand Settings" message:message
                                                           preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [controller presentViewController:alert animated:YES completion:nil];
}

NSString *SaushHandEndpoint(void) {
    NSData *data;
    if (readSettings(&data) != errSecSuccess || !data) return @"Hand provider configuration";
    NSDictionary *settings = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    NSURLComponents *url = [NSURLComponents componentsWithString:settings[@"url"]];
    url.user = nil; url.password = nil; url.query = nil; url.fragment = nil;
    return url.string ?: @"Hand provider configuration";
}

void PresentHandSettings(UIViewController *controller) {
    NSData *data;
    OSStatus status = readSettings(&data);
    if (status != errSecSuccess && status != errSecItemNotFound) {
        showError(controller, @"Could not read Hand settings from the Keychain. Unlock the device and try again.");
        return;
    }
    NSDictionary *saved = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Hand Settings"
        message:@"Enter an OpenAI-compatible endpoint and its model ID. The API key is optional. Changes apply the next time you start hand."
        preferredStyle:UIAlertControllerStyleAlert];
    for (NSString *name in @[@"Base URL", @"Model ID", @"API key"]) {
        [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
            field.placeholder = name;
            field.accessibilityLabel = name;
            field.autocapitalizationType = UITextAutocapitalizationTypeNone;
            field.autocorrectionType = UITextAutocorrectionTypeNo;
        }];
    }
    UITextField *url = alert.textFields[0], *model = alert.textFields[1], *key = alert.textFields[2];
    url.keyboardType = UIKeyboardTypeURL;
    url.text = saved[@"url"];
    model.text = saved[@"model"];
    key.secureTextEntry = YES;
    key.text = saved[@"key"];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    if (saved) {
        [alert addAction:[UIAlertAction actionWithTitle:@"Clear Settings" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
            if (saveSettings(nil) != errSecSuccess)
                showError(controller, @"Could not remove Hand settings from the Keychain.");
        }]];
    }
    [alert addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSCharacterSet *space = NSCharacterSet.whitespaceAndNewlineCharacterSet;
        NSString *address = [url.text stringByTrimmingCharactersInSet:space];
        NSString *modelID = [model.text stringByTrimmingCharactersInSet:space];
        NSURLComponents *parts = [NSURLComponents componentsWithString:address];
        NSString *scheme = parts.scheme.lowercaseString;
        if (!parts.host.length || parts.user || parts.password || parts.query || parts.fragment ||
            !([scheme isEqual:@"https"] || [scheme isEqual:@"http"]) || !modelID.length) {
            showError(controller, @"Enter an HTTP or HTTPS base URL and a model ID.");
            return;
        }
        if (saveSettings(@{@"url": address, @"model": modelID, @"key": key.text ?: @""}) != errSecSuccess)
            showError(controller, @"Could not save Hand settings to the Keychain.");
    }]];
    [controller presentViewController:alert animated:YES completion:nil];
}

#if !ISH_LINUX
// Compare host file identities so a guest path or executable name cannot
// impersonate the copy of Hand shipped in the signed app bundle.
static int bundledSettings(char **buffer, size_t *size) {
    struct fd *exe = current->mm->exefile;
    struct stat actual, bundled;
    NSURL *url = [NSBundle.mainBundle URLForResource:@"hand-linux-arm64" withExtension:nil subdirectory:@"Hand"];
    if (!exe || exe->ops != &realfs_fdops || !url || fstat(exe->real_fd, &actual) ||
        stat(url.fileSystemRepresentation, &bundled) || actual.st_dev != bundled.st_dev ||
        actual.st_ino != bundled.st_ino)
        return _EACCES;
    NSData *data;
    OSStatus status = readSettings(&data);
    if (status == errSecItemNotFound)
        return 0;
    if (status != errSecSuccess)
        return _EACCES;
    *buffer = malloc(data.length);
    if (!*buffer)
        return _ENOMEM;
    [data getBytes:*buffer length:data.length];
    *size = data.length;
    return 0;
}
#endif

void RegisterHandSettings(void) {
#if !ISH_LINUX
    get_hand_settings = bundledSettings;
#endif
}
