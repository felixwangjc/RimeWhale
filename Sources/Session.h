#import <InputMethodKit/InputMethodKit.h>
#import "Engine.h"
#import "Learning.h"
#import "Panel.h"
typedef NS_ENUM(NSInteger, RWMode) { RWAuto, RWChinese, RWEnglishDirect, RWEnglish };
RWMode RWModeForApplication(NSString *bundleID, NSUserDefaults *defaults);
@class RWJev, RWPG200Result;
@interface RWSession : NSObject
- (instancetype)initWithClient:(id<IMKTextInput>)client learning:(RWLearning *)learning
                         panel:(RWPanel *)panel defaults:(NSUserDefaults *)defaults;
- (instancetype)initWithClient:(id<IMKTextInput>)client learning:(RWLearning *)learning
                         panel:(RWPanel *)panel defaults:(NSUserDefaults *)defaults jev:(RWJev *)jev;
- (BOOL)handle:(NSEvent *)event;
- (BOOL)canPromoteCandidateAtIndex:(NSUInteger)index;
- (void)finish;
- (void)cancel;
- (void)commitComposition;
- (void)leave;
- (void)setMode:(RWMode)mode;
- (void)setTraditional:(BOOL)traditional;
- (void)setPrivate:(BOOL)privateMode;
- (void)modelChanged;
@property(readonly) RWMode mode;
@property(readonly) BOOL traditional, privateMode;
@property(readonly) NSArray<RWCandidate *> *choices;
@property(readonly) NSString *suggestedWord, *generationStatus;
@property(readonly) NSString *jevIssue, *automaticRoute;
@property(readonly) NSUInteger modelCandidateLimit;
@property(readonly) BOOL pg200Finished, appleFinished, novaFinished, novaUnavailable;
@property(readonly) RWPG200Result *pg200Result;
@end
