#import "Updates.h"

static NSString *const sourceKey=@"updateManifestURL";
static NSString *const releaseFolder=@"~/Documents/RimeWhale/build/release";

static NSURL *httpsURL(NSString *text) {
    if (![text isKindOfClass:NSString.class]) return nil;
    NSURL *url=[NSURL URLWithString:text];
    if (![url.scheme.lowercaseString isEqual:@"https"] || !url.host.length || url.user || url.password) return nil;
    return url;
}

static BOOL validVersion(NSString *version) {
    return [version isKindOfClass:NSString.class] && version.length<=32 &&
        [version rangeOfString:@"^[0-9]+[.][0-9]+[.][0-9]+$" options:NSRegularExpressionSearch].location!=NSNotFound;
}

@implementation RWUpdates
+ (void)configure:(id)sender {
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    NSAlert *dialog=[NSAlert new];
    dialog.messageText=@"更新源";
    dialog.informativeText=[NSString stringWithFormat:@"留空时检查本机发布目录 %@。也可填写 HTTPS 更新清单地址。",releaseFolder];
    NSTextField *field=[[NSTextField alloc] initWithFrame:NSMakeRect(0,0,365,26)];
    field.placeholderString=@"https://example.com/latest.json";
    field.stringValue=[defaults stringForKey:sourceKey] ?: @"";
    dialog.accessoryView=field;
    [dialog addButtonWithTitle:@"保存"]; [dialog addButtonWithTitle:@"取消"];
    dialog.window.initialFirstResponder=field;
    while ([dialog runModal]==NSAlertFirstButtonReturn) {
        NSString *text=[field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!text.length) [defaults removeObjectForKey:sourceKey];
        else if (httpsURL(text)) [defaults setObject:text forKey:sourceKey];
        else { dialog.informativeText=@"请输入有效的 HTTPS 地址，或留空使用本机发布目录。"; continue; }
        [defaults synchronize];
        return;
    }
}

+ (NSURL *)latestInDirectory:(NSURL *)directory version:(NSString **)version error:(NSError **)error {
    NSArray *files=[NSFileManager.defaultManager contentsOfDirectoryAtURL:directory
        includingPropertiesForKeys:@[NSURLIsRegularFileKey,NSURLIsSymbolicLinkKey,NSURLFileSizeKey]
        options:NSDirectoryEnumerationSkipsHiddenFiles error:error];
    NSString *prefix=@"RimeWhale-";
#if defined(__arm64__)
    NSString *suffix=@"-arm64.dmg";
#else
    NSString *suffix=@"-x86_64.dmg";
#endif
    NSURL *latest=nil;
    NSString *best=nil;
    for (NSURL *url in files) {
        NSString *name=url.lastPathComponent;
        if (![name hasPrefix:prefix] || ![name hasSuffix:suffix] || name.length<=prefix.length+suffix.length) continue;
        NSString *candidate=[name substringWithRange:NSMakeRange(prefix.length,name.length-prefix.length-suffix.length)];
        if (!validVersion(candidate)) continue;
        NSNumber *regular=nil, *link=nil, *size=nil;
        [url getResourceValue:&regular forKey:NSURLIsRegularFileKey error:nil];
        [url getResourceValue:&link forKey:NSURLIsSymbolicLinkKey error:nil];
        [url getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
        if (!regular.boolValue || link.boolValue || !size.unsignedLongLongValue) continue;
        if (!best || [candidate compare:best options:NSNumericSearch]==NSOrderedDescending) {
            latest=url; best=candidate;
        }
    }
    if (version) *version=best;
    return latest;
}

+ (NSURL *)parseManifest:(NSData *)data version:(NSString **)version {
    if (!data.length || data.length>65536) return nil;
    id manifest=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![manifest isKindOfClass:NSDictionary.class] || !validVersion(manifest[@"version"])) return nil;
    NSURL *url=httpsURL(manifest[@"url"]);
    if (url && version) *version=manifest[@"version"];
    return url;
}

+ (void)showResult:(NSDictionary *)result {
    NSButton *button=result[@"button"];
    button.enabled=YES; button.title=@"检查更新";
    if (!button.window.visible) return;
    NSURL *url=result[@"url"];
    NSString *current=NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"];
    NSString *latest=result[@"version"];
    NSAlert *alert=[NSAlert new];
    NSString *source=result[@"source"];
    BOOL newer=url && [latest compare:current options:NSNumericSearch]==NSOrderedDescending;
    if (!url) {
        alert.messageText=@"无法检查更新";
        alert.informativeText=[NSString stringWithFormat:@"%@\n%@",source,result[@"issue"]];
    } else {
        alert.messageText=newer ? [@"发现新版本 " stringByAppendingString:latest] : @"当前更新源没有更新版本";
        alert.informativeText=[NSString stringWithFormat:@"已安装 %@，可用版本 %@。\n%@",current,latest,source];
        if (newer) {
            [alert addButtonWithTitle:url.isFileURL ? @"在 Finder 中显示" : @"打开下载页面"];
            if (!url.isFileURL) alert.informativeText=[alert.informativeText stringByAppendingFormat:@"\n下载站点 %@",url.host];
        }
    }
    [alert addButtonWithTitle:newer ? @"稍后" : @"好"];
    if ([alert runModal]==NSAlertFirstButtonReturn && newer) {
        if (url.isFileURL) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[url]];
        else [NSWorkspace.sharedWorkspace openURL:url];
    }
}

+ (void)check:(NSButton *)button {
    NSString *source=[NSUserDefaults.standardUserDefaults stringForKey:sourceKey];
    button.enabled=NO; button.title=@"检查中…";
    void (^finish)(NSURL *,NSString *,NSString *)=^(NSURL *url,NSString *version,NSString *issue) {
        NSMutableDictionary *result=[@{@"button":button,@"source":source.length ? (httpsURL(source).host ?: @"HTTPS 更新源") : releaseFolder} mutableCopy];
        result[@"url"]=url; result[@"version"]=version; result[@"issue"]=issue;
        [self performSelectorOnMainThread:@selector(showResult:) withObject:result waitUntilDone:NO
            modes:@[NSModalPanelRunLoopMode,NSDefaultRunLoopMode]];
    };
    if (!source.length) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
            NSError *error=nil;
            NSString *version=nil;
            NSURL *folder=[NSURL fileURLWithPath:releaseFolder.stringByExpandingTildeInPath isDirectory:YES];
            NSURL *url=[self latestInDirectory:folder version:&version error:&error];
            finish(url,version,error.localizedDescription ?: @"目录内没有适用于这台 Mac 的鲸输入法安装包。");
        });
        return;
    }
    NSURL *endpoint=httpsURL(source);
    if (!endpoint) { finish(nil,nil,@"请在「更新源」中填写有效的 HTTPS 地址。"); return; }
    NSURLRequest *request=[NSURLRequest requestWithURL:endpoint cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:12];
    NSURLSession *session=[NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration];
    [[session dataTaskWithRequest:request completionHandler:^(NSData *data,NSURLResponse *response,NSError *error) {
        NSString *version=nil;
        BOOL success=!error && [(NSHTTPURLResponse *)response statusCode]==200 && httpsURL(response.URL.absoluteString);
        NSURL *url=success ? [self parseManifest:data version:&version] : nil;
        finish(url,version,error.localizedDescription ?: @"更新清单无法读取，请检查地址和清单格式。");
    }] resume];
    [session finishTasksAndInvalidate];
}
@end
