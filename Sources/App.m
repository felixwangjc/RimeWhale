#import "ModelStore.h"
#import "ModelRouter.h"
#import "Offline.h"
#import "Session.h"
#import "English.h"
#import "Jev.h"
#import "Preferences.h"
#import "PG200.h"
#import "Reranker.h"
#import "AppleModel.h"
#import <Carbon/Carbon.h>

static RWLearning *learning;
static IMKServer *server;
static void configureJev(RWJevProvider provider, NSString *issue, void (^finished)(BOOL));

static OSStatus activateSavedJev(RWJevKeyStore *store) {
    OSStatus status=errSecSuccess;
    if ([store readKey:&status allowInteraction:YES].length) return errSecSuccess;
    return status==errSecSuccess ? errSecItemNotFound : status;
}
static BOOL prepareInput(void) {
    static BOOL ready;
    if (!ready) {
        NSString *home=[NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,NSUserDomainMask,YES).firstObject stringByAppendingPathComponent:@"RimeWhale"];
        NSString *data=[NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"Rime"];
        ready=[RWEngine startWithData:data user:[home stringByAppendingPathComponent:@"Rime"]];
        if (ready) learning=[[RWLearning alloc] initWithPath:[home stringByAppendingPathComponent:@"preferences.sqlite3"]];
    }
    return ready;
}

@interface RWInputController : IMKInputController
@end
@implementation RWInputController {
    RWSession *_session;
    NSMenu *_commandMenu;
    NSString *_activeApplication;
}
- (void)activateServer:(id)sender {
    [super activateServer:sender];
    _activeApplication=[NSWorkspace.sharedWorkspace.frontmostApplication.bundleIdentifier copy];
}
// InputMethodKit also asks controllers for menus before there is a text client.
- (RWSession *)sessionForClient:(id)client {
    if (!_session && client && prepareInput())
        _session=[[RWSession alloc] initWithClient:client learning:learning panel:[RWPanel new] defaults:NSUserDefaults.standardUserDefaults];
    return _session;
}
- (BOOL)handleEvent:(NSEvent *)event client:(id)sender {
    return [[self sessionForClient:sender ?: self.client] handle:event];
}
- (void)deactivateServer:(id)sender { [_session leave]; _session=nil; [super deactivateServer:sender]; }
// A host can request a commit without leaving this input session.
- (void)commitComposition:(id)sender { [_session commitComposition]; }
- (void)inputControllerWillClose { [_session leave]; _session=nil; [super inputControllerWillClose]; }
- (NSUInteger)recognizedEvents:(id)sender { return NSEventMaskKeyDown | NSEventMaskFlagsChanged; }
- (RWSession *)commandSession:(id)sender {
    id client=[sender isKindOfClass:NSDictionary.class] ? sender[kIMKCommandClientName] : nil;
    return _session ?: [self sessionForClient:client ?: self.client];
}
- (void)chooseAuto:(id)sender { [[self commandSession:sender] setMode:RWAuto]; }
- (void)chooseDirectEnglish:(id)sender { [[self commandSession:sender] setMode:RWEnglishDirect]; }
- (void)chooseEnglish:(id)sender { [[self commandSession:sender] setMode:RWEnglish]; }
- (void)chooseScript:(id)sender {
    RWSession *session=[self commandSession:sender]; [session setTraditional:!session.traditional];
}
- (void)choosePrivate:(id)sender {
    RWSession *session=[self commandSession:sender]; [session setPrivate:!session.privateMode];
}
- (void)showPreferences:(id)sender { RWOpenSettings(); }
- (void)selectModel:(id)sender { RWOpenConfiguration(@"--configure-local",nil); }
- (void)selectTypeSafe:(id)sender { RWOpenConfiguration(@"--configure-typesafe",_session.jevIssue); }
- (void)disableJev:(id)sender { RWSetJevProvider(NSUserDefaults.standardUserDefaults,RWJevOff); }

