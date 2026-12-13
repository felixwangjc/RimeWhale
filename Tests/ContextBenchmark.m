#import <Foundation/Foundation.h>
#import "Jev.h"
#import "Reranker.h"

// Use only the signed-in-bundle public cases. Each route receives the same candidate order.
int RWBenchmarkContext(NSString *route) {
    BOOL smoke=[route isEqual:@"typesafe-check"];
    RWJevProvider provider=RWJevOff;
    if (smoke || [route isEqual:@"typesafe"]) provider=RWJevTypeSafe;
    else if ([route isEqual:@"vercel"]) provider=RWJevVercel;
    BOOL cloud=provider!=RWJevOff;
    NSString *model=@{@"qwen":@"qwen3.8:latest", @"tev":@"rimewhale-tev-q8:0.8b"}[route];
    if (!cloud && !model) return 2;
    BOOL (^permitted)(void)=^BOOL{
        NSUserDefaults *prefs=NSUserDefaults.standardUserDefaults;
        return RWActiveJevProvider(prefs)==provider && ![prefs boolForKey:@"privateMode"];
    };
    if (cloud && !permitted()) { fprintf(stderr,"Selected Jev route is disabled or learning is paused.\n"); return 2; }
    NSURL *url=[NSBundle.mainBundle URLForResource:@"public-acceptance" withExtension:@"json"];
    NSData *data=url ? [NSData dataWithContentsOfURL:url] : nil;
    NSArray *cases=data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (cases.count!=200) return 2;
    if (smoke) cases=[cases subarrayWithRange:NSMakeRange(0,1)];
    RWReranker *local=[RWReranker new];
    RWJev *jev=[RWJev new];
    NSUInteger consecutiveFailures=0;
    int status=0;
    for (NSDictionary *sample in cases) {
        @autoreleasepool {
            NSMutableDictionary *row=[sample mutableCopy];
            NSArray *choices=row[@"candidates"];
            NSString *context=row[@"model_context"];
            if (choices.count>1 && context.length) {
                if (cloud && !permitted()) { status=2; break; }
                __block BOOL done=NO;
                __block NSInteger selected=NSNotFound;
                void (^receive)(NSInteger)=^(NSInteger n){ selected=n; done=YES; };
                if (cloud) [jev settingsChanged]; // Treat each public case as a separate trial.
                NSTimeInterval start=NSProcessInfo.processInfo.systemUptime;
                if (cloud)
                    [jev request:choices code:row[@"pinyin"] context:context provider:provider maySend:permitted completion:receive];
                else
                    [local request:choices code:row[@"pinyin"] context:context model:model completion:receive];
                while (!done && !(cloud && jev.lastIssue) && NSProcessInfo.processInfo.systemUptime-start<6)
                    [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
                row[@"model_ms"]=@(1000*(NSProcessInfo.processInfo.systemUptime-start));
                if (!done) {
                    row[@"model_unavailable"]=@YES;
                    consecutiveFailures++;
                    if (smoke) status=3;
                    if (cloud && jev.lastIssue) fprintf(stderr,"%s: %s\n",[row[@"id"] UTF8String],jev.lastIssue.UTF8String);
                    // Authentication, billing and rate limits require attention before another request.
                    if (consecutiveFailures>=3 || (cloud && jev.lastIssue && ![jev.lastIssue isEqual:@"服务暂时不可用。"])) status=3;
                } else {
                    consecutiveFailures=0;
                    if (selected==NSNotFound) row[@"abstained"]=@YES;
                    else row[@"suggestion"]=choices[(NSUInteger)selected];
                }
            }
            NSData *encoded=[NSJSONSerialization dataWithJSONObject:row options:0 error:nil];
            if (!encoded || fwrite(encoded.bytes,1,encoded.length,stdout)!=encoded.length) { status=4; break; }
            fputc('\n',stdout); fflush(stdout);
            if (status) break;
        }
    }
    [local close]; [jev close]; return status;
}
