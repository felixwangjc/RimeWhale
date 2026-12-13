#import "Engine.h"
#import <dlfcn.h>

@implementation RWCandidate
+ (instancetype)word:(NSString *)text index:(NSInteger)index {
    RWCandidate *item = [self new];
    item.text = text;
    item.index = index;
    return item;
}
@end

static RimeApi *api;
@implementation RWEngine {
    RimeSessionId _session;
}
+ (BOOL)startWithData:(NSString *)shared user:(NSString *)user {
    [[NSFileManager defaultManager] createDirectoryAtPath:user withIntermediateDirectories:YES
        attributes:@{NSFilePosixPermissions:@0700} error:nil];
    NSString *plugin = [NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:@"librime-octagram.dylib"];
    if (!dlopen(plugin.fileSystemRepresentation, RTLD_NOW | RTLD_GLOBAL)) return NO;
    api = rime_get_api();
    if (!api) return NO;
    RIME_STRUCT(RimeTraits, traits);
    const char *modules[] = {"default", "octagram", NULL};
    traits.modules = modules;
    traits.shared_data_dir = shared.fileSystemRepresentation;
    traits.user_data_dir = user.fileSystemRepresentation;
    traits.app_name = "rime.rimewhale";
    traits.log_dir = "";
    traits.min_log_level = 2;
    api->setup(&traits);
    api->initialize(&traits);
    return YES;
}
- (instancetype)init {
    if ((self = [super init])) {
        if (!api || !(_session = api->create_session()) || !api->select_schema(_session, "whale")) return nil;
    }
    return self;
}
- (void)dealloc { if (_session) api->destroy_session(_session); }
- (BOOL)key:(int)key { return api->process_key(_session, key, 0); }
- (void)clear { api->clear_composition(_session); }
- (void)setTraditional:(BOOL)value { api->set_option(_session,"traditional",value); }
- (NSString *)raw { const char *v=api->get_input(_session); return v ? @(v) : @""; }
- (NSString *)preedit {
    RIME_STRUCT(RimeContext, ctx);
    if (!api->get_context(_session,&ctx)) return @"";
    NSString *result = ctx.composition.preedit ? @(ctx.composition.preedit) : @"";
    api->free_context(&ctx);
    return result;
}
- (NSArray<RWCandidate *> *)choices { return [self choicesUpTo:120]; }
- (NSArray<RWCandidate *> *)choicesUpTo:(NSUInteger)limit {
    NSMutableArray *items=[NSMutableArray array];
    RimeCandidateListIterator it;
    if (api->candidate_list_begin(_session,&it)) {
        while (items.count<limit && api->candidate_list_next(&it)) {
            if (it.candidate.text) [items addObject:[RWCandidate word:@(it.candidate.text) index:it.index]];
        }
        api->candidate_list_end(&it);
    }
    return items;
}
- (NSString *)select:(NSInteger)index {
    if (index<0 || !api->select_candidate(_session,index)) return nil;
    RIME_STRUCT(RimeCommit, commit);
    if (!api->get_commit(_session,&commit)) return nil; // partial selection
    NSString *text=commit.text ? @(commit.text) : nil;
    api->free_commit(&commit);
    return text;
}
@end
