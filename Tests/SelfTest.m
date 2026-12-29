// Exercises the same composition/event handler that InputMethodKit calls.
// The host implements marked text, UTF-16 ranges and normal backspace delivery.
#import "Session.h"
#import "Continuations.h"
#import "ModelRouter.h"
#import "English.h"
#import "Preferences.h"
#import "Shortcuts.h"
#import "Updates.h"
#import "Reranker.h"
#import "AppleModel.h"
#import "Offline.h"
#import "ModelStore.h"
#import "PG200.h"
#import "Jev.h"
#import <sqlite3.h>
#define CHECK(expr) do { if (!(expr)) { fprintf(stderr,"FAIL line %d: %s\n",__LINE__,#expr); return 1; } } while(0)

@interface RWSession (BenchmarkRecommendations)
- (void)applyIndex:(NSInteger)n baseline:(NSArray<RWCandidate *> *)base alternative:(BOOL)alternative mayLead:(BOOL)mayLead;
@end

@interface RWTestHost : NSObject
@property NSMutableString *document;
@property BOOL suppressRead;
@property NSRange markedRange, selectedRange;
@property NSString *bundleIdentifier;
@end
@implementation RWTestHost
- (NSInteger)length { return (NSInteger)_document.length; }
- (instancetype)init {
    if ((self=[super init])) {
        _document=[NSMutableString new]; _markedRange=NSMakeRange(NSNotFound,0);
        _bundleIdentifier=@"test.editor";
    }
    return self;
}
- (void)setMarkedText:(id)text selectionRange:(NSRange)selection replacementRange:(NSRange)range {
    if (range.location==NSNotFound) range=_markedRange.location==NSNotFound ? _selectedRange : _markedRange;
    [_document replaceCharactersInRange:range withString:text];
    _markedRange=[text length] ? NSMakeRange(range.location,[text length]) : NSMakeRange(NSNotFound,0);
    _selectedRange=NSMakeRange(range.location+selection.location,selection.length);
}
- (void)insertText:(NSString *)text replacementRange:(NSRange)range {
    [self setMarkedText:text selectionRange:NSMakeRange(text.length,0) replacementRange:range];
    _markedRange=NSMakeRange(NSNotFound,0);
}
- (NSAttributedString *)attributedSubstringFromRange:(NSRange)range {
    if (_suppressRead) return nil;
    return [[NSAttributedString alloc] initWithString:[_document substringWithRange:range]];
}
@end
static BOOL press(RWSession *s, RWTestHost *host, NSString *chars, int key, NSUInteger mods) {
    NSEvent *e=[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods timestamp:0 windowNumber:0 context:nil characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:key];
    BOOL handled=[s handle:e];
    if (!handled && (key==51 || key==117)) {
        NSRange r=host.selectedRange;
        if (!r.length) {
            if ((key==51 && !r.location) || (key==117 && r.location>=host.document.length)) return handled;
            r=[host.document rangeOfComposedCharacterSequenceAtIndex:r.location-(key==51 ? 1 : 0)];
        }
        [host.document deleteCharactersInRange:r]; host.selectedRange=NSMakeRange(r.location,0);
    } else if (!handled && chars.length && !mods && key!=51) [host insertText:chars replacementRange:NSMakeRange(NSNotFound,0)];
    return handled;
}
static void type(RWSession *s,RWTestHost *host,NSString *text) {
    for (NSUInteger i=0;i<text.length;i++) press(s,host,[text substringWithRange:NSMakeRange(i,1)],0,0);
}
static BOOL choose(RWSession *s,RWTestHost *host,NSString *text) {
    NSUInteger n=[[s.choices valueForKey:@"text"] indexOfObject:text];
    if (n==NSNotFound) return NO;
    for (NSUInteger i=0;i<n/5;i++) press(s,host,@"",121,0);
    return press(s,host,[@(1+n%5) stringValue],18+(int)(n%5),0);
}
static void flags(RWSession *session, unsigned short key, NSEventModifierFlags mods) {
    [session handle:[NSEvent keyEventWithType:NSEventTypeFlagsChanged location:NSZeroPoint modifierFlags:mods timestamp:0 windowNumber:0 context:nil characters:@"" charactersIgnoringModifiers:@"" isARepeat:NO keyCode:key]];
}
@interface RWGlossPanel : RWPanel
@property NSArray *rows, *details;
@property NSMutableArray<NSString *> *hints;
@property(copy) void (^selectRow)(NSUInteger,BOOL);
@end
@implementation RWGlossPanel
- (void)hide { self.rows=nil; self.selectRow=nil; }
- (void)showModeHint:(NSString *)name caret:(NSRect)caret { [self.hints addObject:name]; }
- (void)show:(NSArray *)words details:(NSArray *)details translations:(NSIndexSet *)translations
   highlight:(NSUInteger)highlight info:(NSString *)info caret:(NSRect)caret click:(void (^)(NSUInteger,BOOL))click {
    self.rows=words; self.details=details; self.selectRow=click;
}
@end
static int glossTests(void) {
    NSString *suite=[@"test.rimewhale.gloss." stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *d=[[NSUserDefaults alloc] initWithSuiteName:suite];
    [d setBool:YES forKey:@"privateMode"];
    RWTestHost *host=[RWTestHost new];
    RWGlossPanel *panel=[RWGlossPanel new]; panel.hints=[NSMutableArray new];
    RWSession *s=[[RWSession alloc] initWithClient:(id)host learning:nil panel:panel defaults:d];
    [s setMode:RWEnglish];
    type(s,host,@"apple");
    CHECK([panel.details.firstObject containsString:@"苹果"]);
    CHECK([RWEnglishGloss(@"Algorithm") containsString:@"算法"]);
    panel.selectRow(0,NO); CHECK([host.document isEqual:@"apple "]);
    [s setMode:RWAuto];
    CHECK([RWChineseGloss(@"郵箱") isEqual:@"mailbox"]);
    CHECK([RWChineseGloss(@"油箱") isEqual:@"fuel tank"]);
    CHECK([RWChineseGloss(@"電腦") isEqual:@"computer"]);
    type(s,host,@"pingguo");
    CHECK([panel.rows.firstObject isEqual:@"苹果"] && [panel.details.firstObject isEqual:@"apple"]);
    panel.selectRow(0,YES); CHECK([host.document isEqual:@"apple apple"]);
    [s setMode:RWAuto]; type(s,host,@"suanfa");
    CHECK([panel.details.firstObject isEqual:@"algorithm"]);
    CHECK(([panel.hints isEqual:@[@"智能英文",@"中英自动"]])); // Reselecting Auto is silent.
    CHECK(press(s,host,@"\r",36,NSEventModifierFlagOption) && [host.document hasSuffix:@"applealgorithm"]);
    type(s,host,@"zidong"); CHECK(press(s,host,@" ",49,0) && [host.document hasSuffix:@"自动"]);
    [s leave]; [d removePersistentDomainForName:suite];
    puts("PASS: inline English and Chinese glosses, traditional lookup, homophones, translation click and Option-Return.");
    return 0;
}
static int continuationTests(NSString *dir) {
    NSString *suite=[@"test.rimewhale.next." stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *d=[[NSUserDefaults alloc] initWithSuiteName:suite];
    [d setBool:NO forKey:RWJevEnabled]; [d setBool:NO forKey:@"privateMode"];
    [d setInteger:5 forKey:@"candidatesPerPage"];
    RWTestHost *h=[RWTestHost new];
    RWGlossPanel *p=[RWGlossPanel new];
    RWLearning *learn=[[RWLearning alloc] initWithPath:[dir stringByAppendingPathComponent:@"continuations.sqlite3"]];
    RWSession *s=[[RWSession alloc] initWithClient:(id)h learning:learn panel:p defaults:d];
    [s setTraditional:NO]; [s setMode:RWAuto];
    CHECK(RWContinuationsEnabled(d));
    type(s,h,@"jintian"); CHECK(press(s,h,@" ",49,0));
    CHECK([h.document isEqual:@"今天"] && !s.choices.count && h.markedRange.location==NSNotFound);
    CHECK([p.rows.firstObject isEqual:@"天气"] && p.rows.count==5);
    void (^stale)(NSUInteger,BOOL)=p.selectRow;
    CHECK(press(s,h,@"",48,0) && [h.document isEqual:@"今天天气"] && [p.rows.firstObject isEqual:@"很好"]);
    stale(0,NO); CHECK([h.document isEqual:@"今天天气"]);
    p.selectRow(0,NO); CHECK([h.document isEqual:@"今天天气很好"] && p.rows.count);
    CHECK(press(s,h,@"",53,0) && !p.rows && [h.document isEqual:@"今天天气很好"]);
    CHECK(!press(s,h,@"",53,0));
    type(s,h,@"nihao"); CHECK(press(s,h,@" ",49,0) && [p.rows.firstObject isEqual:@"请问"]);
    CHECK(press(s,h,@"2",19,NSEventModifierFlagOption) && [h.document hasSuffix:@"你好吗"]);
    CHECK([learn continuationScores:@"你好" script:0][@"吗"].doubleValue>0.5);
    CHECK(!press(s,h,@"",51,0)); CHECK([h.document hasSuffix:@"你好"] && !p.rows);
    type(s,h,@"nihao"); CHECK(press(s,h,@" ",49,0));
    CHECK([learn continuationScores:@"你好" script:0][@"吗"].doubleValue<0 && ![p.rows containsObject:@"吗"]);
    type(s,h,@"zidong"); CHECK([s.choices.firstObject.text isEqual:@"自动"]);
    CHECK(press(s,h,@" ",49,0) && [h.document hasSuffix:@"你好自动"]);
    CHECK(RWContinuationDigitsEnabled(d));
    CHECK(press(s,h,@"2",19,0) && [h.document hasSuffix:@"自动化"] && p.rows.count);
    NSString *next=p.rows[0];
    CHECK(press(s,h,@"1",83,NSEventModifierFlagNumericPad) && [h.document hasSuffix:next] && p.rows.count);
    CHECK(press(s,h,@"",53,0) && !press(s,h,@"1",18,0) && [h.document hasSuffix:@"1"]);
    type(s,h,@"jintian"); CHECK(press(s,h,@" ",49,0));
    CHECK(!press(s,h,@"9",25,0) && [h.document hasSuffix:@"今天9"] && !p.rows);
    type(s,h,@"jintian"); CHECK(press(s,h,@" ",49,0));
    CHECK(!press(s,h,@"0",29,0) && [h.document hasSuffix:@"今天0"] && !p.rows);
    [d setInteger:9 forKey:@"candidatesPerPage"];
    type(s,h,@"mingtian"); CHECK(press(s,h,@" ",49,0) && p.rows.count==9);
    NSString *ninth=p.rows.lastObject;
    CHECK(press(s,h,@"9",25,0) && [h.document hasSuffix:ninth]);
    [d setInteger:5 forKey:@"candidatesPerPage"];
    [d setBool:NO forKey:@"continuationDigits"];
    type(s,h,@"zidong"); CHECK(press(s,h,@" ",49,0) && p.rows.count);
    CHECK(!press(s,h,@"1",18,0) && [h.document hasSuffix:@"自动1"] && !p.rows);
    type(s,h,@"jintian"); CHECK(press(s,h,@" ",49,0));
    CHECK(press(s,h,@"2",19,NSEventModifierFlagOption) && [h.document hasSuffix:@"今天晚上"]);
    [d setBool:YES forKey:@"continuationDigits"];
    type(s,h,@"jintian"); CHECK(press(s,h,@" ",49,0));
    h.selectedRange=NSMakeRange(0,0);
    CHECK(!press(s,h,@"2",19,0) && [h.document hasPrefix:@"2"] && !p.rows);
    h.selectedRange=NSMakeRange(h.document.length,0);
    [s setTraditional:YES]; type(s,h,@"jintian"); CHECK(press(s,h,@" ",49,0));
    CHECK([p.rows.firstObject isEqual:@"天氣"]);
    CHECK(press(s,h,@"1",18,0) && [h.document hasSuffix:@"今天天氣"]);
    NSString *before=h.document.copy;
    h.selectedRange=NSMakeRange(0,0); p.selectRow(0,NO); CHECK([h.document isEqual:before] && !p.rows);
    h.selectedRange=NSMakeRange(h.document.length,0);
    [s setTraditional:NO]; [s setMode:RWEnglish];
    type(s,h,@"hello"); CHECK(press(s,h,@" ",49,0) && [p.rows.firstObject isEqual:@"world"]);
    CHECK(press(s,h,@"",48,0) && [h.document hasSuffix:@"hello world "]);
    CHECK(press(s,h,@"!",18,NSEventModifierFlagShift) && [h.document hasSuffix:@"hello world!"]);
    type(s,h,@"hello"); CHECK(press(s,h,@" ",49,0));
    CHECK(!press(s,h,@" ",49,0) && [h.document hasSuffix:@"hello  "] && !p.rows);
    type(s,h,@"hello"); CHECK(press(s,h,@" ",49,0));
    CHECK(!press(s,h,@"2",19,0) && [h.document hasSuffix:@"hello 2"] && !p.rows);
    [s setMode:RWAuto]; type(s,h,@"nihao"); CHECK(press(s,h,@" ",49,0));
    before=h.document.copy; [s leave]; CHECK(!p.rows && [before isEqual:h.document]);
    type(s,h,@"jintian"); [s commitComposition]; CHECK(!p.rows);
    type(s,h,@"jintian"); h.suppressRead=YES; CHECK(press(s,h,@" ",49,0) && !p.rows); h.suppressRead=NO;
    [s setPrivate:YES]; type(s,h,@"jintian"); CHECK(press(s,h,@" ",49,0) && !p.rows);
    [s setPrivate:NO]; [d setBool:NO forKey:@"continuations"];
    type(s,h,@"jintian"); CHECK(press(s,h,@" ",49,0) && !p.rows);
    CHECK(!press(s,h,@"2",19,0) && [h.document hasSuffix:@"今天2"]);
    type(s,h,@"nihao"); NSString *second=s.choices[1].text;
    CHECK(press(s,h,@"2",19,0) && [h.document hasSuffix:second] && !p.rows);
    [d setBool:YES forKey:@"continuations"]; [s setMode:RWEnglishDirect];
    type(s,h,@"hello"); CHECK(!p.rows && [h.document hasSuffix:@"hello"]);
    [s leave]; [d removePersistentDomainForName:suite];
    puts("PASS: chained continuations, digits, keypad, switches, Tab, click, Option-digit, Esc, English, privacy and stale caret.");
    return 0;
}

static int frostTests(void) {
    for (NSArray *pair in @[@[@"快递",@"到了"],@[@"调试",@"代码"],@[@"需求",@"变更"],
                             @[@"订单",@"状态"],@[@"退货",@"退款"],@[@"会议",@"纪要"]]) {
        NSArray *words=RWContinuations(pair[0],pair[0],NO,NO,@{},9);
        CHECK([words.firstObject isEqual:pair[1]] && [NSSet setWithArray:words].count==words.count);
    }
    CHECK(![RWContinuations(@"会议",@"会议",NO,NO,@{},9) containsObject:@"纪"]);
    CHECK([RWContinuations(@"快递",@"快递",NO,NO,@{@"包裹":@2},5).firstObject isEqual:@"包裹"]);
    CHECK(![RWContinuations(@"快递",@"快递",NO,NO,@{@"到了":@(-1)},5) containsObject:@"到了"]);
    CHECK([RWFrostCandidates(@"slzw",NO) containsObject:@"熟练掌握"]);
    CHECK([RWFrostCandidates(@"shulianzhangwo",NO) containsObject:@"熟练掌握"]);
    CHECK([RWFrostCandidates(@"esnx",YES) containsObject:@"耳熟能詳"]);
    CHECK(!RWFrostCandidates(@"shi",NO).count && !RWFrostCandidates(@"SLZW",NO).count);
    puts("PASS: Frost readings, initials, traditional, conversation ranking and user overrides.");
    return 0;
}

static int rareCharacterTests(void) {
    NSString *suite=[@"test.rimewhale.rare." stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *d=[[NSUserDefaults alloc] initWithSuiteName:suite];
    CHECK(!RWRareCharactersEnabled(d));
    [d setInteger:5 forKey:@"candidatesPerPage"];
    RWTestHost *h=[RWTestHost new];
    RWLearning *learning=[[RWLearning alloc] initWithPath:@":memory:"];
    RWSession *s=[[RWSession alloc] initWithClient:(id)h learning:learning panel:nil defaults:d];
    type(s,h,@"da");
    NSArray *original=[s.choices valueForKey:@"text"];
    CHECK(![original containsObject:@"龘"]);
    [d setBool:YES forKey:@"rareCharacters"]; RWNotifySettings(d);
    NSArray *words=[s.choices valueForKey:@"text"];
    CHECK([[words subarrayWithRange:NSMakeRange(0,original.count)] isEqual:original]);
    NSUInteger i=[words indexOfObject:@"龘"];
    CHECK(i!=NSNotFound && i>=original.count && ![s canPromoteCandidateAtIndex:i]);
    [s applyIndex:i baseline:s.choices alternative:NO mayLead:YES];
    CHECK([[s.choices valueForKey:@"text"] isEqual:words]);
    [s applyIndex:1 baseline:s.choices alternative:NO mayLead:NO];
    CHECK(choose(s,h,@"龘") && [h.document isEqual:@"龘"]);
    type(s,h,@"da"); CHECK([[s.choices valueForKey:@"text"] isEqual:words]);
    [d setBool:NO forKey:@"rareCharacters"]; RWNotifySettings(d);
    CHECK([[s.choices valueForKey:@"text"] isEqual:original]); [s cancel];
    [d setBool:YES forKey:@"rareCharacters"];
    type(s,h,@"nia"); CHECK(choose(s,h,@"𲰹") && [h.document hasSuffix:@"𲰹"]);
    for (NSArray *pair in @[@[@"jie",@"偈"],@[@"niao",@"溺"],@[@"qie",@"契"],@[@"qie",@"砌"],
                            @[@"xian",@"铣"],@[@"zhuo",@"著"],@[@"zhuo",@"躅"]]) {
        type(s,h,pair[0]);
        CHECK(choose(s,h,pair[1]) && [h.document hasSuffix:pair[1]] && h.markedRange.location==NSNotFound);
    }
    [s setTraditional:YES]; type(s,h,@"zhe");
    CHECK(choose(s,h,@"𪚥") && [h.document hasSuffix:@"𪚥"]);
    [s setMode:RWEnglish]; type(s,h,@"da"); CHECK(![[s.choices valueForKey:@"text"] containsObject:@"龘"]);
    [s cancel]; [d removePersistentDomainForName:suite];
    puts("PASS: optional rare characters, stable common prefix, model isolation, live switch, extended Unicode and Smart English.");
    return 0;
}

static int habitTests(NSString *dir) {
    NSString *suite=[@"test.rimewhale.pairs." stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *d=[[NSUserDefaults alloc] initWithSuiteName:suite];
    [d setBool:NO forKey:RWJevEnabled]; [d setBool:NO forKey:@"privateMode"];
    [d setBool:YES forKey:@"continuations"]; [d setInteger:5 forKey:@"candidatesPerPage"];
    CHECK(RWHabitsEnabled(d));
    NSString *path=[dir stringByAppendingPathComponent:@"pairs.sqlite3"];
    RWLearning *learn=[[RWLearning alloc] initWithPath:path];
    RWTestHost *h=[RWTestHost new];
    RWGlossPanel *p=[RWGlossPanel new];
    RWSession *s=[[RWSession alloc] initWithClient:(id)h learning:learn panel:p defaults:d];
    [s setTraditional:NO]; [s setMode:RWAuto];
    for (int i=0;i<2;i++) {
        [s leave]; type(s,h,@"zhoumo"); CHECK(press(s,h,@" ",49,0));
        CHECK([h.document hasSuffix:@"周末"] && ![p.rows.firstObject isEqual:@"跑步"]);
        type(s,h,@"paobu"); CHECK(press(s,h,@" ",49,0) && [h.document hasSuffix:@"周末跑步"]);
        h.selectedRange=NSMakeRange(0,h.document.length);
        CHECK(!press(s,h,@"",51,0)); [s leave]; CHECK(!h.document.length);
        CHECK(([learn habitScores:@"周末" script:0][@"跑步"]!=nil)==(i==1));
    }
    [s leave];
    learn=[[RWLearning alloc] initWithPath:path];
    s=[[RWSession alloc] initWithClient:(id)h learning:learn panel:p defaults:d];
    type(s,h,@"zhoumo"); CHECK(press(s,h,@" ",49,0) && [p.rows.firstObject isEqual:@"跑步"]);
    type(s,h,@"paobu"); CHECK(s.choices.firstObject.habitual && [s.choices.firstObject.text isEqual:@"跑步"]);
    [s cancel]; type(s,h,@"jintian"); CHECK(press(s,h,@" ",49,0) && [p.rows.firstObject isEqual:@"天气"]);
    CHECK(press(s,h,@"",48,0) && press(s,h,@"",48,0) && press(s,h,@"",53,0));
    CHECK([h.document hasSuffix:@"今天天气很好"] && ![learn habitScores:@"今天" script:0].count);
    CHECK(![learn habitScores:@"周末" script:1].count);
    [d setBool:NO forKey:@"predictHabits"];
    [s leave]; type(s,h,@"zhoumo"); CHECK(press(s,h,@" ",49,0) && ![p.rows.firstObject isEqual:@"跑步"]);
    type(s,h,@"paobu"); CHECK(!s.choices.firstObject.habitual); [s cancel];
    [d setBool:YES forKey:@"predictHabits"];
    for (int i=0;i<2;i++) {
        [s leave]; type(s,h,@"jintian"); CHECK(press(s,h,@" ",49,0));
        type(s,h,@"xuexi"); CHECK(press(s,h,@" ",49,0) && [h.document hasSuffix:@"今天学习"]);
    }
    CHECK([learn habitScores:@"今天" script:0][@"学习"]);
    CHECK(!press(s,h,@"",51,0) && !press(s,h,@"",51,0)); [s leave];
    CHECK(![learn habitScores:@"今天" script:0][@"学习"]);
    [s setMode:RWEnglish];
    for (int i=0;i<2;i++) {
        [s leave]; type(s,h,@"hello"); CHECK(press(s,h,@" ",49,0));
        type(s,h,@"apple"); CHECK(press(s,h,@" ",49,0) && [h.document hasSuffix:@"hello apple "]);
    }
    [s leave]; type(s,h,@"hello"); CHECK(press(s,h,@" ",49,0) && [p.rows.firstObject isEqual:@"apple"]);
    CHECK(press(s,h,@"",48,0) && [h.document hasSuffix:@"hello apple "]);
    [s leave]; type(s,h,@"hello"); CHECK(press(s,h,@" ",49,0));
    type(s,h,@"app");
    CHECK([s.choices.firstObject.text isEqual:@"app"] && [s.choices[1].text isEqual:@"apple"]);
    CHECK(s.choices[1].habitual && press(s,h,@" ",49,0) && [h.document hasSuffix:@"hello app "]);
    [s setMode:RWAuto];
    for (int i=0;i<2;i++) CHECK([learn recordPair:@"油箱" after:@"汽车" script:0 undo:NO]);
    type(s,h,@"qiche"); CHECK(press(s,h,@" ",49,0)); type(s,h,@"youxiang");
    CHECK([s.choices.firstObject.text isEqual:@"油箱"] && s.choices.firstObject.habitual);
    [s cancel]; type(s,h,@"youxiang"); CHECK([s.choices.firstObject.text isEqual:@"邮箱"]); [s cancel];
    for (int i=0;i<6;i++) {
        [s leave]; [s setPrivate:i<2]; h.suppressRead=i==2 || i==3;
        type(s,h,@"mingtian"); CHECK(press(s,h,@" ",49,0));
        type(s,h,@"paobu"); if (i>=4) [s commitComposition]; else CHECK(press(s,h,@" ",49,0));
    }
    CHECK(![learn habitScores:@"明天" script:0].count);
    [s leave]; [d removePersistentDomainForName:suite];
    puts("PASS: repeated typed pairs, restart, Chinese homophones, English, verified deletion, privacy, toggle, host commits and script isolation.");
    return 0;
}

static int sessionTests(NSString *dir) {
    NSString *db=[dir stringByAppendingPathComponent:@"test.sqlite3"];
    RWLearning *learning=[[RWLearning alloc] initWithPath:db];
    CHECK(learning);
    RWTestHost *host=[RWTestHost new];
    NSString *suite=[@"test.rimewhale." stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *defaults=[[NSUserDefaults alloc] initWithSuiteName:suite];
    [defaults setBool:NO forKey:RWJevEnabled];
    RWSession *s=[[RWSession alloc] initWithClient:(id)host learning:learning panel:nil defaults:defaults];
    [s setMode:RWAuto];
    flags(s,56,NSEventModifierFlagShift); flags(s,56,0); CHECK(s.mode==RWEnglish);
    [defaults setObject:@{@"brb":@"be right back"} forKey:@"englishExpansions"];
    for (NSArray *sample in @[@[@"conectivity",@"connectivity"],@[@"kerrage",@"courage"],@[@"cerrage",@"courage"],
                               @[@"aosome",@"awesome"],@[@"ausome",@"awesome"],@[@"suanfa",@"algorithm"],@[@"brb",@"be right back"]]) {
        type(s,host,sample[0]);
        CHECK([s.choices.firstObject.text isEqual:sample[0]]);
        NSUInteger rank=[[s.choices valueForKey:@"text"] indexOfObject:sample[1]];
        fprintf(stderr,"English %s → %s: rank %ld\n",[sample[0] UTF8String],[sample[1] UTF8String],rank==NSNotFound ? -1L : (long)rank+1);
        CHECK(choose(s,host,sample[1]));
        CHECK([host.document hasSuffix:[sample[1] stringByAppendingString:@" "]] && host.markedRange.location==NSNotFound);
    }
    CHECK([RWEnglishDefinition(@"algorithm") containsString:@"算法"]);
    type(s,host,@"hell"); CHECK([s.choices.firstObject.text isEqual:@"hell"]);
    CHECK(choose(s,host,@"hello") && [host.document hasSuffix:@"hello "]);
    type(s,host,@"Hello"); press(s,host,@" ",49,0); CHECK([host.document hasSuffix:@"hello Hello "]);
    type(s,host,@"brb"); CHECK(press(s,host,@"\r",36,0) && [host.document hasSuffix:@"brb"]);
    type(s,host,@"brb"); CHECK(press(s,host,@"",48,0) && [host.document hasSuffix:@"brbbrb "]);
    type(s,host,@"brb"); CHECK(press(s,host,@"",125,0));
    CHECK(press(s,host,@"\003",76,NSEventModifierFlagNumericPad) && [host.document hasSuffix:@"be right back"]);
    CHECK(!press(s,host,@"\r",36,0) && [host.document hasSuffix:@"be right back\r"]);
    type(s,host,@"brb"); CHECK(press(s,host,@"2",19,0) && [host.document hasSuffix:@"be right back "]);
    type(s,host,@"Conectivity"); CHECK(press(s,host,@" ",49,0) && [host.document hasSuffix:@"Conectivity "]);
    type(s,host,@"iPhonE"); CHECK(press(s,host,@"1",18,0) && [host.document hasSuffix:@"iPhonE "]);
    type(s,host,@"teh"); CHECK(press(s,host,@"",51,0) && [s.choices.firstObject.text isEqual:@"te"]);
    type(s,host,@"H"); CHECK([s.choices.firstObject.text isEqual:@"teH"]); [s cancel];
    for (NSNumber *pageSize in @[@3,@5,@9]) {
        [defaults setInteger:pageSize.integerValue forKey:@"candidatesPerPage"];
        type(s,host,@"pro");
        NSUInteger count=pageSize.unsignedIntegerValue;
        CHECK(s.choices.count>count);
        NSString *nextWord=s.choices[count].text;
        NSString *marked=host.document.copy;
        CHECK(press(s,host,@",",43,0));
        CHECK(press(s,host,@".",47,0) && press(s,host,@"，",43,0));
        CHECK(press(s,host,@"。",47,0) && press(s,host,@",",43,0));
        CHECK(press(s,host,@".",47,0) && [host.document isEqual:marked]);
        CHECK(press(s,host,@"1",18,0) && [host.document hasSuffix:[nextWord stringByAppendingString:@" "]]);
        CHECK(press(s,host,@".",47,0) && [host.document hasSuffix:[nextWord stringByAppendingString:@"."]]);
    }
    [defaults setInteger:5 forKey:@"candidatesPerPage"];
    for (NSString *sep in @[@".",@",",@"。",@"，"]) {
        type(s,host,@"pro");
        BOOL dot=[sep isEqual:@"."] || [sep isEqual:@"。"];
        CHECK(press(s,host,sep,dot ? 47 : 43,0) && [host.document hasSuffix:@"pro"]);
        type(s,host,@"File");
        CHECK([s.choices.firstObject.text isEqual:dot ? @"pro.File" : @"pro,File"] && press(s,host,@"\r",36,0));
        CHECK([host.document hasSuffix:dot ? @"pro.File" : @"pro,File"] && s.mode==RWEnglish);
    }
    type(s,host,@"hello"); CHECK(press(s,host,@" ",49,0));
    CHECK(!press(s,host,@" ",49,0) && !press(s,host,@",",43,0) && [host.document hasSuffix:@"hello  ,"]);
    type(s,host,@"RimeWhaleTestWord"); press(s,host,@".",47,0);
    CHECK([host.document hasSuffix:@"RimeWhaleTestWord."]);
    type(s,host,@"brb"); press(s,host,@"",53,0); CHECK([host.document hasSuffix:@"RimeWhaleTestWord."]);
    type(s,host,@"RimeWhaleTestWord。"); CHECK([host.document hasSuffix:@"RimeWhaleTestWord."]);
    [host.document setString:@""]; host.selectedRange=NSMakeRange(0,0);
    flags(s,60,NSEventModifierFlagShift); flags(s,60,0); CHECK(s.mode==RWAuto);
    flags(s,56,NSEventModifierFlagShift); press(s,host,@"A",0,NSEventModifierFlagShift); flags(s,56,0);
    CHECK(s.mode==RWAuto); [s cancel];
    type(s,host,@"shi"); NSUInteger size=RWCandidatesPerPage(defaults);
    CHECK(s.choices.count>size); NSString *secondPage=s.choices[size].text;
    CHECK(press(s,host,@".",47,0) && press(s,host,@",",43,0) && press(s,host,@"。",47,0));
    CHECK(press(s,host,@"1",18,0) && [host.document isEqual:secondPage]);
    CHECK(press(s,host,@",",43,0) && [host.document hasSuffix:@"，"]);
    [host.document setString:@""]; host.selectedRange=NSMakeRange(0,0); [s leave]; [s setMode:RWAuto];
    [defaults setBool:YES forKey:@"autoEnglish"];
    type(s,host,@"api.example.com");
    CHECK([host.document isEqual:@"api.example.com"] && [s.choices.firstObject.text isEqual:@"api.example.com"] && host.markedRange.length==15);
    CHECK(press(s,host,@" ",49,0) && [host.document isEqual:@"api.example.com"] && s.mode==RWAuto);
    for (NSNumber *mode in @[@(RWEnglish),@(RWAuto)]) {
        [s setMode:mode.integerValue];
        for (NSString *address in @[@"shi@example.com",@"li.ming+qa@dev.example.org",@"foo_bar@api2.example.com",
                                    @"shi-team.example.com",@"shi,nihao,world"]) {
            type(s,host,address);
            CHECK(press(s,host,@"\r",36,0) && [host.document hasSuffix:address]);
            CHECK(s.mode==mode.integerValue);
        }
    }
    type(s,host,@"shi"); CHECK(press(s,host,@"@",19,NSEventModifierFlagShift));
    type(s,host,@"a"); CHECK(press(s,host,@"",51,0) && press(s,host,@"",51,0));
    CHECK(!s.choices.firstObject.english && [host.document hasSuffix:@"shi"]); [s cancel];
    type(s,host,@"shi@pro"); CHECK(s.choices.count>size);
    NSString *domainChoice=s.choices[size].text;
    CHECK(press(s,host,@".",47,0) && press(s,host,@"1",18,0));
    CHECK([host.document hasSuffix:[@"shi@" stringByAppendingString:domainChoice]]);
    type(s,host,@"shi"); CHECK(!s.choices.firstObject.english); [s cancel];
    type(s,host,@"shi，nihao"); CHECK([s.choices.firstObject.text isEqual:@"shi,nihao"]);
    CHECK(press(s,host,@" ",49,0) && [host.document hasSuffix:@"shi,nihao"]);
    type(s,host,@"a。b"); CHECK(press(s,host,@"\r",36,0) && [host.document hasSuffix:@"a.b"]);
    type(s,host,@"shi.a"); CHECK(press(s,host,@"",51,0) && press(s,host,@"",51,0));
    CHECK(!s.choices.firstObject.english && [host.document hasSuffix:@"shi"]); [s cancel];
    type(s,host,@"api.appl"); CHECK(choose(s,host,@"application") && [host.document hasSuffix:@"api.application"]);
    type(s,host,@"shi."); CHECK(press(s,host,@"",53,0));
    type(s,host,@"nihao"); CHECK([s.choices.firstObject.text isEqual:@"你好"]); [s cancel];
    type(s,host,@"gan."); CHECK(press(s,host,@"",51,0)); type(s,host,@"nj");
    CHECK([s.choices.firstObject.text isEqual:@"感觉"]); [s cancel];
    type(s,host,@"gan"); CHECK(press(s,host,@"",121,0)); type(s,host,@"j");
    CHECK([s.choices.firstObject.text isEqual:@"感觉"]); [s cancel];
    [defaults setBool:NO forKey:@"autoEnglish"];
    type(s,host,@"gan.j"); CHECK([s.choices.firstObject.text isEqual:@"感觉"]); [s cancel];
    type(s,host,@"nihao@"); CHECK([host.document hasSuffix:@"你好@"]);
    [defaults setBool:YES forKey:@"autoEnglish"];
    puts("PASS: comma and period paging, literal English segments, chained domains, cancellation and disabled recognition.");
    [host.document setString:@""]; host.selectedRange=NSMakeRange(0,0); [s leave];
    type(s,host,@"zidng"); press(s,host,@"",123,0); press(s,host,@"",123,0);
    CHECK(host.selectedRange.location==3); type(s,host,@"o");
    CHECK([host.document isEqual:@"zidong"] && host.selectedRange.location==4);
    CHECK([s.choices.firstObject.text isEqual:@"自动"]);
    press(s,host,@"",115,0); press(s,host,@"",117,0); type(s,host,@"z");
    CHECK([host.document isEqual:@"zidong"]);
    press(s,host,@"",119,0); press(s,host,@"",123,0); press(s,host,@"",51,0);
    CHECK([host.document isEqual:@"zidog"]); type(s,host,@"n");
    CHECK(press(s,host,@" ",49,0) && [host.document isEqual:@"自动"]);
    for (NSArray *sample in @[@[@"woyongpythonxiedaima",@"我用python写代码"],@[@"dakaigithub",@"打开github"],@[@"pythonhenhao",@"python很好"]]) {
        [s leave]; type(s,host,sample[0]);
        CHECK([s.choices.firstObject.text isEqual:sample[1]]);
        CHECK(press(s,host,@" ",49,0) && [host.document hasSuffix:sample[1]]);
    }
    [s leave]; type(s,host,@"went");
    CHECK([s.choices.firstObject.text isEqual:@"问题"] && [[s.choices valueForKey:@"text"] indexOfObject:@"went"]==4);
    CHECK(press(s,host,@" ",49,0) && [host.document hasSuffix:@"问题"]);
    type(s,host,@"went"); CHECK(press(s,host,@"\r",36,0) && [host.document hasSuffix:@"问题went"]);
    type(s,host,@"went"); CHECK([s.choices.firstObject.text isEqual:@"问题"]); [s cancel];
    type(s,host,@"hello"); CHECK(press(s,host,@" ",49,0) && press(s,host,@" ",49,0));
    type(s,host,@"went"); CHECK([s.choices.firstObject.text isEqual:@"went"]); [s cancel];
    [s setMode:RWEnglish]; type(s,host,@"went"); CHECK([s.choices.firstObject.text isEqual:@"went"]); [s cancel];
    [s setMode:RWAuto];
    [s leave]; type(s,host,@"you"); CHECK(!s.choices.firstObject.english && [[s.choices valueForKey:@"text"] indexOfObject:@"you"]>=4);
    [s cancel]; [host.document setString:@""]; host.selectedRange=NSMakeRange(0,0);
    type(s,host,@"hello"); press(s,host,@" ",49,0); type(s,host,@"you");
    CHECK(!s.choices.firstObject.english && [[s.choices valueForKey:@"text"] indexOfObject:@"you"]>=4);
    [s cancel]; type(s,host,@"hello"); press(s,host,@" ",49,0); press(s,host,@" ",49,0); type(s,host,@"you");
    CHECK([s.choices.firstObject.text isEqual:@"you"]);
    [s cancel]; [defaults setBool:NO forKey:@"autoEnglish"]; type(s,host,@"hello");
    CHECK(!s.choices.firstObject.english);
    [defaults setBool:YES forKey:@"autoEnglish"]; [s cancel]; [host.document setString:@""]; host.selectedRange=NSMakeRange(0,0);
    NSArray *samples=@[@"ganj",@"ganjin",@"ganjue",@"jintiantianqi",@"woyong",@"hello"];
    NSMutableArray<NSNumber *> *latencies=[NSMutableArray array];
    for (int round=0;round<8;round++) {
        for (NSString *sample in samples) {
            for (NSUInteger i=0;i<sample.length;i++) {
                NSString *letter=[sample substringWithRange:NSMakeRange(i,1)];
                double start=NSProcessInfo.processInfo.systemUptime;
                press(s,host,letter,0,0);
                if (round) [latencies addObject:@(1000*(NSProcessInfo.processInfo.systemUptime-start))];
            }
            [s cancel];
        }
    }
    [latencies sortUsingSelector:@selector(compare:)];
    printf("Warm local session, %lu key events, p50 %.2f ms, p95 %.2f ms (text host, excluding window paint).\n",
           (unsigned long)latencies.count,[latencies[latencies.count/2] doubleValue],[latencies[latencies.count*95/100] doubleValue]);
    type(s,host,@"ganjin"); CHECK([s.choices.firstObject.text isEqual:@"赶紧"]); [s cancel];
    type(s,host,@"ganj"); CHECK([s.choices.firstObject.text isEqual:@"感觉"]);
    CHECK(choose(s,host,@"感觉")); CHECK([host.document isEqual:@"感觉"]);
    press(s,host,@"",51,0); press(s,host,@"",51,0); CHECK(!host.document.length);
    type(s,host,@"ganj"); CHECK(choose(s,host,@"赶紧")); CHECK([host.document isEqual:@"赶紧"]);
    RWLearning *reopened=[[RWLearning alloc] initWithPath:db];
    RWEngine *e=[RWEngine new]; for (char *p="ganj";*p;p++) [e key:*p];
    CHECK([[[reopened rank:e.choices code:@"ganj" script:NO cue:nil] firstObject].text isEqual:@"赶紧"]);
    sqlite3 *conn; sqlite3_stmt *query=NULL; sqlite3_open(db.fileSystemRepresentation,&conn);
    sqlite3_prepare_v2(conn,"SELECT score FROM choice_evidence WHERE word='感觉' AND code='ganj'",-1,&query,NULL);
    CHECK(sqlite3_step(query)==SQLITE_ROW && sqlite3_column_double(query,0)<0);
    sqlite3_finalize(query);
    [s setTraditional:YES]; type(s,host,@"ganjue"); CHECK([s.choices.firstObject.text isEqual:@"感覺"]);
    press(s,host,@" ",49,0); CHECK([host.document hasSuffix:@"感覺"]);
    [s setTraditional:NO]; type(s,host,@"hello"); CHECK(s.choices.firstObject.english);
    press(s,host,@" ",49,0); CHECK([host.document hasSuffix:@"hello"]);
    type(s,host,@"woyongAPI"); press(s,host,@" ",49,0); CHECK([host.document hasSuffix:@"我用API"]);
    type(s,host,@"nihao"); press(s,host,@"",53,0); CHECK(![host.document hasSuffix:@"nihao"]);
    type(s,host,@"RimeWhale"); press(s,host,@"\r",36,0); CHECK([host.document hasSuffix:@"RimeWhale"]);
    [defaults setInteger:0 forKey:@"languageShortcutV2"];
    RWMode beforeShift=s.mode;
    flags(s,56,NSEventModifierFlagShift); flags(s,56,0); CHECK(s.mode==beforeShift);
    CHECK(press(s,host,@" ",49,NSEventModifierFlagControl|NSEventModifierFlagOption)); CHECK(s.mode==RWEnglish);
    type(s,host,@"Hi"); CHECK([host.document hasSuffix:@"Hi"]);
    RWSession *next=[[RWSession alloc] initWithClient:(id)host learning:learning panel:nil defaults:defaults];
    CHECK(next.mode==RWEnglish);
    [s setMode:RWAuto];
    [s setPrivate:YES]; type(s,host,@"pingguo"); press(s,host,@" ",49,0);
    sqlite3_prepare_v2(conn,"SELECT count(*) FROM choice_evidence WHERE code='pingguo'",-1,&query,NULL);
    CHECK(sqlite3_step(query)==SQLITE_ROW && sqlite3_column_int(query,0)==0); sqlite3_finalize(query); sqlite3_close(conn);
    RWRepair *repair=[[RWRepair alloc] initWithWord:@"感觉" code:@"ganj" start:7];
    CHECK(![repair expectBackspaceAt:NSMakeRange(11,0) remainingText:@"感觉"]);
    CHECK(![repair expectBackspaceAt:NSMakeRange(9,0) remainingText:@"错词"]);
    CHECK([repair expectBackspaceAt:NSMakeRange(9,0) remainingText:@"感觉"]);
    CHECK(![repair readyAt:NSMakeRange(7,0)]); // partial deletion gives no negative feedback
    CHECK([repair expectBackspaceAt:NSMakeRange(8,0) remainingText:@"感"]);
    CHECK(![repair readyAt:NSMakeRange(8,0)] && [repair readyAt:NSMakeRange(7,0)]);
    [s setPrivate:NO];
    for (int i=0;i<2;i++) {
        type(s,host,@"ganjin"); CHECK(choose(s,host,@"赶紧"));
        press(s,host,@"",51,0); press(s,host,@"",51,0);
        type(s,host,@"ganjue"); CHECK(choose(s,host,@"感觉"));
    }
    type(s,host,@"ganjin"); CHECK([s.choices.firstObject.text isEqual:@"感觉"]);
    [s cancel]; type(s,host,@"zidong"); CHECK([s.choices.firstObject.text isEqual:@"自动"]);
    [s cancel]; [s setTraditional:YES]; type(s,host,@"zidong"); CHECK([s.choices.firstObject.text isEqual:@"自動"]);
    [s cancel]; [s setTraditional:NO]; type(s,host,@"zongguo");
    CHECK([[s.choices valueForKey:@"text"] containsObject:@"中国"]);
    [s cancel]; type(s,host,@"shi"); CHECK(s.choices.count>45);
    [defaults setInteger:9 forKey:@"candidatesPerPage"]; CHECK(RWCandidatesPerPage(defaults)==9);
    NSString *ninth=s.choices[8].text; CHECK(press(s,host,@"9",25,0)); CHECK([host.document hasSuffix:ninth]);
    CHECK(press(s,host,@".",47,NSEventModifierFlagControl|NSEventModifierFlagOption));
    press(s,host,@".",47,0); CHECK([host.document hasSuffix:@"."]);
    CHECK(press(s,host,@".",47,NSEventModifierFlagControl|NSEventModifierFlagOption));
    press(s,host,@".",47,0); CHECK([host.document hasSuffix:@"。"]);
    type(s,host,@"3."); CHECK([host.document hasSuffix:@"3。"]); // explicit Chinese
    [defaults setInteger:0 forKey:@"punctuationMode"];
    type(s,host,@"3.14,12:30!"); CHECK([host.document hasSuffix:@"3.14,12:30!"]);
    [s setMode:RWAuto];
    [host.document setString:@"第９段"]; host.selectedRange=NSMakeRange(2,0);
    press(s,host,@",",43,0); CHECK([host.document isEqual:@"第９,段"]);
    host.selectedRange=NSMakeRange(4,0);
    press(s,host,@",",43,0); CHECK([host.document isEqual:@"第９,段，"]);
    host.selectedRange=NSMakeRange(2,2);
    press(s,host,@".",47,0); CHECK([host.document isEqual:@"第９.，"]);
    host.suppressRead=YES; type(s,host,@"5.6,"); CHECK([host.document containsString:@"5.6,"]);
    host.suppressRead=NO;
    puts("PASS: punctuation after digits, decimal, time, pasted fullwidth digits, selection and explicit Chinese override.");
    [s cancel]; [s leave]; [defaults removePersistentDomainForName:suite];
    return 0;
}
static int adaptiveTests(NSString *dir) {
    NSString *path=[dir stringByAppendingPathComponent:@"adaptive.sqlite3"];
    RWLearning *learning=[[RWLearning alloc] initWithPath:path];
    sqlite3 *db=NULL;
    CHECK(sqlite3_open(path.fileSystemRepresentation,&db)==SQLITE_OK);
    // Reproduce the three legacy zidong weights seen in the 0.4.1 profile.
    CHECK(sqlite3_exec(db,"INSERT INTO preference VALUES "
                       "(0,'zidong','自东',5.991,0,strftime('%s','now')),"
                       "(0,'zidong','配置',3,1,strftime('%s','now')),"
                       "(0,'zidong','自动',0.008,0,strftime('%s','now'))",NULL,NULL,NULL)==SQLITE_OK);
    NSString *suite=[@"test.rimewhale.adaptive." stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *d=[[NSUserDefaults alloc] initWithSuiteName:suite];
    [d setBool:NO forKey:RWJevEnabled];
    RWTestHost *h=[RWTestHost new];
    RWSession *s=[[RWSession alloc] initWithClient:(id)h learning:learning panel:nil defaults:d];
    for (NSUInteger i=0;i<8;i++) {
        [s leave]; type(s,h,@"zidong"); CHECK([s.choices.firstObject.text isEqual:@"自动"]);
        if (i%2) [s finish]; else CHECK(press(s,h,@" ",49,0));
    }
    sqlite3_stmt *query=NULL;
    CHECK(sqlite3_prepare_v2(db,"SELECT count(*) FROM choice_evidence",-1,&query,NULL)==SQLITE_OK);
    CHECK(sqlite3_step(query)==SQLITE_ROW && sqlite3_column_int(query,0)==0);
    sqlite3_finalize(query); sqlite3_close(db);

    for (NSUInteger i=0;i<2;i++) {
        [s leave]; type(s,h,@"qiche"); CHECK(press(s,h,@" ",49,0));
        type(s,h,@"youxiang"); CHECK([s.choices.firstObject.text isEqual:@"邮箱"]);
        CHECK(choose(s,h,@"油箱"));
    }
    // Reopen, alternate contexts, and check a deliberate habit survives only in its context.
    [s leave];
    learning=[[RWLearning alloc] initWithPath:path];
    s=[[RWSession alloc] initWithClient:(id)h learning:learning panel:nil defaults:d];
    type(s,h,@"qiche"); CHECK(press(s,h,@" ",49,0)); type(s,h,@"youxiang");
    CHECK([s.choices.firstObject.text isEqual:@"油箱"] && s.choices.firstObject.habitual);
    NSUInteger mail=[[s.choices valueForKey:@"text"] indexOfObject:@"邮箱"];
    CHECK(mail!=NSNotFound && ![s canPromoteCandidateAtIndex:mail]);
    CHECK(press(s,h,@" ",49,0) && [h.document hasSuffix:@"汽车油箱"]);
    [s leave]; type(s,h,@"dianzi"); CHECK(choose(s,h,@"电子")); type(s,h,@"youxiang");
    CHECK([s.choices.firstObject.text isEqual:@"邮箱"] && !s.choices.firstObject.habitual);
    [s cancel]; type(s,h,@"youxiang"); CHECK([s.choices.firstObject.text isEqual:@"邮箱"]);
    [s cancel]; type(s,h,@"qiche"); CHECK(press(s,h,@" ",49,0));
    [h.document replaceCharactersInRange:NSMakeRange(h.document.length-2,2) withString:@"邮件"];
    type(s,h,@"youxiang"); CHECK([s.choices.firstObject.text isEqual:@"邮箱"]);
    [s cancel]; [s setPrivate:YES]; type(s,h,@"qiche"); CHECK(press(s,h,@" ",49,0));
    type(s,h,@"youxiang"); CHECK([s.choices.firstObject.text isEqual:@"邮箱"]);
    [s setPrivate:NO];
    type(s,h,@"lihua");
    NSArray *words=[s.choices valueForKey:@"text"];
    CHECK([s canPromoteCandidateAtIndex:[words indexOfObject:@"李华"]]);
    CHECK([words containsObject:@"里"] && ![s canPromoteCandidateAtIndex:[words indexOfObject:@"里"]]);
    [s cancel]; type(s,h,@"zongguo"); words=[s.choices valueForKey:@"text"];
    CHECK([words containsObject:@"中国"] && ![s canPromoteCandidateAtIndex:[words indexOfObject:@"中国"]]);
    NSArray *pairs=@[@[@"anquan",@"安全",@"shijian",@"事件"],
                     @[@"shuxue",@"数学",@"gongshi",@"公式"],
                     @[@"yantu",@"岩土",@"dizhi",@"地质"]];
    for (NSArray *pair in pairs) {
        for (NSUInteger trial=0;trial<3;trial++) {
            [s leave]; type(s,h,pair[0]); CHECK(choose(s,h,pair[1])); type(s,h,pair[2]);
            if (trial<2) {
                CHECK(![s.choices.firstObject.text isEqual:pair[3]]);
                CHECK(choose(s,h,pair[3]));
            } else {
                CHECK(s.choices.firstObject.habitual && [s.choices.firstObject.text isEqual:pair[3]]);
                CHECK(press(s,h,@" ",49,0) && [h.document hasSuffix:pair[3]]);
            }
        }
        [s leave]; type(s,h,pair[2]); CHECK(![s.choices.firstObject.text isEqual:pair[3]]);
    }
    [s leave]; [d removePersistentDomainForName:suite];
    puts("PASS: legacy weights, passive Space and host commits, contextual picks after reopening, caret edits, private mode, full vs partial and fuzzy candidate promotion.");
    return 0;
}
static int recoveryTests(NSString *dir) {
    NSString *path=[dir stringByAppendingPathComponent:@"recovery.sqlite3"];
    RWLearning *learn=[[RWLearning alloc] initWithPath:path];
    sqlite3 *db=NULL;
    CHECK(sqlite3_open(path.fileSystemRepresentation,&db)==SQLITE_OK);
    CHECK(sqlite3_exec(db,
        "INSERT INTO preference VALUES(0,'zuo','做',-4,0,strftime('%s','now'));"
        "INSERT INTO choice_evidence VALUES(0,'zuo','','做',-3.4,0,strftime('%s','now'));"
        "INSERT INTO choice_evidence VALUES(0,'zuo','','左',0.8,0,strftime('%s','now'));",
        NULL,NULL,NULL)==SQLITE_OK);
    NSString *suite=[@"test.rimewhale.recovery." stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *d=[[NSUserDefaults alloc] initWithSuiteName:suite];
    [d setInteger:3 forKey:@"candidatesPerPage"];
    RWTestHost *host=[RWTestHost new];
    RWSession *s=[[RWSession alloc] initWithClient:(id)host learning:learn panel:nil defaults:d];
    type(s,host,@"zuo");
    CHECK([s.choices.firstObject.text isEqual:@"左"] && [[s.choices valueForKey:@"text"] indexOfObject:@"做"]<3);
    [s cancel];
    CHECK([learn recordDeletion:@"做" code:@"zuo" script:0 cue:nil]==0);
    CHECK(sqlite3_exec(db,"UPDATE preference SET updated=updated-15*86400;"
        "UPDATE choice_evidence SET updated=updated-15*86400 WHERE word='做';",NULL,NULL,NULL)==SQLITE_OK);
    type(s,host,@"zuo");
    CHECK([s.choices.firstObject.text isEqual:@"做"] && !s.choices.firstObject.disfavored);
    CHECK(press(s,host,@"1",18,0) && [host.document isEqual:@"做"]);
    sqlite3_stmt *q=NULL;
    CHECK(sqlite3_prepare_v2(db,"SELECT score FROM choice_evidence WHERE word='做'",-1,&q,NULL)==SQLITE_OK);
    CHECK(sqlite3_step(q)==SQLITE_ROW && fabs(sqlite3_column_double(q,0)-0.8)<0.001);
    sqlite3_finalize(q);
    [s leave]; type(s,host,@"zuo");
    CHECK(!s.choices.firstObject.disfavored && [s.choices.firstObject.text isEqual:@"做"]); [s cancel];
    for (NSArray *sample in @[@[@"ji",@"𬯀"],@[@"yi",@"𬺈"]]) {
        type(s,host,sample[0]);
        NSUInteger i=[[s.choices valueForKey:@"text"] indexOfObject:sample[1]];
        CHECK(i!=NSNotFound);
        for (NSUInteger page=0;page<i/3;page++) CHECK(press(s,host,@".",47,0));
        CHECK(press(s,host,[@(i%3+1) stringValue],18+i%3,0) && [host.document hasSuffix:sample[1]]);
        [s leave];
    }
    sqlite3_close(db); [d removePersistentDomainForName:suite];
    puts("PASS: legacy and recent penalties, three-row recovery, expired negative scores, and deep paging for ji and yi.");
    return 0;
}
static int deletionTests(NSString *dir) {
    NSString *db=[dir stringByAppendingPathComponent:@"deletions.sqlite3"];
    NSString *suite=[@"test.rimewhale.delete." stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *d=[[NSUserDefaults alloc] initWithSuiteName:suite];
    [d setBool:NO forKey:RWJevEnabled];
    RWLearning *learning=[[RWLearning alloc] initWithPath:db];
    RWTestHost *h=[RWTestHost new];
    RWSession *s=[[RWSession alloc] initWithClient:(id)h learning:learning panel:nil defaults:d];
    [s setMode:RWAuto]; [s setTraditional:NO];
    sqlite3 *reader=NULL; CHECK(sqlite3_open_v2(db.fileSystemRepresentation,&reader,SQLITE_OPEN_READONLY,NULL)==SQLITE_OK);
    double (^score)(NSString *,NSString *,BOOL)=^double(NSString *code,NSString *word,BOOL contextual){
        sqlite3_stmt *q=NULL; double value=0;
        sqlite3_prepare_v2(reader,"SELECT score FROM choice_evidence WHERE script=0 AND code=? AND word=? AND (cue!='')=?",-1,&q,NULL);
        sqlite3_bind_text(q,1,code.UTF8String,-1,SQLITE_TRANSIENT); sqlite3_bind_text(q,2,word.UTF8String,-1,SQLITE_TRANSIENT);
        sqlite3_bind_int(q,3,contextual);
        if (sqlite3_step(q)==SQLITE_ROW) value=sqlite3_column_double(q,0);
        sqlite3_finalize(q); return value;
    };
    void (^settle)(void)=^{ [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.04]]; };
    type(s,h,@"zidong"); CHECK(press(s,h,@" ",49,0));
    press(s,h,@"",51,0); settle(); CHECK(score(@"zidong",@"自动",NO)==0);
    press(s,h,@"",51,0); settle(); CHECK(fabs(score(@"zidong",@"自动",NO)+0.25)<0.001);
    type(s,h,@"zidong"); CHECK([s.choices.firstObject.text isEqual:@"自动"]);
    CHECK(choose(s,h,@"自动")); CHECK(fabs(score(@"zidong",@"自动",NO)-0.8)<0.001);
    // A passed-through key which the host ignores is not a deletion.
    h.selectedRange=NSMakeRange(0,2);
    NSEvent *back=[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0 context:nil characters:@"" charactersIgnoringModifiers:@"" isARepeat:NO keyCode:51];
    CHECK(![s handle:back]); settle(); CHECK(fabs(score(@"zidong",@"自动",NO)-0.8)<0.001);
    [s leave]; [h.document setString:@"前"]; h.selectedRange=NSMakeRange(1,0);
    type(s,h,@"qiche"); CHECK(press(s,h,@" ",49,0)); type(s,h,@"youxiang"); CHECK(choose(s,h,@"油箱"));
    CHECK([h.document isEqual:@"前汽车油箱"]); h.selectedRange=NSMakeRange(3,2); press(s,h,@"",51,0); settle();
    CHECK(fabs(score(@"youxiang",@"油箱",YES)-0.55)<0.001 && score(@"youxiang",@"油箱",NO)==0);
    type(s,h,@"youxiang"); CHECK(choose(s,h,@"邮箱"));
    CHECK(fabs(score(@"youxiang",@"油箱",YES)+3.2)<0.001 && fabs(score(@"youxiang",@"邮箱",YES)-4)<0.001);
    h.selectedRange=NSMakeRange(1,h.document.length-1); press(s,h,@"",117,0); settle();
    CHECK([h.document isEqual:@"前"] && fabs(score(@"qiche",@"汽车",NO)+0.25)<0.001 && fabs(score(@"youxiang",@"邮箱",YES)-3.75)<0.001);
    [s leave]; [h.document setString:@""]; h.selectedRange=NSMakeRange(0,0); type(s,h,@"nihao"); CHECK(press(s,h,@" ",49,0));
    h.selectedRange=NSMakeRange(0,0); press(s,h,@"",117,0); press(s,h,@"",117,0); settle();
    CHECK(fabs(score(@"nihao",@"你好",NO)+0.25)<0.001);
    [s setPrivate:YES]; type(s,h,@"pingguo"); press(s,h,@" ",49,0); h.selectedRange=NSMakeRange(0,h.document.length); press(s,h,@"",51,0); settle();
    CHECK(score(@"pingguo",@"苹果",NO)==0);
    [s setPrivate:NO]; [s leave]; sqlite3_close(reader); [d removePersistentDomainForName:suite];
    puts("PASS: standalone persisted deletion, selected range, forward/backward delete, multiple committed words, contextual debit, retype refund, single correction debit, ignored host edits and privacy.");
    return 0;
}
@interface RWStubGenerator : RWReranker
@property(copy) void (^answer)(NSString *,NSString *);
@property(copy) NSString *input;
@end
@implementation RWStubGenerator
- (void)generate:(RWGenerationKind)kind source:(NSString *)source reading:(NSString *)reading draft:(NSString *)draft context:(NSString *)context traditional:(BOOL)traditional model:(NSString *)model completion:(void (^)(NSString *,NSString *))completion {
    self.input=source; self.answer=completion;
}
@end

// Force a dictionary prefix while keeping the normal Rime key and marked-text paths.
@interface RWPrefixTestEngine : RWEngine
@end
@implementation RWPrefixTestEngine
- (NSArray<RWCandidate *> *)choices { return @[[RWCandidate word:@"鲸" index:-2]]; }
- (NSString *)preedit { return @"jing chi wei guang"; }
@end

static int generationTests(NSString *dir) {
    CHECK([RWValidatedGeneration(@"西安",RWSentence,@"xi'an",NO) isEqual:@"西安"]);
    CHECK(!RWValidatedGeneration(@"先",RWSentence,@"xi'an",NO));
    CHECK(!RWValidatedGeneration(@"我明天去上海",RWSentence,@"womingtianqubeijing",NO));
    CHECK([RWValidatedGeneration(@"绿色。",RWSentence,@"lvse",YES) isEqual:@"綠色"]);
    CHECK(!RWValidatedGeneration(@"你好\n解释",RWTranslation,@"hello",NO));
    CHECK(!RWValidatedGeneration(@"Hello world",RWTranslation,@"hello",NO));
    CHECK([RWValidatedGeneration(@"谢谢",RWTranslation,@"thanks",YES) isEqual:@"謝謝"]);
    NSString *suite=[@"test.rimewhale.generation." stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *d=[[NSUserDefaults alloc] initWithSuiteName:suite];
    [d setBool:NO forKey:RWJevEnabled]; [d setBool:NO forKey:@"privateMode"];
    RWTestHost *h=[RWTestHost new]; NSString *db=[dir stringByAppendingPathComponent:@"generation.sqlite3"];
    RWLearning *learning=[[RWLearning alloc] initWithPath:db];
    RWSession *s=[[RWSession alloc] initWithClient:(id)h learning:learning panel:nil defaults:d];
    RWStubGenerator *stub=[RWStubGenerator new]; [s setValue:stub forKey:@"model"];
    NSUInteger mods=NSEventModifierFlagControl|NSEventModifierFlagOption;
    [s setTraditional:NO]; [s setMode:RWAuto]; type(s,h,@"nihao");
    NSString *base=s.choices.firstObject.text;
    CHECK(press(s,h,@"t",17,mods) && [stub.input isEqual:base]);
    stub.answer(@"Hello",@"mock");
    CHECK([s.choices[1].text isEqual:@"Hello"] && [s.choices.firstObject.text isEqual:base]);
    CHECK(press(s,h,@" ",49,0) && [h.document isEqual:base]);
    type(s,h,@"nihao"); CHECK(press(s,h,@"t",17,mods)); stub.answer(@"Hello",@"mock");
    CHECK(press(s,h,@"\t",48,0) && [h.document hasSuffix:@"Hello"]);
    type(s,h,@"nihao"); CHECK(press(s,h,@"t",17,mods));
    void (^old)(NSString *,NSString *)=stub.answer;
    type(s,h,@"m"); old(@"Too late",@"mock"); CHECK(![[s.choices valueForKey:@"text"] containsObject:@"Too late"]);
    [s cancel]; type(s,h,@"nihao"); CHECK(press(s,h,@"t",17,mods));
    old=stub.answer; h.selectedRange=NSMakeRange(0,0); old(@"Wrong cursor",@"mock");
    CHECK(![[s.choices valueForKey:@"text"] containsObject:@"Wrong cursor"]);
    [s cancel]; [s setPrivate:YES]; type(s,h,@"nihao"); stub.answer=nil;
    CHECK(!press(s,h,@"t",17,mods) && !stub.answer);
    [s setPrivate:NO]; [s leave];
    // A verified phrase outside the original candidates can return under its own
    // pinyin after one retained commitment. An immediate deletion cancels retention.
    NSString *word=@"鲸池微光", *code=@"jingchiweiguang";
    CHECK(RWValidatedGeneration(word,RWSentence,code,NO));
    NSString *discarded=@"晶池微光";
    type(s,h,code); CHECK(press(s,h,@"g",5,mods)); stub.answer(discarded,@"mock"); CHECK(press(s,h,@"2",19,0));
    for (NSUInteger n=0;n<discarded.length;n++) press(s,h,@"",51,0);
    [s leave]; type(s,h,code);
    CHECK(![[s.choices valueForKey:@"text"] containsObject:discarded]); [s cancel];
    {
        [s leave]; type(s,h,code); CHECK(![[s.choices valueForKey:@"text"] containsObject:word]);
        CHECK(press(s,h,@"g",5,mods)); stub.answer(word,@"mock"); CHECK(press(s,h,@"2",19,0));
    }
    [s leave]; type(s,h,code); CHECK([[s.choices valueForKey:@"text"] containsObject:word]);
    [s cancel]; [s setValue:[RWPrefixTestEngine new] forKey:@"engine"];
    [d setObject:@"test-local" forKey:@"ollamaModel"];
    [d setBool:NO forKey:@"fuzzyPinyin"];
    // A fresh spelling avoids the learned complete phrase above.
    for (NSNumber *enabled in @[@YES,@NO]) {
        [d setBool:enabled.boolValue forKey:@"autoSentence"];
        stub.input=nil; type(s,h,@"jinchiweiguang");
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.6]];
        CHECK(enabled.boolValue ? [stub.input isEqual:@"jinchiweiguang"] : stub.input==nil);
        [s cancel];
    }
    [s cancel]; [s leave]; [d removePersistentDomainForName:suite];
    puts("PASS: generated sentence reading and script, marked range, stable Space, Tab translation, stale result cancellation, privacy and learned phrases.");
    return 0;
}

int RWGenerationBenchmark(NSString *data,NSString *model) {
    NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    CHECK([RWEngine startWithData:data user:dir]);
    NSString *suite=[@"test.rimewhale.generation.live." stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *d=[[NSUserDefaults alloc] initWithSuiteName:suite];
    [d setBool:NO forKey:RWJevEnabled]; [d setBool:NO forKey:@"privateMode"];
    [d setBool:[model isEqual:RWAppleModelID] forKey:@"appleModelEnabled"];
    [d setObject:[model isEqual:RWAppleModelID] ? @"" : model forKey:@"ollamaModel"];
    NSArray *examples=@[
        @[@"sentence",@"womingtianqubeijing",@"我明天去北京"],@[@"sentence",@"qingbangwokaiyixiamen",@"请帮我开一下门"],
        @[@"sentence",@"xiawusandiankaihui",@"下午三点开会"],@[@"sentence",@"qingbawenjianfageiwo",@"请把文件发给我"],
        @[@"sentence",@"jintiantianqizhenhao",@"今天天气真好"],@[@"sentence",@"woxianghedianreshui",@"我想喝点热水"],
        @[@"sentence",@"qingqingkongliulanqihuancun",@"请清空浏览器缓存"],@[@"sentence",@"qingjianchaxianchengshifouanquan",@"请检查线程是否安全"],
        @[@"sentence",@"zheduandaimaxuyaochonggou",@"这段代码需要重构"],@[@"sentence",@"shujukulianjiechaoshi",@"数据库连接超时"],
        @[@"sentence",@"qingbadaimatuidaocangku",@"请把代码推到仓库"],@[@"sentence",@"qingbayuangaofadaoyouxiang",@"请把原稿发到邮箱"],
        @[@"translation",@"nihao",@"你好"],@[@"translation",@"xiexie",@"谢谢"],@[@"translation",@"tushuguan",@"图书馆"],
        @[@"translation",@"hello",@"hello"],@[@"translation",@"database",@"database"],@[@"translation",@"software",@"software"]];
    RWTestHost *h=[RWTestHost new];
    RWSession *s=[[RWSession alloc] initWithClient:(id)h learning:nil panel:nil defaults:d];
    for (NSArray *ex in examples) {
        [s leave]; [h.document setString:@""]; h.selectedRange=NSMakeRange(0,0);
        BOOL sentence=[ex[0] isEqual:@"sentence"];
        [s setTraditional:NO]; [s setMode:RWAuto]; type(s,h,ex[1]);
        NSString *first=s.choices.firstObject.text;
        if (!sentence) {
            NSUInteger n=[[s.choices valueForKey:@"text"] indexOfObject:ex[2]];
            CHECK(n!=NSNotFound);
            for (NSUInteger i=0;i<n;i++) press(s,h,@"",125,0);
        }
        double start=NSProcessInfo.processInfo.systemUptime;
        CHECK(press(s,h,sentence ? @"g" : @"t",sentence ? 5 : 17,NSEventModifierFlagControl|NSEventModifierFlagOption));
        while ([s.generationStatus hasPrefix:@"正在"] && NSProcessInfo.processInfo.systemUptime-start<24)
            [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:.015]];
        NSString *answer=[s.generationStatus containsString:@"与首选相同"] ? first :
            [s.generationStatus containsString:@" · "] ? s.suggestedWord : nil;
        CHECK([s.choices.firstObject.text isEqual:first]);
        NSDictionary *out=@{@"task":ex[0],@"pinyin":ex[1],@"reference":ex[2],@"first":first,@"result":answer ?: NSNull.null,
            @"status":s.generationStatus ?: @"",@"model":model,@"ms":@(1000*(NSProcessInfo.processInfo.systemUptime-start))};
        NSData *json=[NSJSONSerialization dataWithJSONObject:out options:0 error:nil];
        fwrite(json.bytes,1,json.length,stdout); putchar('\n'); fflush(stdout);
        if (answer) { CHECK(press(s,h,@"\t",48,0) && [h.document isEqual:answer]); }
    }
    [s cancel]; [d removePersistentDomainForName:suite]; [[NSFileManager defaultManager] removeItemAtPath:dir error:nil];
    return 0;
}

static int englishLearningTests(NSString *dir) {
    NSString *db=[dir stringByAppendingPathComponent:@"english-repairs.sqlite3"];
    NSString *suite=[@"test.rimewhale.english.edits." stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *d=[[NSUserDefaults alloc] initWithSuiteName:suite];
    [d setInteger:5 forKey:@"languageShortcutV2"]; [d setInteger:5 forKey:@"candidatesPerPage"];
    [d setBool:NO forKey:@"privateMode"]; [d setObject:@{} forKey:@"englishExpansions"];
    RWLearning *learning=[[RWLearning alloc] initWithPath:db];
    RWTestHost *h=[RWTestHost new];
    RWSession *s=[[RWSession alloc] initWithClient:(id)h learning:learning panel:nil defaults:d];
    [s setMode:RWAuto];
    flags(s,60,NSEventModifierFlagShift); flags(s,60,0); CHECK(s.mode==RWEnglish);
    for (NSArray *pair in @[@[@"integ",@"integration"],@[@"sched",@"scheduler"],@[@"progr",@"programming"]]) {
        type(s,h,pair[0]); CHECK([s.choices.firstObject.text isEqual:pair[0]]);
        NSString *wrong=s.choices[1].text;
        CHECK(![wrong isEqual:pair[1]]);
        CHECK(choose(s,h,wrong)); // The mistaken selection is positive evidence until corrected.
        CHECK([h.document hasSuffix:[wrong stringByAppendingString:@" "]]);
        NSUInteger erase=wrong.length+1;
        h.selectedRange=NSMakeRange(h.document.length-erase,erase);
        CHECK(!press(s,h,@"",51,0));
        type(s,h,pair[1]); CHECK(choose(s,h,pair[1])); // Re-enter with the full spelling.
        type(s,h,pair[0]); CHECK([s.choices.firstObject.text isEqual:pair[0]] && [s.choices[1].text isEqual:pair[1]]);
        NSUInteger index=[[s.choices valueForKey:@"text"] indexOfObject:wrong];
        CHECK(index!=NSNotFound && index>1 && s.choices[index].disfavored); [s cancel];
    }
    // The long word exceeds the Chinese learning limit. Keep its history across a real separator.
    for (NSUInteger i=0;i<3;i++) { type(s,h,@"confiden"); CHECK(choose(s,h,@"confidentiality")); }
    type(s,h,@"Confiden"); CHECK([s.choices.firstObject.text isEqual:@"Confiden"] && [s.choices[1].text isEqual:@"Confidentiality"]);
    CHECK(press(s,h,@"2",19,0)); CHECK([h.document hasSuffix:@"Confidentiality "]); press(s,h,@"",51,0);
    for (NSUInteger i=0;i<15;i++) press(s,h,@"",51,0);
    type(s,h,@"confiden"); CHECK(choose(s,h,@"confidence"));
    type(s,h,@"confiden"); CHECK([s.choices.firstObject.text isEqual:@"confiden"] && [s.choices[1].text isEqual:@"confidence"]); [s cancel];
    [s setPrivate:YES]; type(s,h,@"integ"); CHECK([s.choices.firstObject.text isEqual:@"integ"] && ![s.choices[1].text isEqual:@"integration"]);
    for (NSUInteger i=0;i<4;i++) { CHECK(choose(s,h,@"integrity")); type(s,h,@"integ"); }
    [s cancel]; [s setPrivate:NO];
    RWLearning *opened=[[RWLearning alloc] initWithPath:db];
    RWSession *next=[[RWSession alloc] initWithClient:(id)h learning:opened panel:nil defaults:d];
    type(next,h,@"integ"); CHECK([next.choices.firstObject.text isEqual:@"integ"] && [next.choices[1].text isEqual:@"integration"]);
    [next cancel]; [d removePersistentDomainForName:suite];
    puts("PASS: Smart English auto-space, three verified delete/retype demotions, separator and long-word edits, case, private mode and reopened database.");
    return 0;
}

static int shiftTests(void) {
    NSString *suite=[@"test.rimewhale.shift." stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *d=[[NSUserDefaults alloc] initWithSuiteName:suite];
    [d setInteger:5 forKey:@"languageShortcutV2"];
    [d setBool:NO forKey:RWJevEnabled];
    RWTestHost *h=[RWTestHost new];
    RWSession *(^openSession)(void)=^{
        return [[RWSession alloc] initWithClient:(id)h learning:nil panel:nil defaults:d];
    };
    RWSession *s=openSession();
    NSEventModifierFlags shift=NSEventModifierFlagShift, command=NSEventModifierFlagCommand;
    int failures=0;
    for (NSNumber *saved in @[@1,@0]) {
        [d setObject:saved forKey:@"mode.test.editor"];
        [d setObject:saved forKey:@"returnMode.test.editor"];
        s=openSession();
        CHECK(s.mode==RWAuto);
        RWMode origin=s.mode;
        [s setMode:origin];
        flags(s,56,shift); flags(s,56,shift); flags(s,56,0); flags(s,56,0);
        if (s.mode!=RWEnglish) { fprintf(stderr,"FAIL: duplicate Shift down, mode %ld\n",(long)origin); failures++; }
        [s setMode:origin];
        flags(s,55,command); // client lost the Command release during a shortcut
        flags(s,60,shift); flags(s,60,0);
        if (s.mode!=RWEnglish) { fprintf(stderr,"FAIL: missed Command release, mode %ld\n",(long)origin); failures++; }
        [s setMode:origin];
        flags(s,56,shift); press(s,h,@"A",0,shift); [s cancel]; // Shift release lost
        flags(s,56,shift); flags(s,56,0);
        if (s.mode!=RWEnglish) { fprintf(stderr,"FAIL: missed Shift release, mode %ld\n",(long)origin); failures++; }
        [s setMode:origin]; [s setMode:RWEnglish]; [s leave]; s=openSession();
        CHECK(s.mode==RWEnglish);
        flags(s,60,shift); flags(s,60,0);
        if (s.mode!=origin) { fprintf(stderr,"FAIL: return after session recreation, mode %ld\n",(long)origin); failures++; }
    }
    CHECK(failures==0);
    // Electron may deliver a delayed Command release between duplicate Shift
    // downs when switching windows with Command-grave. Switch only on Shift up.
    for (NSNumber *side in @[@56,@60]) {
        unsigned short k=side.unsignedShortValue;
        [s setMode:RWAuto];
        flags(s,55,0); flags(s,k,shift); flags(s,55,0);
        CHECK(s.mode==RWAuto);
        flags(s,k,shift); flags(s,k,0); flags(s,k,0);
        CHECK(s.mode==RWEnglish);
        flags(s,k,shift); flags(s,55,0); flags(s,55,0);
        CHECK(s.mode==RWEnglish);
        flags(s,k,0); CHECK(s.mode==RWAuto);
        flags(s,k,shift); flags(s,55,0); press(s,h,@"A",0,shift); flags(s,k,0);
        CHECK(s.mode==RWAuto); [s cancel];
    }
    puts("PASS: interleaved Command releases around duplicate left and right Shift events.");
    [s setMode:RWAuto];
    flags(s,56,shift); [s leave]; flags(s,56,0); CHECK(s.mode==RWAuto);
    flags(s,56,shift); flags(s,55,command|shift); flags(s,55,shift); flags(s,56,0);
    CHECK(s.mode==RWAuto);
    flags(s,56,shift|2); flags(s,60,shift|6); flags(s,56,shift|4); flags(s,60,0);
    CHECK(s.mode==RWAuto);
    flags(s,56,shift); press(s,h,@"A",0,shift); flags(s,56,0); [s cancel];
    CHECK(s.mode==RWAuto);
    // A standalone chord takes effect only on final release, in either order.
    NSEventModifierFlags ctrl=NSEventModifierFlagControl;
    for (NSUInteger i=0;i<8;i++) {
        RWMode original=(i&1) ? RWEnglish : RWAuto;
        [s setMode:original];
        unsigned short c=(i&2) ? 62 : 59, k=(i&4) ? 60 : 56;
        flags(s,c,ctrl); flags(s,k,ctrl|shift); flags(s,k,ctrl|shift);
        if (i&1) flags(s,k,ctrl); else flags(s,c,shift);
        CHECK(s.mode==original);
        flags(s,(i&1) ? c : k,0); CHECK(s.mode==RWEnglishDirect);
        [s leave]; s=openSession(); CHECK(s.mode==RWEnglishDirect);
        flags(s,k,shift); flags(s,k,0); CHECK(s.mode==RWEnglishDirect);
        CHECK(!press(s,h,@"a",0,0) && !press(s,h,@" ",49,0) && !s.choices.count);
        flags(s,k,shift); flags(s,c,ctrl|shift);
        if (i&1) flags(s,c,shift); else flags(s,k,ctrl);
        flags(s,(i&1) ? k : c,0); CHECK(s.mode==original);
    }
    [s setMode:RWAuto];
    flags(s,56,shift); flags(s,59,ctrl|shift);
    CHECK(!press(s,h,@"C",8,ctrl|shift)); flags(s,59,shift); flags(s,56,0);
    CHECK(s.mode==RWAuto);
    flags(s,59,ctrl); flags(s,56,ctrl|shift); [s leave]; flags(s,56,ctrl); flags(s,59,0);
    CHECK(s.mode==RWAuto);
    puts("PASS: Ctrl+Shift direct round trips, both release orders, left/right, legacy mode, focus loss and shortcut passthrough.");
    // Two clients keep independent modes, including after recreation.
    flags(s,56,shift); flags(s,56,0); CHECK(s.mode==RWEnglish); [s leave];
    h.bundleIdentifier=@"test.second"; s=openSession(); CHECK(s.mode==RWAuto);
    flags(s,60,shift); flags(s,60,0); CHECK(s.mode==RWEnglish); [s leave];
    h.bundleIdentifier=@"test.editor"; s=openSession();
    flags(s,56,shift); flags(s,56,0); CHECK(s.mode==RWAuto); [s leave];
    h.bundleIdentifier=@"test.second"; s=openSession();
    flags(s,60,shift); flags(s,60,0); CHECK(s.mode==RWAuto);
    for (NSUInteger i=0;i<500;i++) {
        RWMode start=RWAuto;
        [s setMode:start];
        unsigned short key=i%3 ? 56 : 60;
        flags(s,key,shift);
        if (i%2) flags(s,key,shift);
        if (i%5==0) [s commitComposition];
        flags(s,key,0); CHECK(s.mode==RWEnglish);
        flags(s,key,0); CHECK(s.mode==RWEnglish);
        flags(s,key,shift); flags(s,key,0); CHECK(s.mode==start);
    }
    [d setInteger:4 forKey:@"languageShortcutV2"];
    flags(s,56,shift); flags(s,56,0); CHECK(s.mode==RWAuto);
    [s leave]; [d removePersistentDomainForName:suite];
    puts("PASS: 1000 Shift transitions, app isolation, focus loss, chords, typing and disabled shortcut.");
    puts("PASS: Shift duplicates, missed releases and session recreation.");
    return 0;
}

static int preferencesTests(NSString *dir) {
    NSString *suite=[@"test.rimewhale.shortcuts." stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *d=[[NSUserDefaults alloc] initWithSuiteName:suite];
    CHECK(RWBindingMatches(RWBinding(d,NO),RWModifierTap,NSEventModifierFlagShift));
    CHECK(RWBindingMatches(RWBinding(d,YES),47,NSEventModifierFlagControl|NSEventModifierFlagOption));
    [d setObject:@{@"key":@(RWModifierTap),@"flags":@(RWDirectTap),@"name":@""} forKey:@"languageShortcutV2"];
    CHECK(RWBindingMatches(RWBinding(d,NO),RWModifierTap,NSEventModifierFlagShift));
    [d removeObjectForKey:@"languageShortcutV2"];
    [d setInteger:1 forKey:@"languageShortcut"];
    CHECK(RWBindingMatches(RWBinding(d,NO),49,NSEventModifierFlagControl|NSEventModifierFlagShift));
    NSEventModifierFlags commandShift=NSEventModifierFlagCommand|NSEventModifierFlagShift;
    NSEvent *record=[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:commandShift
        timestamp:0 windowNumber:0 context:nil characters:@"K" charactersIgnoringModifiers:@"K" isARepeat:NO keyCode:40];
    NSDictionary *key=RWRecordedKey(record);
    CHECK(RWBindingMatches(key,40,commandShift) && !RWBindingMatches(key,40,NSEventModifierFlagCommand));
    [d setObject:key forKey:@"languageShortcutV2"];
    [d setObject:@{@"key":@(RWModifierTap),@"flags":@(NSEventModifierFlagOption),@"name":@""} forKey:@"punctuationShortcut"];
    RWTestHost *h=[RWTestHost new];
    RWSession *s=[[RWSession alloc] initWithClient:(id)h learning:nil panel:nil defaults:d];
    [s setMode:RWAuto];
    CHECK([s handle:record] && s.mode==RWEnglish);
    flags(s,56,NSEventModifierFlagShift); flags(s,56,0); CHECK(s.mode==RWEnglish);
    flags(s,58,NSEventModifierFlagOption); flags(s,58,0); CHECK([d integerForKey:@"punctuationMode"]==1);
    flags(s,58,NSEventModifierFlagOption); press(s,h,@"a",0,NSEventModifierFlagOption);
    flags(s,58,0); CHECK([d integerForKey:@"punctuationMode"]==1);
    [d setObject:@{@"key":@(RWModifierTap),@"flags":@(commandShift),@"name":@""} forKey:@"languageShortcutV2"];
    flags(s,55,NSEventModifierFlagCommand); flags(s,55,NSEventModifierFlagCommand);
    flags(s,56,commandShift); flags(s,56,commandShift);
    flags(s,56,NSEventModifierFlagCommand); flags(s,56,NSEventModifierFlagCommand);
    flags(s,55,0); CHECK(s.mode==RWAuto);
    [s leave]; [d removePersistentDomainForName:suite];

    NSURL *folder=[NSURL fileURLWithPath:dir isDirectory:YES];
    for (NSString *name in @[@"RimeWhale-0.9.9-arm64.dmg",@"RimeWhale-0.10.0-arm64.dmg",
                             @"RimeWhale-1.0.0-x86_64.dmg",@"RimeWhale-9.0.0-arm64.dmg.part"]) {
        CHECK([@"fixture" writeToURL:[folder URLByAppendingPathComponent:name] atomically:YES encoding:NSUTF8StringEncoding error:nil]);
    }
    NSString *version=nil;
    CHECK([RWUpdates latestInDirectory:folder version:&version error:nil]);
#if defined(__arm64__)
    CHECK([version isEqual:@"0.10.0"]);
#else
    CHECK([version isEqual:@"1.0.0"]);
#endif
    NSData *(^manifest)(NSString *,NSString *)=^NSData *(NSString *v,NSString *url){
        return [NSJSONSerialization dataWithJSONObject:@{@"version":v,@"url":url} options:0 error:nil];
    };
    CHECK([RWUpdates parseManifest:manifest(@"1.2.0",@"https://example.com/download") version:&version] && [version isEqual:@"1.2.0"]);
    CHECK(![RWUpdates parseManifest:manifest(@"1.2.0",@"file:///tmp/test") version:NULL]);
    CHECK(![RWUpdates parseManifest:manifest(@"bad",@"https://example.com") version:NULL]);
    puts("PASS: legacy shortcuts, custom chord, modifier taps, local release selection and HTTPS manifest validation.");
    return 0;
}

static int routerTests(void) {
    NSString *suite=[@"test.rimewhale.router." stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *d=[[NSUserDefaults alloc] initWithSuiteName:suite];
    [d setBool:NO forKey:RWModelStatsEnabled];
    CHECK(![d boolForKey:RWAutoSelect]);
    CHECK(![RWModelRouter choose:d localContext:@"汽车" sessionContext:@"汽车" cloudReady:YES]);
    [d setBool:YES forKey:RWAutoSelect];
    NSArray *options=@[@"PG200",@"Nova",RWPair];
    CHECK([[RWModelRouter best:options defaults:d] isEqual:RWPair]);
    for (int i=0;i<24;i++) {
        [RWModelRouter record:@"PG200" hit:YES milliseconds:12 defaults:d];
        [RWModelRouter record:@"Nova" hit:YES milliseconds:1200 defaults:d];
    }
    CHECK([[RWModelRouter best:options defaults:d] isEqual:@"PG200"]);
    for (int i=0;i<24;i++) [RWModelRouter record:@"PG200" hit:NO milliseconds:12 defaults:d];
    CHECK([[RWModelRouter best:options defaults:d] isEqual:@"Nova"]);
    [RWModelRouter failed:@"Nova" defaults:d];
    CHECK(![[RWModelRouter best:options defaults:d] isEqual:@"Nova"]);
    [RWModelRouter check:@"example:1" digest:@"a" passed:YES defaults:d];
    CHECK([[RWModelRouter checked:@"example:1" digest:@"a" defaults:d] boolValue]);
    CHECK(![RWModelRouter checked:@"example:1" digest:@"b" defaults:d]);
    [RWModelRouter check:@"example:1" digest:@"a" passed:NO defaults:d];
    CHECK([[RWModelRouter checked:@"example:1" digest:@"a" defaults:d] isEqual:@NO]);
    for (int i=0;i<80;i++) [RWModelRouter record:RWCloud hit:YES milliseconds:2 defaults:d];
    CHECK([[d dictionaryForKey:RWRouteHistory][RWCloud][@"n"] intValue]==64);
    CHECK(![[RWModelRouter choose:d localContext:@"汽车" sessionContext:@"汽车" cloudReady:YES] isEqual:RWCloud]);
    RWSetJevProvider(d,RWJevTypeSafe);
    CHECK(![[RWModelRouter choose:d localContext:@"汽车" sessionContext:@"" cloudReady:YES] isEqual:RWCloud]);
    CHECK(![[RWModelRouter choose:d localContext:@"汽车" sessionContext:@"汽车" cloudReady:NO] isEqual:RWCloud]);
    CHECK([[RWModelRouter choose:d localContext:@"汽车" sessionContext:@"汽车" cloudReady:YES] isEqual:RWCloud]);
    NSDictionary *old=[d dictionaryForKey:RWRouteHistory];
    [d setBool:YES forKey:@"privateMode"];
    [RWModelRouter record:RWCloud hit:NO milliseconds:1 defaults:d];
    CHECK([old isEqual:[d dictionaryForKey:RWRouteHistory]]);
    CHECK(![RWModelRouter choose:d localContext:@"汽车" sessionContext:@"汽车" cloudReady:YES]);
    [d setBool:NO forKey:@"privateMode"];
    RWSetJevProvider(d,RWJevOff);
    [d removeObjectForKey:RWRouteHistory];
    if (RWPG200.installed) CHECK([RWPG200 passesInferenceCheck]);
    if (RWNovaGPT2.installed) CHECK([RWNovaGPT2 passesInferenceCheck]);
    if (RWPG200.installed && RWNovaGPT2.installed) {
        RWTestHost *host=[RWTestHost new];
        RWSession *s=[[RWSession alloc] initWithClient:(id)host learning:nil panel:nil defaults:d];
        [host.document setString:@"课程同时涉及物理与化学"]; host.selectedRange=NSMakeRange(host.document.length,0);
        type(s,host,@"lihua");
        CHECK([s.automaticRoute isEqual:RWPair]);
        NSDate *until=[NSDate dateWithTimeIntervalSinceNow:4];
        while ((!s.pg200Finished || !s.novaFinished) && until.timeIntervalSinceNow>0)
            [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
        CHECK(s.pg200Finished && s.novaFinished && [s.choices.firstObject.text isEqual:@"理化"]);
        CHECK(press(s,host,@" ",49,0) && [host.document hasSuffix:@"理化"]);
        NSDictionary *history=[d dictionaryForKey:RWRouteHistory];
        for (NSString *label in options) CHECK([history[label][@"hits"] intValue]==1 && [history[label][@"ms"] doubleValue]>0);
        CHECK(![history.description containsString:@"理化"] && ![history.description containsString:@"lihua"]);
        for (int i=0;i<20;i++) [RWModelRouter record:@"PG200" hit:YES milliseconds:1 defaults:d];
        type(s,host,@"li"); CHECK([s.automaticRoute isEqual:@"PG200"]);
        for (int i=0;i<30;i++) [RWModelRouter record:@"PG200" hit:NO milliseconds:1 defaults:d];
        type(s,host,@"hua"); CHECK([s.automaticRoute isEqual:@"PG200"]);
        [s cancel]; type(s,host,@"lihua"); CHECK(![s.automaticRoute isEqual:@"PG200"]);
        [s cancel]; [d setBool:NO forKey:RWAutoSelect]; RWNotifySettings(d);
        type(s,host,@"lihua"); CHECK(!s.automaticRoute);
        [s cancel]; [s leave];
    }
    [d removePersistentDomainForName:suite];
    puts("PASS: adaptive ranking, latency tie-break, capped history, real combined commits, per-word stability, cloud consent, private mode and model digest gates.");
    return 0;
}

static int statsTests(NSString *dir) {
    CHECK(!setenv("RIMEWHALE_STATS_DIR",dir.fileSystemRepresentation,1));
    NSString *suite=[@"test.rimewhale.stats." stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *d=[[NSUserDefaults alloc] initWithSuiteName:suite];
    [d setBool:NO forKey:RWModelStatsEnabled];
    [d setBool:YES forKey:RWJevEnabled]; [d setObject:@"deprecated" forKey:@"jevProvider"];
    CHECK(RWActiveJevProvider(d)==RWJevOff);
    RWTestHost *h=[RWTestHost new]; RWJev *jev=[RWJev new];
    RWSession *s=[[RWSession alloc] initWithClient:(id)h learning:nil panel:nil defaults:d jev:jev];
    CHECK(s && !jev.stats && !RWModelStats.summary.count);
    [d setBool:YES forKey:RWModelStatsEnabled]; RWNotifySettings(d);
    RWModelStats *stats=jev.stats; CHECK(stats);
    NSArray *words=@[@"测试文本",@"忽略"];
    [[stats begin:@"Nova"] finish:YES]; [[stats begin:@"PG200"] finish:YES];
    [stats predict:@"Nova" index:0 choices:words]; [stats predict:@"PG200" index:1 choices:words];
    [stats commit:words[0]]; [stats commit:words[0]];
    [[stats begin:@"Nova"] cancel]; [[stats begin:@"Nova"] finish:NO];
    [stats predict:@"Nova" index:1 choices:words]; [s cancel]; [stats commit:words[0]];
    [stats predict:@"PG200" index:NSNotFound choices:words]; [stats commit:words[0]];
    RWModelCall *stale=[stats begin:@"Apple"]; [s setPrivate:YES]; [stale finish:YES];
    CHECK(!jev.stats && ![stats begin:@"Nova"]);
    [s setPrivate:NO]; CHECK(jev.stats);
    [d setBool:NO forKey:RWModelStatsEnabled]; RWNotifySettings(d); CHECK(!jev.stats);
    NSDictionary *report=RWModelStats.summary, *nova=report[@"Nova"];
    CHECK(report.count==2 && [nova[@"calls"] intValue]==3 && [nova[@"response"] intValue]==1);
    CHECK([nova[@"error"] intValue]==1 && [nova[@"cancel"] intValue]==1 && nova[@"ms"]);
    CHECK([nova[@"hit"] intValue]==1 && !nova[@"miss"] && [report[@"PG200"][@"miss"] intValue]==1);
    NSString *log=[NSString stringWithContentsOfURL:RWModelStats.logURL encoding:NSUTF8StringEncoding error:nil];
    CHECK([log containsString:@"INFO"] && ![log containsString:words[0]] && ![log containsString:words[1]]);
    [s leave]; [d removePersistentDomainForName:suite];
    puts("PASS: model counters, independent predictions, hit/miss, errors, cancellation, stale and private requests, log privacy.");
    return 0;
}
int RWTests(NSString *dataDir) {
    NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    CHECK([RWEngine startWithData:dataDir user:dir]);
    int result=statsTests(dir);
    if (!result) result=routerTests();
    if (!result) result=preferencesTests(dir);
    if (!result) result=shiftTests();
    if (!result) result=glossTests();
    if (!result) result=continuationTests(dir);
    if (!result) result=frostTests();
    if (!result) result=rareCharacterTests();
    if (!result) result=habitTests(dir);
    if (!result) result=sessionTests(dir);
    if (!result) result=adaptiveTests(dir);
    if (!result) result=deletionTests(dir);
    if (!result) result=recoveryTests(dir);
    if (!result) result=englishLearningTests(dir);
    if (!result) result=generationTests(dir);
    if (!result) puts("PASS: real librime, simplified/traditional, candidate selection, mixed input, app modes, privacy, verified deletion, correction aliases and SQLite persistence.");
    [[NSFileManager defaultManager] removeItemAtPath:dir error:nil];
    return result;
}
int RWEnglishBenchmark(NSString *dataDir) {
    NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    CHECK([RWEngine startWithData:dataDir user:dir]);
    NSString *db=[dir stringByAppendingPathComponent:@"practice.sqlite3"];
    NSString *suite=[@"test.rimewhale.english." stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *d=[[NSUserDefaults alloc] initWithSuiteName:suite];
    [d setBool:NO forKey:@"privateMode"]; [d setInteger:5 forKey:@"candidatesPerPage"];
    [d setObject:@{} forKey:@"englishExpansions"]; [d setInteger:5 forKey:@"languageShortcutV2"];
    NSArray *groups=@[
        @[@"repeat-prefix",@"appl application",@"progr programming",@"develop developer",@"integ integration",
          @"deploy deployment",@"envir environment",@"sched scheduler",@"trans translation",@"meeti meeting",
          @"imple implement",@"inter interface",@"collab collaboration",@"repor reporting",@"analy analysis",
          @"auto automation",@"manag manager"],
        @[@"repeat-typo",@"conectivity connectivity",@"recieve receive",@"definately definitely",@"acommodate accommodate",
          @"teh the",@"seperate separate",@"enviroment environment",@"langauge language",@"algoritm algorithm",
          @"adress address",@"tommorow tomorrow",@"calender calendar",@"aosome awesome",@"kerrage courage",
          @"occured occurred",@"succesful successful"],
        @[@"unseen-prefix",@"appli application",@"integra integration",@"schedu scheduler",@"interf interface",
          @"rep reporting",@"automat automation",@"market market",@"manage manage",@"softw software",@"diction dictionary"],
        @[@"unseen-typo",@"connectivty connectivity",@"receve receive",@"enviornment environment",@"ausome awesome",
          @"cerrage courage",@"aplicaton application",@"beleive believe",@"libary library",@"documant document",@"responce response"],
        // Same keystrokes with a different intended word: measure the cost of a personal default.
        @[@"alternate",@"integ integrated",@"sched schedule",@"inter international",@"manag management",
          @"deploy deploy",@"progr progress",@"auto auto",@"analy analyst"]];
    for (NSString *phase in @[@"dictionary",@"empty",@"learned"]) {
        RWTestHost *h=[RWTestHost new];
        RWLearning *learning=[phase isEqual:@"dictionary"] ? nil : [[RWLearning alloc] initWithPath:db];
        CHECK(learning || [phase isEqual:@"dictionary"]);
        RWSession *s=[[RWSession alloc] initWithClient:(id)h learning:learning panel:nil defaults:d];
        [s setMode:RWAuto]; flags(s,56,NSEventModifierFlagShift); flags(s,56,0); CHECK(s.mode==RWEnglish);
        // Warm both the prefix and phonetic paths before measuring interactive steady state.
        type(s,h,@"kerrage"); [s cancel];
        for (NSArray *group in groups) {
            for (NSString *pair in [group subarrayWithRange:NSMakeRange(1,group.count-1)]) @autoreleasepool {
                NSArray *parts=[pair componentsSeparatedByString:@" "];
                NSString *token=parts[0], *target=parts[1], *first=nil, *suggestion=nil;
                NSMutableArray *times=[NSMutableArray array];
                for (NSUInteger run=0;run<5;run++) {
                    for (NSUInteger i=0;i<token.length;i++) {
                        NSString *key=[token substringWithRange:NSMakeRange(i,1)];
                        double begin=NSProcessInfo.processInfo.systemUptime;
                        press(s,h,key,0,0);
                        [times addObject:@((NSProcessInfo.processInfo.systemUptime-begin)*1000)];
                    }
                    first=s.choices.firstObject.text; CHECK([first isEqual:token]);
                    NSArray *words=[s.choices valueForKey:@"text"];
                    CHECK([NSSet setWithArray:words].count==words.count);
                    suggestion=words.count>1 ? words[1] : @"";
                    [s cancel];
                }
                NSDictionary *out=@{@"phase":phase,@"group":group[0],@"input":token,@"target":target,@"first":first,@"suggestion":suggestion,@"ms":times};
                NSData *line=[NSJSONSerialization dataWithJSONObject:out options:0 error:nil];
                fwrite(line.bytes,1,line.length,stdout); putchar('\n');
            }
        }
        if ([phase isEqual:@"empty"]) {
            for (NSArray *group in [groups subarrayWithRange:NSMakeRange(0,2)]) {
                for (NSString *pair in [group subarrayWithRange:NSMakeRange(1,group.count-1)]) {
                    NSArray *parts=[pair componentsSeparatedByString:@" "];
                    for (NSUInteger i=0;i<3;i++) {
                        type(s,h,parts[0]);
                        if (!choose(s,h,parts[1])) { [s cancel]; break; }
                        CHECK([h.document hasSuffix:[parts[1] stringByAppendingString:@" "]]); [s leave];
                    }
                }
            }
        }
        [s leave];
    }
    [d removePersistentDomainForName:suite]; [[NSFileManager defaultManager] removeItemAtPath:dir error:nil];
    return 0;
}

int RWTypingTest(NSString *dataDir) {
    NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    CHECK([RWEngine startWithData:dataDir user:dir]);
    NSString *suite=[@"test.rimewhale.typing." stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *defaults=[[NSUserDefaults alloc] initWithSuiteName:suite];
    [defaults setBool:NO forKey:RWJevEnabled];
    RWLearning *learning=[[RWLearning alloc] initWithPath:[dir stringByAppendingPathComponent:@"typing.sqlite3"]];
    NSArray *cases=@[
        @[@"简体",@"went",@"问题"],@[@"繁体",@"went",@"問題"],@[@"简体",@"bend",@"本地"],
        @[@"简体",@"many",@"满意"],@[@"英文",@"chat",@"chat"],@[@"英文",@"Went",@"Went"],
        @[@"简体",@"nihao",@"你好"],@[@"简体",@"xiexie",@"谢谢"],@[@"简体",@"mingtian",@"明天"],
        @[@"简体",@"beijing",@"北京"],@[@"简体",@"gongzuo",@"工作"],@[@"简体",@"shujuku",@"数据库"],
        @[@"简体",@"tushuguan",@"图书馆"],@[@"简体",@"xiangjiao",@"香蕉"],@[@"简体",@"ziji",@"自己"],
        @[@"整句",@"jintiantianqihenhao",@"今天天气很好"],@[@"整句",@"womenmingtianjian",@"我们明天见"],
        @[@"整句",@"wozaijiashangban",@"我在家上班"],@[@"整句",@"qingdengyixia",@"请等一下"],
        @[@"整句",@"woxiangheyibeikafei",@"我想喝一杯咖啡"],
        @[@"繁体",@"ruanjian",@"軟件"],@[@"繁体",@"diannao",@"電腦"],@[@"繁体",@"tushuguan",@"圖書館"],
        @[@"繁体",@"xuexi",@"學習"],@[@"繁体",@"kaiguan",@"開關"],@[@"繁体",@"shujuku",@"數據庫"],
        @[@"英文",@"hello",@"hello"],@[@"英文",@"world",@"world"],@[@"英文",@"GitHub",@"GitHub"],
        @[@"英文",@"SaaS",@"SaaS"],@[@"英文",@"SwiftUI",@"SwiftUI"],
        @[@"混输",@"woyongAPI",@"我用API"],@[@"混输",@"dakaiGitHub",@"打开GitHub"],
        @[@"混输",@"cunchuJSON",@"存储JSON"],@[@"英文直通",@"user@example.com",@"user@example.com"]];
    NSUInteger correct=0;
    for (NSArray *row in cases) {
        RWTestHost *h=[RWTestHost new];
        RWSession *s=[[RWSession alloc] initWithClient:(id)h learning:learning panel:nil defaults:defaults];
        BOOL direct=[row[0] isEqual:@"英文直通"];
        [s setMode:direct ? RWEnglishDirect : RWAuto]; [s setTraditional:[row[0] isEqual:@"繁体"]];
        type(s,h,row[1]); if (!direct) press(s,h,@" ",49,0);
        BOOL hit=[h.document isEqual:row[2]]; correct+=hit;
        printf("%s\t%s\t%s\t%s\t%s\n",[row[0] UTF8String],[row[1] UTF8String],[row[2] UTF8String],h.document.UTF8String,hit?"ok":"miss");
        [s leave];
    }
    [defaults removePersistentDomainForName:suite];
    [[NSFileManager defaultManager] removeItemAtPath:dir error:nil];
    fprintf(stderr,"Typing exact match: %lu/%lu\n",(unsigned long)correct,(unsigned long)cases.count);
    return correct==cases.count ? 0 : 1;
}
int RWModelTest(NSString *model) {
    RWReranker *ranker=[RWReranker new];
    NSArray *choices=@[@"赶紧",@"干净",@"感觉"];
    NSArray *samples=@[@[@"请问你现在有什么",@"感觉"],@[@"地上还有灰，请把地板擦",@"干净"],@[@"火车马上就要开了，我们得",@"赶紧"]];
    BOOL passed=YES;
    for (NSArray *sample in samples) {
        __block NSInteger index=-1;
        double start=NSProcessInfo.processInfo.systemUptime;
        [ranker request:choices code:@"ganj" context:sample[0] model:model completion:^(NSInteger n){ index=n; }];
        NSDate *end=[NSDate dateWithTimeIntervalSinceNow:7];
        while (index<0 && end.timeIntervalSinceNow>0) [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];
        NSString *word=index<0 ? @"(timeout)" : index==NSNotFound ? @"(abstain)" : choices[index];
        printf("%s → %s (%.0f ms)\n",[sample[0] UTF8String],word.UTF8String,1000*(NSProcessInfo.processInfo.systemUptime-start));
        passed &= [word isEqual:sample[1]];
    }
    [ranker close];
    return passed ? 0 : 1;
}

// A single input session starts with a stale Nova preference and an empty cache.
// Exercise the same settings transaction before the next composition.
int RWOfflineSwitchTest(NSString *data, NSString *mode, NSString *legacy) {
    CHECK(NSProcessInfo.processInfo.environment[@"RIMEWHALE_MODEL_DIR"].length);
    CHECK(![RWModelStore installed:@"nova"] && ![RWModelStore installed:@"wanxiang"]);
    NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    CHECK([RWEngine startWithData:data user:dir]);
    CHECK(!setenv("RIMEWHALE_STATS_DIR",dir.fileSystemRepresentation,1));
    NSString *suite=[@"test.rimewhale.packs." stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *d=[[NSUserDefaults alloc] initWithSuiteName:suite];
    [d setBool:YES forKey:@"novaEnabled"]; [d setBool:YES forKey:@"novaOnly"];
    [d setBool:YES forKey:@"pg200AutoFirst"]; [d setBool:NO forKey:RWJevEnabled];
    RWTestHost *host=[RWTestHost new];
    RWSession *s=[[RWSession alloc] initWithClient:(id)host learning:nil panel:nil defaults:d];
    CHECK([RWModelStatus(d) containsString:@"词库"]);
    type(s,host,@"zidong"); CHECK(press(s,host,@" ",49,0) && [host.document isEqual:@"自动"]);
    [s leave]; [host.document setString:@""]; host.selectedRange=NSMakeRange(0,0);
    [d setBool:YES forKey:@"dictionaryOnly"]; [d setBool:NO forKey:@"novaEnabled"]; RWNotifySettings(d);
    NSArray *keys=[mode isEqual:@"both"] ? @[@"wanxiang",@"nova"] : @[mode];
    BOOL cancelled=RWUseOfflineModels(d,keys,^BOOL(NSString *key){ return NO; });
    CHECK(!cancelled && [d boolForKey:@"dictionaryOnly"]);
    BOOL ok=RWUseOfflineModels(d,keys,^BOOL(NSString *key){
        return legacy ? [RWModelStore migrateFrom:legacy]==0 : [RWModelStore fetch:key]==0;
    });
    CHECK(ok);
    [d setBool:YES forKey:RWModelStatsEnabled]; RWNotifySettings(d);
    BOOL nova=[keys containsObject:@"nova"], grammar=[keys containsObject:@"wanxiang"];
    CHECK(nova==[RWNovaGPT2 installed] && grammar==([RWOffline installedModel]!=nil));
    CHECK(![d boolForKey:@"dictionaryOnly"] && [d boolForKey:@"novaEnabled"]==nova);
    type(s,host,@"qiche"); CHECK(choose(s,host,@"汽车"));
    CHECK(grammar==[NSFileManager.defaultManager fileExistsAtPath:[dir stringByAppendingPathComponent:@"wanxiang-lts-zh-hans.gram"]]);
    type(s,host,@"youxiang");
    if (nova) {
        NSDate *limit=[NSDate dateWithTimeIntervalSinceNow:5];
        while (!s.novaFinished && limit.timeIntervalSinceNow>0)
            [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        CHECK(s.novaFinished && !s.novaUnavailable && [s.choices.firstObject.text isEqual:@"油箱"]);
        CHECK(press(s,host,@" ",49,0));
    } else {
        CHECK([s.suggestedWord isEqual:@"油箱"] && press(s,host,@"\t",48,0));
    }
    CHECK([host.document isEqual:@"汽车油箱"]);
    NSDictionary *metrics=RWModelStats.summary[nova ? @"Nova" : @"万象"];
    CHECK([metrics[@"calls"] intValue]>0 && [metrics[@"hit"] intValue]==1);
    if (legacy && getenv("RIMEWHALE_TEST_REMOVE")) {
        CHECK([RWModelStore removeModel:@"../other" defaults:d]);
        for (NSString *key in keys.reverseObjectEnumerator) {
            CHECK([RWModelStore managedBytes:key]>0);
            CHECK(![RWModelStore removeModel:key defaults:d]);
            [RWOffline releaseIfRemoved]; [RWPG200 releaseRemovedModels];
            CHECK(![RWModelStore installed:key] && ![RWModelStore managedBytes:key]);
            if ([key isEqual:@"nova"]) CHECK(![d boolForKey:@"novaEnabled"] && grammar==([RWOffline installedModel]!=nil));
        }
        CHECK(![RWOffline installedModel] && [RWModelStatus(d) containsString:@"仅词库"]);
        type(s,host,@"zidong"); CHECK(press(s,host,@" ",49,0) && [host.document hasSuffix:@"自动"]);
        CHECK(![RWModelStore migrateFrom:legacy]); RWNotifySettings(d);
        CHECK(nova==[RWNovaGPT2 installed] && grammar==([RWOffline installedModel]!=nil));
        if ([mode isEqual:@"both"]) {
            // Synthetic PG200 pair under a fresh directory in the isolated cache.
            NSFileManager *fm=NSFileManager.defaultManager;
            NSURL *pg=RWModelStore.pgDirectory;
            CHECK([fm createDirectoryAtURL:pg withIntermediateDirectories:NO attributes:nil error:nil]);
            NSURL *weights=[pg URLByAppendingPathComponent:@"pg200.gguf"];
            NSURL *vocab=[pg URLByAppendingPathComponent:@"pg200.vocab.txt"];
            NSURL *other=[pg URLByAppendingPathComponent:@"untouched"];
            NSData *fixture=[@"fixture" dataUsingEncoding:NSUTF8StringEncoding];
            CHECK([fixture writeToURL:weights atomically:YES] && [fixture writeToURL:other atomically:YES]);
            CHECK([fm createSymbolicLinkAtURL:vocab withDestinationURL:other error:nil]);
            CHECK([RWModelStore removeModel:@"pg200" defaults:d] && [fm fileExistsAtPath:weights.path]);
            CHECK([fm removeItemAtURL:vocab error:nil] && [fixture writeToURL:vocab atomically:YES]);
            [d setBool:YES forKey:@"pg200Enabled"]; [d setBool:YES forKey:@"jevWithPG200"];
            CHECK([RWModelStore managedBytes:@"pg200"]==2*fixture.length);
            CHECK(![RWPG200 passesInferenceCheck]);
            CHECK(![RWModelStore removeModel:@"pg200" defaults:d]);
            CHECK(![d boolForKey:@"pg200Enabled"] && ![d boolForKey:@"jevWithPG200"]);
            CHECK(![RWModelStore managedBytes:@"pg200"] && [[NSData dataWithContentsOfURL:other] isEqual:fixture]);
            puts("PASS: PG200 pair removal, symlink protection, unrelated files preserved and hybrid fallback.");
        }
        puts("PASS: real model selection metrics, live removal, dictionary fallback and reinstall.");
    }
    [s leave]; [d removePersistentDomainForName:suite];
    [NSFileManager.defaultManager removeItemAtPath:dir error:nil];
    printf("PASS: empty cache fallback, cancel, live switch to %s, context and commit.\n",mode.UTF8String);
    return 0;
}

int RWModelSessionTest(NSString *dataDir,NSString *model) {
    NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    CHECK([RWEngine startWithData:dataDir user:dir]);
    NSString *suite=[@"test.rimewhale.hint." stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *defaults=[[NSUserDefaults alloc] initWithSuiteName:suite];
    [defaults setBool:NO forKey:RWJevEnabled];
    [defaults setObject:model forKey:@"ollamaModel"];
    RWTestHost *host=[RWTestHost new];
    RWLearning *learning=[[RWLearning alloc] initWithPath:[dir stringByAppendingPathComponent:@"hint.sqlite3"]];
    RWSession *s=[[RWSession alloc] initWithClient:(id)host learning:learning panel:nil defaults:defaults];
    type(s,host,@"qiche"); CHECK(choose(s,host,@"汽车"));
    type(s,host,@"youxiang"); NSArray *before=[s.choices valueForKey:@"text"];
    NSDate *end=[NSDate dateWithTimeIntervalSinceNow:5.5];
    while (!s.suggestedWord && end.timeIntervalSinceNow>0)
        [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];
    CHECK([before[0] isEqual:@"邮箱"] && [s.suggestedWord isEqual:@"油箱"]);
    CHECK([s.choices[1].text isEqual:@"油箱"]);
    CHECK(press(s,host,@"\t",48,0) && [host.document isEqual:@"汽车油箱"]);
    [s leave]; [defaults removePersistentDomainForName:suite];
    [[NSFileManager defaultManager] removeItemAtPath:dir error:nil];
    puts("PASS: two live compositions, verified context, stable first candidate and Tab → 汽车油箱.");
    return 0;
}

int RWEvaluate(NSString *dataDir,NSString *file,NSString *model,BOOL offline,BOOL native) {
    NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    CHECK([RWEngine startWithData:dataDir user:dir]);
    RWLearning *learning=[[RWLearning alloc] initWithPath:[dir stringByAppendingPathComponent:@"eval.sqlite3"]];
    NSString *suite=[@"test.rimewhale.eval." stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *defaults=[[NSUserDefaults alloc] initWithSuiteName:suite];
    [defaults setBool:NO forKey:RWJevEnabled];
    BOOL solo=native && [model isEqual:@"@nova-only"];
    BOOL nova=solo || (native && [model isEqual:@"@nova"]);
    [defaults setBool:solo forKey:@"novaOnly"];
    [defaults setBool:nova forKey:@"novaEnabled"];
    BOOL apple=native && [model isEqual:RWAppleModelID];
    [defaults setBool:apple forKey:@"appleModelEnabled"];
    [defaults setBool:native && !apple && !nova forKey:@"pg200Enabled"];
    [defaults setBool:YES forKey:@"pg200AutoFirst"];
    RWTestHost *host=[RWTestHost new];
    RWSession *s=[[RWSession alloc] initWithClient:(id)host learning:learning panel:nil defaults:defaults];
    RWReranker *ranker=[RWReranker new];
    NSString *input=[NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:nil];
    CHECK(input.length);
    for (NSString *line in [input componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        if (!line.length) continue;
        @autoreleasepool {
            NSDictionary *row=[NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
            CHECK([row[@"pinyin"] isKindOfClass:NSString.class] && [row[@"context"] isKindOfClass:NSString.class]);
            [s setTraditional:[row[@"traditional"] boolValue]];
            double start=NSProcessInfo.processInfo.systemUptime;
            if (native) {
                [host.document setString:row[@"context"]];
                host.selectedRange=NSMakeRange(host.document.length,0);
            }
            NSMutableArray *keyMs=[NSMutableArray array];
            NSString *code=row[@"pinyin"];
            for (NSUInteger i=0;i<code.length;i++) {
                double keyStart=NSProcessInfo.processInfo.systemUptime;
                press(s,host,[code substringWithRange:NSMakeRange(i,1)],0,0);
                [keyMs addObject:@(1000*(NSProcessInfo.processInfo.systemUptime-keyStart))];
            }
            double lastKey=NSProcessInfo.processInfo.systemUptime;
            NSArray *baseline=s.choices;
            NSArray *all=[baseline valueForKey:@"text"] ?: @[];
            CHECK(all.count);
            NSArray *choices=[all subarrayWithRange:NSMakeRange(0,MIN(s.modelCandidateLimit,all.count))];
            NSMutableDictionary *out=[row mutableCopy];
            out[@"candidates"]=choices; out[@"base"]=choices[0]; out[@"all"]=all;
            out[@"base_ms"]=@(1000*(lastKey-start)); out[@"key_ms"]=keyMs;
            if (native && [row[@"context"] length] && choices.count>1) {
                while (((!s.pg200Finished && ((!apple && !nova) || (!solo && [RWPG200 installed]))) || (apple && !s.appleFinished) || (nova && !s.novaFinished)) && NSProcessInfo.processInfo.systemUptime-lastKey<(apple ? 12 : 3))
                    [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.001]];
                out[@"model_ms"]=@(1000*(NSProcessInfo.processInfo.systemUptime-lastKey));
                CHECK(nova ? (s.novaFinished && !s.novaUnavailable) : apple ? s.appleFinished : s.pg200Result!=nil);
                if (s.suggestedWord) out[@"suggestion"]=s.suggestedWord;
                else out[@"abstained"]=@YES;
                if (![choices[0] isEqual:s.choices.firstObject.text]) out[@"promoted"]=s.choices.firstObject.text;
                out[@"displayed_pair"]=[[s.choices subarrayWithRange:NSMakeRange(0,2)] valueForKey:@"text"];
                out[@"displayed_top3"]=[[s.choices subarrayWithRange:NSMakeRange(0,MIN(3,s.choices.count))] valueForKey:@"text"];
                out[@"margin"]=@(s.pg200Result.margin); out[@"lead"]=@(s.pg200Result.lead);
            }
            if (native && row[@"cloud_fixture"]) {
                NSDictionary *cloud=row[@"cloud_fixture"];
                NSArray *sent=[all subarrayWithRange:NSMakeRange(0,MIN(RWModelCandidateLimit,all.count))];
                CHECK([sent isEqual:cloud[@"candidates"]] && [row[@"context"] isEqual:cloud[@"context"]]);
                if (cloud[@"suggestion"]) {
                    NSUInteger n=[sent indexOfObject:cloud[@"suggestion"]]; CHECK(n!=NSNotFound);
                    BOOL lead=RWJevShouldPromote((NSInteger)n,[cloud[@"confidence"] doubleValue],[cloud[@"probability"] doubleValue]);
                    [s applyIndex:(NSInteger)n baseline:baseline alternative:YES mayLead:lead];
                }
                out[@"replay_top3"]=[[s.choices subarrayWithRange:NSMakeRange(0,MIN(3,s.choices.count))] valueForKey:@"text"];
            }
            NSMutableArray *eligible=[NSMutableArray array];
            for (NSUInteger i=1;!native && i<choices.count;i++) {
                if ([s canPromoteCandidateAtIndex:i]) [eligible addObject:choices[i]];
            }
            if (!native) out[@"auto_first_eligible"]=eligible;
            NSString *context=row[@"context"];
            if (context.length>48) context=[context substringWithRange:[context rangeOfComposedCharacterSequencesForRange:NSMakeRange(context.length-48,48)]];
            out[@"model_context"]=context;
            if (offline && choices.count>1 && context.length) {
                start=NSProcessInfo.processInfo.systemUptime;
                RWOffline *grammar=[RWOffline installedModel]; CHECK(grammar);
                NSInteger n=[grammar suggestion:choices context:context traditional:s.traditional];
                out[@"model_ms"]=@(1000*(NSProcessInfo.processInfo.systemUptime-start));
                if (n==NSNotFound) out[@"abstained"]=@YES;
                else out[@"suggestion"]=choices[n];
            } else if (!native && model.length && choices.count>1 && context.length) {
                __block NSInteger index=-1;
                start=NSProcessInfo.processInfo.systemUptime;
                [ranker request:choices code:row[@"pinyin"] context:context model:model completion:^(NSInteger n){ index=n; }];
                NSDate *end=[NSDate dateWithTimeIntervalSinceNow:[model isEqual:RWAppleModelID] ? 12 : 6];
                while (index<0 && end.timeIntervalSinceNow>0)
                    [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];
                out[@"model_ms"]=@(1000*(NSProcessInfo.processInfo.systemUptime-start));
                if (ranker.rankUnavailable) out[@"model_unavailable"]=@YES;
                else if (index==NSNotFound) out[@"abstained"]=@YES;
                else if (index>=0) out[@"suggestion"]=choices[index];
                else out[@"model_unavailable"]=@YES;
            }
            if (nova && out[@"promoted"]) {
                CHECK(press(s,host,@" ",49,0));
                CHECK([host.document isEqual:[row[@"context"] stringByAppendingString:out[@"promoted"]]]);
                out[@"space_verified"]=@YES;
            }
            NSData *encoded=[NSJSONSerialization dataWithJSONObject:out options:0 error:nil];
            CHECK(encoded); fwrite(encoded.bytes,1,encoded.length,stdout); fputc('\n',stdout); fflush(stdout);
            [s cancel];
        }
    }
    [ranker close]; [defaults removePersistentDomainForName:suite];
    [[NSFileManager defaultManager] removeItemAtPath:dir error:nil];
    return 0;
}

// NSTextView supplies the marked text and caret behavior of a native Cocoa editor.
@interface RWNativeEditor : NSTextView
@property BOOL suppressCaret;
@property NSRect caret, fallbackRect;
@property NSUInteger lastCaretIndex;
@end
@implementation RWNativeEditor
- (NSInteger)length { return (NSInteger)self.string.length; }
- (NSString *)bundleIdentifier { return @"test.rimewhale.nativeeditor"; }
- (void)setMarkedText:(id)text selectionRange:(NSRange)selection replacementRange:(NSRange)replacement {
    [self setMarkedText:text selectedRange:selection replacementRange:replacement];
}
- (NSRect)firstRectForCharacterRange:(NSRange)range actualRange:(NSRangePointer)actualRange {
    if (actualRange) *actualRange=range;
    return self.fallbackRect;
}
- (NSDictionary *)attributesForCharacterIndex:(NSUInteger)index lineHeightRectangle:(NSRect *)rect {
    self.lastCaretIndex=index;
    if (rect) *rect=self.suppressCaret ? NSZeroRect : self.caret;
    return @{};
}
@end

static NSPanel *visibleModeHint(NSString *name) {
    for (NSWindow *w in NSApp.windows) {
        if (!w.isVisible || ![w.identifier isEqual:@"RimeWhaleModeHint"]) continue;
        for (NSView *v in w.contentView.subviews)
            if ([v isKindOfClass:NSTextField.class] && [[(NSTextField *)v stringValue] isEqual:name]) return (NSPanel *)w;
    }
    return nil;
}

int RWNativeTest(RWLearning *learning) {
    RWNativeEditor *editor=[[RWNativeEditor alloc] initWithFrame:NSMakeRect(0,0,480,200)];
    editor.caret=NSMakeRect(120,300,1,18);
    NSString *suite=[@"test.rimewhale.native." stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *defaults=[[NSUserDefaults alloc] initWithSuiteName:suite];
    [defaults setBool:NO forKey:RWJevEnabled];
    RWPanel *candidates=[RWPanel new];
    RWSession *session=[[RWSession alloc] initWithClient:(id)editor learning:learning panel:candidates defaults:defaults];
    BOOL (^sendKey)(NSString *,unsigned short)=^BOOL(NSString *c,unsigned short key){
        NSEvent *event=[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0 context:nil characters:c charactersIgnoringModifiers:c isARepeat:NO keyCode:key];
        return [session handle:event];
    };
    NSString *input=@"ganj";
    for (NSUInteger i=0;i<input.length;i++) CHECK(sendKey([input substringWithRange:NSMakeRange(i,1)],0));
    CHECK(editor.hasMarkedText && [editor.string isEqual:input]);
    NSButton *pick=nil, *settings=nil;
    NSPanel *panel=nil;
    for (NSWindow *window in NSApp.windows) {
        if (![window isKindOfClass:NSPanel.class] || !window.isVisible) continue;
        panel=(NSPanel *)window;
        for (NSView *v in window.contentView.subviews) {
            if ([v isKindOfClass:NSButton.class] && [[(NSButton *)v accessibilityLabel] isEqual:@"鲸输入法设置"]) settings=(NSButton *)v;
            if ([v isKindOfClass:NSButton.class] && [[(NSButton *)v accessibilityLabel] hasSuffix:@"感觉"]) pick=(NSButton *)v;
        }
    }
    CHECK(pick && pick.tag==0);
    CHECK(settings.enabled && settings.action && [settings.target respondsToSelector:settings.action]);
    [pick performClick:nil];
    CHECK(!editor.hasMarkedText && [editor.string isEqual:@"感觉"]);
    CHECK(panel.isVisible); CGFloat anchor=NSMinX(panel.frame);
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.1]];
    CHECK(panel.isVisible && sendKey(@"",53) && !panel.isVisible && [editor.string isEqual:@"感觉"]);
    for (NSString *c in @[@"j",@"i",@"n",@"t",@"i",@"a",@"n"]) CHECK(sendKey(c,0));
    CHECK(sendKey(@" ",49) && [editor.string hasSuffix:@"今天"] && panel.isVisible);
    CHECK(sendKey(@"",48) && [editor.string hasSuffix:@"今天天气"] && panel.isVisible);
    NSButton *continued=nil;
    for (NSView *v in panel.contentView.subviews)
        if ([v isKindOfClass:NSButton.class] && [[(NSButton *)v accessibilityLabel] isEqual:@"1 很好"]) continued=(NSButton *)v;
    CHECK(continued); [continued performClick:nil];
    CHECK([editor.string hasSuffix:@"今天天气很好"] && !editor.hasMarkedText && panel.isVisible);
    CHECK(sendKey(@"",53) && !panel.isVisible && [editor.string hasSuffix:@"今天天气很好"]);
    for (NSString *c in @[@"k",@"u",@"a",@"i",@"d",@"i"]) CHECK(sendKey(c,0));
    CHECK(sendKey(@" ",49) && [editor.string hasSuffix:@"快递"] && panel.isVisible);
    CHECK(sendKey(@"2",19) && [editor.string hasSuffix:@"快递小哥"] && panel.isVisible);
    CHECK(sendKey(@"",53) && !panel.isVisible);
    puts("PASS: native continuation persists, Tab, click and number selection, Esc preserves committed text.");
    editor.suppressCaret=YES;
    NSEvent *next=[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0
                              windowNumber:0 context:nil characters:@"n" charactersIgnoringModifiers:@"n" isARepeat:NO keyCode:45];
    CHECK([session handle:next] && panel.isVisible && NSMinX(panel.frame)==anchor);
    [session cancel];
    if ([RWPG200 installed]) {
        [defaults setBool:YES forKey:@"pg200Enabled"]; [defaults setBool:YES forKey:@"pg200AutoFirst"];
        NSString *prefix=@"课程同时涉及物理与化学";
        [editor setString:prefix]; [editor setSelectedRange:NSMakeRange(prefix.length,0)];
        input=@"lihua";
        for (NSUInteger i=0;i<input.length;i++) CHECK(sendKey([input substringWithRange:NSMakeRange(i,1)],0));
        NSDate *until=[NSDate dateWithTimeIntervalSinceNow:2];
        while (!session.pg200Finished && until.timeIntervalSinceNow>0)
            [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
        CHECK([session.choices.firstObject.text isEqual:@"理化"]);
        CHECK(sendKey(@" ",49) && [editor.string isEqual:[prefix stringByAppendingString:@"理化"]]);
        puts("PASS: native NSTextView host context, PG200 promotion, and Space commit.");
    }
    [session cancel]; [editor setString:@""]; [editor setSelectedRange:NSMakeRange(0,0)];
    input=@"zidong";
    for (NSUInteger i=0;i<input.length;i++) CHECK(sendKey([input substringWithRange:NSMakeRange(i,1)],0));
    CHECK(sendKey(@" ",49) && [editor.string isEqual:@"自动"]);
    [editor setSelectedRange:NSMakeRange(0,2)];
    CHECK(!sendKey(@"",51)); [editor deleteBackward:nil];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    CHECK(!editor.string.length);
    for (NSUInteger i=0;i<input.length;i++) CHECK(sendKey([input substringWithRange:NSMakeRange(i,1)],0));
    CHECK([session.choices.firstObject.text isEqual:@"自动"] && session.choices.firstObject.disfavored);
    puts("PASS: native NSTextView selection deletion lowers confidence without losing the default.");
    [session cancel]; [editor setString:@""]; [editor setSelectedRange:NSMakeRange(0,0)];
    [defaults setInteger:5 forKey:@"languageShortcutV2"];
    [session setMode:RWAuto];
    for (NSString *c in @[@"n",@"i",@"h",@"a",@"o"]) CHECK(sendKey(c,0));
    flags(session,56,NSEventModifierFlagShift); [session commitComposition]; flags(session,56,0);
    CHECK([editor.string isEqual:@"你好"] && !editor.hasMarkedText && session.mode==RWEnglish);
    for (NSString *c in @[@"a",@"p",@"p"]) CHECK(sendKey(c,0));
    flags(session,60,NSEventModifierFlagShift); flags(session,60,0);
    CHECK([editor.string isEqual:@"你好app"] && !editor.hasMarkedText && session.mode==RWAuto);
    puts("PASS: native marked text commits once across Shift transitions and a host commit.");
    [editor setString:@""]; [editor setSelectedRange:NSMakeRange(0,0)];
    for (NSString *c in @[@"h",@"e",@"l",@"l",@"o"]) CHECK(sendKey(c,0));
    CHECK(sendKey(@" ",49) && [editor.string isEqual:@"hello"]);
    flags(session,56,NSEventModifierFlagShift); flags(session,56,0);
    for (NSString *c in @[@"a",@"p",@"p",@"l",@"e"]) CHECK(sendKey(c,0));
    CHECK(sendKey(@" ",49) && [editor.string isEqual:@"helloapple "] && !editor.hasMarkedText);
    CHECK(sendKey(@",",43) && [editor.string isEqual:@"helloapple,"]);
    for (NSString *c in @[@"t",@"e",@"h"]) CHECK(sendKey(c,0));
    CHECK([session.choices.firstObject.text isEqual:@"teh"] && panel.isVisible);
    CHECK(sendKey(@" ",49) && [editor.string isEqual:@"helloapple,teh "] && !editor.hasMarkedText);
    for (NSString *c in @[@"t",@"e",@"h"]) CHECK(sendKey(c,0));
    CHECK(sendKey(@"\r",36) && [editor.string isEqual:@"helloapple,teh teh"] && !editor.hasMarkedText && !panel.isVisible);
    puts("PASS: native Smart English preserves literal spelling, Space adds a separator and Return does not.");
    for (NSString *c in @[@"p",@"r",@"o"]) CHECK(sendKey(c,0));
    CHECK(sendKey(@".",47) && [editor.string hasSuffix:@"pro"]);
    CHECK(sendKey(@"a",0) && sendKey(@"i",0) && [editor.string hasSuffix:@"pro.ai"]);
    CHECK(sendKey(@"\r",36) && [editor.string hasSuffix:@"pro.ai"] && !editor.hasMarkedText);
    puts("PASS: native paging followed by letters preserves the spelling and period.");
    flags(session,59,NSEventModifierFlagControl); flags(session,60,RWDirectTap);
    flags(session,59,NSEventModifierFlagShift); flags(session,60,0);
    CHECK(session.mode==RWEnglishDirect && !sendKey(@"a",0) && !editor.hasMarkedText);
    flags(session,56,NSEventModifierFlagShift); flags(session,62,RWDirectTap);
    flags(session,56,NSEventModifierFlagControl); flags(session,62,0);
    CHECK(session.mode==RWEnglish);
    puts("PASS: native auto vs smart English spacing, punctuation, direct mode and Ctrl+Shift return.");
    editor.suppressCaret=NO;
    NSRect screen=NSScreen.mainScreen.visibleFrame;
    editor.caret=NSMakeRect(floor(NSMidX(screen)),floor(NSMidY(screen)),1,18);
    NSWindow *keyWindow=NSApp.keyWindow;
    NSString *before=editor.string.copy;
    flags(session,56,NSEventModifierFlagShift); flags(session,56,0);
    CHECK(editor.selectedRange.location>0 && editor.lastCaretIndex==0);
    NSPanel *hint=visibleModeHint(@"中英自动");
    CHECK(hint && hint.ignoresMouseEvents && !hint.isKeyWindow && NSApp.keyWindow==keyWindow);
    CHECK(NSMinX(hint.frame)==NSMinX(editor.caret) && NSMaxY(hint.frame)==NSMinY(editor.caret)-4);
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.4]];
    editor.caret=NSMakeRect(NSMaxX(screen)-2,NSMinY(screen)+1,1,18);
    flags(session,59,NSEventModifierFlagControl); flags(session,56,RWDirectTap);
    flags(session,56,NSEventModifierFlagControl); flags(session,59,0);
    CHECK(visibleModeHint(@"英文直通")==hint && !visibleModeHint(@"中英自动"));
    CHECK(NSContainsRect(screen,hint.frame) && NSMinY(hint.frame)>=NSMaxY(editor.caret));
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.55]];
    CHECK(hint.isVisible && [before isEqual:editor.string]);
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.48]];
    CHECK(!hint.isVisible);
    [session setMode:RWEnglishDirect]; CHECK(!hint.isVisible);
    editor.suppressCaret=YES;
    [session setMode:RWEnglish];
    CHECK(visibleModeHint(@"智能英文")==hint && NSMinY(hint.frame)>=NSMaxY(editor.caret));
    CHECK(sendKey(@"a",0) && !hint.isVisible && panel.isVisible);
    [session cancel]; editor.fallbackRect=NSMakeRect(floor(NSMidX(screen)),floor(NSMidY(screen)),1,18);
    [session setMode:RWAuto]; CHECK(hint.isVisible && NSMinX(hint.frame)==NSMinX(editor.fallbackRect));
    [session leave]; CHECK(!hint.isVisible);
    puts("PASS: three nonactivating mode hints, caret fallback, screen edges, rapid switches, timeout, candidates and focus loss.");
    [defaults removePersistentDomainForName:suite];
    NSArray *sample=@[@"把",@"瘪",@"焱",@"劓",@"瘩",@"混",@"候选词",@"Apple",@"第九"];
    for (NSUInteger focus=0; focus<sample.count; focus+=4) {
        __block NSInteger chosen=-1; __block BOOL translated=NO;
        [candidates show:sample details:@[@"",@"",@"",@"",@"",@"",@"candidate",@"苹果",@""] translations:[NSIndexSet indexSetWithIndex:6]
                highlight:focus info:@"TypeSafe Jev + 本机 PG200    繁    ba    1/2" caret:NSMakeRect(180,540,1,18)
                click:^(NSUInteger row, BOOL translate){chosen=row; translated=translate;}];
        [panel.contentView layoutSubtreeIfNeeded];
        NSMutableDictionary *columns=[NSMutableDictionary dictionary];
        NSUInteger count=0;
        for (NSView *row in panel.contentView.subviews) {
            for (NSView *field in row.subviews) {
                if (![@[@"candidateNumber",@"candidateWord"] containsObject:field.identifier ?: @""]) continue;
                NSRect rect=[field convertRect:field.bounds toView:panel.contentView];
                NSNumber *last=columns[field.identifier];
                CHECK(!last || last.doubleValue==NSMinX(rect));
                columns[field.identifier]=@(NSMinX(rect)); count++;
                NSPoint p=NSMakePoint(NSMinX(rect)+6,NSMidY(rect));
                CHECK([panel.contentView hitTest:p]==row);
            }
            if ([row isKindOfClass:NSButton.class] && [(NSButton *)row tag]==6 && [[(NSButton *)row title] isEqual:@"candidate"])
                [(NSButton *)row performClick:nil];
        }
        CHECK(count==2*sample.count && columns.count==2 && chosen==6 && translated);
        if (!focus && getenv("RIMEWHALE_PANEL_PREVIEW")) {
            NSView *view=panel.contentView;
            NSBitmapImageRep *rep=[view bitmapImageRepForCachingDisplayInRect:view.bounds];
            [view cacheDisplayInRect:view.bounds toBitmapImageRep:rep];
            [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:@(getenv("RIMEWHALE_PANEL_PREVIEW")) atomically:YES];
        }
    }
    [candidates hide];
    puts("PASS: nine aligned number and word columns, highlights 1/5/9, row and translation hit targets.");
    puts("PASS: IMKServer created, NSTextView marked text, visible candidate panel and click-to-commit.");
    return 0;
}

// Intercept the production HTTPS request inside URLSession; no external traffic.
@interface RWFixtureKeyStore : RWJevKeyStore
@property(copy) NSString *fixtureKey;
@end
@implementation RWFixtureKeyStore
- (NSString *)readKey:(OSStatus *)status { if (status) *status=errSecSuccess; return self.fixtureKey; }
@end
static NSURLRequest *fixtureRequest;
static NSUInteger fixtureCount;
static NSInteger fixtureStatus;
static NSString *fixtureChoice;
static NSNumber *fixtureConfidence;
@interface RWFixtureProtocol : NSURLProtocol @end
@implementation RWFixtureProtocol
+ (BOOL)canInitWithRequest:(NSURLRequest *)request { return YES; }
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request { return request; }
- (void)startLoading {
    @synchronized(RWFixtureProtocol.class) { fixtureCount++; fixtureRequest=self.request; }
    NSMutableDictionary *word=[@{@"type":@"choice",@"choice":fixtureChoice} mutableCopy];
    if (fixtureConfidence) {
        word[@"confidence"]=fixtureConfidence; word[@"probabilities"]=@{fixtureChoice:fixtureConfidence};
    }
    NSDictionary *answer=@{@"answers":@{@"word":word}};
    NSData *data=[NSJSONSerialization dataWithJSONObject:answer options:0 error:nil];
    NSHTTPURLResponse *response=[[NSHTTPURLResponse alloc] initWithURL:self.request.URL statusCode:fixtureStatus HTTPVersion:@"HTTP/1.1" headerFields:nil];
    [self.client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    [self.client URLProtocol:self didLoadData:data]; [self.client URLProtocolDidFinishLoading:self];
}
- (void)stopLoading {}
@end
static void spin(NSTimeInterval seconds) {
    NSDate *end=[NSDate dateWithTimeIntervalSinceNow:seconds];
    while (end.timeIntervalSinceNow>0)
        [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.015]];
}
static NSDictionary *bodyOfRequest(NSURLRequest *req) {
    NSData *data=req.HTTPBody;
    if (!data && req.HTTPBodyStream) {
        NSInputStream *stream=req.HTTPBodyStream; [stream open];
        NSMutableData *bytes=[NSMutableData data]; uint8_t block[1024]; NSInteger n;
        while ((n=[stream read:block maxLength:sizeof(block)])>0) [bytes appendBytes:block length:n];
        [stream close]; data=bytes;
    }
    return data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
}
int RWJevTests(NSString *dataDir) {
    NSURLSessionConfiguration *config=NSURLSessionConfiguration.ephemeralSessionConfiguration;
    config.protocolClasses=@[RWFixtureProtocol.class];
    RWFixtureKeyStore *direct=[RWFixtureKeyStore new];
    direct.fixtureKey=@"fixture-only";
    RWJev *jev=[[RWJev alloc] initWithConfiguration:config typeSafeStore:direct];
    NSArray *words=@[@"邮箱",@"油箱"]; __block NSInteger outcome=-1;
    BOOL (^allow)(void)=^BOOL{return YES;};
    void (^result)(NSInteger)=^(NSInteger n){outcome=n;};
    fixtureStatus=200; fixtureChoice=@"w1"; fixtureCount=0;
    [jev request:words code:@"youxiang" context:@"汽车" provider:RWJevTypeSafe maySend:allow completion:result];
    spin(0.65); CHECK(outcome==1 && fixtureCount==1);
    CHECK([fixtureRequest.URL.absoluteString isEqual:@"https://api.typesafe.ai/v1/systemone"]);
    CHECK([[fixtureRequest valueForHTTPHeaderField:@"Authorization"] isEqual:@"Bearer fixture-only"]);
    NSDictionary *body=bodyOfRequest(fixtureRequest);
    CHECK([body[@"model"] isEqual:@"jev-latest"] && [body[@"state"][@"上文"] isEqual:@"汽车"]);
    CHECK([body[@"questions"][@"word"][@"criteria"][@"w1"] isEqual:@"油箱"]);
    outcome=-1;
    double startHit=NSProcessInfo.processInfo.systemUptime;
    [jev request:words code:@"youxiang" context:@"汽车" provider:RWJevTypeSafe maySend:allow completion:result];
    while (outcome==-1 && NSProcessInfo.processInfo.systemUptime-startHit<0.3) spin(0.001);
    CHECK(outcome==1 && fixtureCount==1);
    printf("Verified identical Jev query, one transport call across two requests, warm %.2f ms.\n",1000*(NSProcessInfo.processInfo.systemUptime-startHit));
    outcome=-1;
    [jev request:words code:@"youxiang" context:@"汽车" provider:RWJevTypeSafe maySend:^BOOL{return NO;} completion:result];
    spin(0.01); CHECK(outcome==-1 && fixtureCount==1);
    NSArray *reordered=@[@"油箱",@"邮箱"]; fixtureChoice=@"w0";
    [jev request:reordered code:@"youxiang" context:@"汽车" provider:RWJevTypeSafe maySend:allow completion:result];
    spin(0.35); CHECK(outcome==0 && fixtureCount==2);
    [jev clearCache]; fixtureChoice=@"none"; outcome=-1;
    [jev request:words code:@"youxiang" context:@"汽车" provider:RWJevTypeSafe maySend:allow completion:result];
    spin(0.5); CHECK(outcome==NSNotFound);
    fixtureChoice=@"w99"; outcome=-1;
    [jev request:words code:@"youxiang" context:@"汽车" provider:RWJevTypeSafe maySend:allow completion:result];
    spin(0.5); CHECK(outcome==-1 && jev.lastIssue.length);
    [jev settingsChanged]; fixtureStatus=401;
    [jev request:words code:@"youxiang" context:@"汽车" provider:RWJevTypeSafe maySend:allow completion:result];
    spin(0.5); CHECK(outcome==-1 && [jev.lastIssue containsString:@"密钥"]);
    NSUInteger before=fixtureCount;
    [jev request:words code:@"youxiang" context:@"汽车" provider:RWJevTypeSafe maySend:allow completion:result];
    spin(0.3); CHECK(fixtureCount==before);
    [jev settingsChanged]; fixtureStatus=200;
    NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    CHECK([RWEngine startWithData:dataDir user:dir]);
    CHECK(!setenv("RIMEWHALE_STATS_DIR",dir.fileSystemRepresentation,1));
    NSString *suite=[@"test.rimewhale.jev." stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *d=[[NSUserDefaults alloc] initWithSuiteName:suite];
    [d setBool:NO forKey:RWJevEnabled]; [d setBool:NO forKey:@"privateMode"]; [d setObject:@"" forKey:@"ollamaModel"];
    RWTestHost *h=[RWTestHost new];
    RWSession *s=[[RWSession alloc] initWithClient:(id)h learning:nil panel:nil defaults:d jev:jev];
    type(s,h,@"qiche"); CHECK(choose(s,h,@"汽车")); type(s,h,@"youxiang"); spin(0.3);
    CHECK(fixtureCount==before && [s.suggestedWord isEqual:@"油箱"]);
    [s cancel];
    [d setBool:YES forKey:RWJevEnabled];
    CHECK(RWActiveJevProvider(d)==RWJevTypeSafe); // settings from 0.2.0
    [d setBool:YES forKey:RWModelStatsEnabled];
    [NSNotificationCenter.defaultCenter postNotificationName:RWModelSettingsChanged object:d];
    type(s,h,@"qiche"); CHECK(choose(s,h,@"汽车")); type(s,h,@"youxiang");
    NSUInteger oil=[[s.choices valueForKey:@"text"] indexOfObject:@"油箱"]; CHECK(oil<16);
    fixtureChoice=[NSString stringWithFormat:@"w%lu",(unsigned long)oil];
    spin(0.5); CHECK(fixtureCount==before+1 && [s.suggestedWord isEqual:@"油箱"]);
    CHECK([s.choices.firstObject.text isEqual:@"邮箱"]);
    CHECK(press(s,h,@"\t",48,0) && [h.document hasSuffix:@"汽车油箱"]);
    NSDictionary *jevMetrics=RWModelStats.summary[@"TypeSafe Jev"];
    CHECK([jevMetrics[@"calls"] intValue]==1 && [jevMetrics[@"hit"] intValue]==1 && [jevMetrics[@"ms"] doubleValue]>=0);
    NSString *log=[NSString stringWithContentsOfURL:RWModelStats.logURL encoding:NSUTF8StringEncoding error:nil];
    for (NSString *private in @[@"油箱",@"汽车",@"youxiang",@"fixture-only"]) CHECK(![log containsString:private]);
    before=fixtureCount;
    type(s,h,@"qiche"); [s setPrivate:YES]; spin(0.3); CHECK(fixtureCount==before);
    type(s,h,@"qiche"); CHECK(choose(s,h,@"汽车")); type(s,h,@"youxiang"); spin(0.3);
    CHECK(fixtureCount==before && !s.suggestedWord);
    [s setPrivate:NO]; type(s,h,@"qiche"); CHECK(choose(s,h,@"汽车")); type(s,h,@"youxiang");
    [s cancel]; spin(0.3); CHECK(fixtureCount==before);
    // Change provider before the debounce expires. Text already composed for the old route stays local.
    type(s,h,@"qiche"); CHECK(choose(s,h,@"汽车")); type(s,h,@"youxiang");
    RWSetJevProvider(d,RWJevOff); spin(0.3); CHECK(fixtureCount==before);
    [s cancel];
    NSUserDefaults *reopened=[[NSUserDefaults alloc] initWithSuiteName:suite];
    CHECK(RWActiveJevProvider(reopened)==RWJevOff);
    [s cancel]; direct.fixtureKey=nil; RWSetJevProvider(d,RWJevTypeSafe);
    type(s,h,@"qiche"); CHECK(choose(s,h,@"汽车")); type(s,h,@"youxiang");
    spin(0.45); CHECK(fixtureCount==before && [jev.lastIssue containsString:@"密钥"]);
    CHECK(!s.suggestedWord && [s.choices.firstObject.text isEqual:@"邮箱"]);
    CHECK(press(s,h,@" ",49,0) && [h.document hasSuffix:@"汽车邮箱"]);
    [jev settingsChanged]; direct.fixtureKey=@"fixture-only"; fixtureStatus=402; outcome=-1;
    [jev request:words code:@"youxiang" context:@"汽车" provider:RWJevTypeSafe maySend:allow completion:result];
    spin(0.5); CHECK(outcome==-1 && [jev.lastIssue containsString:@"TypeSafe"]);
    before=fixtureCount;
    [jev request:words code:@"youxiang" context:@"汽车" provider:RWJevTypeSafe maySend:allow completion:result];
    spin(0.3); CHECK(fixtureCount==before);
    [s cancel]; [d setObject:@"qwen3.8:latest" forKey:@"ollamaModel"]; RWSetJevProvider(d,RWJevOff);
    CHECK([RWModelStatus(d) isEqual:@"本地 LLM"]);
    RWSetJevProvider(d,RWJevTypeSafe); fixtureStatus=200; fixtureConfidence=@0.95;
    CHECK([RWModelStatus(d) containsString:@"TypeSafe"]);
    type(s,h,@"qiche"); CHECK(choose(s,h,@"汽车")); type(s,h,@"youxiang");
    spin(0.6); CHECK([s.choices.firstObject.text isEqual:@"油箱"]);
    CHECK(press(s,h,@" ",49,0) && [h.document hasSuffix:@"汽车油箱"]);
    [s leave];
    // Even a highly confident Jev response should offer Tab beside a learned first.
    RWLearning *habits=[[RWLearning alloc] initWithPath:[dir stringByAppendingPathComponent:@"jev-habits.sqlite3"]];
    for (int i=0;i<2;i++) [habits accept:@"邮箱" code:@"youxiang" script:NO cue:@"汽车" explicit:YES generated:NO oldWord:nil oldCode:nil deletionDebit:0];
    s=[[RWSession alloc] initWithClient:(id)h learning:habits panel:nil defaults:d jev:jev];
    type(s,h,@"qiche"); CHECK(choose(s,h,@"汽车")); type(s,h,@"youxiang");
    oil=[[s.choices valueForKey:@"text"] indexOfObject:@"油箱"]; CHECK(oil<16);
    fixtureChoice=[NSString stringWithFormat:@"w%lu",(unsigned long)oil];
    spin(0.6);
    CHECK(s.choices.firstObject.habitual && [s.choices.firstObject.text isEqual:@"邮箱"] && [s.suggestedWord isEqual:@"油箱"]);
    CHECK(press(s,h,@"\t",48,0) && [h.document hasSuffix:@"汽车油箱"]);
    if ([RWPG200 installed]) {
        [s leave]; [d setBool:YES forKey:@"jevWithPG200"]; [d setBool:YES forKey:@"pg200AutoFirst"];
        RWJev *hybridJev=[[RWJev alloc] initWithConfiguration:config typeSafeStore:direct];
        RWSession *hybrid=[[RWSession alloc] initWithClient:(id)h learning:nil panel:nil defaults:d jev:hybridJev];
        fixtureConfidence=@0.80; before=fixtureCount;
        for (int trial=0;trial<2;trial++) {
            [hybrid cancel]; [h.document setString:@"课程同时涉及物理与"]; h.selectedRange=NSMakeRange(h.document.length,0);
            type(hybrid,h,@"huaxue"); CHECK(choose(hybrid,h,@"化学")); type(hybrid,h,@"lihua");
            NSUInteger other=[[hybrid.choices valueForKey:@"text"] indexOfObject:@"礼花"]; CHECK(other<16);
            fixtureChoice=[NSString stringWithFormat:@"w%lu",(unsigned long)other];
            if (!trial) {
                spin(0.14); CHECK(hybrid.pg200Finished && [hybrid.choices.firstObject.text isEqual:@"理化"] && fixtureCount==before);
            }
            spin(0.4); CHECK(fixtureCount==before+1 && [hybrid.choices.firstObject.text isEqual:@"理化"]);
            CHECK([hybrid.choices[1].text isEqual:@"礼花"] && [hybrid.suggestedWord isEqual:@"礼花"]);
            CHECK([bodyOfRequest(fixtureRequest)[@"state"][@"上文"] isEqual:@"化学"]);
            CHECK(press(hybrid,h,@"2",19,0) && [h.document hasSuffix:@"化学礼花"]);
        }
        [hybrid leave]; [hybridJev close];
        puts("PASS: PG200 first, Jev second, stable cold/cached arrival order, verified cloud suffix only and numeric commit.");
    }
    fixtureConfidence=nil;
    [s leave]; [jev close]; [d removePersistentDomainForName:suite];
    [[NSFileManager defaultManager] removeItemAtPath:dir error:nil];
    puts("PASS: direct TypeSafe HTTPS route and auth, 0.2 migration, offline default, Tab commit, abstention, 401/402 backoff, missing API key, private mode and provider-switch cancellation (intercepted transport).");
    return 0;
}
// Text already in the editor is a local-model input, distinct from the
// committed-session suffix permitted for a remote provider.
int RWPG200Tests(NSString *dataDir) {
    NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    CHECK([RWPG200 installed] && [RWEngine startWithData:dataDir user:dir]);
    CHECK(!setenv("RIMEWHALE_STATS_DIR",dir.fileSystemRepresentation,1));
    NSString *suite=[@"test.rimewhale.pg200." stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *d=[[NSUserDefaults alloc] initWithSuiteName:suite];
    [d setBool:YES forKey:RWModelStatsEnabled];
    [d setBool:NO forKey:RWJevEnabled]; [d setBool:YES forKey:@"pg200Enabled"];
    [d setBool:YES forKey:@"pg200AutoFirst"];
    RWTestHost *h=[RWTestHost new];
    NSURLSessionConfiguration *config=NSURLSessionConfiguration.ephemeralSessionConfiguration;
    config.protocolClasses=@[RWFixtureProtocol.class];
    RWFixtureKeyStore *store=[RWFixtureKeyStore new]; store.fixtureKey=@"fixture";
    RWJev *jev=[[RWJev alloc] initWithConfiguration:config typeSafeStore:store];
    RWLearning *habits=[[RWLearning alloc] initWithPath:[dir stringByAppendingPathComponent:@"preferences.sqlite3"]];
    RWSession *s=[[RWSession alloc] initWithClient:(id)h learning:habits panel:nil defaults:d jev:jev];
    [s setTraditional:NO]; [s setMode:RWAuto];
    NSString *prefix=@"课程同时涉及物理与化学";
    void (^compose)(NSString *,NSString *)=^(NSString *context,NSString *code){
        [s cancel]; [h.document setString:context]; h.selectedRange=NSMakeRange(context.length,0); type(s,h,code);
    };
    void (^settle)(void)=^{
        NSDate *until=[NSDate dateWithTimeIntervalSinceNow:2];
        while (!s.pg200Finished && until.timeIntervalSinceNow>0) spin(0.002);
    };
    compose(prefix,@"lihua"); settle();
    CHECK([s.choices.firstObject.text isEqual:@"理化"]);
    CHECK(press(s,h,@" ",49,0) && [h.document isEqual:[prefix stringByAppendingString:@"理化"]]);
    CHECK([RWModelStats.summary[@"PG200"][@"hit"] intValue]==1);
    [d setBool:NO forKey:@"pg200AutoFirst"]; compose(prefix,@"lihua"); settle();
    CHECK([s.choices.firstObject.text isEqual:@"梨花"] && [s.suggestedWord isEqual:@"理化"]);
    CHECK(press(s,h,@"\t",48,0) && [h.document hasSuffix:@"理化"]);
    [d setBool:YES forKey:@"pg200AutoFirst"];
    compose(prefix,@"lihua"); press(s,h,@"",125,0); spin(0.15);
    CHECK(!s.pg200Finished && !s.suggestedWord && [s.choices.firstObject.text isEqual:@"梨花"]);
    compose(prefix,@"lihua"); [h.document replaceCharactersInRange:NSMakeRange(0,1) withString:@"无"]; settle();
    CHECK(!s.suggestedWord && [s.choices.firstObject.text isEqual:@"梨花"]);
    compose([prefix stringByAppendingString:@"\n"],@"lihua"); spin(0.1); CHECK(!s.pg200Finished && !s.suggestedWord);
    [s setPrivate:YES]; compose(prefix,@"lihua"); spin(0.1); CHECK(!s.pg200Finished && !s.suggestedWord);
    [s setPrivate:NO]; compose(prefix,@"lihua"); NSUInteger sent=fixtureCount;
    RWSetJevProvider(d,RWJevTypeSafe); spin(0.35);
    CHECK(!s.pg200Finished && !s.suggestedWord && fixtureCount==sent);
    RWSetJevProvider(d,RWJevOff);
    for (int n=0;n<2;n++) [habits accept:@"梨花" code:@"lihua" script:NO cue:nil explicit:YES generated:NO oldWord:nil oldCode:nil deletionDebit:0];
    compose(prefix,@"lihua"); settle();
    CHECK([s.choices.firstObject.text isEqual:@"梨花"] && s.choices.firstObject.habitual && [s.suggestedWord isEqual:@"理化"]);
    [s setTraditional:YES]; compose(@"課程同時涉及物理與化學",@"lihua"); settle();
    CHECK([s.choices.firstObject.text isEqual:@"理化"] && s.pg200Result);
    [s leave]; [d removePersistentDomainForName:suite];
    [[NSFileManager defaultManager] removeItemAtPath:dir error:nil];
    puts("PASS: real PG200 in process, native host context, Space and Tab, traditional text, deliberate habits, navigation, host edit, paragraph boundary, private mode, and no host text sent on switching to Jev.");
    return 0;
}
int RWKeyTest(void) {
    NSString *service=[@"test.rimewhale." stringByAppendingString:NSUUID.UUID.UUIDString];
    RWJevKeyStore *store=[[RWJevKeyStore alloc] initWithService:service provider:RWJevTypeSafe];
    @try {
        OSStatus status=errSecSuccess;
        CHECK([store saveKey:@"synthetic-fixture-A"]==errSecSuccess);
        CHECK([[store readKey:&status] isEqual:@"synthetic-fixture-A"] && status==errSecSuccess);
        CHECK([store saveKey:@"synthetic-fixture-B"]==errSecSuccess);
        CHECK([[store readKey:&status] isEqual:@"synthetic-fixture-B"]);
        CHECK([store removeKey]==errSecSuccess);
        CHECK(![store readKey:&status] && status==errSecItemNotFound);
    } @finally { [store removeKey]; }
    puts("PASS: macOS Keychain add, read, update and delete with a unique temporary synthetic credential.");
    return 0;
}
