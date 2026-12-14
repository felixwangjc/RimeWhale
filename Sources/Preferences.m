#import "ModelStore.h"
#import "Preferences.h"
#import "Jev.h"
#import "Shortcuts.h"
#import "Updates.h"

// Keep modal configuration UI off the process serving synchronous IMK requests.
void RWOpenConfiguration(NSString *option, NSString *issue) {
    static NSMutableDictionary<NSString *,NSTask *> *dialogs;
    if (!dialogs) dialogs=[NSMutableDictionary dictionary];
    NSTask *existing=dialogs[option];
    if (existing.running) {
        NSRunningApplication *app=[NSRunningApplication runningApplicationWithProcessIdentifier:existing.processIdentifier];
        [app activateWithOptions:NSApplicationActivateIgnoringOtherApps];
        return;
    }
    NSTask *task=[NSTask new];
    task.executableURL=NSBundle.mainBundle.executableURL;
    task.arguments=issue.length ? @[option,issue] : @[option];
    task.terminationHandler=^(NSTask *ended) {
        dispatch_async(dispatch_get_main_queue(),^{ if (dialogs[option]==ended) [dialogs removeObjectForKey:option]; });
    };
    NSError *error=nil;
    if ([task launchAndReturnError:&error]) dialogs[option]=task;
    else NSLog(@"打开鲸输入法配置失败：%@",error.localizedDescription);
}

void RWOpenSettings(void) {
    NSURL *launcher=[NSBundle.mainBundle.bundleURL URLByAppendingPathComponent:@"Contents/Helpers/鲸输入法设置.app"];
    [NSWorkspace.sharedWorkspace openApplicationAtURL:launcher configuration:NSWorkspaceOpenConfiguration.configuration completionHandler:^(NSRunningApplication *app, NSError *error){
        if (error) dispatch_async(dispatch_get_main_queue(),^{ RWOpenConfiguration(@"--settings",nil); });
    }];
}

// A batch is activated only once all requested files have been verified.
// A successful first download remains reusable if the second one is cancelled.
BOOL RWUseOfflineModels(NSUserDefaults *d, NSArray<NSString *> *keys, BOOL (^prepare)(NSString *key)) {
    if (!keys.count) return NO;
    for (NSString *key in keys) {
        if (!prepare(key) || ![RWModelStore installed:key]) return NO;
    }
    BOOL nova=[keys containsObject:@"nova"];
    [d setBool:NO forKey:@"dictionaryOnly"];
    [d setBool:NO forKey:@"pg200Enabled"];
    [d setBool:NO forKey:@"appleModelEnabled"];
    [d setBool:nova forKey:@"novaEnabled"];
    [d setBool:nova forKey:@"novaOnly"];
    [d setObject:@"" forKey:@"ollamaModel"];
    RWSetJevProvider(d,RWJevOff);
    return YES;
}

static NSString *packTitle(void) {
    NSUInteger count=([RWModelStore installed:@"wanxiang"] ? 1 : 0)+([RWModelStore installed:@"nova"] ? 1 : 0);
    return [NSString stringWithFormat:@"下载离线模型…（已安装 %lu/2）",(unsigned long)count];
}

@interface RWModelMenuAction : NSObject
@property(weak) NSAlert *settings;
@end
@implementation RWModelMenuAction
- (void)download:(NSButton *)sender {
    NSUserDefaults *d=NSUserDefaults.standardUserDefaults;
    NSAlert *panel=[NSAlert new];
    panel.messageText=@"离线模型";
    panel.informativeText=@"万象负责中文组词，Nova 根据上文排序。下载并启用后将切换到本地模式，下一次输入时生效。";
    NSView *view=[[NSView alloc] initWithFrame:NSMakeRect(0,0,326,72)];
    NSButton *wanxiang=[NSButton checkboxWithTitle:[RWModelStore title:@"万象" key:@"wanxiang"] target:nil action:NULL];
    NSButton *nova=[NSButton checkboxWithTitle:[RWModelStore title:@"Nova GPT-2" key:@"nova"] target:nil action:NULL];
    if ([RWModelStore installed:@"wanxiang"]) wanxiang.title=@"万象（已安装）";
    if ([RWModelStore installed:@"nova"]) nova.title=@"Nova GPT-2（已安装）";
    wanxiang.frame=NSMakeRect(0,38,320,26); nova.frame=NSMakeRect(0,6,320,26);
    wanxiang.state=nova.state=NSControlStateValueOn;
    [view addSubview:wanxiang]; [view addSubview:nova]; panel.accessoryView=view;
    [panel addButtonWithTitle:@"下载并启用"]; [panel addButtonWithTitle:@"取消"];
    NSMutableArray *keys=[NSMutableArray array];
    while (!keys.count) {
        if ([panel runModal]!=NSAlertFirstButtonReturn) return;
        if (wanxiang.state==NSControlStateValueOn) [keys addObject:@"wanxiang"];
        if (nova.state==NSControlStateValueOn) [keys addObject:@"nova"];
        if (!keys.count) panel.informativeText=@"请至少选择一个模型。";
    }
    BOOL success=RWUseOfflineModels(d,keys,^BOOL(NSString *key){
        return [RWModelStore prepareWithProgress:key];
    });
    sender.title=packTitle();
    if (success) {
        self.settings.informativeText=[NSString stringWithFormat:@"当前模型  %@\n组词时，⌃⌥G 转整句，⌃⌥T 中英互译，Tab 采纳。",RWModelStatus(d)];
        NSAlert *done=[NSAlert new]; done.messageText=@"离线模型已就绪";
        done.informativeText=[NSString stringWithFormat:@"当前模式为%@。无需重启输入法。",RWModelStatus(d)];
        [done addButtonWithTitle:@"完成"]; [done runModal];
    }
}

