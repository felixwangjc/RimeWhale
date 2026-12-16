#import "ModelStats.h"
#import <Foundation/Foundation.h>
#import <Security/Security.h>

FOUNDATION_EXPORT NSString *const RWJevEnabled;
FOUNDATION_EXPORT NSString *const RWModelSettingsChanged;
FOUNDATION_EXPORT void RWNotifySettings(NSUserDefaults *defaults);
typedef NS_ENUM(NSInteger, RWJevProvider) {
    RWJevOff, RWJevTypeSafe
};
FOUNDATION_EXPORT RWJevProvider RWActiveJevProvider(NSUserDefaults *defaults);
FOUNDATION_EXPORT void RWSetJevProvider(NSUserDefaults *defaults, RWJevProvider provider);

@interface RWJevKeyStore : NSObject
- (instancetype)initWithProvider:(RWJevProvider)provider;
- (instancetype)initWithService:(NSString *)service provider:(RWJevProvider)provider;
- (NSString *)readKey:(OSStatus *)status;
- (NSString *)readKey:(OSStatus *)status allowInteraction:(BOOL)interactive;
- (OSStatus)saveKey:(NSString *)key;
- (OSStatus)removeKey;
@end

FOUNDATION_EXPORT BOOL RWJevShouldPromote(NSInteger index, double confidence, double probability);

@interface RWJev : NSObject <NSURLSessionTaskDelegate>
@property(strong) RWModelStats *stats;
- (instancetype)initWithConfiguration:(NSURLSessionConfiguration *)configuration typeSafeStore:(RWJevKeyStore *)direct;
- (void)request:(NSArray<NSString *> *)choices code:(NSString *)code context:(NSString *)context
       provider:(RWJevProvider)provider maySend:(BOOL (^)(void))maySend completion:(void (^)(NSInteger))completion;
- (void)cancel;
- (void)close;
- (void)clearCache;
- (void)settingsChanged;
@property(readonly,copy) NSString *lastIssue;
@property(readonly) double confidence, probability;
@property(readonly) BOOL cached, coolingDown;
@end
