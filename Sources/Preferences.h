#import <Cocoa/Cocoa.h>

NSUInteger RWCandidatesPerPage(NSUserDefaults *defaults);
BOOL RWHabitsEnabled(NSUserDefaults *defaults);
BOOL RWContinuationDigitsEnabled(NSUserDefaults *defaults);
BOOL RWContinuationsEnabled(NSUserDefaults *defaults);
BOOL RWSentenceSuggestionsEnabled(NSUserDefaults *defaults);
BOOL RWAutoEnglish(NSUserDefaults *defaults);
BOOL RWRareCharactersEnabled(NSUserDefaults *defaults);
BOOL RWFuzzyEnabled(NSUserDefaults *defaults);
BOOL RWPG200AutoFirst(NSUserDefaults *defaults);
BOOL RWJevAutoFirst(NSUserDefaults *defaults);
BOOL RWUseOfflineModels(NSUserDefaults *defaults, NSArray<NSString *> *keys, BOOL (^prepare)(NSString *key));
NSString *RWModelStatus(NSUserDefaults *defaults);
void RWOpenConfiguration(NSString *option, NSString *issue);
void RWOpenSettings(void);
void RWShowPreferences(void);
