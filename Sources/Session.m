#import "Session.h"
#import "Continuations.h"
#import "ModelRouter.h"
#import "Shortcuts.h"
#import "English.h"
#import "Preferences.h"
#import "Reranker.h"
#import "AppleModel.h"
#import "Jev.h"
#import "Offline.h"
#import "PG200.h"
#import <Carbon/Carbon.h>

static const NSInteger RWRareIndex=-4;
typedef NS_ENUM(NSUInteger, RWSelection) { RWAutomatic, RWDeliberate, RWEnglishReturn, RWRaw, RWImplicit, RWContinuation };

NSString *RWModeName(RWMode mode) {
    switch (mode) {
        case RWEnglish: return @"智能英文";
        case RWEnglishDirect: return @"英文直通";
        default: return @"中英自动";
    }
}

RWMode RWModeForApplication(NSString *bundleID, NSUserDefaults *defaults) {
    NSNumber *saved=[defaults objectForKey:[@"mode." stringByAppendingString:bundleID ?: @"unknown"]];
    if (saved) {
        NSInteger value=saved.integerValue;
        return value==RWEnglish || value==RWEnglishDirect ? (RWMode)value : RWAuto;
    }
    return [@[@"com.apple.Terminal",@"com.googlecode.iterm2"] containsObject:bundleID ?: @""] ? RWEnglishDirect : RWAuto;
}

static NSRange activeRange(void) { return NSMakeRange(NSNotFound,0); }
static BOOL validCaret(NSRect rect) {
    if (!isfinite(rect.origin.x) || !isfinite(rect.origin.y) || rect.size.height<=0 ||
        rect.size.height>200 || rect.size.width<0) return NO;
    for (NSScreen *screen in NSScreen.screens)
        if (NSPointInRect(rect.origin,NSInsetRect(screen.frame,-2,-2))) return YES;
    return NO;
}

// The host performs the actual edit. Keep just enough evidence to verify
// its extent after the key has been passed through.
@interface RWPendingDeletion : NSObject
@property NSRange range;
@property NSUInteger lengthBefore;
@property(copy) NSString *left, *right;
@end
@implementation RWPendingDeletion
@end

static BOOL englishText(RWCandidate *item) {
    return item.english || ([item.text canBeConvertedToEncoding:NSASCIIStringEncoding] &&
        [item.text rangeOfCharacterFromSet:NSCharacterSet.letterCharacterSet].location!=NSNotFound);
}

@implementation RWSession {
    id<IMKTextInput> _client;
    RWEngine *_engine, *_probeEngine;
    BOOL _reloadEngine, _dictionaryOnly, _lastKeyWasDigit, _smartSpace;
    NSRect _lastCaret;
    RWModifierTracker *_modifierTracker;
    NSUInteger _lettersAfterCaret;
    NSString *_returnModeKey;
    BOOL _promoted, _pg200Failed, _localLeads, _alternativeLeads, _hybrid;
    RWCandidate *_localChoice, *_alternativeChoice;
    RWPG200 *_pg200;
    RWNovaGPT2 *_nova;
    BOOL _novaMode, _novaFailed;
    NSString *_localContext;
    NSUserDefaults *_defaults;
    RWLearning *_learning;
    RWPanel *_panel;
    RWReranker *_model;
    RWJev *_jev;
    RWModelStats *_stats;
    NSTimeInterval _rankStart;
    NSMutableDictionary<NSString *,NSArray *> *_observations;
    NSString *_rankIssue;
    RWRepair *_recent, *_replacement;
    NSMutableArray<RWRepair *> *_history;
    RWPendingDeletion *_pendingDeletion;
    NSString *_typed, *_context, *_cue, *_appKey;
    NSString *_pagePunctuation;
    NSUInteger _englishPrefixLength;
    NSArray<NSString *> *_continuations;
    NSString *_continuationCue;
    NSDictionary<NSString *,NSNumber *> *_habitScores;
    NSUInteger _focus, _nextLocation;
    NSInteger _modelIndex;
    NSUInteger _revision;
    NSString *_generationStatus;
    RWCandidate *_generatedChoice;
    BOOL _translation, _appleFallback, _appleMode, _localPairWithPG;
    BOOL _afterEnglish, _englishBoost, _chineseRanking, _partial;
    NSMutableArray<RWRepair *> *_pendingWords, *_newlySavedWords;
}
- (instancetype)initWithClient:(id<IMKTextInput>)client learning:(RWLearning *)learning panel:(RWPanel *)panel defaults:(NSUserDefaults *)defaults {
    return [self initWithClient:client learning:learning panel:panel defaults:defaults jev:[RWJev new]];
}
- (instancetype)initWithClient:(id<IMKTextInput>)client learning:(RWLearning *)learning panel:(RWPanel *)panel defaults:(NSUserDefaults *)defaults jev:(RWJev *)jev {
    if (!(self=[super init])) return nil;
    _modifierTracker=[RWModifierTracker new];
    _dictionaryOnly=[defaults boolForKey:@"dictionaryOnly"];
    _engine=[[RWEngine alloc] initWithDictionaryOnly:_dictionaryOnly];
    if (!_engine) return nil;
    _pendingWords=[NSMutableArray array]; _newlySavedWords=[NSMutableArray array];
    _history=[NSMutableArray array]; _defaults=defaults; _client=client; _learning=learning; _panel=panel; _pg200=[RWPG200 new]; _nova=[RWNovaGPT2 new]; _model=[RWReranker new]; _jev=jev;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(settingsChanged:) name:RWModelSettingsChanged object:defaults];
    NSString *app=[client bundleIdentifier] ?: @"unknown";
    _appKey=[@"mode." stringByAppendingString:app];
    _returnModeKey=[@"returnMode." stringByAppendingString:app];
    _mode=RWModeForApplication(app,defaults);
    _traditional=[_defaults boolForKey:@"traditional"];
    _privateMode=[_defaults boolForKey:@"privateMode"];
    [self configureStats];
    _localPairWithPG=([_defaults boolForKey:@"appleModelEnabled"] || ([_defaults boolForKey:@"novaEnabled"] && ![_defaults boolForKey:@"novaOnly"])) && [RWPG200 installed];
    [_engine setTraditional:_traditional];
    _typed=@""; _localContext=nil; _context=@""; _nextLocation=NSNotFound; _modelIndex=-1;
    return self;
}
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; [_model close]; [_jev close]; }
- (void)configureStats {
    BOOL enabled=!_privateMode && [_defaults boolForKey:RWModelStatsEnabled];
    if (enabled==(_stats!=nil)) return;
    [_stats stop];
    _stats=enabled ? [RWModelStats new] : nil;
    _pg200.stats=_nova.stats=_model.stats=_jev.stats=_stats;
}
- (void)invalidateGeneration {
    [_stats reset];
    _observations=nil; _rankIssue=nil;
    _revision++;
    _novaFinished=NO; _novaFailed=NO; _generationStatus=nil; _generatedChoice=nil; _translation=NO; _appleFallback=NO; _appleFinished=NO;
}
- (void)dismissContinuations {
    if (!_continuations) return;
    _continuations=nil; _continuationCue=nil;
    [_panel hide];
}
- (BOOL)englishInput { return _mode==RWEnglish || _englishPrefixLength>0; }
- (void)reset {
    _pagePunctuation=nil; _englishPrefixLength=0;
    _habitScores=nil;
    [self dismissContinuations];
    [self invalidateGeneration]; _automaticRoute=nil;
    [_engine clear]; [_pg200 cancel]; [_nova cancel]; [_model cancel]; [_jev cancel]; [_panel hide]; _typed=@""; _lettersAfterCaret=0; _choices=@[];
    _focus=0; _promoted=NO; _modelIndex=-1; _pg200Result=nil; _pg200Finished=NO; _pg200Failed=NO; _localContext=nil; _partial=NO; _replacement=nil;
    [self reloadIfNeeded];
}
- (void)forgetContext {
    _pagePunctuation=nil;
    _habitScores=nil;
    [self dismissContinuations];
    _lastKeyWasDigit=NO; _smartSpace=NO;
    [self verifyRetainedWords]; [_newlySavedWords removeAllObjects]; _englishBoost=NO;
    _pendingDeletion=nil; [_history removeAllObjects];
    _recent=nil; _replacement=nil; _englishBoost=NO; _afterEnglish=NO; _cue=nil; _localContext=nil; _context=@""; _nextLocation=NSNotFound;
}
- (void)cancel {
    if (_typed.length) [_client setMarkedText:@"" selectionRange:NSMakeRange(0,0) replacementRange:activeRange()];
    [self reset]; [self forgetContext];
}
- (void)leave { [_modifierTracker reset]; [_panel hideModeHint]; [self commitComposition]; }
- (void)commitComposition { [_jev clearCache]; [self confirmDeletion]; [self finish]; [self forgetContext]; _lastCaret=NSZeroRect; [_panel hide]; }
- (void)setMode:(RWMode)value {
    // IMK may recreate the controller between the two halves of a round trip.
    if (value!=RWEnglish && value!=RWEnglishDirect) value=RWAuto;
    BOOL changed=value!=_mode;
    if (value==RWEnglishDirect && _mode!=RWEnglishDirect) [_defaults setInteger:_mode forKey:_returnModeKey];
    [self finish]; [self forgetContext]; _mode=value;
    [_defaults setInteger:value forKey:_appKey];
    if (changed && _panel && !IsSecureEventInputEnabled()) {
        // Finishing a composition can move the insertion point.
        [self updateInsertionCaret];
        [_panel showModeHint:RWModeName(_mode) caret:validCaret(_lastCaret) ? _lastCaret : NSZeroRect];
    }
}
- (void)setTraditional:(BOOL)value {
    [self finish]; [self forgetContext]; _traditional=value; [_engine setTraditional:value];
    [_defaults setBool:value forKey:@"traditional"];
}
- (void)setPrivate:(BOOL)value {
    if (value) [_pendingWords removeAllObjects];
    [self cancel]; _privateMode=value;
    [_defaults setBool:value forKey:@"privateMode"];
    RWNotifySettings(_defaults);
}
- (void)settingsChanged:(NSNotification *)notification {
    _reloadEngine=YES; _automaticRoute=nil;
    if (!_typed.length) [self reloadIfNeeded];
    _privateMode=[_defaults boolForKey:@"privateMode"];
    [self configureStats];
    _localPairWithPG=([_defaults boolForKey:@"appleModelEnabled"] || ([_defaults boolForKey:@"novaEnabled"] && ![_defaults boolForKey:@"novaOnly"])) && [RWPG200 installed];
    [self modelChanged];
}
- (void)modelChanged { [_pg200 cancel]; [_nova cancel]; [_model cancel]; [_jev settingsChanged]; [self forgetContext]; _modelIndex=-1; if (_typed.length) [self refresh]; }
- (BOOL)novaUnavailable { return _novaFailed; }
- (NSString *)jevIssue { return _jev.lastIssue; }
- (NSString *)suggestedWord { return _modelIndex>=0 && (NSUInteger)_modelIndex<_choices.count ? _choices[(NSUInteger)_modelIndex].text : nil; }
- (void)updateInsertionCaret {
    // IMK indexes are relative to the inline session. Without marked
    // text, zero requests the current selection even in a long document.
    @try {
        NSRect rect=NSZeroRect;
        [_client attributesForCharacterIndex:0 lineHeightRectangle:&rect];
        if (validCaret(rect)) { _lastCaret=rect; return; }
    } @catch (NSException *ex) {}
    @try {
        NSRange selection=[_client selectedRange];
        if (selection.location!=NSNotFound) {
            NSRect rect=[_client firstRectForCharacterRange:NSMakeRange(selection.location,0) actualRange:NULL];
            if (validCaret(rect)) _lastCaret=rect;
        }
    } @catch (NSException *ex) {}
}
- (void)updateCaret {
    if (!_panel) return;
    @try {
        NSRange selection=[_client selectedRange], mark=[_client markedRange];
        NSUInteger positions[]={selection.location,mark.location};
        for (NSUInteger i=0;i<2;i++) {
            if (positions[i]==NSNotFound) continue;
            NSRect rect=NSZeroRect;
            [_client attributesForCharacterIndex:positions[i] lineHeightRectangle:&rect];
            if (validCaret(rect)) { _lastCaret=rect; return; }
        }
    } @catch (NSException *ex) {}
}
- (NSArray<RWCandidate *> *)fuzzyChoicesExcluding:(NSArray<RWCandidate *> *)exact {
    NSArray *variants=RWFuzzySpellings(_typed);
    if (!variants.count) return @[];
    if (!_probeEngine) _probeEngine=[[RWEngine alloc] initWithDictionaryOnly:_dictionaryOnly];
    [_probeEngine setTraditional:_traditional];
    NSMutableSet *seen=[NSMutableSet setWithArray:[exact valueForKey:@"text"]];
    NSMutableArray *matches=[NSMutableArray array];
    for (NSString *variant in variants) {
        [_probeEngine clear];
        for (NSUInteger i=0;i<variant.length;i++) [_probeEngine key:[variant characterAtIndex:i]];
        RWCandidate *item=[_probeEngine choicesUpTo:1].firstObject;
        if (!item || [seen containsObject:item.text]) continue;
        NSString *committed=[_probeEngine select:item.index];
        if (![committed isEqual:item.text]) continue;
        [seen addObject:committed];
        RWCandidate *match=[RWCandidate word:committed index:-2];
        match.fuzzy=YES;
        [matches addObject:match];
    }
    [_probeEngine clear]; return matches;
}

