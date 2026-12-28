#import "ModelStore.h"
#import "ModelRouter.h"
#import "PG200.h"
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
    return [NSString stringWithFormat:@"下载离线模型…（%lu/2）",(unsigned long)count];
}

@interface RWModelMenuAction : NSObject
@property(weak) NSAlert *settings;
@property(weak) NSButton *packs, *hybrid, *digits;
@end
@implementation RWModelMenuAction
- (void)updateDigits:(NSButton *)follow {
    self.digits.enabled=follow.state==NSControlStateValueOn;
}
- (void)removeModel:(id)sender {
    NSAlert *panel=[NSAlert new];
    panel.messageText=@"删除本地模型";
    NSPopUpButton *models=[[NSPopUpButton alloc] initWithFrame:NSMakeRect(0,0,306,28) pullsDown:NO];
    NSDictionary *names=@{@"wanxiang":@"万象",@"nova":@"Nova GPT-2",@"pg200":@"Suzu PG200"};
    for (NSString *key in @[@"wanxiang",@"nova",@"pg200"]) {
        long long bytes=[RWModelStore managedBytes:key];
        if (!bytes) continue;
        [models addItemWithTitle:[NSString stringWithFormat:@"%@（%.1f MiB）",names[key],bytes/1048576.0]];
        models.lastItem.representedObject=key;
    }
    if (!models.numberOfItems) {
        panel.informativeText=@"没有可删除的本地模型。Ollama 和 Apple 模型由各自的服务管理。";
        [panel addButtonWithTitle:@"完成"]; [panel runModal]; return;
    }
    panel.accessoryView=models;
    panel.informativeText=@"选中的模型文件将永久删除，可以重新下载。基础词库和输入习惯会保留。Ollama 和 Apple 模型由各自的服务管理。";
    [panel addButtonWithTitle:@"取消"];
    NSButton *remove=[panel addButtonWithTitle:@"确认删除"]; remove.hasDestructiveAction=YES;
    if ([panel runModal]!=NSAlertSecondButtonReturn) return;
    NSString *key=models.selectedItem.representedObject;
    NSUserDefaults *d=NSUserDefaults.standardUserDefaults;
    NSError *error=[RWModelStore removeModel:key defaults:d];
    self.packs.title=packTitle();
    if ([key isEqual:@"pg200"] && !RWPG200.installed) {
        self.hybrid.state=NSControlStateValueOff; self.hybrid.enabled=NO;
    }
    self.settings.informativeText=[NSString stringWithFormat:@"当前模型  %@\n组词时，⌃⌥G 转整句，⌃⌥T 中英互译，Tab 采纳。",RWModelStatus(d)];
    NSAlert *result=[NSAlert new];
    result.messageText=error ? @"删除未完成" : [NSString stringWithFormat:@"已删除%@",names[key]];
    result.informativeText=error.localizedDescription ?: [NSString stringWithFormat:@"当前模式为%@。",RWModelStatus(d)];
    [result addButtonWithTitle:@"完成"]; [result runModal];
}

