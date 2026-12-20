#import <Foundation/Foundation.h>
BOOL RWEnglishWord(NSString *token);
NSString *RWCanonicalEnglish(NSString *token);
BOOL RWPreferEnglish(NSString *token, BOOL englishContext);

NSArray<NSString *> *RWFuzzySpellings(NSString *token);

NSRange RWMixedEnglishSpan(NSString *token);
NSArray<NSString *> *RWSmartEnglishSuggestions(NSString *token, NSDictionary<NSString *,NSString *> *expansions);
NSString *RWEnglishDefinition(NSString *word);
NSString *RWEnglishCaseLike(NSString *word, NSString *token);
NSString *RWChineseGloss(NSString *word);
NSString *RWEnglishGloss(NSString *word);
