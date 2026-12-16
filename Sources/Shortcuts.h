#import <Cocoa/Cocoa.h>

// Negative key codes distinguish a disabled binding from a modifier-only tap.
enum { RWDisabledKey = -1, RWModifierTap = -2 };
static const NSEventModifierFlags RWDirectTap = NSEventModifierFlagControl | NSEventModifierFlagShift;
NSDictionary *RWBinding(NSUserDefaults *defaults, BOOL punctuation);
NSDictionary *RWRecordedKey(NSEvent *event);
BOOL RWBindingMatches(NSDictionary *binding, NSInteger key, NSEventModifierFlags modifiers);

@interface RWModifierTracker : NSObject
- (NSEventModifierFlags)consume:(NSEvent *)event;
- (void)reset;
@end

@interface RWShortcutButton : NSButton
@property(copy) NSDictionary *binding;
+ (instancetype)addTo:(NSView *)parent title:(NSString *)title y:(CGFloat)y punctuation:(BOOL)punctuation;
- (void)stopRecording;
- (void)saveTo:(NSUserDefaults *)defaults;
@end
