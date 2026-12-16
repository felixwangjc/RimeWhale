#import "ModelStats.h"
#import <fcntl.h>
#import <sys/stat.h>
#import <unistd.h>

NSString *const RWModelStatsEnabled=@"modelStatsEnabled";
NSString *RWOllamaLabel(NSString *name) {
    if (!name.length || name.length>128 ||
        [name rangeOfString:@"[^A-Za-z0-9_./:-]" options:NSRegularExpressionSearch].location!=NSNotFound)
        return @"Ollama";
    return [@"Ollama / " stringByAppendingString:name];
}
static dispatch_queue_t logQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once,^{ queue=dispatch_queue_create("RimeWhale.ModelStats",DISPATCH_QUEUE_SERIAL); });
    return queue;
}

// No prompts, predictions, keys, client identifiers or error strings enter this queue.
static void record(NSString *model, NSString *event, double ms) {
    NSTimeInterval time=NSDate.date.timeIntervalSince1970;
    dispatch_async(logQueue(),^{
        NSMutableDictionary *row=[@{@"level":@"INFO",@"time":@((long long)time),@"model":model,@"event":event} mutableCopy];
        if (ms>=0) row[@"ms"]=@(round(ms*1000)/1000);
        NSMutableData *line=[[NSJSONSerialization dataWithJSONObject:row options:0 error:nil] mutableCopy];
        [line appendBytes:"\n" length:1];
        NSURL *file=RWModelStats.logURL;
        if (![NSFileManager.defaultManager createDirectoryAtURL:file.URLByDeletingLastPathComponent
              withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:nil]) return;
        struct stat st;
        if (!lstat(file.fileSystemRepresentation,&st) && S_ISREG(st.st_mode) && st.st_size>=2*1024*1024) {
            if (rename(file.fileSystemRepresentation,[file URLByAppendingPathExtension:@"1"].fileSystemRepresentation)) return;
        }
        int fd=open(file.fileSystemRepresentation,O_WRONLY|O_CREAT|O_APPEND|O_NOFOLLOW|O_NONBLOCK,0600);
        if (fd<0) return;
        if (!fstat(fd,&st) && S_ISREG(st.st_mode)) (void)write(fd,line.bytes,line.length);
        close(fd);
    });
}
@interface RWModelStats ()
@property(atomic) BOOL stopped;
@end
@implementation RWModelCall {
    RWModelStats *_owner;
    NSString *_model;
    NSTimeInterval _start;
}
- (instancetype)initWithOwner:(RWModelStats *)owner model:(NSString *)model {
    if ((self=[super init])) {
        _owner=owner; _model=[model copy]; _start=NSProcessInfo.processInfo.systemUptime;
    }
    return self;
}
- (void)end:(NSString *)event {
    if (_owner && !_owner.stopped) record(_model,event,1000*(NSProcessInfo.processInfo.systemUptime-_start));
    _owner=nil;
}
- (void)finish:(BOOL)success { [self end:success ? @"response" : @"error"]; }
- (void)cancel { [self end:@"cancel"]; }
@end

@implementation RWModelStats {
    NSMutableDictionary<NSString *,NSString *> *_predictions;
}
+ (NSURL *)logURL {
    const char *override=getenv("RIMEWHALE_STATS_DIR");
    NSString *base=override ? @(override) : nil;
    if (!base.length) base=[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs/RimeWhale"];
    return [NSURL fileURLWithPath:[base stringByAppendingPathComponent:@"models.log"]];
}
- (RWModelCall *)begin:(NSString *)model {
    return self.stopped ? nil : [[RWModelCall alloc] initWithOwner:self model:model];
}
- (void)predict:(NSString *)model index:(NSInteger)index choices:(NSArray<NSString *> *)choices {
    if (self.stopped || index<0 || index>=(NSInteger)choices.count || !choices[index].length) return;
    if (!_predictions) _predictions=[NSMutableDictionary dictionary];
    _predictions[model]=[choices[index] copy];
}
- (void)commit:(NSString *)word {
    if (!self.stopped) for (NSString *model in _predictions)
        record(model,[_predictions[model] isEqual:word] ? @"hit" : @"miss",-1);
    [self reset];
}
- (void)reset { _predictions=nil; }
- (void)stop { self.stopped=YES; [self reset]; }

// Read only when the settings helper opens the summary. No cumulative state
// lives outside the two bounded logs.
+ (NSDictionary<NSString *,NSDictionary *> *)summary {
    NSMutableDictionary *result=[NSMutableDictionary dictionary];
    dispatch_sync(logQueue(),^{
        NSURL *file=self.logURL;
        for (NSURL *url in @[[file URLByAppendingPathExtension:@"1"],file]) {
            NSString *log=[NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:nil];
            [log enumerateLinesUsingBlock:^(NSString *line, BOOL *stop) {
                @autoreleasepool {
                    id row=[NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
                    if (![row isKindOfClass:NSDictionary.class] || ![row[@"model"] isKindOfClass:NSString.class]) return;
                    NSString *name=row[@"model"], *event=row[@"event"];
                    if (![@[@"response",@"cancel",@"error",@"hit",@"miss"] containsObject:event ?: @""]) return;
                    NSMutableDictionary *totals=result[name];
                    if (!totals) result[name]=totals=[NSMutableDictionary dictionary];
                    totals[event]=@([totals[event] integerValue]+1);
                    if ([event isEqual:@"hit"] || [event isEqual:@"miss"]) return;
                    totals[@"calls"]=@([totals[@"calls"] integerValue]+1);
                    if ([event isEqual:@"response"] && [row[@"ms"] isKindOfClass:NSNumber.class])
                        totals[@"ms"]=@([totals[@"ms"] doubleValue]+[row[@"ms"] doubleValue]);
                }
            }];
        }
    });
    return result;
}
@end
