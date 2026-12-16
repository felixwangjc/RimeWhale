#import "ModelRouter.h"
#import "AppleModel.h"
#import "Jev.h"
#import "ModelStore.h"
#import "PG200.h"
#import "Reranker.h"

NSString *const RWAutoSelect=@"autoSelectModel";
NSString *const RWRouteHistory=@"routeHistoryV1";
NSString *const RWOllamaChecks=@"ollamaChecksV1";
NSString *const RWPair=@"Nova + PG200";
NSString *const RWCloud=@"TypeSafe Jev";

// Keep model discovery and HTTP requests off the synchronous input path.
// Only names with a successful real inference for the current digest qualify.
static NSDictionary *localDigests;
static RWReranker *catalog;
static NSTimeInterval catalogExpiry;
@implementation RWModelRouter
+ (void)refreshLocalModels:(NSUserDefaults *)d {
    if (d!=NSUserDefaults.standardUserDefaults || ![d boolForKey:RWAutoSelect] ||
        [d boolForKey:@"privateMode"] || ![d dictionaryForKey:RWOllamaChecks].count || catalog) return;
    catalog=[RWReranker new];
    [catalog listLocalModels:^(NSArray *models){
        localDigests=models ? catalog.modelDigests : nil;
        catalogExpiry=NSProcessInfo.processInfo.systemUptime+60;
        [catalog close]; catalog=nil;
    }];
}
+ (NSNumber *)checked:(NSString *)model digest:(NSString *)digest defaults:(NSUserDefaults *)d {
    NSDictionary *entry=[d dictionaryForKey:RWOllamaChecks][model];
    if (!digest.length || ![entry[@"digest"] isEqual:digest]) return nil;
    return entry[@"passed"];
}
+ (void)check:(NSString *)model digest:(NSString *)digest passed:(BOOL)passed defaults:(NSUserDefaults *)d {
    if (!digest.length || !model.length) return;
    NSMutableDictionary *checks=[[d dictionaryForKey:RWOllamaChecks] mutableCopy] ?: [NSMutableDictionary dictionary];
    NSString *route=RWOllamaLabel(model);
    NSMutableDictionary *history=[[d dictionaryForKey:RWRouteHistory] mutableCopy];
    if (![checks[model][@"digest"] isEqual:digest]) [history removeObjectForKey:route];
    else if (passed && history[route]) {
        NSMutableDictionary *row=[history[route] mutableCopy];
        [row removeObjectForKey:@"until"]; history[route]=row;
    }
    if (history) [d setObject:history forKey:RWRouteHistory];
    NSMutableDictionary *entry=[@{@"digest":digest,@"passed":@(passed)} mutableCopy];
    if ([checks[model][@"digest"] isEqual:digest] && checks[model][@"p50"])
        entry[@"p50"]=checks[model][@"p50"];
    checks[model]=entry;
    [d setObject:checks forKey:RWOllamaChecks];
}

