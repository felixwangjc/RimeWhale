#import "Shortcuts.h"
#import <Carbon/Carbon.h>
#import <IOKit/hidsystem/IOLLEvent.h>

static const NSEventModifierFlags mask = NSEventModifierFlagControl | NSEventModifierFlagOption |
    NSEventModifierFlagShift | NSEventModifierFlagCommand;

static NSString *preference(BOOL punctuation) {
    return punctuation ? @"punctuationShortcut" : @"languageShortcutV2";
}

static NSDictionary *bindingFor(NSInteger key, NSEventModifierFlags flags, NSString *name) {
    return @{@"key":@(key), @"flags":@(flags & mask), @"name":name};
}

NSDictionary *RWBinding(NSUserDefaults *defaults, BOOL punctuation) {
    id saved=[defaults objectForKey:preference(punctuation)];
    if ([saved isKindOfClass:NSDictionary.class] && [saved[@"key"] isKindOfClass:NSNumber.class] &&
        [saved[@"flags"] isKindOfClass:NSNumber.class] && [saved[@"name"] isKindOfClass:NSString.class]) {
        if (!RWBindingMatches(saved,RWModifierTap,RWDirectTap)) return saved;
        // A previous modifier-only assignment is now reserved for direct input.
        return punctuation ? bindingFor(RWDisabledKey,0,@"") : bindingFor(RWModifierTap,NSEventModifierFlagShift,@"");
    }
    // Previous releases stored the index in a fixed menu.
    if (!punctuation && !saved) {
        NSInteger legacy=[defaults integerForKey:@"languageShortcut"];
        if (legacy>0 && legacy<=4) saved=@(legacy);
    }
    static NSArray *oldBindings;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        NSEventModifierFlags controlOption=NSEventModifierFlagControl|NSEventModifierFlagOption;
        NSEventModifierFlags controlShift=NSEventModifierFlagControl|NSEventModifierFlagShift;
        oldBindings=@[bindingFor(49,controlOption,@"空格"),bindingFor(49,controlShift,@"空格"),
                      bindingFor(47,controlOption,@"."),bindingFor(47,controlShift,@"."),
                      bindingFor(RWDisabledKey,0,@""),bindingFor(RWModifierTap,NSEventModifierFlagShift,@"")];
    });
    NSInteger index=[saved isKindOfClass:NSNumber.class] ? [saved integerValue] : -1;
    if (index<0 || index>(punctuation ? 4 : 5)) index=punctuation ? 2 : 5;
    return oldBindings[index];
}

BOOL RWBindingMatches(NSDictionary *binding, NSInteger key, NSEventModifierFlags modifiers) {
    return key!=RWDisabledKey && [binding[@"key"] integerValue]==key &&
        [binding[@"flags"] unsignedIntegerValue]==(modifiers & mask);
}

static NSEventModifierFlags modifierForKey(unsigned short key) {
    switch (key) {
        case kVK_Shift: case kVK_RightShift: return NSEventModifierFlagShift;
        case kVK_Command: case kVK_RightCommand: return NSEventModifierFlagCommand;
        case kVK_Control: case kVK_RightControl: return NSEventModifierFlagControl;
        case kVK_Option: case kVK_RightOption: return NSEventModifierFlagOption;
        default: return 0;
    }
}

@implementation RWModifierTracker {
    NSEventModifierFlags _held, _peak;
    BOOL _bothShifts;
    NSTimeInterval _lastEventTime;
}
- (void)reset { _held=0; _peak=0; _bothShifts=NO; _lastEventTime=0; }
- (NSEventModifierFlags)consume:(NSEvent *)event {
    NSEventModifierFlags current=event.modifierFlags & mask;
    // Ignore a delayed replay of the down event after a shifted character.
    if (event.timestamp>0) {
        if (event.type==NSEventTypeFlagsChanged && event.timestamp<_lastEventTime) return 0;
        _lastEventTime=MAX(_lastEventTime,event.timestamp);
    }
    if (event.type!=NSEventTypeFlagsChanged) {
        // A printable key or shortcut always disqualifies the pending tap.
        _held=current; _peak=0;
        if (!(current & NSEventModifierFlagShift)) _bothShifts=NO;
        return 0;
    }
    NSEventModifierFlags result=0;
    NSEventModifierFlags changed=modifierForKey(event.keyCode);
    // After a window switch, a key-up from the old client may report an empty
    // mask while the new client is holding Shift. It cannot end this gesture.
    if (_peak && changed && !(changed & (_held | current))) return 0;
    NSEventModifierFlags sides=event.modifierFlags & (NX_DEVICELSHIFTKEYMASK|NX_DEVICERSHIFTKEYMASK);
    if (sides==(NX_DEVICELSHIFTKEYMASK|NX_DEVICERSHIFTKEYMASK)) _bothShifts=YES;
    if ((event.modifierFlags & NSEventModifierFlagFunction) || _bothShifts) {
        _peak=0;
    } else if (!current) {
        result=_peak;
        _peak=0;
    } else if (changed==NSEventModifierFlagShift && current==NSEventModifierFlagShift) {
        // A new physical Shift down is authoritative even if the client omitted
        // the previous key-up. Repeated reports of this down remain one tap.
        _peak=current;
    } else if (!_held) {
        _peak=current;
    } else if ((_held & current)==_held && _peak==_held && (current!=_held || (changed & current))) {
        _peak=current;
    } else if ((_held & current)!=current || current==_held) {
        _peak=0;
    }
    if (!(current & NSEventModifierFlagShift)) _bothShifts=NO;
    _held=current;
    return result;
}
@end

