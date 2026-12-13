#import <Cocoa/Cocoa.h>

// Finder may launch this bundle from a read-only or translocated volume.
@interface RWInstaller : NSObject <NSApplicationDelegate>
@end
@implementation RWInstaller {
    NSWindow *_progress;
    BOOL _installing;
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    [NSApp activateIgnoringOtherApps:YES];
    _installing=YES;
    _progress=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,350,95)
        styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    _progress.title=@"安装鲸输入法";
    NSTextField *label=[NSTextField labelWithString:@"正在为当前用户安装并注册输入法…"];
    label.frame=NSMakeRect(22,48,310,22);
    [_progress.contentView addSubview:label];
    NSProgressIndicator *bar=[[NSProgressIndicator alloc] initWithFrame:NSMakeRect(22,20,306,18)];
    bar.indeterminate=YES;
    [_progress.contentView addSubview:bar]; [bar startAnimation:nil];
    [_progress center]; [_progress makeKeyAndOrderFront:nil];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        @autoreleasepool {
            NSTask *task=[NSTask new];
            task.executableURL=[NSURL fileURLWithPath:@"/bin/bash"];
            task.arguments=@[[NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"install.sh"],@"--from-archive"];
            NSPipe *pipe=[NSPipe pipe]; task.standardOutput=pipe; task.standardError=pipe;
            NSError *error=nil;
            BOOL started=[task launchAndReturnError:&error];
            NSString *details=error.localizedDescription;
            if (started) {
                NSData *data=[pipe.fileHandleForReading readDataToEndOfFile];
                [task waitUntilExit];
                details=[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
            }
            BOOL success=started && task.terminationStatus==0;
            dispatch_async(dispatch_get_main_queue(),^{
                self->_installing=NO; [self->_progress orderOut:nil];
                NSAlert *result=[NSAlert new];
                result.messageText=success ? @"鲸输入法已安装" : @"安装未完成";
                result.informativeText=success ? @"可从菜单栏的输入法菜单选择「鲸输入法」。" : details ?: @"请重新打开安装程序。";
                [result addButtonWithTitle:@"完成"];
                if (success) [result addButtonWithTitle:@"打开鲸输入法设置"];
                if ([result runModal]==NSAlertSecondButtonReturn) {
                    NSURL *helper=[NSURL fileURLWithPath:[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Input Methods/RimeWhale.app/Contents/Helpers/鲸输入法设置.app"]];
                    [NSWorkspace.sharedWorkspace openURL:helper];
                }
                [NSApp terminate:nil];
            });
        }
    });
}
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    return _installing ? NSTerminateCancel : NSTerminateNow;
}
@end
int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication]; [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        __attribute__((objc_precise_lifetime)) RWInstaller *delegate=[RWInstaller new];
        NSApp.delegate=delegate; [NSApp run];
    }
    return 0;
}
