#import <Foundation/Foundation.h>

FOUNDATION_EXPORT NSString *const RWModelStatsEnabled;
FOUNDATION_EXPORT NSString *RWOllamaLabel(NSString *name);

@interface RWModelCall : NSObject
- (void)finish:(BOOL)success;
- (void)cancel;
@end

// One per enabled input session. Only the pending predictions contain text.
// Their lifetime ends with the current composition revision.
@interface RWModelStats : NSObject
+ (NSURL *)logURL;
+ (NSDictionary<NSString *,NSDictionary *> *)summary;
- (RWModelCall *)begin:(NSString *)model;
- (void)predict:(NSString *)model index:(NSInteger)index choices:(NSArray<NSString *> *)choices;
- (void)commit:(NSString *)word;
- (void)reset;
- (void)stop;
@end
