#import "ModelStore.h"
#import <Cocoa/Cocoa.h>
#import <CommonCrypto/CommonDigest.h>
#import <sys/file.h>
#import <sys/stat.h>
#import <unistd.h>

static NSDictionary *manifest(void) {
    static NSDictionary *specs;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        NSURL *file=[NSBundle.mainBundle URLForResource:@"Models" withExtension:@"json"];
        NSData *data=file ? [NSData dataWithContentsOfURL:file] : nil;
        if (data) specs=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    });
    return specs;
}
static NSURL *destination(NSDictionary *spec) {
    static NSURL *root;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        NSString *override=NSProcessInfo.processInfo.environment[@"RIMEWHALE_MODEL_DIR"];
        NSFileManager *fm=NSFileManager.defaultManager;
        NSURL *support=[fm URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
        root=override.length ? [NSURL fileURLWithPath:override isDirectory:YES] :
            [support URLByAppendingPathComponent:@"RimeWhale/Models" isDirectory:YES];
    });
    return [[root URLByAppendingPathComponent:spec[@"sha256"] isDirectory:YES] URLByAppendingPathComponent:spec[@"file"]];
}
static BOOL matches(NSURL *file, NSDictionary *spec, BOOL verify) {
    struct stat st;
    if (!file || lstat(file.fileSystemRepresentation,&st) || !S_ISREG(st.st_mode) || st.st_size!=[spec[@"bytes"] longLongValue]) return NO;
    if (!verify) return YES;
    NSData *data=[NSData dataWithContentsOfURL:file options:NSDataReadingMappedAlways error:nil];
    if (!data || data.length!=st.st_size || data.length>UINT32_MAX) return NO;
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes,(CC_LONG)data.length,hash);
    NSMutableString *hex=[NSMutableString string];
    for (NSUInteger i=0;i<sizeof(hash);i++) [hex appendFormat:@"%02x",hash[i]];
    return [hex isEqual:spec[@"sha256"]];
}
static NSError *issue(NSString *description) {
    return [NSError errorWithDomain:@"RimeWhale.Models" code:1 userInfo:@{NSLocalizedDescriptionKey:description}];
}

@interface RWModelTransfer : NSOperation
@property(copy) NSDictionary *spec;
@property(strong) NSURL *legacy;
@property(atomic,strong) NSURLSessionDownloadTask *task;
@property(atomic,strong) NSError *failure;
@end