+ (void)editExpansions:(id)sender {
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    NSDictionary *existing=[defaults dictionaryForKey:@"englishExpansions"];
    NSMutableArray *lines=[NSMutableArray array];
    for (NSString *key in [existing.allKeys sortedArrayUsingSelector:@selector(compare:)])
        [lines addObject:[NSString stringWithFormat:@"%@=%@",key,existing[key]]];
    NSAlert *alert=[NSAlert new];
    alert.messageText=@"英文短语替换";
    alert.informativeText=@"每行输入一组缩写和短语，例如 brb=be right back。删除整行即可移除。";
    NSScrollView *scroll=[[NSScrollView alloc] initWithFrame:NSMakeRect(0,0,360,180)];
    scroll.hasVerticalScroller=YES; scroll.borderType=NSBezelBorder;
    NSTextView *editor=[[NSTextView alloc] initWithFrame:scroll.contentView.bounds];
    editor.richText=NO; editor.automaticQuoteSubstitutionEnabled=NO; editor.automaticTextReplacementEnabled=NO;
    editor.verticallyResizable=YES; editor.autoresizingMask=NSViewWidthSizable;
    editor.string=[lines componentsJoinedByString:@"\n"];
    scroll.documentView=editor; alert.accessoryView=scroll;
    [alert addButtonWithTitle:@"保存"]; [alert addButtonWithTitle:@"取消"];
    alert.window.initialFirstResponder=editor;
    while ([alert runModal]==NSAlertFirstButtonReturn) {
        NSMutableDictionary *entries=[NSMutableDictionary dictionary];
        BOOL valid=YES;
        for (NSString *line in [editor.string componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
            NSString *trim=[line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            if (!trim.length) continue;
            NSRange split=[trim rangeOfString:@"="];
            if (split.location==NSNotFound || !split.location || NSMaxRange(split)==trim.length) { valid=NO; break; }
            NSString *key=[[trim substringToIndex:split.location] lowercaseString];
            if (key.length>96 || [key rangeOfString:@"^[a-z]+$" options:NSRegularExpressionSearch].location==NSNotFound || entries[key]) { valid=NO; break; }
            entries[key]=[[trim substringFromIndex:NSMaxRange(split)] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        }
        if (valid) { [defaults setObject:entries forKey:@"englishExpansions"]; RWNotifySettings(defaults); return; }
        alert.informativeText=@"请使用「英文字母=短语」格式，每个缩写只能出现一次。";
    }
}
+ (void)open:(NSMenuItem *)sender { RWOpenConfiguration(sender.representedObject,nil); }
@end

NSUInteger RWCandidatesPerPage(NSUserDefaults *defaults) {
    NSInteger value=[defaults integerForKey:@"candidatesPerPage"];
    return value>=3 && value<=9 ? (NSUInteger)value : 5;
}

static BOOL enabledByDefault(NSUserDefaults *defaults, NSString *key) {
    return ![defaults objectForKey:key] || [defaults boolForKey:key];
}
BOOL RWSentenceSuggestionsEnabled(NSUserDefaults *defaults) { return enabledByDefault(defaults,@"autoSentence"); }
BOOL RWAutoEnglish(NSUserDefaults *defaults) { return enabledByDefault(defaults,@"autoEnglish"); }
BOOL RWFuzzyEnabled(NSUserDefaults *defaults) { return enabledByDefault(defaults,@"fuzzyPinyin"); }
BOOL RWJevAutoFirst(NSUserDefaults *defaults) { return enabledByDefault(defaults,@"jevAutoFirst"); }

BOOL RWPG200AutoFirst(NSUserDefaults *defaults) { return enabledByDefault(defaults,@"pg200AutoFirst"); }

NSString *RWModelStatus(NSUserDefaults *defaults) {
    if ([defaults boolForKey:@"privateMode"]) return @"私密 · 词库";
    switch (RWActiveJevProvider(defaults)) {
        case RWJevTypeSafe: return [defaults boolForKey:@"jevWithPG200"] ? @"TypeSafe Jev + 本机 PG200" : @"云端 · TypeSafe Jev";
        case RWJevVercel: return [defaults boolForKey:@"jevWithPG200"] ? @"Vercel Jev + 本机 PG200" : @"云端 · Vercel Jev";
        case RWJevOff: break;
    }
    if ([defaults boolForKey:@"novaEnabled"])
        return [RWModelStore installed:@"nova"] ?
            ([RWModelStore installed:@"wanxiang"] ? @"本机 · 万象 + Nova" : @"本机 · Nova GPT-2") :
            ([RWModelStore installed:@"wanxiang"] ? @"Nova 待下载 · 万象" : @"Nova 待下载 · 词库");
    if ([defaults boolForKey:@"appleModelEnabled"]) return @"本机 · Apple 端侧模型";
    if ([defaults boolForKey:@"pg200Enabled"]) return @"本机 · Suzu PG200";
    if ([defaults stringForKey:@"ollamaModel"].length) return @"本地 LLM";
    return ![defaults boolForKey:@"dictionaryOnly"] && [RWModelStore installed:@"wanxiang"] ? @"离线 · 万象" : @"离线 · 仅词库";
}

static NSPopUpButton *popup(NSView *parent, NSString *title, NSArray *items, NSInteger selected, CGFloat y) {
    NSTextField *label=[NSTextField labelWithString:title];
    label.frame=NSMakeRect(0,y+4,145,20); [parent addSubview:label];
    NSPopUpButton *box=[[NSPopUpButton alloc] initWithFrame:NSMakeRect(145,y,190,28) pullsDown:NO];
    [box addItemsWithTitles:items]; [box selectItemAtIndex:selected]; [parent addSubview:box]; return box;
}
void RWShowPreferences(void) {
    NSUserDefaults *d=NSUserDefaults.standardUserDefaults;
    NSAlert *alert=[NSAlert new]; alert.messageText=@"鲸输入法设置";
    alert.icon=[NSBundle.mainBundle imageForResource:@"RimeWhale"];
    alert.informativeText=[NSString stringWithFormat:@"当前模型  %@\n组词时，⌃⌥G 转整句，⌃⌥T 中英互译，Tab 采纳。",RWModelStatus(d)];
    NSView *view=[[NSView alloc] initWithFrame:NSMakeRect(0,0,340,432)];
    alert.accessoryView=view;
    NSTextField *version=[NSTextField labelWithString:[NSString stringWithFormat:@"版本 %@（%@）",
        NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"],NSBundle.mainBundle.infoDictionary[@"CFBundleVersion"]]];
    version.frame=NSMakeRect(0,401,154,22);
    [view addSubview:version];
    NSButton *source=[NSButton buttonWithTitle:@"更新源…" target:RWUpdates.class action:@selector(configure:)];
    source.frame=NSMakeRect(152,397,82,28);
    [view addSubview:source];
    NSButton *check=[NSButton buttonWithTitle:@"检查更新" target:RWUpdates.class action:@selector(check:)];
    check.frame=NSMakeRect(235,397,99,28);
    [view addSubview:check];
    __attribute__((objc_precise_lifetime)) RWModelMenuAction *downloads=[RWModelMenuAction new];
    downloads.settings=alert;
    NSButton *packs=[NSButton buttonWithTitle:packTitle() target:downloads action:@selector(download:)];
    packs.frame=NSMakeRect(0,361,334,28); [view addSubview:packs];
    NSPopUpButton *models=[[NSPopUpButton alloc] initWithFrame:NSMakeRect(0,325,180,28) pullsDown:YES];
    [models addItemWithTitle:@"配置模型"];
    for (NSArray *option in @[@[@"本地模型…",@"--configure-local"],@[@"TypeSafe 直连…",@"--configure-typesafe"],@[@"Vercel AI Gateway…",@"--configure-vercel"]]) {
        [models addItemWithTitle:option[0]];
        models.lastItem.representedObject=option[1];
        models.lastItem.target=RWModelMenuAction.class;
        models.lastItem.action=@selector(open:);
    }
    [view addSubview:models];
    NSButton *phrases=[NSButton buttonWithTitle:@"英文短语替换…" target:RWModelMenuAction.class action:@selector(editExpansions:)];
    phrases.frame=NSMakeRect(186,325,148,28); [view addSubview:phrases];
    NSButton *automatic=[NSButton checkboxWithTitle:@"自动识别英文和中英混输" target:nil action:NULL];
    automatic.frame=NSMakeRect(0,294,335,23); automatic.state=RWAutoEnglish(d); [view addSubview:automatic];
    NSButton *sentence=[NSButton checkboxWithTitle:@"长拼音候选不完整时自动建议整句" target:nil action:NULL];
    sentence.frame=NSMakeRect(0,263,335,23); sentence.state=RWSentenceSuggestionsEnabled(d); [view addSubview:sentence];
    NSPopUpButton *size=popup(view,@"每页候选数",@[@"3",@"4",@"5",@"6",@"7",@"8",@"9"],RWCandidatesPerPage(d)-3,228);
    RWShortcutButton *language=[RWShortcutButton addTo:view title:@"切换中文 / 英文" y:196 punctuation:NO];
    RWShortcutButton *punct=[RWShortcutButton addTo:view title:@"切换中文 / 英文标点" y:164 punctuation:YES];
    NSInteger currentPunct=[d integerForKey:@"punctuationMode"];
    NSPopUpButton *style=popup(view,@"标点模式",@[@"随输入语言",@"中文标点",@"英文标点"],currentPunct>=0 && currentPunct<=2 ? currentPunct : 0,132);
    NSButton *fuzzy=[NSButton checkboxWithTitle:@"自动补充模糊拼音候选" target:nil action:NULL];
    fuzzy.frame=NSMakeRect(0,101,335,23); fuzzy.state=RWFuzzyEnabled(d); [view addSubview:fuzzy];
    NSButton *promote=[NSButton checkboxWithTitle:@"Jev 高置信度时自动升为首选" target:nil action:NULL];
    promote.frame=NSMakeRect(0,70,335,23); promote.state=RWJevAutoFirst(d); [view addSubview:promote];
    NSButton *native=[NSButton checkboxWithTitle:@"PG200 或 Nova 优势明显时自动升为首选" target:nil action:NULL];
    native.frame=NSMakeRect(0,39,335,23); native.state=RWPG200AutoFirst(d); [view addSubview:native];
    NSButton *hybrid=[NSButton checkboxWithTitle:@"使用云端 Jev 时同时参考本机 PG200" target:nil action:NULL];
    hybrid.frame=NSMakeRect(0,8,335,23); hybrid.state=[d boolForKey:@"jevWithPG200"]; [view addSubview:hybrid];
    [alert addButtonWithTitle:@"保存"]; [alert addButtonWithTitle:@"取消"];
    for (;;) {
        NSModalResponse response=[alert runModal];
        [language stopRecording]; [punct stopRecording];
        if (response!=NSAlertFirstButtonReturn) return;
        if (!RWBindingMatches(language.binding,[punct.binding[@"key"] integerValue],[punct.binding[@"flags"] unsignedIntegerValue])) break;
        alert.informativeText=@"请选择两组不同的快捷键。";
    }
    [d setBool:automatic.state==NSControlStateValueOn forKey:@"autoEnglish"];
    [d setBool:sentence.state==NSControlStateValueOn forKey:@"autoSentence"];
    [d setInteger:size.indexOfSelectedItem+3 forKey:@"candidatesPerPage"];
    [language saveTo:d];
    [punct saveTo:d];
    [d setInteger:style.indexOfSelectedItem forKey:@"punctuationMode"];
    [d setBool:fuzzy.state==NSControlStateValueOn forKey:@"fuzzyPinyin"];
    [d setBool:promote.state==NSControlStateValueOn forKey:@"jevAutoFirst"];
    [d setBool:native.state==NSControlStateValueOn forKey:@"pg200AutoFirst"];
    [d setBool:hybrid.state==NSControlStateValueOn forKey:@"jevWithPG200"];
    RWNotifySettings(d);
}