+ (void)showStats:(id)sender {
    NSAlert *panel=[NSAlert new];
    panel.messageText=@"模型统计与自动选模";
    panel.informativeText=@"命中率按选词建议与上屏词一致的比例计算。平均响应时间只计成功返回，不含输入等待。取消和失败计入调用次数。日志最多保留约 4 MiB，不保存输入内容。";
    NSDictionary *stats=[RWModelStats summary];
    NSMutableArray *lines=[NSMutableArray array];
    NSDictionary *history=[NSUserDefaults.standardUserDefaults dictionaryForKey:RWRouteHistory];
    for (NSString *name in [history.allKeys sortedArrayUsingSelector:@selector(localizedStandardCompare:)]) {
        NSDictionary *row=history[name];
        double n=[row[@"n"] doubleValue];
        if (n>0) [lines addObject:[NSString stringWithFormat:@"%@ · 首选命中 %.1f%% · %.1f ms",name,
            100*[row[@"hits"] doubleValue]/n,[row[@"ms"] doubleValue]/n]];
    }
    if (lines.count) [lines insertObject:@"自动选模依据 · 近期首选与上屏一致率，含等待时间" atIndex:0];
    if (stats.count) [lines addObject:@"本地 INFO 日志 · 各模型的原始建议"];
    for (NSString *name in [stats.allKeys sortedArrayUsingSelector:@selector(localizedStandardCompare:)]) {
        NSDictionary *row=stats[name];
        NSInteger hits=[row[@"hit"] integerValue], scored=hits+[row[@"miss"] integerValue], replies=[row[@"response"] integerValue];
        NSString *accuracy=scored ? [NSString stringWithFormat:@"%.1f%%（%ld/%ld）",100.0*hits/scored,(long)hits,(long)scored] : @"暂无样本";
        NSString *mean=replies ? [NSString stringWithFormat:@"%.2f ms",[row[@"ms"] doubleValue]/replies] : @"—";
        [lines addObject:[NSString stringWithFormat:@"%@  ·  %ld 次调用（失败 %ld，取消 %ld）\n命中率 %@    平均响应 %@",name,
            [row[@"calls"] integerValue],[row[@"error"] integerValue],[row[@"cancel"] integerValue],accuracy,mean]];
    }
    NSScrollView *scroll=[[NSScrollView alloc] initWithFrame:NSMakeRect(0,0,378,186)];
    scroll.hasVerticalScroller=YES; scroll.borderType=NSBezelBorder;
    NSTextView *info=[[NSTextView alloc] initWithFrame:scroll.contentView.bounds];
    info.editable=NO; info.verticallyResizable=YES; info.autoresizingMask=NSViewWidthSizable;
    info.string=lines.count ? [lines componentsJoinedByString:@"\n\n"] : @"暂无记录。开启自动选模或本地统计并保存后开始统计。";
    scroll.documentView=info; panel.accessoryView=scroll;
    [panel addButtonWithTitle:@"完成"];
    if (stats.count) [panel addButtonWithTitle:@"显示日志"];
    if ([panel runModal]==NSAlertSecondButtonReturn)
        [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[RWModelStats.logURL]];
}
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
BOOL RWHabitsEnabled(NSUserDefaults *defaults) { return enabledByDefault(defaults,@"predictHabits"); }
BOOL RWContinuationDigitsEnabled(NSUserDefaults *defaults) { return enabledByDefault(defaults,@"continuationDigits"); }
BOOL RWContinuationsEnabled(NSUserDefaults *defaults) { return enabledByDefault(defaults,@"continuations"); }
BOOL RWSentenceSuggestionsEnabled(NSUserDefaults *defaults) { return enabledByDefault(defaults,@"autoSentence"); }
BOOL RWAutoEnglish(NSUserDefaults *defaults) { return enabledByDefault(defaults,@"autoEnglish"); }
BOOL RWRareCharactersEnabled(NSUserDefaults *defaults) { return [defaults boolForKey:@"rareCharacters"]; }
BOOL RWFuzzyEnabled(NSUserDefaults *defaults) { return enabledByDefault(defaults,@"fuzzyPinyin"); }
BOOL RWJevAutoFirst(NSUserDefaults *defaults) { return enabledByDefault(defaults,@"jevAutoFirst"); }

BOOL RWPG200AutoFirst(NSUserDefaults *defaults) { return enabledByDefault(defaults,@"pg200AutoFirst"); }

