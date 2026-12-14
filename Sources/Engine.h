#import <Foundation/Foundation.h>
#import "rime_api.h"

@interface RWCandidate : NSObject
@property(copy) NSString *text;
@property NSInteger index; // Rime index, or a negative index for a literal candidate.
@property BOOL english;
@property BOOL habitual, fuzzy, disfavored;
+ (instancetype)word:(NSString *)text index:(NSInteger)index;
@end

@interface RWEngine : NSObject
+ (BOOL)startWithData:(NSString *)shared user:(NSString *)user;
- (instancetype)initWithDictionaryOnly:(BOOL)dictionaryOnly;
- (BOOL)key:(int)key;
- (void)clear;
- (void)setTraditional:(BOOL)value;
- (NSArray<RWCandidate *> *)choices;
- (NSArray<RWCandidate *> *)choicesUpTo:(NSUInteger)limit;
- (NSString *)select:(NSInteger)index;
@property(readonly) NSString *raw;
@property(readonly) NSString *preedit;
@end
