#import "AppleModel.h"
#import <dlfcn.h>

NSString *const RWAppleModelID=@"@apple-foundation-models";
static Class<RWAppleGenerating> appleClass(void) {
    static Class runtime;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        if (@available(macOS 26.0,*)) {
            NSString *file=[NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:@"libRWAppleRuntime.dylib"];
            if (dlopen(file.fileSystemRepresentation,RTLD_LOCAL|RTLD_NOW)) runtime=NSClassFromString(@"RWAppleRuntime");
        }
    });
    return runtime;
}
NSString *RWAppleAvailabilityIssue(void) {
    if (@available(macOS 26.0,*)) {
        Class<RWAppleGenerating> runtime=appleClass();
        return runtime ? [runtime availabilityIssue] : @"当前构建缺少系统模型组件";
    }
    return @"需要 macOS 26 或更新版本";
}
id<RWAppleGenerating> RWNewAppleModel(void) { return [appleClass() new]; }
NSString *RWLocalLanguageModel(NSUserDefaults *d) {
    return [d boolForKey:@"appleModelEnabled"] ? RWAppleModelID : [d stringForKey:@"ollamaModel"];
}