@implementation RWModelTransfer
- (void)cancel { [super cancel]; [self.task cancel]; }
- (NSError *)install:(NSURL *)source {
    NSURL *file=destination(_spec);
    NSURL *stage=[file.URLByDeletingLastPathComponent URLByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSFileManager *fm=NSFileManager.defaultManager;
    NSError *error=nil;
    if (![fm copyItemAtURL:source toURL:stage error:&error]) {
        [fm removeItemAtURL:stage error:nil];
        return error;
    }
    if (!matches(stage,_spec,YES)) error=issue(@"文件大小或 SHA-256 校验失败，请重试。");
    else if (!self.cancelled && rename(stage.fileSystemRepresentation,file.fileSystemRepresentation))
        error=[NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
    if (error || self.cancelled) [fm removeItemAtURL:stage error:nil];
    return error;
}
- (void)main {
    NSURL *file=destination(_spec), *dir=file.URLByDeletingLastPathComponent;
    NSError *error=nil;
    if (![NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES
        attributes:@{NSFilePosixPermissions:@0700} error:&error]) { self.failure=error; return; }
    int fd=open([dir URLByAppendingPathComponent:@".lock"].fileSystemRepresentation,O_CREAT|O_RDWR,0600);
    if (fd<0 || flock(fd,LOCK_EX|LOCK_NB)) {
        if (fd>=0) close(fd);
        self.failure=issue(@"无法锁定模型目录，请检查权限或等待另一个下载完成。"); return;
    }
    @try {
        if (matches(file,_spec,YES) || self.cancelled) return;
        if (_legacy) {
            // Copy to a private staging file and verify before replacing a cached model.
            self.failure=[self install:_legacy];
            return;
        }
        NSURL *url=[NSURL URLWithString:_spec[@"url"]];
        if (![url.scheme isEqual:@"https"]) { self.failure=issue(@"缺少 HTTPS 模型地址。"); return; }
        NSURLSessionConfiguration *config=NSURLSessionConfiguration.ephemeralSessionConfiguration;
        config.timeoutIntervalForResource=1800;
        NSURLSession *session=[NSURLSession sessionWithConfiguration:config];
        dispatch_semaphore_t done=dispatch_semaphore_create(0);
        self.task=[session downloadTaskWithURL:url completionHandler:^(NSURL *location,NSURLResponse *response,NSError *err){
            NSInteger status=[(NSHTTPURLResponse *)response statusCode];
            if (err) self.failure=err;
            else if (status!=200 || ![response.URL.scheme isEqual:@"https"])
                self.failure=issue([NSString stringWithFormat:@"模型服务器返回 HTTP %ld。",(long)status]);
            else if (!self.cancelled) self.failure=[self install:location];
            dispatch_semaphore_signal(done);
        }];
        if (self.cancelled) [self.task cancel]; else [self.task resume];
        dispatch_semaphore_wait(done,DISPATCH_TIME_FOREVER);
        [session finishTasksAndInvalidate];
        self.task=nil;
    } @finally { close(fd); }
}
@end

@implementation RWModelStore
+ (NSURL *)installed:(NSString *)key {
    NSDictionary *spec=manifest()[key];
    if (!spec) return nil;
    NSURL *file=destination(spec);
    return matches(file,spec,NO) ? file : nil;
}
+ (NSString *)title:(NSString *)title key:(NSString *)key {
    if ([self installed:key]) return title;
    return [title stringByAppendingFormat:@"（下载 %.0f MiB）",[manifest()[key][@"bytes"] doubleValue]/1048576];
}
+ (BOOL)prepareWithProgress:(NSString *)key {
    for (;;) {
        RWModelTransfer *transfer=[RWModelTransfer new];
        transfer.spec=manifest()[key];
        if (!transfer.spec) return NO;
        NSAlert *alert=[NSAlert new];
        alert.messageText=[NSString stringWithFormat:@"正在准备 %@",transfer.spec[@"file"]];
        alert.informativeText=@"已下载的模型会在校验后直接复用。";
        [alert addButtonWithTitle:@"取消"];
        NSProgressIndicator *bar=[[NSProgressIndicator alloc] initWithFrame:NSMakeRect(0,0,320,18)];
        bar.indeterminate=NO; bar.maxValue=[transfer.spec[@"bytes"] doubleValue];
        alert.accessoryView=bar;
        NSOperationQueue *queue=[NSOperationQueue new];
        [queue addOperation:transfer];
        NSTimer *timer=[NSTimer timerWithTimeInterval:0.15 repeats:YES block:^(NSTimer *timer){
            if (transfer.task) {
                bar.doubleValue=transfer.task.countOfBytesReceived;
                alert.informativeText=[NSString stringWithFormat:@"已下载 %.1f / %.1f MiB，完成后将校验文件。",
                    bar.doubleValue/1048576,bar.maxValue/1048576];
            }
            if (transfer.finished) [NSApp stopModalWithCode:NSModalResponseOK];
        }];
        [NSRunLoop.mainRunLoop addTimer:timer forMode:NSModalPanelRunLoopMode];
        NSModalResponse result=[alert runModal];
        [timer invalidate];
        if (result!=NSModalResponseOK) {
            [transfer cancel]; [transfer waitUntilFinished]; return NO;
        }
        if (!transfer.failure) return YES;
        NSAlert *retry=[NSAlert new]; retry.messageText=@"未切换模型";
        retry.informativeText=transfer.failure.localizedDescription;
        [retry addButtonWithTitle:@"重试"]; [retry addButtonWithTitle:@"取消"];
        if ([retry runModal]!=NSAlertFirstButtonReturn) return NO;
    }
}
+ (int)run:(NSString *)key legacy:(NSURL *)source {
    RWModelTransfer *transfer=[RWModelTransfer new];
    transfer.spec=manifest()[key]; transfer.legacy=source;
    if (!transfer.spec) return 2;
    [transfer start];
    if (transfer.failure) { fprintf(stderr,"%s\n",transfer.failure.localizedDescription.UTF8String); return 1; }
    return 0;
}
+ (int)installPack:(NSString *)folder {
    NSURL *root=[NSURL fileURLWithPath:folder isDirectory:YES];
    for (NSString *key in @[@"wanxiang",@"nova"]) {
        NSDictionary *spec=manifest()[key];
        if (!spec || [self run:key legacy:[root URLByAppendingPathComponent:spec[@"file"]]]) return 1;
    }
    return 0;
}
+ (int)migrateFrom:(NSString *)resources {
    for (NSString *key in manifest()) {
        NSURL *root=[NSURL fileURLWithPath:resources isDirectory:YES];
        if ([key isEqual:@"wanxiang"]) root=[root URLByAppendingPathComponent:@"Rime"];
        NSURL *source=[root URLByAppendingPathComponent:manifest()[key][@"file"]];
        if (matches(source,manifest()[key],YES) && [self run:key legacy:source]) return 1;
    }
    return 0;
}
+ (int)fetch:(NSString *)key { return [self run:key legacy:nil]; }
@end
