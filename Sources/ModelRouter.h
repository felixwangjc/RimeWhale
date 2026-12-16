#import <Foundation/Foundation.h>

FOUNDATION_EXPORT NSString *const RWAutoSelect;
FOUNDATION_EXPORT NSString *const RWRouteHistory;
FOUNDATION_EXPORT NSString *const RWOllamaChecks;
FOUNDATION_EXPORT NSString *const RWPair;
FOUNDATION_EXPORT NSString *const RWCloud;

@interface RWModelRouter : NSObject
+ (NSString *)best:(NSArray<NSString *> *)available defaults:(NSUserDefaults *)d;
+ (NSString *)choose:(NSUserDefaults *)d localContext:(NSString *)local sessionContext:(NSString *)session
            cloudReady:(BOOL)cloudReady;
+ (void)record:(NSString *)route hit:(BOOL)hit milliseconds:(double)ms defaults:(NSUserDefaults *)d;
+ (void)failed:(NSString *)route defaults:(NSUserDefaults *)d;
+ (BOOL)cooling:(NSString *)route defaults:(NSUserDefaults *)d;
+ (void)refreshLocalModels:(NSUserDefaults *)d;
+ (void)check:(NSString *)model digest:(NSString *)digest passed:(BOOL)passed defaults:(NSUserDefaults *)d;
+ (NSNumber *)checked:(NSString *)model digest:(NSString *)digest defaults:(NSUserDefaults *)d;
@end