// The C candidate iterator has no consumed-span field. Probe just the proposed
// promotion on a separate Rime session so a prefix never takes over Space.
- (BOOL)canPromoteCandidateAtIndex:(NSUInteger)index {
    return index>0 && index<_choices.count && [self canLead:_choices[index] baseline:_choices.firstObject];
}
- (BOOL)canLead:(RWCandidate *)candidate baseline:(RWCandidate *)first {
    if (_partial || first.habitual || first.english) return NO;
    if (candidate.index==RWRareIndex || candidate.english || candidate.fuzzy || candidate.disfavored) return NO;
    if (candidate.index<0) return YES; // A directly committed correction alias or full literal.
    if (!_probeEngine) _probeEngine=[[RWEngine alloc] initWithDictionaryOnly:_dictionaryOnly];
    [_probeEngine clear];
    [_probeEngine setTraditional:_traditional];
    for (NSUInteger i=0;i<_typed.length;i++) [_probeEngine key:tolower((int)[_typed characterAtIndex:i])];
    NSString *commit=[_probeEngine select:candidate.index];
    [_probeEngine clear];
    return [commit isEqual:candidate.text];
}
- (NSString *)translationFor:(RWCandidate *)item {
    if (_partial || _mode==RWEnglish || englishText(item)) return @"";
    return RWChineseGloss(item.text);
}
- (BOOL)commitTranslationAt:(NSUInteger)index {
    if (index>=_choices.count || IsSecureEventInputEnabled()) return NO;
    NSString *translation=[self translationFor:_choices[index]];
    if (!translation.length) return NO;
    [self commitText:translation english:YES selection:RWRaw];
    return YES;
}
- (void)display {
    if (!_panel) return;
    if (!_choices.count || !_typed.length) { [_panel hide]; return; }
    NSUInteger pageSize=RWCandidatesPerPage(_defaults);
    NSUInteger page=_focus/pageSize*pageSize;
    NSMutableArray *words=[NSMutableArray array], *details=[NSMutableArray array];
    NSMutableIndexSet *translations=[NSMutableIndexSet indexSet];
    for (RWCandidate *item in [_choices subarrayWithRange:NSMakeRange(page,MIN(pageSize,_choices.count-page))]) {
        NSString *translation=[self translationFor:item];
        if (translation.length) [translations addIndex:words.count];
        [details addObject:englishText(item) ? RWEnglishGloss(item.text) : translation];
        NSString *source=nil;
        if (_hybrid) {
            BOOL local=[item.text isEqual:_localChoice.text], alternative=[item.text isEqual:_alternativeChoice.text];
            NSString *name=_novaMode ? @"Nova" : _appleMode ? @"Apple" : @"Jev";
            source=local && alternative ? [@"PG200 + " stringByAppendingString:name] : local ? @"PG200" : alternative ? name : nil;
        }
        [words addObject:source ? [NSString stringWithFormat:@"%@  · %@",item.text,source] : item.text];
    }
    NSString *status=RWModelStatus(_defaults);
    if (_appleMode && _hybrid) status=@"本机 · PG200 + Apple";
    if (_novaMode && _hybrid && !_privateMode) status=@"本机 · PG200 + Nova";
    if (_novaFailed) status=_hybrid ? @"Nova 不可用 · PG200" : @"Nova 不可用 · 词库";
    if (_appleFallback) status=_hybrid ? @"Apple 不可用 · PG200" : @"Apple 不可用 · 离线候选";
    if (_pg200Failed) status=_hybrid ? [status stringByAppendingString:@"（PG200 不可用）"] : @"PG200 不可用 · 词库";
    if (_automaticRoute && !_privateMode && !_novaFailed && !_pg200Failed && !_appleFallback)
        status=[@"自动 · " stringByAppendingString:_automaticRoute];
    if (_rankIssue && !_privateMode) status=_rankIssue;
    NSString *info=[NSString stringWithFormat:@"%@%@ · %@    %@    %lu/%lu",
                    status,_promoted ? @" · 语境首选" : (_choices.firstObject.habitual ? @" · 常选首选" : @""),_traditional?@"繁":@"简",_typed,
                    (unsigned long)(page/pageSize+1),(unsigned long)((_choices.count+pageSize-1)/pageSize)];
    if (self.suggestedWord && _modelIndex==1) info=[info stringByAppendingFormat:@"    %@  %@",page==0 ? @"2 / Tab" : @"Tab",self.suggestedWord];
    if (self.englishInput) info=[NSString stringWithFormat:@"智能英文%@  %lu/%lu    %@",_choices.count>1 && _choices[1].habitual ? @" · 常选建议" : @"",(unsigned long)(page/pageSize+1),
        (unsigned long)((_choices.count+pageSize-1)/pageSize),RWEnglishDefinition(_choices[_focus].text)];
    if (_generationStatus.length) info=[info stringByAppendingFormat:@"    %@",_generationStatus];
    [self updateCaret];
    NSRect caret=validCaret(_lastCaret) ? _lastCaret : NSZeroRect;
    __weak RWSession *weakSelf=self;
    [_panel show:words details:details translations:translations highlight:_focus%pageSize info:info caret:caret click:^(NSUInteger row, BOOL translate){
        if (translate) [weakSelf commitTranslationAt:page+row];
        else [weakSelf pick:page+row selection:RWDeliberate];
    }];
}
// Both models refer to the original candidate snapshot. Rebuild the small
// recommendation prefix so network completion order cannot change the result.
- (void)applyIndex:(NSInteger)n baseline:(NSArray<RWCandidate *> *)base alternative:(BOOL)alternative mayLead:(BOOL)mayLead {
    if (n<0 || n>=(NSInteger)base.count) return;
    RWCandidate *pick=base[(NSUInteger)n], *first=base.firstObject;
    if (pick.index==RWRareIndex || pick.disfavored || (_chineseRanking && englishText(pick))) return;
    BOOL leads=n>0 && mayLead && [self canLead:pick baseline:first];
    if (alternative) { _alternativeChoice=pick; _alternativeLeads=leads; }
    else { _localChoice=pick; _localLeads=leads; }
    RWCandidate *leader=_localLeads ? _localChoice : _alternativeLeads ? _alternativeChoice : first;
    NSMutableArray *ranked=[NSMutableArray arrayWithObject:leader];
    NSMutableSet *front=[NSMutableSet setWithObject:leader.text];
    NSArray *recommendations=((_appleMode || _novaMode) && _hybrid) ? @[_localChoice ?: leader,_alternativeChoice ?: leader] : @[_alternativeChoice ?: leader,_localChoice ?: leader];
    for (RWCandidate *candidate in recommendations) {
        if (![front containsObject:candidate.text]) { [front addObject:candidate.text]; [ranked addObject:candidate]; }
    }
    _promoted=leader!=first;
    _modelIndex=ranked.count>1 ? 1 : _promoted ? 0 : -1;
    for (RWCandidate *candidate in base) if (![front containsObject:candidate.text]) [ranked addObject:candidate];
    _choices=ranked;
}
- (NSString *)convertPinyinPart:(NSString *)part {
    if (!part.length) return @"";
    if (!_probeEngine) _probeEngine=[[RWEngine alloc] initWithDictionaryOnly:_dictionaryOnly];
    [_probeEngine clear]; [_probeEngine setTraditional:_traditional];
    for (NSUInteger i=0;i<part.length;i++) [_probeEngine key:[part characterAtIndex:i]];
    NSString *word=[_probeEngine select:0];
    [_probeEngine clear];
    return RWValidatedGeneration(word,RWSentence,part,_traditional);
}
- (NSString *)mixedCandidate {
    NSRange span=RWMixedEnglishSpan(_typed);
    if (span.location==NSNotFound) return nil;
    NSString *left=[self convertPinyinPart:[_typed substringToIndex:span.location]];
    NSString *right=[self convertPinyinPart:[_typed substringFromIndex:NSMaxRange(span)]];
    return left && right ? [NSString stringWithFormat:@"%@%@%@",left,[_typed substringWithRange:span],right] : nil;
}
// Keep only the candidate for this revision in memory. Grade the first
// choice the user would have got with Space, including protection rules.
- (void)observeRoute:(NSString *)route first:(NSString *)first {
    if ((!_stats && !_automaticRoute) || !first.length || _privateMode || IsSecureEventInputEnabled()) return;
    if (!_observations) _observations=[NSMutableDictionary dictionary];
    double elapsed=1000*(NSProcessInfo.processInfo.systemUptime-_rankStart);
    _observations[route]=@[first,@(elapsed)];
    if (_novaMode && _hybrid && _observations[@"PG200"] && _observations[@"Nova"])
        _observations[RWPair]=@[_choices.firstObject.text,@(elapsed)];
}
- (void)rankOffline:(NSArray *)words context:(NSString *)context baseline:(NSArray<RWCandidate *> *)base {
    RWOffline *offline=[RWOffline installedModel];
    if (!offline) return;
    RWModelCall *call=[_stats begin:@"万象"];
    NSInteger prediction=NSNotFound;
    NSInteger n=[offline suggestion:words context:context traditional:_traditional prediction:&prediction];
    [call finish:YES];
    [_stats predict:@"万象" index:prediction choices:words];
    [self applyIndex:n baseline:base alternative:NO mayLead:NO];
    [self observeRoute:@"万象" first:base.firstObject.text];
}
// Only reorder candidates that the current spelling actually produced.
// Do not override explicit corrections, complete English words or expansions.
- (void)applyHabitScores {
    if (!_habitScores.count || !_choices.count || _privateMode || _partial) return;
    RWCandidate *first=_choices.firstObject;
    BOOL english=self.englishInput;
    if (first.habitual || (!english && !_chineseRanking)) return;
    NSString *token=_typed.lowercaseString;
    if (english && (token.length<2 || [_defaults dictionaryForKey:@"englishExpansions"][token])) return;
    NSUInteger leader=NSNotFound;
    double best=0;
    for (NSUInteger i=0;i<MIN(_choices.count,24);i++) {
        RWCandidate *item=_choices[i];
        NSString *key=english ? item.text.lowercaseString : item.text;
        double score=_habitScores[key].doubleValue;
        if (score<=best || item.disfavored || item.fuzzy) continue;
        if (english ? ![key hasPrefix:token] : (item.english || (i && ![self canPromoteCandidateAtIndex:i]))) continue;
        leader=i; best=score;
    }
    if (leader==NSNotFound) return;
    RWCandidate *item=_choices[leader];
    item.habitual=YES;
    if (leader) {
        NSMutableArray *ordered=_choices.mutableCopy;
        [ordered removeObjectAtIndex:leader]; [ordered insertObject:item atIndex:0];
        _choices=ordered;
    }
}
- (void)refresh {
    [self invalidateGeneration];
    _localChoice=nil; _alternativeChoice=nil; _localLeads=NO; _alternativeLeads=NO; _hybrid=NO;
    _modelCandidateLimit=RWModelCandidateLimit; _pg200Finished=NO; _pg200Failed=NO; _pg200Result=nil;
    [_pg200 cancel]; [_nova cancel]; [_model cancel]; [_jev cancel]; _modelIndex=-1; _focus=0; _promoted=NO;
    if (!_typed.length) { [self cancel]; return; }
    if (self.englishInput) {
        NSMutableArray *choices=[NSMutableArray array];
        NSDictionary *expansions=[_defaults dictionaryForKey:@"englishExpansions"];
        NSString *token=[_typed substringFromIndex:_englishPrefixLength];
        for (NSString *word in RWSmartEnglishSuggestions(token,expansions)) {
            RWCandidate *candidate=[RWCandidate word:word index:-1];
            candidate.english=YES;
            [choices addObject:candidate];
        }
        _choices=(token.length && _learning && !_privateMode) ? [_learning rankEnglish:choices token:token expansion:expansions[token.lowercaseString]] : choices.copy;
        if (!_englishPrefixLength) [self applyHabitScores];
        // The literal is never scored. Even a learned correction or a custom
        // expansion must require an explicit selection.
        RWCandidate *literal=[RWCandidate word:_typed index:-1];
        literal.english=YES;
        _choices=[@[literal] arrayByAddingObjectsFromArray:_choices];
        [_client setMarkedText:_typed selectionRange:NSMakeRange(_typed.length-_lettersAfterCaret,0) replacementRange:activeRange()];
        [self display];
        return;
    }
    NSMutableArray<RWCandidate *> *items=[_engine choices].mutableCopy ?: [NSMutableArray array];
    BOOL preferEnglish=!_partial && RWPreferEnglish(_typed,_englishBoost);
    BOOL englishFirst=preferEnglish && _mode==RWAuto && RWAutoEnglish(_defaults);
    if (!_partial) {
        if ([_typed isEqualToString:@"zidong"]) {
            NSString *word=_traditional ? @"自動" : @"自动";
            NSUInteger index=[[items valueForKey:@"text"] indexOfObject:word];
            if (index==NSNotFound) [items insertObject:[RWCandidate word:word index:-2] atIndex:0];
            else if (index>0) { RWCandidate *item=items[index]; [items removeObjectAtIndex:index]; [items insertObject:item atIndex:0]; }
        }
        // Keep the decoder's first choice and any personal ranking. A direct
        // Frost match consumes the whole spelling, even if Rime only has prefixes.
        if (!englishFirst) {
            NSArray *extras=RWFrostCandidates(_typed,_traditional);
            if (extras.count) {
                NSMutableSet *seen=[NSMutableSet setWithArray:[items valueForKey:@"text"]];
                NSUInteger position=MIN(2,items.count);
                for (NSString *word in extras) {
                    if ([seen containsObject:word]) continue;
                    [seen addObject:word];
                    [items insertObject:[RWCandidate word:word index:-2] atIndex:position++];
                    if (position>=4) break;
                }
            }
        }
        if (RWFuzzyEnabled(_defaults) && !preferEnglish) {
            NSArray *matches=[self fuzzyChoicesExcluding:items];
            [items insertObjects:matches atIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(MIN(9,items.count),matches.count)]];
        }
        RWCandidate *literal=[RWCandidate word:_typed index:-1]; literal.english=YES;
        [items insertObject:literal atIndex:englishFirst ? 0 : MIN(4,items.count)];
        NSString *form=RWCanonicalEnglish(_typed);
        if (form && ![[items valueForKey:@"text"] containsObject:form]) {
            RWCandidate *spelled=[RWCandidate word:form index:-1]; spelled.english=YES;
            [items insertObject:spelled atIndex:englishFirst ? 1 : MIN(5,items.count)];
        }
        NSString *mixed=_mode==RWAuto && RWAutoEnglish(_defaults) ? [self mixedCandidate] : nil;
        if (mixed) {
            NSUInteger existing=[[items valueForKey:@"text"] indexOfObject:mixed];
            if (existing!=NSNotFound) [items removeObjectAtIndex:existing];
            [items insertObject:[RWCandidate word:mixed index:-2] atIndex:0];
        }
    }
    _chineseRanking=!_partial && !englishFirst;
    if (!_privateMode && !_partial && _learning) _choices=[_learning rank:items code:_typed script:_traditional cue:_cue];
    else _choices=items;
    if (_chineseRanking) {
        NSMutableArray *front=[NSMutableArray arrayWithCapacity:4], *rest=[NSMutableArray array];
        for (RWCandidate *c in _choices) {
            if (front.count<4 && !englishText(c)) [front addObject:c]; else [rest addObject:c];
        }
        _choices=[front arrayByAddingObjectsFromArray:rest];
    }
    [self applyHabitScores];
    // Keep the tail through asynchronous reordering, outside every model's input.
    NSUInteger regularCount=_choices.count;
    if (!_partial && RWRareCharactersEnabled(_defaults)) {
        NSArray *extra=RWRareCharacters(_typed);
        if (extra.count) {
            NSSet *known=[NSSet setWithArray:[_choices valueForKey:@"text"]];
            NSMutableArray *all=_choices.mutableCopy;
            for (NSString *word in extra) {
                if (![known containsObject:word]) [all addObject:[RWCandidate word:word index:RWRareIndex]];
            }
            _choices=all;
        }
    }
    NSString *mark=_partial ? _engine.preedit : _typed;
    [_client setMarkedText:mark selectionRange:NSMakeRange(mark.length-_lettersAfterCaret,0) replacementRange:activeRange()];
    NSString *generationModel=RWLocalLanguageModel(_defaults);
    NSString *model=generationModel;
    RWJevProvider provider=RWActiveJevProvider(_defaults);
    NSString *localContext=_localContext ?: _context;
    // Resolve once per word so adding letters never switches the active model.
    if (!_automaticRoute && !_privateMode && !_partial && regularCount>1)
        _automaticRoute=[RWModelRouter choose:_defaults localContext:localContext sessionContext:_context cloudReady:!_jev.coolingDown];
    BOOL native=NO;
    if (_automaticRoute) {
        provider=[_automaticRoute isEqual:RWCloud] ? RWJevTypeSafe : RWJevOff;
        model=[_automaticRoute isEqual:@"Apple"] ? RWAppleModelID : nil;
        if ([_automaticRoute hasPrefix:@"Ollama / "]) model=[_automaticRoute substringFromIndex:@"Ollama / ".length];
        _appleMode=[model isEqual:RWAppleModelID];
        _hybrid=[_automaticRoute isEqual:RWPair];
        _novaMode=_hybrid || [_automaticRoute isEqual:@"Nova"];
        native=_hybrid || [_automaticRoute isEqual:@"PG200"];
    } else {
        _appleMode=provider==RWJevOff && [model isEqual:RWAppleModelID];
        _novaMode=provider==RWJevOff && [_defaults boolForKey:@"novaEnabled"] && [RWNovaGPT2 installed];
        _hybrid=((_appleMode || _novaMode) && _localPairWithPG) || (provider!=RWJevOff && [_defaults boolForKey:@"jevWithPG200"]);
        native=_hybrid || (provider==RWJevOff && [_defaults boolForKey:@"pg200Enabled"]);
    }
    BOOL apple=_appleMode;
    if (!_privateMode && !_partial && regularCount>1) {
        NSArray<RWCandidate *> *base=_choices;
        __weak RWSession *weakSelf=self;
        _rankStart=NSProcessInfo.processInfo.systemUptime;
        BOOL useStandard=(provider!=RWJevOff || (model.length && !apple)) ? _context.length>0 : localContext.length>0;
        NSArray *standard=(!native || _hybrid) && useStandard ? [[base subarrayWithRange:NSMakeRange(0,MIN(RWModelCandidateLimit,regularCount))] valueForKey:@"text"] : nil;
        if (provider!=RWJevOff && _context.length) {
            [_jev request:standard code:_typed context:_context provider:provider maySend:^BOOL{
                RWSession *s=weakSelf;
                return s && RWActiveJevProvider(s->_defaults)==provider && [s maySendToJev];
            } completion:^(NSInteger n){
                RWSession *s=weakSelf;
                if (!s || s->_focus) return;
                if (!s->_jev.cached) [s->_stats predict:@"TypeSafe Jev" index:n choices:standard];
                BOOL lead=RWJevAutoFirst(s->_defaults) && RWJevShouldPromote(n,s->_jev.confidence,s->_jev.probability);
                [s applyIndex:n baseline:base alternative:YES mayLead:lead];
                if (!s->_jev.cached) [s observeRoute:RWCloud first:s->_alternativeLeads ? s->_alternativeChoice.text : base.firstObject.text];
                [s display];
            }];
        }
        if (native && localContext.length) {
            _modelCandidateLimit=RWPG200CandidateLimit(_typed,_engine.preedit);
            NSMutableArray *readings=[NSMutableArray array];
            for (RWCandidate *item in [base subarrayWithRange:NSMakeRange(0,MIN(regularCount,_modelCandidateLimit))])
                [readings addObject:item.fuzzy || item.english ? @"" : item.text];
            [_pg200 request:readings.copy context:localContext traditional:_traditional completion:^(RWPG200Result *result){
                RWSession *s=weakSelf;
                if (!s || s->_privateMode || IsSecureEventInputEnabled() || s->_focus) return;
                s->_pg200Finished=YES; s->_pg200Result=result;
                if (!result) { s->_pg200Failed=YES; [RWModelRouter failed:@"PG200" defaults:s->_defaults]; [s display]; return; }
                if (![s markedTextFollowsContext:localContext]) return;
                [s->_stats predict:@"PG200" index:result.prediction choices:readings];
                [s applyIndex:result.index baseline:base alternative:NO mayLead:result.promote && RWPG200AutoFirst(s->_defaults)];
                if (result.prediction!=NSNotFound)
                    [s observeRoute:@"PG200" first:s->_localLeads ? s->_localChoice.text : base.firstObject.text];
                if (result.index!=NSNotFound) [s display];
            }];
        }
        if (_novaMode && localContext.length) {
            NSArray *words=[[base subarrayWithRange:NSMakeRange(0,MIN(RWModelCandidateLimit,regularCount))] valueForKey:@"text"];
            [_nova request:words context:localContext traditional:_traditional completion:^(RWPG200Result *result){
                RWSession *s=weakSelf;
                if (!s || s->_privateMode || IsSecureEventInputEnabled() || s->_focus) return;
                s->_novaFinished=YES; s->_novaFailed=result==nil;
                if (!result) [RWModelRouter failed:@"Nova" defaults:s->_defaults];
                if (result && [s markedTextFollowsContext:localContext]) {
                    [s->_stats predict:@"Nova" index:result.prediction choices:words];
                    [s applyIndex:result.index baseline:base alternative:YES mayLead:result.promote && RWPG200AutoFirst(s->_defaults)];
                    if (result.prediction!=NSNotFound)
                        [s observeRoute:@"Nova" first:s->_alternativeLeads ? s->_alternativeChoice.text : base.firstObject.text];
                }
                [s display];
            }];
        }
        if ((!native || apple) && provider==RWJevOff && model.length && standard.count) {
            NSString *context=apple ? localContext : _context;
            if (apple && !native) {
                [self rankOffline:standard context:context baseline:base];
            }
            if (!apple && _defaults==NSUserDefaults.standardUserDefaults) [RWReranker prepareLocalModel:model];
            [_model request:standard code:_typed context:context model:model completion:^(NSInteger n){
                RWSession *s=weakSelf;
                if (!s || s->_privateMode || IsSecureEventInputEnabled() || s->_focus || ![s markedTextFollowsContext:context]) return;
                NSString *label=apple ? @"Apple" : RWOllamaLabel(model);
                if (s->_model.rankUnavailable) {
                    BOOL warming=!apple && [RWReranker isWarming:model];
                    if (!warming) [RWModelRouter failed:label defaults:s->_defaults];
                    if (!apple) s->_rankIssue=warming ? @"Ollama 加载中 · 词库" : @"Ollama 未就绪 · 词库";
                } else {
                    [s->_stats predict:label index:n choices:standard];
                    [s observeRoute:label first:base.firstObject.text];
                }
                s->_appleFinished=apple; s->_appleFallback=apple && s->_model.rankUnavailable;
                [s applyIndex:n baseline:base alternative:apple mayLead:NO]; [s display];
            }];
        } else if ((!_automaticRoute || [_automaticRoute isEqual:@"万象"]) && ![_defaults boolForKey:@"dictionaryOnly"] && !_novaMode && !native && provider==RWJevOff && !model.length && localContext.length) {
            [self rankOffline:standard context:localContext baseline:base];
        }
    }
    // Only generate automatically when the dictionary covers a prefix of a long reading.
    if (!_privateMode && !_partial && RWActiveJevProvider(_defaults)==RWJevOff && generationModel.length && RWSentenceSuggestionsEnabled(_defaults) && _typed.length>=12 &&
        !_choices.firstObject.english && ![_typed isEqualToString:_typed.uppercaseString]) {
        NSArray *parts=[_engine.preedit componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" '"]];
        NSUInteger count=0;
        for (NSString *part in parts) if (part.length) count++;
        if (count>=4 && _choices.firstObject.text.length<count) {
            NSUInteger revision=_revision;
            __weak RWSession *weakSelf=self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,450*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
                RWSession *session=weakSelf;
                if (session && session->_revision==revision) [session requestGeneration:RWSentence automatic:YES];
            });
        }
    }
    [self display];
}
// Complete Rime segments on a separate session, leaving the user's composition intact.
- (NSString *)sentenceDraft {
    NSString *first=_choices.firstObject.text;
    if (RWValidatedGeneration(first,RWSentence,_typed,_traditional)) return first;
    if (!_probeEngine) _probeEngine=[[RWEngine alloc] initWithDictionaryOnly:_dictionaryOnly];
    [_probeEngine clear]; [_probeEngine setTraditional:_traditional];
    for (NSUInteger i=0;i<_typed.length;i++) [_probeEngine key:[_typed characterAtIndex:i]];
    NSString *whole=nil;
    for (NSUInteger i=0;!whole && i<_typed.length && [_probeEngine choicesUpTo:1].count;i++) whole=[_probeEngine select:0];
    [_probeEngine clear];
    return RWValidatedGeneration(whole,RWSentence,_typed,_traditional) ?: first;
}
- (void)requestGeneration:(RWGenerationKind)kind automatic:(BOOL)automatic {
    if (_privateMode || IsSecureEventInputEnabled() || !_typed.length || _partial || _focus>=_choices.count) return;
    NSString *source=kind==RWSentence ? _typed : _choices[_focus].text;
    if (source.length>96) return;
    if (kind==RWSentence && [source rangeOfString:@"^[a-z]+('[a-z]+)*$" options:NSRegularExpressionSearch].location==NSNotFound) return;
    NSString *model=RWLocalLanguageModel(_defaults);
    NSString *context=kind==RWTranslation ? @"" : _context;
    if (![self markedTextFollowsContext:context]) return;
    NSRange mark;
    @try { mark=[_client markedRange]; } @catch (NSException *ex) { return; }
    NSUInteger revision=++_revision;
    _observations=nil; [_stats reset];
    [_model cancel]; [_jev cancel]; [_pg200 cancel]; [_nova cancel];
    _generationStatus=automatic ? nil : (kind==RWSentence ? @"正在转换整句…" : @"正在翻译…");
    [self display];
    __weak RWSession *weakSelf=self;
    NSString *reading=kind==RWSentence ? _engine.preedit : @"";
    NSString *draft=kind==RWSentence ? [self sentenceDraft] : @"";
    [_model generate:kind source:source reading:reading draft:draft context:context traditional:_traditional model:model completion:^(NSString *word,NSString *provider){
        RWSession *s=weakSelf;
        if (!s || s->_revision!=revision || s->_privateMode || IsSecureEventInputEnabled() || ![s markedTextFollowsContext:context]) return;
        @try { if (!NSEqualRanges([s->_client markedRange],mark)) return; } @catch (NSException *ex) { return; }
        NSString *label=kind==RWSentence ? @"整句" : @"译文";
        if (!word && kind==RWSentence && ![draft isEqual:s->_choices.firstObject.text]) {
            word=RWValidatedGeneration(draft,kind,source,s->_traditional);
            provider=@"词库";
        }
        if (!word) {
            s->_generationStatus=automatic ? nil : @"未得到可用建议"; [s display]; return;
        }
        RWCandidate *oldFocus=s->_choices[s->_focus], *first=s->_choices.firstObject;
        for (RWCandidate *c in s->_choices) if ([c.text isEqual:word] && c.disfavored) {
            s->_generationStatus=nil; [s display]; return;
        }
        if ([word isEqual:first.text]) {
            s->_generationStatus=[NSString stringWithFormat:@"%@与首选相同 · %@",label,provider];
            if (s->_generatedChoice) {
                NSMutableArray *choices=s->_choices.mutableCopy;
                [choices removeObjectIdenticalTo:s->_generatedChoice];
                s->_choices=choices; s->_generatedChoice=nil; s->_focus=0; s->_translation=NO;
            }
            s->_modelIndex=0;
        } else {
            RWCandidate *item=[RWCandidate word:word index:-3];
            if (kind==RWSentence && s->_learning) {
                [s->_learning rank:@[item] code:s->_typed script:s->_traditional cue:s->_cue];
                if (item.disfavored) { s->_generationStatus=nil; [s display]; return; }
            }
            NSMutableArray *choices=[NSMutableArray arrayWithObjects:first,item,nil];
            for (RWCandidate *c in s->_choices) {
                if (c!=first && c!=s->_generatedChoice && ![c.text isEqual:word]) [choices addObject:c];
            }
            s->_generatedChoice=item; s->_translation=kind==RWTranslation;
            s->_choices=choices;
            NSUInteger focus=[choices indexOfObjectIdenticalTo:oldFocus];
            s->_focus=focus==NSNotFound ? 0 : focus;
            s->_modelIndex=1;
            s->_generationStatus=[NSString stringWithFormat:@"%@ · %@",label,provider];
        }
        [s display];
    }];
}
- (BOOL)maySendToJev {
    if (![_defaults boolForKey:RWJevEnabled] || [_defaults boolForKey:@"privateMode"] || IsSecureEventInputEnabled() || !_typed.length || !_context.length) return NO;
    return [self markedTextFollowsContext:_context];
}
- (BOOL)markedTextFollowsContext:(NSString *)context {
    @try {
        NSRange mark=[_client markedRange], caret=[_client selectedRange];
        if (mark.location==NSNotFound || mark.location<context.length || mark.length!=_typed.length ||
            !NSEqualRanges(caret,NSMakeRange(NSMaxRange(mark)-_lettersAfterCaret,0))) return NO;
        NSRange before=NSMakeRange(mark.location-context.length,context.length);
        NSString *verified=context.length ? [_client attributedSubstringFromRange:before].string : @"";
        NSString *composing=[_client attributedSubstringFromRange:mark].string;
        return [verified isEqual:context] && (!composing.length || [composing isEqual:_typed]);
    } @catch (NSException *ex) { return NO; }
}
- (void)confirmRetainedWord:(RWRepair *)entry {
    if (!_privateMode && !IsSecureEventInputEnabled() && [[self readRange:entry.remainingRange] isEqual:entry.word] &&
        [_learning rememberWord:entry.word code:entry.code script:_traditional]) {
        [_newlySavedWords addObject:entry];
        if (_newlySavedWords.count>32) [_newlySavedWords removeObjectAtIndex:0];
    }
}
- (void)verifyRetainedWords {
    for (RWRepair *entry in _pendingWords) [self confirmRetainedWord:entry];
    [_pendingWords removeAllObjects];
}
- (void)trackWord:(NSString *)word code:(NSString *)code start:(NSUInteger)start {
    if (!_learning || word.length<2 || word.length>12 || code.length>32 ||
        [word rangeOfString:@"^\\p{Han}+$" options:NSRegularExpressionSearch].location==NSNotFound) return;
    RWRepair *entry=[[RWRepair alloc] initWithWord:word code:code start:start];
    if (!entry) return;
    [_pendingWords addObject:entry];
    __weak RWSession *weakSelf=self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        RWSession *s=weakSelf;
        if (s && [s->_pendingWords containsObject:entry]) {
            [s confirmRetainedWord:entry];
            [s->_pendingWords removeObjectIdenticalTo:entry];
        }
    });
}
// Continuations never create marked text. Before accepting one, verify the
// insertion point and the text we committed, including a smart English space.
- (BOOL)continuationAnchorIsCurrent {
    if (_privateMode || IsSecureEventInputEnabled() || !RWContinuationsEnabled(_defaults) ||
        _typed.length || !_context.length || _nextLocation==NSNotFound || _nextLocation<_context.length) return NO;
    @try {
        NSRange mark=[_client markedRange];
        if ((mark.location!=NSNotFound && mark.length) ||
            !NSEqualRanges([_client selectedRange],NSMakeRange(_nextLocation,0))) return NO;
        return [[self readRange:NSMakeRange(_nextLocation-_context.length,_context.length)] isEqual:_context];
    } @catch (NSException *ex) { return NO; }
}
- (BOOL)acceptContinuation:(NSUInteger)index {
    if (index>=_continuations.count) return NO;
    if (![self continuationAnchorIsCurrent]) { [self dismissContinuations]; return NO; }
    NSString *word=_continuations[index];
    _cue=_continuationCue;
    [self dismissContinuations];
    [self commitText:word english:_mode==RWEnglish selection:RWContinuation];
    return YES;
}
- (void)offerContinuationsAfter:(NSString *)word english:(BOOL)english {
    if (!_panel || _mode==RWEnglishDirect || english!=(_mode==RWEnglish) || ![self continuationAnchorIsCurrent]) return;
    if (english && ![_context hasSuffix:@" "]) return;
    if (!english && [word rangeOfString:@"[一-鿿]$" options:NSRegularExpressionSearch].location==NSNotFound) return;
    NSString *cue=english ? word.lowercaseString : word;
    NSInteger script=english ? RWEnglishLearningScope : _traditional;
    NSMutableDictionary *scores=[[_learning continuationScores:cue script:script] mutableCopy];
    if (RWHabitsEnabled(_defaults)) {
        NSDictionary *pairs=[_learning habitScores:cue script:script];
        for (NSString *candidate in pairs) {
            double explicitScore=[scores[candidate] doubleValue];
            if (explicitScore>=0) scores[candidate]=@(explicitScore+0.4*[pairs[candidate] doubleValue]);
        }
    }
    NSArray *words=RWContinuations(_context,cue,_traditional,english,scores,RWCandidatesPerPage(_defaults));
    if (!words.count) return;
    _continuations=words; _continuationCue=cue;
    NSMutableArray *details=[NSMutableArray array];
    for (NSString *item in words) [details addObject:english ? RWEnglishGloss(item) : @""];
    [self updateInsertionCaret];
    __weak RWSession *weakSelf=self;
    NSString *hint=!english && RWContinuationDigitsEnabled(_defaults) ?
        @"联想   数字选词 · Tab 首选 · Esc 收起" : @"联想   Tab 首选 · ⌥数字 · Esc 收起";
    [_panel show:words details:details translations:[NSIndexSet indexSet] highlight:0
            info:hint caret:validCaret(_lastCaret) ? _lastCaret : NSZeroRect
            click:^(NSUInteger row, BOOL translate) {
        RWSession *s=weakSelf;
        if (s && s->_continuations==words) [s acceptContinuation:row];
    }];
}
// Track adjacent, independently confirmed words only. Host edits, literal
// commits and machine-generated continuations cannot train themselves.
- (void)learnPairEndingAt:(RWRepair *)entry previous:(RWRepair *)previous english:(BOOL)english {
    if (!entry || !_learning || !RWHabitsEnabled(_defaults) || IsSecureEventInputEnabled() ||
        english!=(_mode==RWEnglish)) return;
    entry.canStartPair=YES;
    if (!previous.canStartPair || ![previous.remainingText isEqual:previous.word]) return;
    if (entry.remainingRange.location!=NSMaxRange(previous.remainingRange)+(english ? 1 : 0)) return;
    NSString *pair=[NSString stringWithFormat:@"%@%@%@",previous.word,english ? @" " : @"",entry.word];
    if (![[self readRange:NSUnionRange(previous.remainingRange,entry.remainingRange)] isEqual:pair]) return;
    if ([_learning recordPair:entry.word after:previous.word script:english ? RWEnglishLearningScope : _traditional undo:NO])
        entry.pairStart=previous;
}
- (void)commitText:(NSString *)word english:(BOOL)english selection:(RWSelection)selection {
    if (!word.length) { [self cancel]; return; }
    BOOL continuation=selection==RWContinuation;
    NSUInteger start=continuation ? _nextLocation : [_client markedRange].location;
    NSString *code=continuation ? RWContinuationCode : _typed;
    BOOL compound=_englishPrefixLength>0;
    BOOL assembled=_partial || compound;
    BOOL generated=!_translation && [_generatedChoice.text isEqual:word];
    // Return confirms the highlighted English choice without a separator.
    BOOL deliberate=selection==RWDeliberate || selection==RWEnglishReturn;
    unichar last=[word characterAtIndex:word.length-1];
    BOOL addSpace=_mode==RWEnglish && english && selection!=RWRaw && selection!=RWEnglishReturn &&
        ((last>='a' && last<='z') || (last>='A' && last<='Z'));
    NSString *output=addSpace ? [word stringByAppendingString:@" "] : word;
    RWRepair *repair=_replacement;
    BOOL verifiedRepair=repair && [repair readyAt:NSMakeRange(start,0)];
    [_client insertText:output replacementRange:activeRange()];
    if (!_privateMode && !continuation && selection!=RWRaw && !assembled && !IsSecureEventInputEnabled()) {
        [_stats commit:word];
        for (NSString *route in _observations) {
            NSArray *answer=_observations[route];
            [RWModelRouter record:route hit:[answer[0] isEqual:word] milliseconds:[answer[1] doubleValue] defaults:_defaults];
        }
    }
    [self reset];
    NSRange after=[_client selectedRange];
    _nextLocation=after.location;
    _smartSpace=addSpace && start!=NSNotFound && NSEqualRanges(after,NSMakeRange(start+output.length,0));
    _englishBoost=NO; _afterEnglish=english;
    _recent=nil;
    if (!_privateMode) {
        NSString *updated=[_context stringByAppendingString:output];
        _context=updated.length>48 ? [updated substringWithRange:[updated rangeOfComposedCharacterSequencesForRange:NSMakeRange(updated.length-48,48)]] : updated;
        if (compound) { _cue=nil; return; }
        BOOL correctedLiteral=_mode==RWEnglish && verifiedRepair && RWEnglishWord(word);
        if ((selection!=RWRaw || correctedLiteral) && (_mode==RWEnglish || !english || RWEnglishWord(word))) {
            [_learning accept:word code:code script:_mode==RWEnglish ? RWEnglishLearningScope : _traditional cue:_cue explicit:(deliberate || continuation) generated:generated oldWord:verifiedRepair ? repair.word : nil oldCode:verifiedRepair ? repair.code : nil deletionDebit:verifiedRepair ? repair.deletionDebit : 0];
            if (start!=NSNotFound && NSEqualRanges(after,NSMakeRange(start+output.length,0))) {
                if (!english && (assembled || generated))
                    [self trackWord:word code:code start:start];
                RWRepair *previous=_history.lastObject;
                if (!english && !continuation && previous && ![previous.code isEqual:RWContinuationCode] && previous.word.length+word.length<=6 &&
                    NSMaxRange(previous.remainingRange)==start &&
                    [previous.remainingText isEqual:previous.word] && [[self readRange:previous.remainingRange] isEqual:previous.word])
                    [self trackWord:[previous.word stringByAppendingString:word]
                               code:[previous.code stringByAppendingString:code] start:previous.remainingRange.location];
                _recent=[[RWRepair alloc] initWithWord:word code:code start:start];
                _recent.cue=_cue;
                if ((selection==RWAutomatic || deliberate) && !generated && !assembled)
                    [self learnPairEndingAt:_recent previous:previous english:english];
                if (_recent) {
                    // Inserting into an earlier position invalidates later offsets.
                    while (_history.count && NSMaxRange(_history.lastObject.remainingRange)>start) [_history removeLastObject];
                    [_history addObject:_recent];
                    if (_history.count>32) [_history removeObjectAtIndex:0];
                }
            }
        }
        _cue=!english && word.length<=12 ? word : nil;
        if (selection!=RWRaw && selection!=RWImplicit && start!=NSNotFound &&
            NSEqualRanges(after,NSMakeRange(start+output.length,0)))
            [self offerContinuationsAfter:word english:english];
    }
}
- (void)pick:(NSUInteger)index selection:(RWSelection)selection {
    if (IsSecureEventInputEnabled()) { [self cancel]; return; }
    if (index>=_choices.count) return;
    RWCandidate *item=_choices[index];
    // A rare selection must not teach a correction alias that bypasses the switch.
    if (item.index==RWRareIndex) {
        [self commitText:item.text english:NO selection:RWRaw]; return;
    }
    if (item==_generatedChoice && _translation) {
        [self commitText:item.text english:NO selection:RWRaw]; return;
    }
    NSString *text=item.index<0 ? item.text : [_engine select:item.index];
    if (_englishPrefixLength && index>0) text=[[_typed substringToIndex:_englishPrefixLength] stringByAppendingString:text];
    // Rime may have offered the same glyph for a shorter prefix (ji in jie → 偈).
    if (!text && !_partial && RWRareCharactersEnabled(_defaults) && [RWRareCharacters(_typed) containsObject:item.text]) {
        [self commitText:item.text english:NO selection:RWRaw]; return;
    }
    if (!text && _engine.raw.length) { _partial=YES; _lettersAfterCaret=0; [self refresh]; return; }
    [self commitText:text ?: item.text english:item.english selection:selection];
}
- (void)finish {
    [self dismissContinuations];
    if (!_typed.length) return;
    if (self.englishInput) {
        [self commitText:_typed english:YES selection:RWRaw];
        return;
    }
    NSString *preview=_partial ? _engine.preedit : _typed;
    if (_choices.count) [self pick:_focus selection:RWImplicit];
    // A host-requested commit must also finish any remaining Rime segments.
    for (NSUInteger i=0; _typed.length && _choices.count && i<32; i++) [self pick:0 selection:RWImplicit];
    if (_typed.length) [self commitText:preview english:NO selection:RWRaw];
}
- (void)reloadIfNeeded {
    if (_reloadEngine) {
        // Apply a newly downloaded grammar only between compositions.
        BOOL dictionaryOnly=[_defaults boolForKey:@"dictionaryOnly"];
        RWEngine *engine=[[RWEngine alloc] initWithDictionaryOnly:dictionaryOnly];
        if (engine) {
            _engine=engine; _probeEngine=nil; _reloadEngine=NO; _dictionaryOnly=dictionaryOnly;
            [_engine setTraditional:_traditional];
        }
    }
}
- (void)beginWord {
    [self reloadIfNeeded];
    [self updateCaret];
    [self verifyRetainedWords];
    NSRange caret=[_client selectedRange];
    RWRepair *pending=(!_privateMode && [_recent readyAt:caret]) ? _recent : nil;
    BOOL contiguous=!caret.length && caret.location!=NSNotFound && caret.location==_nextLocation;
    if (contiguous && _context.length) {
        contiguous=NO;
        if (caret.location>=_context.length) {
            NSRange suffix=NSMakeRange(caret.location-_context.length,_context.length);
            @try { contiguous=[[_client attributedSubstringFromRange:suffix].string isEqual:_context]; }
            @catch (NSException *ex) { contiguous=NO; }
        }
    }
    if (!contiguous) [self forgetContext];
    _habitScores=nil;
    RWRepair *last=_history.lastObject;
    BOOL english=_mode==RWEnglish;
    if (contiguous && _context.length && !_privateMode && !IsSecureEventInputEnabled() &&
        RWHabitsEnabled(_defaults) && last.canStartPair && [last.remainingText isEqual:last.word] &&
        NSMaxRange(last.remainingRange)+(english ? 1 : 0)==caret.location)
        _habitScores=[_learning habitScores:last.word script:english ? RWEnglishLearningScope : _traditional];
    _localContext=nil;
    BOOL inProcess=_mode!=RWEnglish && ([_defaults boolForKey:RWAutoSelect] || (RWActiveJevProvider(_defaults)==RWJevOff ?
        ([_defaults boolForKey:@"appleModelEnabled"] || [_defaults boolForKey:@"pg200Enabled"] || ![_defaults stringForKey:@"ollamaModel"].length) : [_defaults boolForKey:@"jevWithPG200"]));
    if (inProcess && !_privateMode && !IsSecureEventInputEnabled() && !caret.length && caret.location!=NSNotFound && caret.location>0) {
        NSUInteger length=MIN(48,caret.location);
        @try {
            // Cocoa may return a live view of the text storage. Freeze it before composing.
            NSString *before=[[_client attributedSubstringFromRange:NSMakeRange(caret.location-length,length)].string copy];
            if (before.length==length) {
                NSRange newline=[before rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet options:NSBackwardsSearch];
                _localContext=newline.location==NSNotFound ? before : [before substringFromIndex:NSMaxRange(newline)];
            }
        } @catch (NSException *ex) {}
    }
    if (pending) _cue=pending.cue;
    _replacement=pending; _recent=nil;
}
- (NSString *)readRange:(NSRange)range {
    if (!range.length) return @"";
    @try {
        NSString *text=[_client attributedSubstringFromRange:range].string;
        return text.length==range.length ? text.copy : nil;
    } @catch (NSException *ex) { return nil; }
}
- (NSInteger)hostLength {
    @try { return [_client length]; }
    @catch (NSException *ex) { return NSNotFound; }
}
- (BOOL)confirmDeletion {
    RWPendingDeletion *edit=_pendingDeletion;
    if (!edit || _privateMode || IsSecureEventInputEnabled()) return NO;
    NSRange target=edit.range;
    NSRange caret;
    @try { caret=[_client selectedRange]; } @catch (NSException *ex) { return NO; }
    if (!NSEqualRanges(caret,NSMakeRange(target.location,0)) ||
        [self hostLength]!=(NSInteger)(edit.lengthBefore-target.length)) return NO;
    if (![[self readRange:NSMakeRange(target.location-edit.left.length,edit.left.length)] isEqual:edit.left] ||
        ![[self readRange:NSMakeRange(target.location,edit.right.length)] isEqual:edit.right]) return NO;
    _pendingDeletion=nil; _recent=nil;
    for (NSMutableArray *entries in @[_pendingWords,_newlySavedWords]) {
        for (RWRepair *entry in entries.copy) {
            if (NSIntersectionRange(entry.remainingRange,target).length) {
                if (entries==_newlySavedWords) [_learning forgetRetainedWord:entry.word code:entry.code script:_traditional];
                [entries removeObjectIdenticalTo:entry];
            } else [entry applyDeletion:target];
        }
    }
    // Clearing a whole multi-word field (e.g. a search box) is not
    // reliable evidence that any particular choice was wrong.
    if (target.location==0 && target.length==edit.lengthBefore && _history.count>1) {
        [_history removeAllObjects];
        _nextLocation=0;
        return YES;
    }
    // Invalidate either side of a learned pair before shifting its offsets.
    for (RWRepair *entry in _history) {
        RWRepair *prior=entry.pairStart;
        if (!prior || !NSIntersectionRange(NSUnionRange(prior.remainingRange,entry.remainingRange),target).length) continue;
        [_learning recordPair:entry.word after:prior.word script:_mode==RWEnglish ? RWEnglishLearningScope : _traditional undo:YES];
        entry.pairStart=nil;
    }
    NSUInteger count=0;
    for (RWRepair *word in [_history copy]) {
        [word applyDeletion:target];
        if (word.remainingRange.length) continue;
        word.deletionDebit=[_learning recordDeletion:word.word code:word.code script:_mode==RWEnglish ? RWEnglishLearningScope : _traditional cue:word.cue];
        [_history removeObjectIdenticalTo:word];
        _recent=word; count++;
    }
    if (count!=1) _recent=nil;
    _nextLocation=target.location;
    return YES;
}
- (void)observeDeletion:(unsigned short)key option:(BOOL)option {
    if (_privateMode || !_history.count) { [self forgetContext]; return; }
    NSRange caret=[_client selectedRange];
    NSInteger length=[self hostLength];
    if (length<0 || length==NSNotFound) {
        // Some clients report ranges but no document length. Retain the
        // existing verified delete-and-retype path for these clients.
        NSUInteger end=NSMaxRange(_recent.remainingRange);
        BOOL deletingSpace=_mode==RWEnglish && _recent && NSEqualRanges(caret,NSMakeRange(end+1,0)) &&
            [[self readRange:NSMakeRange(end,1)] isEqual:@" "];
        if (key!=51 || option || (!deletingSpace && ![_recent expectBackspaceAt:caret remainingText:[self readRange:_recent.remainingRange]])) _recent=nil;
        [_history removeAllObjects];
        if (_recent) [_history addObject:_recent];
        _context=@""; _localContext=nil; _cue=nil; _nextLocation=NSNotFound; _englishBoost=NO; _afterEnglish=NO;
        return;
    }
    if (caret.location>(NSUInteger)length || caret.length>(NSUInteger)length-caret.location) { [self forgetContext]; return; }
    NSRange target=caret;
    if (!target.length) {
        for (RWRepair *word in _history) {
            NSRange r=word.remainingRange;
            BOOL backward=key==51;
            if (backward ? (caret.location<=r.location || caret.location>NSMaxRange(r)) :
                           (caret.location<r.location || caret.location>=NSMaxRange(r))) continue;
            NSUInteger offset=caret.location-r.location;
            if (option) target=backward ? NSMakeRange(r.location,offset) : NSMakeRange(caret.location,r.length-offset);
            else {
                target=[word.remainingText rangeOfComposedCharacterSequenceAtIndex:offset-(backward ? 1 : 0)];
                target.location+=r.location;
            }
            break;
        }
        // Delete a trailing separator without losing attribution of the preceding word.
        NSUInteger end=NSMaxRange(_history.lastObject.remainingRange);
        if (!target.length && key==51 && !option && caret.location>end && caret.location-end<=4) {
            NSRange separator=NSMakeRange(caret.location-1,1);
            NSString *ch=[self readRange:separator];
            if ([ch isEqual:@" "] || [ch rangeOfCharacterFromSet:NSCharacterSet.punctuationCharacterSet].length) target=separator;
        }
    }
    if (!target.length || target.length>384) { [self forgetContext]; return; }
    NSUInteger covered=0;
    for (RWRepair *word in _history) {
        NSRange overlap=NSIntersectionRange(word.remainingRange,target);
        if (!overlap.length) continue;
        if (![[self readRange:word.remainingRange] isEqual:word.remainingText]) { [self forgetContext]; return; }
        covered+=overlap.length;
    }
    // A selection may include the separator inserted with a smart English word.
    // Only attribute the exact verified word plus its one trailing space.
    if (caret.length && covered!=target.length) {
        NSRange word=_recent.remainingRange;
        if (_mode!=RWEnglish || !word.length || target.location!=word.location ||
            target.length!=word.length+1 || ![[self readRange:NSMakeRange(NSMaxRange(word),1)] isEqual:@" "]) {
            [self forgetContext]; return;
        }
    }
    RWPendingDeletion *edit=[RWPendingDeletion new];
    edit.range=target; edit.lengthBefore=(NSUInteger)length;
    NSUInteger left=MIN(4,target.location), right=MIN(4,(NSUInteger)length-NSMaxRange(target));
    edit.left=[self readRange:NSMakeRange(target.location-left,left)];
    edit.right=[self readRange:NSMakeRange(NSMaxRange(target),right)];
    if (!edit.left || !edit.right) { [self forgetContext]; return; }
    _recent=nil; _pendingDeletion=edit; _context=@""; _localContext=nil; _cue=nil; _englishBoost=NO; _afterEnglish=NO; _nextLocation=NSNotFound;
    __weak RWSession *weakSelf=self;
    for (NSNumber *ms in @[@10,@60,@240]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,ms.intValue*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
            RWSession *s=weakSelf;
            if (s && s->_pendingDeletion==edit && ![s confirmDeletion] && ms.intValue==240) [s forgetContext];
        });
    }
}
- (void)replaceLetters:(NSRange)range with:(NSString *)letters {
    _typed=[_typed stringByReplacingCharactersInRange:range withString:letters];
    NSRange separator=[_typed rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@",.@_+-"] options:NSBackwardsSearch];
    _englishPrefixLength=separator.location==NSNotFound ? 0 : NSMaxRange(separator);
    _lettersAfterCaret=_typed.length-range.location-letters.length;
    [_engine clear];
    if (!self.englishInput) for (NSUInteger i=0;i<_typed.length;i++) [_engine key:tolower((int)[_typed characterAtIndex:i])];
    if (_typed.length) [self refresh];
    else {
        [_client setMarkedText:@"" selectionRange:NSMakeRange(0,0) replacementRange:activeRange()];
        [self reset];
    }
}
- (BOOL)handle:(NSEvent *)event {
    if (IsSecureEventInputEnabled()) { [_modifierTracker reset]; [_panel hideModeHint]; [self cancel]; return NO; }
    BOOL flagsChanged=event.type==NSEventTypeFlagsChanged;
    if (!flagsChanged && event.type!=NSEventTypeKeyDown) return NO;
    NSEventModifierFlags tap=[_modifierTracker consume:event];
    if (flagsChanged && !tap) return NO;
    NSString *pagePunctuation=_pagePunctuation;
    _pagePunctuation=nil;
    NSInteger shortcutKey=flagsChanged ? RWModifierTap : (NSInteger)event.keyCode;
    NSEventModifierFlags shortcutMods=flagsChanged ? tap : event.modifierFlags;
    if (tap==RWDirectTap) {
        RWMode previous=[_defaults integerForKey:_returnModeKey]==RWEnglish ? RWEnglish : RWAuto;
        [self setMode:_mode==RWEnglishDirect ? previous : RWEnglishDirect];
        return NO;
    }
    if (_mode==RWEnglishDirect) return NO;
    BOOL language=RWBindingMatches(RWBinding(_defaults,NO),shortcutKey,shortcutMods);
    BOOL punctuationKey=RWBindingMatches(RWBinding(_defaults,YES),shortcutKey,shortcutMods);
    if (language || punctuationKey) {
        if (!flagsChanged && event.isARepeat) return YES;
        if (language) {
            [self setMode:_mode==RWEnglish ? RWAuto : RWEnglish];
        } else {
            NSInteger punctuation=[_defaults integerForKey:@"punctuationMode"];
            BOOL usesChinese=punctuation==1 || (punctuation!=2 && _mode==RWAuto && !_afterEnglish);
            [_defaults setInteger:usesChinese ? 2 : 1 forKey:@"punctuationMode"];
        }
        return !flagsChanged;
    }
    if (flagsChanged) return NO;
    if (_continuations) {
        NSEventModifierFlags modifiers=event.modifierFlags & (NSEventModifierFlagShift|NSEventModifierFlagOption|NSEventModifierFlagControl|NSEventModifierFlagCommand);
        if (!modifiers && event.keyCode==53) { [self dismissContinuations]; return YES; }
        if (!modifiers && event.keyCode==48) return event.isARepeat || [self acceptContinuation:0];
        if (modifiers==NSEventModifierFlagOption ||
            (!modifiers && _mode==RWAuto && RWContinuationDigitsEnabled(_defaults))) {
            NSString *key=event.charactersIgnoringModifiers;
            unichar digit=key.length==1 ? [key characterAtIndex:0] : 0;
            if (digit>='1' && digit<='9' && (NSUInteger)(digit-'1')<_continuations.count) {
                if (event.isARepeat) return YES;
                if ([self acceptContinuation:digit-'1']) return YES;
            }
        }
        // A stale anchor or an unused number must follow normal text handling.
        [self dismissContinuations];
    }
    BOOL followsSpace=_smartSpace; _smartSpace=NO;
    BOOL afterDigit=_lastKeyWasDigit; _lastKeyWasDigit=NO;
    NSString *chars=event.characters ?: @"";
    NSEventModifierFlags mods=event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
    if (_pendingDeletion && ![self confirmDeletion]) [self forgetContext];
    unsigned short key=event.keyCode;
    BOOL deleteKey=key==51 || key==117;
    if (!_typed.length && deleteKey && !(mods & (NSEventModifierFlagCommand|NSEventModifierFlagControl))) {
        [self observeDeletion:key option:(mods&NSEventModifierFlagOption)!=0]; return NO;
    }
    if (!_typed.length && ((key>=123 && key<=126) || (key==0 && (mods&NSEventModifierFlagCommand) && [chars.lowercaseString isEqual:@"a"]))) {
        _recent=nil; _cue=nil; _localContext=nil; _context=@""; _nextLocation=NSNotFound; _englishBoost=NO; _afterEnglish=NO; return NO;
    }
    NSEventModifierFlags commandMods=mods & (NSEventModifierFlagControl|NSEventModifierFlagOption|NSEventModifierFlagCommand|NSEventModifierFlagShift);
    if (_typed.length && commandMods==NSEventModifierFlagOption && (key==36 || key==76) &&
        [self commitTranslationAt:_focus]) return YES;
    if (!self.englishInput && _typed.length && !_partial && !_privateMode && commandMods==(NSEventModifierFlagControl|NSEventModifierFlagOption) && (key==5 || key==17)) {
        [self requestGeneration:key==5 ? RWSentence : RWTranslation automatic:NO]; return YES;
    }
    if (mods & (NSEventModifierFlagCommand|NSEventModifierFlagControl|NSEventModifierFlagOption)) {
        [self finish]; [self forgetContext]; return NO;
    }
    if (_mode==RWAuto && RWAutoEnglish(_defaults) && !_typed.length && _afterEnglish && key==49 && !commandMods) {
        NSRange before=[_client selectedRange];
        if (_nextLocation!=NSNotFound && NSEqualRanges(before,NSMakeRange(_nextLocation,0)) &&
            _context.length && before.location>=_context.length &&
            [[self readRange:NSMakeRange(before.location-_context.length,_context.length)] isEqual:_context]) {
            [_client insertText:@" " replacementRange:activeRange()];
            _nextLocation=NSMaxRange(before)+1; _englishBoost=YES;
            _context=[_context stringByAppendingString:@" "];
            if (_context.length>48) _context=[_context substringFromIndex:_context.length-48];
            return YES;
        }
    }
    // Only replace the just-inserted separator on the very next keystroke.
    // A manual space, a moved caret or an unverifiable host must be left alone.
    if (followsSpace && chars.length==1 && [@",.!?;:" containsString:chars] &&
        [_defaults integerForKey:@"punctuationMode"]!=1 &&
        NSEqualRanges([_client selectedRange],NSMakeRange(_nextLocation,0))) {
        NSRange space=NSMakeRange(_nextLocation-1,1);
        if ([[self readRange:space] isEqual:@" "]) {
            [_client insertText:chars replacementRange:space];
            [self forgetContext]; return YES;
        }
    }
    if (_mode==RWEnglish && !_typed.length && key==49 && !commandMods) {
        // Let the host insert an intentional separator. Retain history for a verified backspace.
        _recent=nil; _context=@""; _nextLocation=NSNotFound;
        return NO;
    }
    if (_typed.length) {
        NSUInteger caret=_typed.length-_lettersAfterCaret;
        if (!_partial && !commandMods && (key==123 || key==124 || key==115 || key==119)) {
            if (key==123 && caret) _lettersAfterCaret++;
            if (key==124 && _lettersAfterCaret) _lettersAfterCaret--;
            if (key==115) _lettersAfterCaret=_typed.length;
            if (key==119) _lettersAfterCaret=0;
            [_client setMarkedText:_typed selectionRange:NSMakeRange(_typed.length-_lettersAfterCaret,0) replacementRange:activeRange()];
            [self display]; return YES;
        }
        if (!_partial && ((!commandMods && (key==117 || (key==51 && _lettersAfterCaret))) || (key==51 && _englishPrefixLength))) {
            if (key==117 && _lettersAfterCaret) [self replaceLetters:NSMakeRange(caret,1) with:@""];
            if (key==51 && caret) [self replaceLetters:NSMakeRange(caret-1,1) with:@""];
            return YES;
        }
        if (key==51) {
            if (!self.englishInput) [_engine key:0xff08];
            _typed=_partial ? _engine.raw : [_typed substringToIndex:_typed.length-1];
            if (!_typed.length) { [_client setMarkedText:@"" selectionRange:NSMakeRange(0,0) replacementRange:activeRange()]; [self reset]; }
            else [self refresh];
            return YES;
        }
        NSUInteger pageSize=RWCandidatesPerPage(_defaults);
        if (key==53) { [self cancel]; return YES; }
        if (self.englishInput && (key==36 || key==76 || key==48)) {
            [self pick:_focus selection:key==48 ? RWDeliberate : RWEnglishReturn];
            return YES;
        }
        if (key==36 || key==76) { [self commitText:_typed english:YES selection:RWRaw]; return YES; }
        if (key==49) { [self pick:_focus selection:_focus ? RWDeliberate : RWAutomatic]; return YES; }
        if (key==48 && _modelIndex>=0) { [self pick:_modelIndex selection:RWDeliberate]; return YES; }
        BOOL previousPage=!commandMods && ([chars isEqual:@","] || [chars isEqual:@"，"]);
        BOOL nextPage=!commandMods && ([chars isEqual:@"."] || [chars isEqual:@"。"]);
        // Single-page English words still accept punctuation directly.
        BOOL pageWithPunctuation=_mode!=RWEnglish || _choices.count>pageSize;
        if (!pageWithPunctuation && (previousPage || nextPage) && [_defaults integerForKey:@"punctuationMode"]!=1) {
            [self commitText:[_typed stringByAppendingString:previousPage ? @"," : @"."] english:YES selection:RWRaw];
            return YES;
        }
        if (pageWithPunctuation && _choices.count && (previousPage || nextPage)) {
            // Even at a page boundary, a following letter can disambiguate the key.
            if (!_partial && !_lettersAfterCaret && (_mode==RWEnglish || RWAutoEnglish(_defaults)))
                _pagePunctuation=previousPage ? @"," : @".";
            if ((previousPage && _focus/pageSize==0) || (nextPage && _focus/pageSize==(_choices.count-1)/pageSize)) return YES;
            key=previousPage ? 116 : 121;
        }
        if (key==125 || key==126 || key==121 || key==116) {
            NSInteger step=key==125 ? 1 : key==126 ? -1 : key==121 ? (NSInteger)pageSize : -(NSInteger)pageSize;
            _focus=(NSUInteger)MAX(0,MIN((NSInteger)_choices.count-1,(NSInteger)_focus+step));
            ++_revision; _generationStatus=nil; [_pg200 cancel]; [_nova cancel]; [_model cancel]; [_jev cancel]; _modelIndex=-1; [self display]; return YES;
        }
        // Keep addresses in one marked range. A number after explicit paging still selects a candidate.
        if (!_partial && caret && _typed.length<96 && chars.length==1 && (self.englishInput || RWAutoEnglish(_defaults))) {
            BOOL domainDigit=!pagePunctuation && !_focus && [@"0123456789" containsString:chars] && [_typed containsString:@"@"];
            if (domainDigit || [@"@_+-" containsString:chars]) {
                [self replaceLetters:NSMakeRange(caret,0) with:chars];
                return YES;
            }
        }
        if (chars.length==1 && chars.integerValue>=1 && chars.integerValue<=(NSInteger)pageSize) {
            NSUInteger i=(_focus/pageSize)*pageSize+chars.integerValue-1;
            if (i<_choices.count) { [self pick:i selection:RWDeliberate]; return YES; }
        }
    }
    unichar c=chars.length==1 ? [chars characterAtIndex:0] : 0;
    BOOL letter=(c>='a' && c<='z') || (c>='A' && c<='Z');
    if (letter || (c==39 && _typed.length)) {
        if (_lettersAfterCaret) {
            if (_typed.length<96) [self replaceLetters:NSMakeRange(_typed.length-_lettersAfterCaret,0) with:chars];
            return YES;
        }
        // IMK may coalesce insertText and setMarkedText within one key event.
        // Keep the entire spelling in one marked range until confirmation.
        if (pagePunctuation && letter) {
            _typed=[_typed stringByAppendingString:pagePunctuation];
            _englishPrefixLength=_typed.length;
            [_engine clear];
        }
        if (!self.englishInput && RWAutoEnglish(_defaults) && c>='A' && c<='Z' && _typed.length>1 &&
            [_typed isEqual:_typed.lowercaseString] && !RWEnglishWord(_typed) &&
            !_choices.firstObject.english) [self finish];
        if (_englishPrefixLength && _typed.length>=96) {
            [self commitText:[_typed stringByAppendingString:chars] english:YES selection:RWRaw];
            return YES;
        }
        if (_typed.length>=96) [self finish];
        if (!_typed.length) [self beginWord];
        _typed=[_typed stringByAppendingString:chars];
        if (!self.englishInput) [_engine key:tolower((int)c)];
        [self refresh]; return YES;
    }
    if (_typed.length) [self finish];
    static NSDictionary *punct;
    static dispatch_once_t punctOnce;
    dispatch_once(&punctOnce,^{
        punct=@{@"[":@"【",@"]":@"】",@"(":@"（",@")":@"）",@"<":@"《",@">":@"》",@"\\":@"、",@",":@"，",@".":@"。",@"!":@"！",@"?":@"？",@":":@"：",@";":@"；"};
    });
    NSInteger punctuation=[_defaults integerForKey:@"punctuationMode"];
    if ((punctuation==1 || (punctuation==0 && _mode==RWAuto && !_afterEnglish)) && punct[chars]) {
        NSRange before=[_client selectedRange];
        if (!punctuation && before.location>0) {
            // Some clients expose key events but no surrounding text.
            NSString *previous=before.location==NSNotFound ? nil : [self readRange:NSMakeRange(before.location-1,1)];
            if (previous.length ? [NSCharacterSet.decimalDigitCharacterSet characterIsMember:[previous characterAtIndex:0]] : afterDigit) {
                [self forgetContext]; return NO;
            }
        }
        [_client insertText:punct[chars] replacementRange:activeRange()];
        NSRange after=[_client selectedRange];
        if (_history.count && !before.length && _nextLocation==before.location && before.location!=NSNotFound &&
            NSEqualRanges(after,NSMakeRange(before.location+[punct[chars] length],0))) {
            _nextLocation=after.location; _recent=nil; _cue=nil; _localContext=nil; _context=@""; _englishBoost=NO; _afterEnglish=NO;
        } else [self forgetContext];
        return YES;
    }
    [self forgetContext];
    _lastKeyWasDigit=c && [NSCharacterSet.decimalDigitCharacterSet characterIsMember:c];
    return NO;
}
@end