NSString *RWModelStatus(NSUserDefaults *defaults) {
    if ([defaults boolForKey:@"privateMode"]) return @"私密 · 词库";
    if ([defaults boolForKey:RWAutoSelect]) return RWActiveJevProvider(defaults)==RWJevTypeSafe ? @"自动选模 · 可用 Jev" : @"自动选模 · 仅本机";
    switch (RWActiveJevProvider(defaults)) {
        case RWJevTypeSafe: return [defaults boolForKey:@"jevWithPG200"] ? @"TypeSafe Jev + 本机 PG200" : @"云端 · TypeSafe Jev";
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
    NSView *view=[[NSView alloc] initWithFrame:NSMakeRect(0,0,340,494)];
    alert.accessoryView=view;
    NSTextField *version=[NSTextField labelWithString:[NSString stringWithFormat:@"版本 %@（%@）",
        NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"],NSBundle.mainBundle.infoDictionary[@"CFBundleVersion"]]];
    version.frame=NSMakeRect(0,463,154,22);
    [view addSubview:version];
    NSButton *source=[NSButton buttonWithTitle:@"更新源…" target:RWUpdates.class action:@selector(configure:)];
    source.frame=NSMakeRect(152,459,82,28);
    [view addSubview:source];
    NSButton *check=[NSButton buttonWithTitle:@"检查更新" target:RWUpdates.class action:@selector(check:)];
    check.frame=NSMakeRect(235,459,99,28);
    [view addSubview:check];
    __attribute__((objc_precise_lifetime)) RWModelMenuAction *downloads=[RWModelMenuAction new];
    downloads.settings=alert;
    NSButton *packs=[NSButton buttonWithTitle:packTitle() target:downloads action:@selector(download:)];
    packs.frame=NSMakeRect(0,423,208,28); [view addSubview:packs]; downloads.packs=packs;
    NSButton *remove=[NSButton buttonWithTitle:@"删除模型…" target:downloads action:@selector(removeModel:)];
    remove.frame=NSMakeRect(212,423,122,28); [view addSubview:remove];
    NSButton *router=[NSButton checkboxWithTitle:@"按历史首选命中率和响应速度自动选模" target:nil action:NULL];
    router.frame=NSMakeRect(0,393,336,24); router.state=[d boolForKey:RWAutoSelect]; [view addSubview:router];
    router.toolTip=@"仅在本机保存每种模式的汇总分数。只有已启用直连时才允许 Jev，Ollama 须通过推理检测。关闭后恢复手动选择。";
    NSButton *stats=[NSButton checkboxWithTitle:@"记录模型统计（本地 INFO）" target:nil action:NULL];
    stats.frame=NSMakeRect(0,362,218,24); stats.state=[d boolForKey:RWModelStatsEnabled]; [view addSubview:stats];
    NSButton *summary=[NSButton buttonWithTitle:@"查看统计…" target:RWModelMenuAction.class action:@selector(showStats:)];
    summary.frame=NSMakeRect(222,361,112,28); [view addSubview:summary];
    NSPopUpButton *models=[[NSPopUpButton alloc] initWithFrame:NSMakeRect(0,325,180,28) pullsDown:YES];
    [models addItemWithTitle:@"配置模型"];
    for (NSArray *option in @[@[@"本地模型…",@"--configure-local"],@[@"TypeSafe 直连…",@"--configure-typesafe"]]) {
        [models addItemWithTitle:option[0]];
        models.lastItem.representedObject=option[1];
        models.lastItem.target=RWModelMenuAction.class;
        models.lastItem.action=@selector(open:);
    }
    [view addSubview:models];
    NSButton *phrases=[NSButton buttonWithTitle:@"英文短语替换…" target:RWModelMenuAction.class action:@selector(editExpansions:)];
    phrases.frame=NSMakeRect(186,325,148,28); [view addSubview:phrases];
    NSButton *automatic=[NSButton checkboxWithTitle:@"自动识别英文和中英混输" target:nil action:NULL];
    automatic.frame=NSMakeRect(0,294,194,23); automatic.state=RWAutoEnglish(d); [view addSubview:automatic];
    NSButton *follow=[NSButton checkboxWithTitle:@"上屏后连续联想" target:nil action:NULL];
    follow.frame=NSMakeRect(200,294,140,23); follow.state=RWContinuationsEnabled(d); [view addSubview:follow];
    follow.toolTip=@"关闭后，中英文上屏均不再弹出后续候选。Tab 采纳首条，Esc 收起。";
    NSButton *digits=[NSButton checkboxWithTitle:@"中文联想数字选词" target:nil action:NULL];
    digits.frame=NSMakeRect(200,263,140,23); digits.state=RWContinuationDigitsEnabled(d); [view addSubview:digits];
    digits.toolTip=@"中文联想时按 1–9 选词。要输入数字可先按 Esc。关闭后仍可按 ⌥ 加数字选词。";
    downloads.digits=digits;
    follow.target=downloads; follow.action=@selector(updateDigits:);
    [downloads updateDigits:follow];
    NSButton *sentence=[NSButton checkboxWithTitle:@"长拼音自动建议整句" target:nil action:NULL];
    sentence.toolTip=@"长拼音候选不完整时自动建议整句";
    NSButton *habits=[NSButton checkboxWithTitle:@"按日常搭配预判" target:nil action:NULL];
    habits.frame=NSMakeRect(200,86,140,23); habits.state=RWHabitsEnabled(d); [view addSubview:habits];
    habits.toolTip=@"从连续确认并保留的短词学习。相同搭配重复后，用于联想和输入时的候选排序。仅保存在本机。";
    sentence.frame=NSMakeRect(0,263,194,23); sentence.state=RWSentenceSuggestionsEnabled(d); [view addSubview:sentence];
    NSPopUpButton *size=popup(view,@"每页候选数",@[@"3",@"4",@"5",@"6",@"7",@"8",@"9"],RWCandidatesPerPage(d)-3,228);
    RWShortcutButton *language=[RWShortcutButton addTo:view title:@"中英自动 ↔ 智能英文" y:196 punctuation:NO];
    NSTextField *direct=[NSTextField labelWithString:@"英文直通"];
    direct.frame=NSMakeRect(0,173,145,20); [view addSubview:direct];
    NSTextField *chord=[NSTextField labelWithString:@"Ctrl + Shift（再按返回）"];
    chord.frame=NSMakeRect(145,173,190,20); chord.alignment=NSTextAlignmentCenter; [view addSubview:chord];
    RWShortcutButton *punct=[RWShortcutButton addTo:view title:@"切换中文 / 英文标点" y:141 punctuation:YES];
    NSInteger currentPunct=[d integerForKey:@"punctuationMode"];
    NSPopUpButton *style=popup(view,@"标点模式",@[@"随输入语言",@"中文标点",@"英文标点"],currentPunct>=0 && currentPunct<=2 ? currentPunct : 0,113);
    NSButton *fuzzy=[NSButton checkboxWithTitle:@"自动补充模糊拼音候选" target:nil action:NULL];
    fuzzy.frame=NSMakeRect(0,86,194,23); fuzzy.state=RWFuzzyEnabled(d); [view addSubview:fuzzy];
    NSButton *rare=[NSButton checkboxWithTitle:@"生僻字扩展库" target:nil action:NULL];
    rare.frame=NSMakeRect(200,59,140,23); rare.state=RWRareCharactersEnabled(d); [view addSubview:rare];
    rare.toolTip=@"输入完整拼音后，在已有候选末尾追加生僻字和异体字。离线可用。";
    NSButton *promote=[NSButton checkboxWithTitle:@"Jev 高置信度自动升为首选" target:nil action:NULL];
    promote.frame=NSMakeRect(0,59,198,23); promote.state=RWJevAutoFirst(d); [view addSubview:promote];
    NSButton *native=[NSButton checkboxWithTitle:@"PG200 或 Nova 优势明显时自动升为首选" target:nil action:NULL];
    native.frame=NSMakeRect(0,32,335,23); native.state=RWPG200AutoFirst(d); [view addSubview:native];
    NSButton *hybrid=[NSButton checkboxWithTitle:@"使用云端 Jev 时同时参考本机 PG200" target:nil action:NULL];
    downloads.hybrid=hybrid; hybrid.enabled=RWPG200.installed;
    hybrid.frame=NSMakeRect(0,5,335,23); hybrid.state=[d boolForKey:@"jevWithPG200"]; [view addSubview:hybrid];
    [alert addButtonWithTitle:@"保存"]; [alert addButtonWithTitle:@"取消"];
    for (;;) {
        NSModalResponse response=[alert runModal];
        [language stopRecording]; [punct stopRecording];
        if (response!=NSAlertFirstButtonReturn) return;
        if (!RWBindingMatches(language.binding,[punct.binding[@"key"] integerValue],[punct.binding[@"flags"] unsignedIntegerValue])) break;
        alert.informativeText=@"请选择两组不同的快捷键。";
    }
    [d setBool:router.state==NSControlStateValueOn forKey:RWAutoSelect];
    [d setBool:stats.state==NSControlStateValueOn forKey:RWModelStatsEnabled];
    [d setBool:automatic.state==NSControlStateValueOn forKey:@"autoEnglish"];
    [d setBool:habits.state==NSControlStateValueOn forKey:@"predictHabits"];
    [d setBool:digits.state==NSControlStateValueOn forKey:@"continuationDigits"];
    [d setBool:follow.state==NSControlStateValueOn forKey:@"continuations"];
    [d setBool:sentence.state==NSControlStateValueOn forKey:@"autoSentence"];
    [d setInteger:size.indexOfSelectedItem+3 forKey:@"candidatesPerPage"];
    [language saveTo:d];
    [punct saveTo:d];
    [d setInteger:style.indexOfSelectedItem forKey:@"punctuationMode"];
    [d setBool:rare.state==NSControlStateValueOn forKey:@"rareCharacters"];
    [d setBool:fuzzy.state==NSControlStateValueOn forKey:@"fuzzyPinyin"];
    [d setBool:promote.state==NSControlStateValueOn forKey:@"jevAutoFirst"];
    [d setBool:native.state==NSControlStateValueOn forKey:@"pg200AutoFirst"];
    [d setBool:RWPG200.installed && hybrid.state==NSControlStateValueOn forKey:@"jevWithPG200"];
    RWNotifySettings(d);
}
