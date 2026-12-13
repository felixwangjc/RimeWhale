#import <Cocoa/Cocoa.h>

// Finder and Spotlight can launch this app without a focused text input client.
@interface RWSettingsLauncher : NSObject <NSApplicationDelegate>
@end
@implementation RWSettingsLauncher {
    NSTask *_dialog;
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    NSURL *helper=NSBundle.mainBundle.bundleURL.URLByResolvingSymlinksInPath;
    NSURL *inputMethod=helper.URLByDeletingLastPathComponent.URLByDeletingLastPathComponent.URLByDeletingLastPathComponent;
    _dialog=[NSTask new];
    _dialog.executableURL=[inputMethod URLByAppendingPathComponent:@"Contents/MacOS/RimeWhale"];
    _dialog.arguments=@[@"--settings"];
    _dialog.terminationHandler=^(NSTask *ended) {
        dispatch_async(dispatch_get_main_queue(),^{ [NSApp terminate:nil]; });
    };
    NSError *error=nil;
    if (![_dialog launchAndReturnError:&error]) {
        [[NSAlert alertWithError:error] runModal];
        [NSApp terminate:nil];
    }
}
- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)visible {
    if (_dialog.running) {
        NSRunningApplication *dialog=[NSRunningApplication runningApplicationWithProcessIdentifier:_dialog.processIdentifier];
        [dialog activateWithOptions:NSApplicationActivateIgnoringOtherApps];
    }
    return NO;
}
@end
int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        __attribute__((objc_precise_lifetime)) RWSettingsLauncher *delegate=[RWSettingsLauncher new];
        NSApp.delegate=delegate;
        [NSApp run];
    }
    return 0;
}
