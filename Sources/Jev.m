#import "Jev.h"
#import <CommonCrypto/CommonDigest.h>
#import "Reranker.h"
#import <LocalAuthentication/LocalAuthentication.h>

NSString *const RWJevEnabled=@"officialJevEnabled";
NSString *const RWModelSettingsChanged=@"RWModelSettingsChanged";
static NSString *const providerPreference=@"jevProvider";

RWJevProvider RWActiveJevProvider(NSUserDefaults *defaults) {
    if (![defaults boolForKey:RWJevEnabled]) return RWJevOff;
    id value=[defaults objectForKey:providerPreference];
    // 0.2.0 had only the direct TypeSafe route.
    if (!value || [value isEqual:@"typesafe"]) return RWJevTypeSafe;
    return [value isEqual:@"vercel"] ? RWJevVercel : RWJevOff;
}
void RWNotifySettings(NSUserDefaults *defaults) {
    [NSNotificationCenter.defaultCenter postNotificationName:RWModelSettingsChanged object:defaults];
    if (defaults==NSUserDefaults.standardUserDefaults) {
        [defaults synchronize];
        [NSDistributedNotificationCenter.defaultCenter postNotificationName:RWModelSettingsChanged
              object:NSBundle.mainBundle.bundleIdentifier
            userInfo:@{@"pid":@(NSProcessInfo.processInfo.processIdentifier)}
  deliverImmediately:YES];
    }
}

void RWSetJevProvider(NSUserDefaults *defaults, RWJevProvider provider) {
    BOOL supported=provider==RWJevTypeSafe || provider==RWJevVercel;
    if (supported)
        [defaults setObject:provider==RWJevVercel ? @"vercel" : @"typesafe" forKey:providerPreference];
    [defaults setBool:supported forKey:RWJevEnabled];
    RWNotifySettings(defaults);
}

