#import "Engine.h"

enum { RWEnglishLearningScope = 2 }; // 0 and 1 are the persisted Chinese script IDs.

extern NSString * const RWContinuationCode;
@interface RWLearning : NSObject
- (BOOL)recordPair:(NSString *)word after:(NSString *)cue script:(NSInteger)script undo:(BOOL)undo;
- (NSDictionary<NSString *,NSNumber *> *)habitScores:(NSString *)cue script:(NSInteger)script;
- (NSDictionary<NSString *,NSNumber *> *)continuationScores:(NSString *)cue script:(NSInteger)script;
- (instancetype)initWithPath:(NSString *)path;
- (void)accept:(NSString *)word code:(NSString *)code script:(NSInteger)traditional
       cue:(NSString *)cue explicit:(BOOL)explicitChoice generated:(BOOL)generated oldWord:(NSString *)oldWord oldCode:(NSString *)oldCode deletionDebit:(double)debit;
- (BOOL)rememberWord:(NSString *)word code:(NSString *)code script:(BOOL)script;
- (void)forgetRetainedWord:(NSString *)word code:(NSString *)code script:(BOOL)script;
- (double)recordDeletion:(NSString *)word code:(NSString *)code script:(NSInteger)traditional cue:(NSString *)cue;
- (NSArray<RWCandidate *> *)rankEnglish:(NSArray<RWCandidate *> *)items token:(NSString *)token expansion:(NSString *)expansion;
- (NSArray<RWCandidate *> *)rank:(NSArray<RWCandidate *> *)items code:(NSString *)code script:(BOOL)traditional cue:(NSString *)cue;
@end

// One recently committed word, scoped to one active client.
@interface RWRepair : NSObject
@property(readonly,copy) NSString *word, *code;
@property(copy) NSString *cue;
@property double deletionDebit;
@property BOOL canStartPair;
@property(weak) RWRepair *pairStart;
@property(readonly,copy) NSString *remainingText;
- (void)applyDeletion:(NSRange)range;
- (instancetype)initWithWord:(NSString *)word code:(NSString *)code start:(NSUInteger)start;
- (BOOL)expectBackspaceAt:(NSRange)caret remainingText:(NSString *)text;
- (BOOL)readyAt:(NSRange)caret;
@property(readonly) NSRange remainingRange;
@end
