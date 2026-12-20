#import <Foundation/Foundation.h>

// Full pinyin and initials from the packaged Frost supplement.
NSArray<NSString *> *RWFrostCandidates(NSString *code, BOOL traditional);

// Only the verified suffix of this input session is used. No network requests.
NSArray<NSString *> *RWContinuations(NSString *context, NSString *cue, BOOL traditional,
                                      BOOL english, NSDictionary<NSString *, NSNumber *> *history,
                                      NSUInteger limit);
