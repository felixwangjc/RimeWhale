#import "ModelStats.h"
#import <Foundation/Foundation.h>

enum { RWPG200MaximumCandidates = 24 };
NSUInteger RWPG200CandidateLimit(NSString *code, NSString *preedit);

@interface RWPG200Result : NSObject
@property NSInteger index, prediction;
@property double margin, lead;
@property BOOL promote;
@end

// Requests and cancellations are made on the main thread. The shared model and
// its KV memory are touched only on the serial inference queue.
@interface RWPG200 : NSObject
@property(strong) RWModelStats *stats;
+ (BOOL)installed;
+ (BOOL)passesInferenceCheck; // configuration helper only
+ (void)releaseRemovedModels;
- (void)request:(NSArray<NSString *> *)words context:(NSString *)context traditional:(BOOL)traditional
     completion:(void (^)(RWPG200Result *result))completion;
- (void)cancel;
@end

@interface RWNovaGPT2 : RWPG200
@end