static void configureLocalModel(void (^finished)(void));
static void verifyOllama(NSArray<NSString *> *models, NSDictionary *digests, void (^finished)(void)) {
    NSAlert *pick=[NSAlert new]; pick.messageText=@"检测 Ollama 模型";
    pick.informativeText=@"用固定的中文样例试选词，不读取当前输入。首次加载可能需要几十秒，检测通过后即可选择。";
    NSPopUpButton *names=[[NSPopUpButton alloc] initWithFrame:NSMakeRect(0,0,340,28) pullsDown:NO];
    [names addItemsWithTitles:models]; pick.accessoryView=names;
    [pick addButtonWithTitle:@"检测"]; [pick addButtonWithTitle:@"取消"];
    if ([pick runModal]!=NSAlertFirstButtonReturn) { configureLocalModel(finished); return; }
    NSString *name=names.titleOfSelectedItem;
    NSAlert *progress=[NSAlert new]; progress.messageText=[@"正在试运行 " stringByAppendingString:name];
    progress.informativeText=@"正在加载本机模型并验证选词结果。取消不会改变原有检测状态。";
    [progress addButtonWithTitle:@"取消"];
    // A separate helper keeps the network callbacks off the modal run loop.
    NSTask *probe=[NSTask new];
    probe.executableURL=NSBundle.mainBundle.executableURL;
    probe.arguments=@[@"--probe-ollama",name];
    NSError *launchError=nil;
    if (![probe launchAndReturnError:&launchError]) {
        [[NSAlert alertWithError:launchError] runModal]; configureLocalModel(finished); return;
    }
    NSTimer *timer=[NSTimer timerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *timer){
        if (!probe.running) [NSApp stopModalWithCode:NSModalResponseOK];
    }];
    [NSRunLoop.mainRunLoop addTimer:timer forMode:NSModalPanelRunLoopMode];
    NSModalResponse answer=[progress runModal];
    [timer invalidate];
    if (probe.running) [probe terminate];
    if (answer==NSModalResponseOK) {
        BOOL passed=probe.terminationStatus==0;
        NSUserDefaults *d=NSUserDefaults.standardUserDefaults;
        [RWModelRouter check:name digest:digests[name] passed:passed defaults:d];
        RWNotifySettings(d);
        NSAlert *result=[NSAlert new];
        result.messageText=passed ? @"检测通过" : @"未收到有效的选词结果";
        result.informativeText=passed ? [name stringByAppendingString:@" 已可选择。"] : @"请检查 Ollama 是否运行、模型是否完整以及内存是否足够。可以随时重试。";
        [result addButtonWithTitle:@"完成"]; [result runModal];
    }
    configureLocalModel(finished);
}
static void configureLocalModel(void (^finished)(void)) {
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    RWReranker *list=[RWReranker new];
    [list listLocalModels:^(NSArray<NSString *> *models){
        [list close];
        NSAlert *alert=[NSAlert new]; alert.messageText=@"本地模型";
        BOOL present=[RWPG200 installed];
        BOOL installed=present && ![RWModelRouter cooling:@"PG200" defaults:defaults] && [RWPG200 passesInferenceCheck];
        BOOL novaReady=![RWModelRouter cooling:@"Nova" defaults:defaults] && (![RWNovaGPT2 installed] || [RWNovaGPT2 passesInferenceCheck]);
        alert.informativeText=[defaults boolForKey:RWAutoSelect] ? @"自动选模已开启。切换只修改手动模式的首选，并关闭云端授权。" : @"切换到本地模型后会关闭云端建议。";
        NSString *hint=!models ? @"未连接到本机 Ollama。" : models.count ? @"灰色 Ollama 模型可通过「检测…」重新试运行。" : @"未发现本机 Ollama 模型。";
        alert.informativeText=[alert.informativeText stringByAppendingFormat:@"\n%@",hint];
        NSPopUpButton *choices=[[NSPopUpButton alloc] initWithFrame:NSMakeRect(0,0,390,28) pullsDown:NO];
        choices.autoenablesItems=NO; choices.menu.autoenablesItems=NO;
        [choices addItemWithTitle:[RWModelStore title:@"离线 · 万象" key:@"wanxiang"]];
        [choices addItemWithTitle:installed ? @"本机 · Suzu PG200" : present ? @"本机 · Suzu PG200（暂不可用）" : @"本机 · Suzu PG200（待安装）"];
        [choices itemAtIndex:1].enabled=installed;
        NSString *appleIssue=RWAppleAvailabilityIssue();
        if (!appleIssue && [RWModelRouter cooling:@"Apple" defaults:defaults]) appleIssue=@"暂不可用";
        [choices addItemWithTitle:appleIssue ? [@"Apple 端侧模型 · " stringByAppendingString:appleIssue] : @"本机 · Apple 端侧模型"];
        [choices itemAtIndex:2].enabled=appleIssue==nil;
        NSString *nova=installed ? @"本机 · Nova GPT-2 + PG200" : @"本机 · Nova GPT-2";
        [choices addItemWithTitle:[RWModelStore title:nova key:@"nova"]];
        if (!novaReady) choices.lastItem.title=[nova stringByAppendingString:@"（暂不可用）"];
        choices.lastItem.enabled=novaReady;
        if (installed) { [choices addItemWithTitle:[RWModelStore title:@"本机 · 仅 Nova GPT-2" key:@"nova"]]; choices.lastItem.enabled=novaReady; }
        NSInteger dictionaryIndex=choices.numberOfItems;
        [choices addItemWithTitle:@"离线 · 仅词库"];
        alert.informativeText=[alert.informativeText stringByAppendingString:@"\n首次切换到万象或 Nova 时下载模型，升级后可继续使用。"];
        NSString *saved=[defaults stringForKey:@"ollamaModel"];
        NSMenuItem *savedItem=nil;
        for (NSString *name in models) {
            NSNumber *ok=[RWModelRouter checked:name digest:list.modelDigests[name] defaults:defaults];
            BOOL cooling=[RWModelRouter cooling:RWOllamaLabel(name) defaults:defaults];
            NSString *reason=!ok ? @"（待检测）" : !ok.boolValue ? @"（推理失败）" : cooling ? @"（暂不可用）" : @"";
            [choices addItemWithTitle:[NSString stringWithFormat:@"Ollama · %@%@",name,reason]];
            choices.lastItem.representedObject=name;
            choices.lastItem.enabled=!reason.length;
            if ([name isEqual:saved] && choices.lastItem.enabled) savedItem=choices.lastItem;
        }
        if ([defaults boolForKey:@"pg200Enabled"] && installed) [choices selectItemAtIndex:1];
        else if ([defaults boolForKey:@"appleModelEnabled"] && !appleIssue) [choices selectItemAtIndex:2];
        else if ([defaults boolForKey:@"novaEnabled"] && novaReady) [choices selectItemAtIndex:installed && [defaults boolForKey:@"novaOnly"] ? 4 : 3];
        else if (savedItem) [choices selectItem:savedItem];
        else if ([defaults boolForKey:@"dictionaryOnly"] || ![RWModelStore installed:@"wanxiang"]) [choices selectItemAtIndex:dictionaryIndex];
        alert.accessoryView=choices;
        [alert addButtonWithTitle:@"切换"]; [alert addButtonWithTitle:@"取消"];
        [NSApp activateIgnoringOtherApps:YES];
        if (!present) [alert addButtonWithTitle:@"安装 PG200…"];
        NSInteger verifyIndex=alert.buttons.count;
        if (models.count) [alert addButtonWithTitle:@"检测…"];
        NSModalResponse choice=[alert runModal];
        if (models.count && choice==NSAlertFirstButtonReturn+verifyIndex) {
            verifyOllama(models,list.modelDigests,finished); return;
        }
        if (!present && choice==NSAlertThirdButtonReturn) {
            NSURL *setup=[NSBundle.mainBundle URLForResource:@"安装本地PG200模型" withExtension:@"command"];
            if (setup) [NSWorkspace.sharedWorkspace openURL:setup];
        }
        if (choice==NSAlertFirstButtonReturn && choices.selectedItem.enabled) {
            BOOL solo=(installed && choices.indexOfSelectedItem==4) || (!installed && choices.indexOfSelectedItem==3);
            BOOL useNova=solo || choices.indexOfSelectedItem==3;
            NSString *key=useNova ? @"nova" : choices.indexOfSelectedItem==0 ? @"wanxiang" : nil;
            if (key && ![RWModelStore prepareWithProgress:key]) { finished(); return; }
            [defaults setBool:choices.indexOfSelectedItem==dictionaryIndex forKey:@"dictionaryOnly"];
            NSString *model=choices.selectedItem.representedObject ?: @"";
            [defaults setBool:choices.indexOfSelectedItem==1 forKey:@"pg200Enabled"];
            [defaults setBool:choices.indexOfSelectedItem==2 forKey:@"appleModelEnabled"];
            [defaults setBool:solo forKey:@"novaOnly"];
            [defaults setBool:useNova forKey:@"novaEnabled"];
            [defaults setObject:model forKey:@"ollamaModel"];
            RWSetJevProvider(defaults,RWJevOff);
        }
        finished();
    }];
}
static void configureJev(RWJevProvider provider, NSString *issue, void (^finished)(BOOL)) {
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    NSAlert *alert=[NSAlert new];
    NSString *name=@"TypeSafe";
    alert.messageText=[NSString stringWithFormat:@"通过 %@ 使用 Jev",name];
    NSString *info=@"启用后，最近的上文、拼码和最多 16 个候选会发送给 TypeSafe Jev，费用计入 TypeSafe 账户。";
    if (RWActiveJevProvider(defaults)==provider && issue.length) info=[info stringByAppendingFormat:@"\n上次请求：%@",issue];
    alert.informativeText=info;
    NSSecureTextField *field=[[NSSecureTextField alloc] initWithFrame:NSMakeRect(0,0,330,24)];
    field.placeholderString=[NSString stringWithFormat:@"%@ API Key（留空使用已保存的密钥）",name];
    alert.accessoryView=field; [alert.window setInitialFirstResponder:field];
    [alert addButtonWithTitle:@"保存并启用"]; [alert addButtonWithTitle:@"取消"]; [alert addButtonWithTitle:@"删除此密钥"];
    [NSApp activateIgnoringOtherApps:YES];
    [alert.window makeKeyAndOrderFront:nil];
    NSModalResponse action=[alert runModal];
    if (action!=NSAlertFirstButtonReturn && action!=NSAlertThirdButtonReturn) {
        if (finished) finished(NO); return;
    }
    BOOL enable=action==NSAlertFirstButtonReturn;
    NSString *key=[field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    field.stringValue=@"";
    if (!enable && RWActiveJevProvider(defaults)==provider) RWSetJevProvider(defaults,RWJevOff);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        RWJevKeyStore *store=[[RWJevKeyStore alloc] initWithProvider:provider]; OSStatus rc=errSecSuccess;
        if (!enable) rc=[store removeKey];
        else if (key.length) rc=[store saveKey:key];
        if (enable && rc==errSecSuccess) rc=activateSavedJev(store);
        dispatch_async(dispatch_get_main_queue(),^{
            if (rc!=errSecSuccess) {
                NSAlert *failure=[NSAlert new]; failure.messageText=@"Jev 配置未保存";
                failure.informativeText=rc==errSecItemNotFound ? [NSString stringWithFormat:@"请填写 %@ API Key 后启用。",name] :
                    [NSString stringWithFormat:@"无法读取钥匙串中的密钥（%d）。请在 macOS 弹出的授权窗口允许鲸输入法访问，或重新填入密钥。",(int)rc];
                [failure runModal]; if (finished) finished(NO); return;
            }
            if (enable) {
                RWSetJevProvider(defaults,provider);
                if ([defaults boolForKey:@"privateMode"]) {
                    NSAlert *paused=[NSAlert new]; paused.messageText=@"已选中 Jev，模型建议仍处于暂停状态";
                    paused.informativeText=@"可在输入菜单取消勾选「暂停学习和模型建议」。";
                    [paused runModal];
                }
            }
            if (finished) finished(enable);
        });
    });
}
- (NSMenu *)menu {
    if (!_commandMenu) {
        _commandMenu=[[NSMenu alloc] initWithTitle:[NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleName"]];
        _commandMenu.autoenablesItems=NO;
        NSArray *titles=@[@"设置…",@"",RWModeName(RWAuto),RWModeName(RWEnglish),RWModeName(RWEnglishDirect),@"繁體輸出",@"暂停学习和模型建议",@"本地模型…",@"云端 Jev · TypeSafe 直连…",@"关闭云端建议"];
        SEL actions[]={@selector(showPreferences:),NULL,@selector(chooseAuto:),@selector(chooseEnglish:),@selector(chooseDirectEnglish:),@selector(chooseScript:),@selector(choosePrivate:),@selector(selectModel:),@selector(selectTypeSafe:),@selector(disableJev:)};
        for (NSUInteger i=0;i<titles.count;i++) {
            if (i==1 || i==5 || i==7) [_commandMenu addItem:NSMenuItem.separatorItem];
            NSMenuItem *item=[_commandMenu addItemWithTitle:titles[i] action:actions[i] keyEquivalent:@""];
            item.target=actions[i] ? self : nil;
            item.enabled=actions[i]!=NULL;
        }
    }
    NSUserDefaults *d=NSUserDefaults.standardUserDefaults;
    RWJevProvider provider=RWActiveJevProvider(d);
    RWMode mode=_session ? _session.mode : RWModeForApplication(_activeApplication,d);
    for (NSMenuItem *item in _commandMenu.itemArray) {
        if (item.separatorItem) continue;
        SEL action=item.action;
        if (!action) { item.title=RWModelStatus(d); continue; }
        BOOL checked=(action==@selector(chooseAuto:) && mode==RWAuto) ||
            (action==@selector(chooseEnglish:) && mode==RWEnglish) ||
            (action==@selector(chooseDirectEnglish:) && mode==RWEnglishDirect) ||
            (action==@selector(chooseScript:) && [d boolForKey:@"traditional"]) ||
            (action==@selector(choosePrivate:) && [d boolForKey:@"privateMode"]) ||
            (action==@selector(selectTypeSafe:) && provider==RWJevTypeSafe) ||
            (action==@selector(disableJev:) && provider==RWJevOff);
        item.state=checked ? NSControlStateValueOn : NSControlStateValueOff;
    }
    return _commandMenu;
}
@end

int RWTests(NSString *dataDir);
int RWTypingTest(NSString *dataDir);
int RWEnglishBenchmark(NSString *dataDir);
int RWGenerationBenchmark(NSString *dataDir,NSString *model);
int RWModelTest(NSString *model);
int RWOfflineSwitchTest(NSString *data, NSString *mode, NSString *legacy);
int RWModelSessionTest(NSString *dataDir, NSString *model);
int RWNativeTest(RWLearning *learning);
int RWEvaluate(NSString *dataDir,NSString *file,NSString *model,BOOL offline,BOOL native);
int RWJevTests(NSString *dataDir);
int RWKeyTest(void);
int RWPG200Tests(NSString *dataDir);
int RWBenchmarkContext(NSString *route);
int main(int argc, const char **argv) {
    @autoreleasepool {
        NSString *data=[NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"Rime"];
        if (argc==3 && !strcmp(argv[1],"--install-models")) {
            int result=[RWModelStore installPack:@(argv[2])];
            if (!result && !NSProcessInfo.processInfo.environment[@"RIMEWHALE_MODEL_DIR"])
                RWNotifySettings(NSUserDefaults.standardUserDefaults);
            return result;
        }
        if (argc==3 && !strcmp(argv[1],"--migrate-models")) return [RWModelStore migrateFrom:@(argv[2])];
        if (argc==3 && !strcmp(argv[1],"--fetch-model")) return [RWModelStore fetch:@(argv[2])];
        if (argc==3 && !strcmp(argv[1],"--benchmark-context")) return RWBenchmarkContext(@(argv[2]));
        if (argc==3 && !strcmp(argv[1],"--test-generation")) return RWGenerationBenchmark(data,@(argv[2]));
        BOOL preferences=argc==2 && !strcmp(argv[1],"--settings");
        BOOL local=argc==2 && !strcmp(argv[1],"--configure-local");
        if (preferences || local || ((argc==2 || argc==3) && !strcmp(argv[1],"--configure-typesafe"))) {
            [NSApplication sharedApplication];
            [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
            NSMenu *main=[NSMenu new], *edit=[[NSMenu alloc] initWithTitle:@"编辑"];
            NSMenuItem *item=[main addItemWithTitle:@"编辑" action:nil keyEquivalent:@""];
            [edit addItemWithTitle:@"粘贴" action:@selector(paste:) keyEquivalent:@"v"];
            [edit addItemWithTitle:@"全选" action:@selector(selectAll:) keyEquivalent:@"a"];
            item.submenu=edit; NSApp.mainMenu=main;
            dispatch_async(dispatch_get_main_queue(),^{
                [NSApp activateIgnoringOtherApps:YES];
                if (preferences) { RWShowPreferences(); exit(0); }
                if (local) { configureLocalModel(^{ exit(0); }); return; }
                configureJev(RWJevTypeSafe,argc==3 ? @(argv[2]) : nil,^(BOOL enabled){
                    [NSUserDefaults.standardUserDefaults synchronize];
                    exit(enabled ? 0 : 2);
                });
            });
            [NSApp run];
            return 2;
        }
        if (argc==2 && !strcmp(argv[1],"--activate-saved-typesafe")) {
            RWJevKeyStore *store=[[RWJevKeyStore alloc] initWithProvider:RWJevTypeSafe];
            OSStatus status=activateSavedJev(store);
            if (status!=errSecSuccess) {
                fprintf(stderr,"TypeSafe Keychain access returned %d\n",(int)status);
                return 2;
            }
            RWSetJevProvider(NSUserDefaults.standardUserDefaults,RWJevTypeSafe);
            puts("TypeSafe Jev selected and saved Keychain credential readable");
            return 0;
        }
        if ((argc==3 || argc==4) && !strcmp(argv[1],"--evaluate"))
            return RWEvaluate(data,@(argv[2]),argc==4 ? @(argv[3]) : nil,NO,NO);
        if (argc==3 && !strcmp(argv[1],"--evaluate-offline")) return RWEvaluate(data,@(argv[2]),nil,YES,NO);
        if (argc==3 && !strcmp(argv[1],"--evaluate-nova-only")) return RWEvaluate(data,@(argv[2]),@"@nova-only",NO,YES);
        if (argc==3 && !strcmp(argv[1],"--evaluate-nova")) return RWEvaluate(data,@(argv[2]),@"@nova",NO,YES);
        if (argc==3 && !strcmp(argv[1],"--evaluate-apple")) return RWEvaluate(data,@(argv[2]),RWAppleModelID,NO,YES);
        if (argc==3 && !strcmp(argv[1],"--evaluate-pg200")) return RWEvaluate(data,@(argv[2]),nil,NO,YES);
        if (argc==2 && !strcmp(argv[1],"--pg200-test")) return RWPG200Tests(data);
        if ((argc==3 || argc==4) && !strcmp(argv[1],"--test-offline-switch"))
            return RWOfflineSwitchTest(data,@(argv[2]),argc==4 ? @(argv[3]) : nil);
        if (argc==2 && !strcmp(argv[1],"--offline-test")) return RWModelSessionTest(data,@"");
        if (argc==3 && !strcmp(argv[1],"--model-test")) return RWModelTest(@(argv[2]));
        if (argc==3 && !strcmp(argv[1],"--model-session-test")) return RWModelSessionTest(data,@(argv[2]));
        if (argc==2 && !strcmp(argv[1],"--jev-test")) return RWJevTests(data);
        if (argc==2 && !strcmp(argv[1],"--keychain-test")) return RWKeyTest();
        if (argc==2 && !strcmp(argv[1],"--self-test")) return RWTests(data);
        if (argc==2 && !strcmp(argv[1],"--english-benchmark")) return RWEnglishBenchmark(data);
        if (argc==2 && !strcmp(argv[1],"--typing-test")) return RWTypingTest(data);
        if (argc==2 && !strcmp(argv[1],"--native-test")) {
            [NSApplication sharedApplication];
            NSString *temp=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
            if (![RWEngine startWithData:data user:temp]) return 1;
            learning=[[RWLearning alloc] initWithPath:[temp stringByAppendingPathComponent:@"test.sqlite3"]];
            server=[[IMKServer alloc] initWithName:[@"RimeWhale_Test_" stringByAppendingString:NSUUID.UUID.UUIDString] bundleIdentifier:NSBundle.mainBundle.bundleIdentifier];
            int result=server ? RWNativeTest(learning) : 2;
            learning=nil;
            [[NSFileManager defaultManager] removeItemAtPath:temp error:nil];
            return result;
        }
        if (argc==3 && !strcmp(argv[1],"--probe-ollama")) {
            RWReranker *probe=[RWReranker new];
            __block int result=-1;
            [probe probe:@(argv[2]) completion:^(BOOL ok){ result=ok ? 0 : 1; }];
            NSDate *limit=[NSDate dateWithTimeIntervalSinceNow:96];
            while (result<0 && limit.timeIntervalSinceNow>0)
                [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
            [probe close];
            return result<0 ? 2 : result;
        }
        if (argc==2 && !strcmp(argv[1],"--list-ollama-models")) {
            __block BOOL done=NO;
            __block BOOL success=NO;
            RWReranker *list=[RWReranker new];
            [list listLocalModels:^(NSArray<NSString *> *models){
                success=models!=nil;
                for (NSString *name in models) puts(name.UTF8String);
                done=YES;
            }];
            NSDate *until=[NSDate dateWithTimeIntervalSinceNow:3];
            while (!done && until.timeIntervalSinceNow>0)
                [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:until];
            [list close];
            return success ? 0 : 2;
        }
        if (argc==2 && !strcmp(argv[1],"--refresh-current")) {
            // After an in-place upgrade, reconnect only an already selected
            // Whale source. Never change the user's active keyboard layout.
            TISInputSourceRef current=TISCopyCurrentKeyboardInputSource();
            if (!current) return 0;
            NSString *source=(__bridge NSString *)TISGetInputSourceProperty(current,kTISPropertyInputSourceID);
            NSString *mode=[NSBundle.mainBundle.bundleIdentifier stringByAppendingString:@".Bilingual"];
            OSStatus status=[source isEqual:mode] ? TISSelectInputSource(current) : noErr;
            CFRelease(current);
            return status==noErr ? 0 : 1;
        }
        if (argc==2 && !strcmp(argv[1],"--register")) {
            OSStatus s=TISRegisterInputSource((__bridge CFURLRef)NSBundle.mainBundle.bundleURL);
            if (s) { fprintf(stderr,"TISRegisterInputSource: %d\n",(int)s); return 1; }
            NSString *bundleID=NSBundle.mainBundle.bundleIdentifier;
            NSDictionary *parentQuery=@{(__bridge NSString *)kTISPropertyInputSourceID:bundleID};
            NSArray *parents=CFBridgingRelease(TISCreateInputSourceList((__bridge CFDictionaryRef)parentQuery,true));
            for (id source in parents) {
                TISInputSourceRef ref=(__bridge TISInputSourceRef)source;
                if (TISGetInputSourceProperty(ref,kTISPropertyInputSourceIsEnableCapable)==kCFBooleanTrue)
                    TISEnableInputSource(ref);
            }
            NSString *modeID=[bundleID stringByAppendingString:@".Bilingual"];
            NSDictionary *query=@{(__bridge NSString *)kTISPropertyInputSourceID:modeID};
            NSArray *list=CFBridgingRelease(TISCreateInputSourceList((__bridge CFDictionaryRef)query,true));
            BOOL enabled=NO;
            for (id source in list) {
                TISInputSourceRef ref=(__bridge TISInputSourceRef)source;
                if (TISGetInputSourceProperty(ref,kTISPropertyInputSourceIsEnableCapable)==kCFBooleanTrue)
                    enabled|=TISEnableInputSource(ref)==noErr;
                enabled|=TISGetInputSourceProperty(ref,kTISPropertyInputSourceIsEnabled)==kCFBooleanTrue;
            }
            return enabled ? 0 : 2;
        }
        if (argc>1 && !strncmp(argv[1],"--",2)) return 2;
        [NSApplication sharedApplication];
        server=[[IMKServer alloc] initWithName:@"RimeWhale_Connection" bundleIdentifier:NSBundle.mainBundle.bundleIdentifier];
        if (!server) return 2;
        [NSDistributedNotificationCenter.defaultCenter addObserverForName:RWModelSettingsChanged
            object:NSBundle.mainBundle.bundleIdentifier queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){
                NSNumber *senderPID=note.userInfo[@"pid"];
                if ([senderPID isKindOfClass:NSNumber.class] && senderPID.intValue==NSProcessInfo.processInfo.processIdentifier) return;
                NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
                [defaults synchronize];
                [RWModelRouter refreshLocalModels:defaults];
                [RWOffline releaseIfRemoved];
                [RWPG200 releaseRemovedModels];
                [NSNotificationCenter.defaultCenter postNotificationName:RWModelSettingsChanged object:defaults];
            }];
        [NSApp run];
    }
    return 0;
}
