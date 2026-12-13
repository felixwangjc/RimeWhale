#import <Foundation/Foundation.h>

FOUNDATION_EXPORT NSString *const RWAppleModelID;
NSString *RWAppleAvailabilityIssue(void);
NSString *RWLocalLanguageModel(NSUserDefaults *defaults);

@protocol RWAppleGenerating <NSObject>
+ (instancetype)new;
+ (NSString *)availabilityIssue;
- (void)respondTo:(NSString *)prompt instructions:(NSString *)instructions choices:(NSArray<NSString *> *)choices
        completion:(void (^)(NSString *answer))completion;
- (void)cancel;
@end
id<RWAppleGenerating> RWNewAppleModel(void);
