#import "Panel.h"
#import "Preferences.h"

// Labels share the row button's hit area and accessibility element.
@interface RWRowLabel : NSTextField
@end
@implementation RWRowLabel
- (NSView *)hitTest:(NSPoint)point { return nil; }
@end

static NSPanel *makePanel(void) {
    NSPanel *panel=[[NSPanel alloc] initWithContentRect:NSZeroRect
        styleMask:NSWindowStyleMaskBorderless|NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
    panel.opaque=NO; panel.backgroundColor=NSColor.clearColor; panel.hasShadow=YES;
    panel.level=NSPopUpMenuWindowLevel;
    panel.collectionBehavior=NSWindowCollectionBehaviorCanJoinAllSpaces|NSWindowCollectionBehaviorFullScreenAuxiliary|NSWindowCollectionBehaviorTransient;
    return panel;
}

static NSRect visibleFrameForCaret(NSRect *caret) {
    if (NSEqualRects(*caret,NSZeroRect)) {
        NSPoint mouse=NSEvent.mouseLocation;
        *caret=NSMakeRect(mouse.x,mouse.y,1,16);
    }
    for (NSScreen *screen in NSScreen.screens)
        if (NSPointInRect(caret->origin,screen.frame)) return screen.visibleFrame;
    NSScreen *fallback=NSScreen.mainScreen ?: NSScreen.screens.firstObject;
    return fallback ? fallback.visibleFrame : NSZeroRect;
}

static NSRect anchoredFrame(NSRect caret, NSRect visible, CGFloat width, CGFloat height) {
    CGFloat x=NSMinX(caret), y=NSMinY(caret)-height-4;
    if (y<NSMinY(visible)) y=NSMaxY(caret)+4;
    x=MAX(NSMinX(visible),MIN(x,NSMaxX(visible)-width));
    y=MAX(NSMinY(visible),MIN(y,NSMaxY(visible)-height));
    return NSMakeRect(x,y,width,height);
}

static NSVisualEffectView *popover(CGFloat width, CGFloat height) {
    NSVisualEffectView *view=[[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0,0,width,height)];
    view.material=NSVisualEffectMaterialPopover; view.state=NSVisualEffectStateActive;
    view.wantsLayer=YES; view.layer.cornerRadius=10; view.layer.masksToBounds=YES;
    return view;
}

@implementation RWPanel {
    NSPanel *_window, *_modeHint;
    NSTimer *_hintTimer;
    void (^_click)(NSUInteger, BOOL);
}
- (void)hideModeHint {
    if (!_hintTimer) return;
    [_hintTimer invalidate]; _hintTimer=nil;
    [_modeHint orderOut:nil];
}
- (void)showModeHint:(NSString *)name caret:(NSRect)caret {
    NSRect visible=visibleFrameForCaret(&caret);
    if (NSIsEmptyRect(visible)) { [self hideModeHint]; return; }
    if (!_modeHint) {
        _modeHint=makePanel();
        _modeHint.identifier=@"RimeWhaleModeHint";
        _modeHint.ignoresMouseEvents=YES;
        _modeHint.hidesOnDeactivate=NO;
        _modeHint.animationBehavior=NSWindowAnimationBehaviorNone;
    }
    NSTextField *label=[NSTextField labelWithString:name];
    label.font=[NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
    [label sizeToFit];
    CGFloat width=ceil(NSWidth(label.frame))+44, height=32;
    NSVisualEffectView *view=popover(width,height);
    NSImageView *check=[NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"checkmark.circle.fill" accessibilityDescription:nil]];
    check.contentTintColor=NSColor.controlAccentColor;
    check.frame=NSMakeRect(10,8,16,16);
    [label setFrameOrigin:NSMakePoint(31,floor((height-NSHeight(label.frame))/2))];
    [view addSubview:check]; [view addSubview:label];
    _modeHint.contentView=view;
    [_modeHint setFrame:anchoredFrame(caret,visible,width,height) display:YES];
    [_modeHint orderFrontRegardless];

    // Restart the lifetime on rapid switches, independently of the candidate window.
    [_hintTimer invalidate];
    __weak RWPanel *owner=self;
    _hintTimer=[NSTimer timerWithTimeInterval:0.85 repeats:NO block:^(NSTimer *timer) {
        [owner hideModeHint];
    }];
    [NSRunLoop.mainRunLoop addTimer:_hintTimer forMode:NSRunLoopCommonModes];
}
- (void)openSettings:(id)sender { RWOpenSettings(); }
- (void)hide { [_window orderOut:nil]; _click=nil; }
- (void)pick:(NSButton *)sender { if (_click) _click(sender.tag,NO); }
- (void)translate:(NSButton *)sender { if (_click) _click(sender.tag,YES); }
- (void)show:(NSArray<NSString *> *)words details:(NSArray<NSString *> *)details translations:(NSIndexSet *)translations
   highlight:(NSUInteger)highlight info:(NSString *)info
       caret:(NSRect)caret click:(void (^)(NSUInteger, BOOL))click {
    if (!words.count) { [self hide]; return; }
    [self hideModeHint];
    NSRect visible=visibleFrameForCaret(&caret);
    if (NSIsEmptyRect(visible)) { [self hide]; return; }
    if (!_window) _window=makePanel();
    NSFont *headerFont=[NSFont systemFontOfSize:12], *wordFont=[NSFont systemFontOfSize:16];
    NSFont *numberFont=[NSFont monospacedDigitSystemFontOfSize:16 weight:NSFontWeightRegular];
    CGFloat desired=MAX(205,ceil([info sizeWithAttributes:@{NSFontAttributeName:headerFont}].width)+55);
    CGFloat column=0, detailWidth=0;
    for (NSUInteger i=0;i<words.count;i++) {
        column=MAX(column,ceil([words[i] sizeWithAttributes:@{NSFontAttributeName:wordFont}].width)+64);
        detailWidth=MAX(detailWidth,ceil([details[i] sizeWithAttributes:@{NSFontAttributeName:headerFont}].width));
    }
    desired=MAX(desired,column+detailWidth+32);
    CGFloat width=MIN(MIN(520,desired),visible.size.width);
    CGFloat height=38+words.count*28;
    NSVisualEffectView *view=popover(width,height);
    NSTextField *label=[NSTextField labelWithString:info];
    label.font=headerFont; label.textColor=NSColor.secondaryLabelColor;
    label.frame=NSMakeRect(12,height-25,width-50,18); label.lineBreakMode=NSLineBreakByTruncatingTail;
    [view addSubview:label];
    NSImage *gear=[NSImage imageWithSystemSymbolName:@"gearshape" accessibilityDescription:@"鲸输入法设置"];
    NSButton *settings=[NSButton buttonWithImage:gear target:self action:@selector(openSettings:)];
    settings.bordered=NO; settings.toolTip=@"鲸输入法设置"; settings.accessibilityLabel=@"鲸输入法设置";
    settings.frame=NSMakeRect(width-32,height-29,26,24);
    [view addSubview:settings];
    for (NSUInteger i=0;i<words.count;i++) {
        NSString *number=[NSString stringWithFormat:@"%lu",(unsigned long)i+1];
        NSButton *button=[NSButton buttonWithTitle:@"" target:self action:@selector(pick:)];
        button.bordered=NO; button.tag=i; button.frame=NSMakeRect(8,height-57-i*28,width-16,26);
        button.accessibilityLabel=[NSString stringWithFormat:@"%@ %@",number,words[i]];
        BOOL showDetail=details[i].length && column<width-35;
        // Separate columns keep the word origin independent of digit width and highlight.
        NSTextField *index=[RWRowLabel labelWithString:number];
        index.identifier=@"candidateNumber"; index.font=numberFont; index.alignment=NSTextAlignmentCenter;
        index.frame=NSMakeRect(2,2,22,22); index.accessibilityElement=NO;
        NSTextField *word=[RWRowLabel labelWithString:words[i]];
        word.identifier=@"candidateWord"; word.font=wordFont; word.alignment=NSTextAlignmentLeft;
        word.lineBreakMode=NSLineBreakByTruncatingTail; word.accessibilityElement=NO;
        CGFloat end=showDetail ? column-NSMinX(button.frame) : NSWidth(button.frame);
        word.frame=NSMakeRect(28,2,MAX(0,end-32),22);
        [button addSubview:index]; [button addSubview:word];
        if (i==highlight) { button.wantsLayer=YES; button.layer.cornerRadius=5; button.layer.backgroundColor=[NSColor.controlAccentColor colorWithAlphaComponent:0.22].CGColor; }
        [view addSubview:button];
        if (showDetail) {
            BOOL selectable=[translations containsIndex:i];
            NSButton *detail=[NSButton buttonWithTitle:details[i] target:self action:selectable ? @selector(translate:) : @selector(pick:)];
            detail.tag=i; detail.bordered=NO; detail.font=headerFont;
            detail.contentTintColor=selectable ? NSColor.linkColor : NSColor.secondaryLabelColor;
            detail.alignment=NSTextAlignmentLeft; detail.cell.lineBreakMode=NSLineBreakByTruncatingTail;
            detail.frame=NSMakeRect(column,button.frame.origin.y,width-column-12,26);
            detail.toolTip=selectable ? [@"点击输入英文 · " stringByAppendingString:details[i]] : details[i];
            [view addSubview:detail];
        }
    }
    _click=[click copy]; _window.contentView=view;
    [_window setFrame:anchoredFrame(caret,visible,width,height) display:YES];
    [_window orderFrontRegardless];
}
@end