// Eight initial observations smooth sparse histories. Priors are the measured
// first-choice results with promotion safeguards, not raw model guesses.
+ (NSString *)best:(NSArray<NSString *> *)available defaults:(NSUserDefaults *)d {
    NSDictionary *history=[d dictionaryForKey:RWRouteHistory];
    NSDictionary *priors=@{RWPair:@[@(96./169),@10],@"PG200":@[@(86./169),@3],
                           @"Nova":@[@(94./169),@8],RWCloud:@[@(69./169),@394],
                           @"万象":@[@(52./169),@1]};
    NSString *winner=nil;
    double best=-INFINITY;
    for (NSString *route in available) {
        NSDictionary *row=history[route];
        if ([row[@"until"] doubleValue]>NSDate.date.timeIntervalSince1970) continue;
        NSArray *prior=priors[route] ?: @[@(52./169),@400];
        if ([route hasPrefix:@"Ollama / "]) {
            NSString *model=[route substringFromIndex:@"Ollama / ".length];
            double p50=[[d dictionaryForKey:RWOllamaChecks][model][@"p50"] doubleValue];
            if (p50>0) prior=@[prior[0],@(p50)];
        }
        double n=[row[@"n"] doubleValue];
        double accuracy=([row[@"hits"] doubleValue]+8*[prior[0] doubleValue])/(n+8);
        double ms=([row[@"ms"] doubleValue]+8*[prior[1] doubleValue])/(n+8);
        double score=accuracy-0.12*ms/(250+ms);
        if (score>best) { best=score; winner=route; }
    }
    return winner;
}
+ (BOOL)cooling:(NSString *)route defaults:(NSUserDefaults *)d {
    return [[d dictionaryForKey:RWRouteHistory][route][@"until"] doubleValue]>NSDate.date.timeIntervalSince1970;
}
+ (NSString *)choose:(NSUserDefaults *)d localContext:(NSString *)local sessionContext:(NSString *)session cloudReady:(BOOL)ready {
    if (![d boolForKey:RWAutoSelect] || [d boolForKey:@"privateMode"]) return nil;
    NSMutableArray *options=[NSMutableArray array];
    if (local.length) {
        BOOL pg=local.length>=2 && [RWPG200 installed] && ![self cooling:@"PG200" defaults:d];
        BOOL nova=[RWNovaGPT2 installed] && ![self cooling:@"Nova" defaults:d];
        if (pg && nova) [options addObject:RWPair];
        if (nova) [options addObject:@"Nova"];
        if (pg) [options addObject:@"PG200"];
        if (![d boolForKey:@"dictionaryOnly"] && [RWModelStore installed:@"wanxiang"]) [options addObject:@"万象"];
        if (!RWAppleAvailabilityIssue()) [options addObject:@"Apple"];
    }
    // Never send a prefix read from the host to a server. Jev also requires
    // the existing explicit cloud opt-in and the usual live range check.
    if (session.length) {
        if (ready && RWActiveJevProvider(d)==RWJevTypeSafe) [options addObject:RWCloud];
        if (catalogExpiry<NSProcessInfo.processInfo.systemUptime) [self refreshLocalModels:d];
        if (d==NSUserDefaults.standardUserDefaults)
            for (NSString *name in [localDigests.allKeys sortedArrayUsingSelector:@selector(compare:)])
                if ([[self checked:name digest:localDigests[name] defaults:d] boolValue])
                    [options addObject:RWOllamaLabel(name)];
    }
    return [self best:options defaults:d] ?: @"词库";
}
+ (void)record:(NSString *)route hit:(BOOL)hit milliseconds:(double)ms defaults:(NSUserDefaults *)d {
    if (!route.length || !isfinite(ms) || ms<0 || [d boolForKey:@"privateMode"] ||
        (![d boolForKey:RWAutoSelect] && ![d boolForKey:RWModelStatsEnabled])) return;
    NSMutableDictionary *history=[[d dictionaryForKey:RWRouteHistory] mutableCopy] ?: [NSMutableDictionary dictionary];
    NSDictionary *old=history[route];
    double n=[old[@"n"] doubleValue], keep=n>=64 ? 63./n : 1;
    history[route]=@{@"n":@(n*keep+1),@"hits":@([old[@"hits"] doubleValue]*keep+hit),
                     @"ms":@([old[@"ms"] doubleValue]*keep+ms)};
    [d setObject:history forKey:RWRouteHistory];
}
+ (void)failed:(NSString *)route defaults:(NSUserDefaults *)d {
    if (!route.length || [d boolForKey:@"privateMode"]) return;
    NSMutableDictionary *history=[[d dictionaryForKey:RWRouteHistory] mutableCopy] ?: [NSMutableDictionary dictionary];
    NSMutableDictionary *row=[history[route] mutableCopy] ?: [NSMutableDictionary dictionary];
    row[@"until"]=@(NSDate.date.timeIntervalSince1970+60);
    history[route]=row; [d setObject:history forKey:RWRouteHistory];
}
@end