NSDictionary *RWRecordedKey(NSEvent *event) {
    NSInteger code=event.keyCode;
    NSEventModifierFlags flags=event.modifierFlags & mask;
    if (!flags && (code==51 || code==117)) return bindingFor(RWDisabledKey,0,@"");
    NSString *characters=event.charactersIgnoringModifiers;
    unichar ch=characters.length ? [characters characterAtIndex:0] : 0;
    BOOL functionKey=ch>=NSF1FunctionKey && ch<=NSF35FunctionKey;
    if (!functionKey && !(flags & (NSEventModifierFlagControl|NSEventModifierFlagOption|NSEventModifierFlagCommand))
        && !(flags==NSEventModifierFlagShift && (code==49 || code==36 || code==48))) return nil;
    NSDictionary *names=@{@49:@"空格",@36:@"Return",@76:@"Enter",@48:@"Tab",@51:@"⌫",@117:@"⌦",
                          @53:@"Esc",@123:@"←",@124:@"→",@125:@"↓",@126:@"↑",@115:@"Home",
                          @119:@"End",@116:@"Page Up",@121:@"Page Down",@47:@".",@43:@","};
    NSString *name=names[@(code)] ?: characters.uppercaseString;
    if (functionKey) name=[NSString stringWithFormat:@"F%d",ch-NSF1FunctionKey+1];
    if (!name.length) return nil;
    return bindingFor(code,flags,name);
}

static NSString *bindingTitle(NSDictionary *binding) {
    NSInteger key=[binding[@"key"] integerValue];
    if (key==RWDisabledKey) return @"已关闭";
    NSEventModifierFlags flags=[binding[@"flags"] unsignedIntegerValue];
    if (key==RWModifierTap && flags==NSEventModifierFlagShift) return @"单按 Shift（左或右）";
    NSMutableString *title=[NSMutableString string];
    if (flags & NSEventModifierFlagControl) [title appendString:@"⌃"];
    if (flags & NSEventModifierFlagOption) [title appendString:@"⌥"];
    if (flags & NSEventModifierFlagShift) [title appendString:@"⇧"];
    if (flags & NSEventModifierFlagCommand) [title appendString:@"⌘"];
    if (key==RWModifierTap) return [@"单按 " stringByAppendingString:title];
    return [title stringByAppendingFormat:@" %@",binding[@"name"]];
}

@implementation RWShortcutButton {
    BOOL _punctuation;
    id _monitor;
    RWModifierTracker *_tracker;
}
+ (instancetype)addTo:(NSView *)parent title:(NSString *)title y:(CGFloat)y punctuation:(BOOL)punctuation {
    NSTextField *label=[NSTextField labelWithString:title];
    label.frame=NSMakeRect(0,y+4,145,20);
    [parent addSubview:label];
    RWShortcutButton *button=[[self alloc] initWithFrame:NSMakeRect(145,y,190,28)];
    button->_punctuation=punctuation;
    button.binding=RWBinding(NSUserDefaults.standardUserDefaults,punctuation);
    button.title=bindingTitle(button.binding);
    button.bezelStyle=NSBezelStyleRounded;
    button.target=button;
    button.action=@selector(record:);
    button.accessibilityLabel=title;
    button.toolTip=@"点击后按快捷键。Esc 取消，Delete 关闭。";
    [parent addSubview:button];
    return button;
}
- (void)saveTo:(NSUserDefaults *)defaults {
    [defaults setObject:self.binding forKey:preference(_punctuation)];
}
- (void)lostFocus:(NSNotification *)notification { [self stopRecording]; }
- (void)stopRecording {
    if (!_monitor) return;
    [NSEvent removeMonitor:_monitor];
    _monitor=nil;
    [NSNotificationCenter.defaultCenter removeObserver:self name:NSWindowDidResignKeyNotification object:nil];
    self.title=bindingTitle(self.binding);
}
- (void)record:(id)sender {
    if (_monitor) return;
    self.title=@"请按快捷键…";
    _tracker=[RWModifierTracker new];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(lostFocus:) name:NSWindowDidResignKeyNotification object:self.window];
    __weak RWShortcutButton *weakSelf=self;
    _monitor=[NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown|NSEventMaskFlagsChanged|NSEventMaskLeftMouseDown
        handler:^NSEvent *(NSEvent *event) {
            RWShortcutButton *button=weakSelf;
            if (!button) return event;
            if (event.type==NSEventTypeLeftMouseDown || !button.window.isKeyWindow) {
                [button stopRecording]; return event;
            }
            NSEventModifierFlags tap=[button->_tracker consume:event];
            if (event.type==NSEventTypeFlagsChanged) {
                if (!tap) return nil;
                if (tap==RWDirectTap) { button.title=@"已用于英文直通，请重按"; return nil; }
                button.binding=bindingFor(RWModifierTap,tap,@"");
            } else if (event.keyCode!=53 || (event.modifierFlags & mask)) {
                NSDictionary *entry=RWRecordedKey(event);
                if (!entry) { button.title=@"请加 ⌃、⌥ 或 ⌘"; return nil; }
                button.binding=entry;
            }
            [button stopRecording];
            return nil;
        }];
}
@end
