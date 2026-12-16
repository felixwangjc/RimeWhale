#import "ModelStats.h"
#import <Foundation/Foundation.h>
FOUNDATION_EXPORT const NSUInteger RWModelCandidateLimit;
@interface RWReranker : NSObject <NSURLSessionTaskDelegate>
@property(strong) RWModelStats *stats;
@property(readonly) BOOL rankUnavailable;
@property(readonly,copy) NSDictionary<NSString *,NSString *> *modelDigests;
+ (void)prepareLocalModel:(NSString *)model;
+ (BOOL)isWarming:(NSString *)model;
- (void)probe:(NSString *)model completion:(void (^)(BOOL success))completion;
- (void)listLocalModels:(void (^)(NSArray<NSString *> *models))completion;
- (void)cancel;
- (void)close;
- (void)request:(NSArray<NSString *> *)choices code:(NSString *)code context:(NSString *)context
          model:(NSString *)model completion:(void (^)(NSInteger))completion;
@end

typedef NS_ENUM(NSUInteger, RWGenerationKind) { RWSentence, RWTranslation };
BOOL RWContainsHan(NSString *text);
NSString *RWValidatedGeneration(NSString *answer, RWGenerationKind kind, NSString *source, BOOL traditional);
@interface RWReranker (Generation)
- (void)generate:(RWGenerationKind)kind source:(NSString *)source reading:(NSString *)reading draft:(NSString *)draft context:(NSString *)context
     traditional:(BOOL)traditional model:(NSString *)model
      completion:(void (^)(NSString *answer, NSString *provider))completion;
@end
