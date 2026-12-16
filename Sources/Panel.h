#import <Cocoa/Cocoa.h>
@interface RWPanel : NSObject
- (void)show:(NSArray<NSString *> *)words details:(NSArray<NSString *> *)details translations:(NSIndexSet *)translations
   highlight:(NSUInteger)highlight info:(NSString *)info
       caret:(NSRect)caret click:(void (^)(NSUInteger, BOOL))click;
- (void)hide;
- (void)showModeHint:(NSString *)name caret:(NSRect)caret;
- (void)hideModeHint;
@end