@implementation RWJevKeyStore {
    NSDictionary *_item;
}
- (instancetype)init { return [self initWithProvider:RWJevTypeSafe]; }
- (instancetype)initWithProvider:(RWJevProvider)provider {
    return [self initWithService:@"local.rimewhale.inputmethod.RimeWhale.Jev" provider:provider];
}
- (instancetype)initWithService:(NSString *)service provider:(RWJevProvider)provider {
    if (provider!=RWJevTypeSafe && provider!=RWJevVercel) return nil;
    if ((self=[super init])) {
        _item=@{(__bridge id)kSecClass:(__bridge id)kSecClassGenericPassword,
                (__bridge id)kSecAttrService:service,(__bridge id)kSecAttrAccount:provider==RWJevVercel ? @"Vercel AI Gateway" : @"TypeSafe API"};
    }
    return self;
}
- (NSString *)readKey:(OSStatus *)status { return [self readKey:status allowInteraction:NO]; }
- (NSString *)readKey:(OSStatus *)status allowInteraction:(BOOL)interactive {
    NSMutableDictionary *query=[_item mutableCopy];
    query[(__bridge id)kSecReturnData]=@YES;
    query[(__bridge id)kSecMatchLimit]=(__bridge id)kSecMatchLimitOne;
    LAContext *authentication=[LAContext new]; authentication.interactionNotAllowed=!interactive;
    query[(__bridge id)kSecUseAuthenticationContext]=authentication;
    CFTypeRef result=NULL;
    OSStatus rc=SecItemCopyMatching((__bridge CFDictionaryRef)query,&result);
    if (status) *status=rc;
    NSData *data=CFBridgingRelease(result);
    return rc==errSecSuccess ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
}
- (OSStatus)saveKey:(NSString *)key {
    if (!key.length || key.length>4096 || [key rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location!=NSNotFound ||
        ![key canBeConvertedToEncoding:NSASCIIStringEncoding] || [key rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location!=NSNotFound) return errSecParam;
    NSDictionary *value=@{(__bridge id)kSecValueData:[key dataUsingEncoding:NSUTF8StringEncoding]};
    OSStatus rc=SecItemUpdate((__bridge CFDictionaryRef)_item,(__bridge CFDictionaryRef)value);
    if (rc!=errSecItemNotFound) return rc;
    NSMutableDictionary *item=[_item mutableCopy];
    [item addEntriesFromDictionary:value];
    item[(__bridge id)kSecAttrLabel]=[NSString stringWithFormat:@"鲸输入法 · %@",_item[(__bridge id)kSecAttrAccount]];
    return SecItemAdd((__bridge CFDictionaryRef)item,NULL);
}
- (OSStatus)removeKey {
    OSStatus rc=SecItemDelete((__bridge CFDictionaryRef)_item);
    return rc==errSecItemNotFound ? errSecSuccess : rc;
}
@end

BOOL RWJevShouldPromote(NSInteger index, double confidence, double probability) {
    return index>0 && index!=NSNotFound && confidence>=0.90 && confidence<=1
        && probability>=0.90 && probability<=1;
}

static double choiceMetric(id value) {
    if (![value isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)value)==CFBooleanGetTypeID()) return 0;
    double metric=[value doubleValue];
    return metric>=0 && metric<=1 ? metric : 0;
}

@implementation RWJev {
    RWJevKeyStore *_typeSafeStore, *_gatewayStore;
    NSURLSessionConfiguration *_configuration;
    NSURLSession *_session;
    NSURLSessionDataTask *_task;
    NSUInteger _generation;
    NSTimeInterval _retryAt;
    NSCache<NSData *, NSArray<NSNumber *> *> *_recentAnswers;
}
- (instancetype)init {
    NSURLSessionConfiguration *config=NSURLSessionConfiguration.ephemeralSessionConfiguration;
    config.URLCache=nil; config.URLCredentialStorage=nil; config.HTTPShouldSetCookies=NO;
    config.timeoutIntervalForRequest=3; config.timeoutIntervalForResource=3;
    return [self initWithConfiguration:config typeSafeStore:[[RWJevKeyStore alloc] initWithProvider:RWJevTypeSafe]
                               gatewayStore:[[RWJevKeyStore alloc] initWithProvider:RWJevVercel]];
}
- (instancetype)initWithConfiguration:(NSURLSessionConfiguration *)configuration typeSafeStore:(RWJevKeyStore *)direct gatewayStore:(RWJevKeyStore *)gateway {
    if ((self=[super init])) { _configuration=[configuration copy]; _typeSafeStore=direct; _gatewayStore=gateway; _recentAnswers=[NSCache new]; _recentAnswers.countLimit=32; }
    return self;
}
- (void)cancel { ++_generation; [_task cancel]; _task=nil; }
- (void)clearCache { [_recentAnswers removeAllObjects]; }
- (void)settingsChanged { [self clearCache]; [self cancel]; _retryAt=0; _lastIssue=nil; }
- (void)close { [self clearCache]; [self cancel]; [_session invalidateAndCancel]; _session=nil; }
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
    completionHandler:(void (^)(NSURLRequest *))handler { handler(nil); }
- (void)unavailable:(NSString *)reason delay:(NSTimeInterval)delay {
    _lastIssue=[reason copy]; _retryAt=NSProcessInfo.processInfo.systemUptime+delay;
}
- (void)request:(NSArray<NSString *> *)choices code:(NSString *)code context:(NSString *)context
       provider:(RWJevProvider)provider maySend:(BOOL (^)(void))maySend completion:(void (^)(NSInteger))completion {
    [self cancel];
    if (provider!=RWJevTypeSafe && provider!=RWJevVercel) return;
    BOOL gateway=provider==RWJevVercel;
    RWJevKeyStore *store=gateway ? _gatewayStore : _typeSafeStore;
    if (choices.count<2 || !code.length || code.length>96 || !context.length ||
        NSProcessInfo.processInfo.systemUptime<_retryAt || !maySend()) return;
    NSArray *words=[choices subarrayWithRange:NSMakeRange(0,MIN(choices.count,RWModelCandidateLimit))];
    NSUInteger start=context.length>48 ? context.length-48 : 0;
    if (start) start=NSMaxRange([context rangeOfComposedCharacterSequenceAtIndex:start-1]);
    NSString *prefix=[context substringFromIndex:start];
    if (!prefix.length) return;
    NSUInteger generation=_generation;
    // The lookup key contains a digest, not a saved copy of editor text.
    NSData *payload=[NSPropertyListSerialization dataWithPropertyList:@[@(provider),code,prefix,words] format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH]; CC_SHA256(payload.bytes,(CC_LONG)payload.length,digest);
    NSData *cacheKey=[NSData dataWithBytes:digest length:sizeof(digest)];
    NSArray<NSNumber *> *hit=[_recentAnswers objectForKey:cacheKey];
    if (hit && NSProcessInfo.processInfo.systemUptime<hit[3].doubleValue) {
        dispatch_async(dispatch_get_main_queue(),^{
            if (self->_generation!=generation || !maySend()) return;
            self->_confidence=hit[1].doubleValue; self->_probability=hit[2].doubleValue; self->_lastIssue=nil;
            completion(hit[0].integerValue);
        });
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,180*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        if (generation!=self->_generation || !maySend()) return;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
            NSString *key=[store readKey:NULL];
            dispatch_async(dispatch_get_main_queue(),^{
                if (generation!=self->_generation || !maySend()) return;
                if (!key.length) { [self unavailable:@"无法读取钥匙串中的密钥，请重新保存。" delay:30]; return; }
                NSMutableDictionary *criteria=[@{@"none":@"没有合适候选或无法判断"} mutableCopy];
                NSMutableArray *ids=[NSMutableArray arrayWithCapacity:words.count];
                for (NSUInteger i=0;i<words.count;i++) {
                    NSString *identifier=[NSString stringWithFormat:@"w%lu",(unsigned long)i];
                    criteria[identifier]=words[i]; [ids addObject:identifier];
                }
                NSString *endpoint=gateway ? @"https://ai-gateway.vercel.sh/typesafe/v1/systemone" : @"https://api.typesafe.ai/v1/systemone";
                NSDictionary *body=@{@"model":gateway ? @"typesafe-ai/jev" : @"jev-latest",@"state":@{@"上文":prefix,@"拼音":code},
                                      @"questions":@{@"word":@{@"type":@"choice",@"instructions":@"哪个候选接在上文末尾语义最自然？无法判断时选 none。",@"criteria":criteria}}};
                NSMutableURLRequest *request=[NSMutableURLRequest requestWithURL:[NSURL URLWithString:endpoint]];
                request.HTTPMethod=@"POST"; request.timeoutInterval=3;
                [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
                [request setValue:[@"Bearer " stringByAppendingString:key] forHTTPHeaderField:@"Authorization"];
                request.HTTPBody=[NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
                if (!self->_session) self->_session=[NSURLSession sessionWithConfiguration:self->_configuration delegate:self delegateQueue:NSOperationQueue.mainQueue];
                self->_task=[self->_session dataTaskWithRequest:request completionHandler:^(NSData *data,NSURLResponse *response,NSError *error){
                    if (generation!=self->_generation || !maySend()) return;
                    self->_task=nil;
                    NSInteger status=[(NSHTTPURLResponse *)response statusCode];
                    if (error || status!=200) {
                        NSString *reason=@{ @401:@"密钥无效，可重新填写。", @403:@"账户无权调用 Jev。", @402:gateway ? @"请检查 Vercel AI Gateway 的余额或预算。" : @"TypeSafe 账户余额不足。", @429:@"请求限流，稍后重试。" }[@(status)];
                        [self unavailable:reason ?: @"服务暂时不可用。" delay:reason ? 60 : 5]; return;
                    }
                    id outer=data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
                    id answers=[outer isKindOfClass:NSDictionary.class] ? outer[@"answers"] : nil;
                    id word=[answers isKindOfClass:NSDictionary.class] ? answers[@"word"] : nil;
                    id choice=[word isKindOfClass:NSDictionary.class] && [word[@"type"] isEqual:@"choice"] ? word[@"choice"] : nil;
                    NSUInteger index=choice ? [ids indexOfObject:choice] : NSNotFound;
                    if (index==NSNotFound && ![choice isEqual:@"none"]) { [self unavailable:@"服务返回了无法使用的候选。" delay:5]; return; }
                    self->_lastIssue=nil;
                    self->_confidence=choiceMetric(word[@"confidence"]);
                    id probabilities=word[@"probabilities"];
                    self->_probability=[probabilities isKindOfClass:NSDictionary.class] && choice
                        ? choiceMetric(probabilities[choice]) : 0;
                    if (index!=NSNotFound) {
                        [self->_recentAnswers setObject:@[@(index),@(self->_confidence),@(self->_probability),@(NSProcessInfo.processInfo.systemUptime+30)] forKey:cacheKey];
                    }
                    completion((NSInteger)index);
                }];
                [self->_task resume];
            });
        });
    });
}
@end
