#import "ModelStore.h"
#import "PG200.h"
#import <CommonCrypto/CommonDigest.h>
#import <math.h>
#import "llama.h"

NSUInteger RWPG200CandidateLimit(NSString *code, NSString *preedit) {
    static NSSet *initials;
    static NSCharacterSet *nonInitials, *boundaries;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        initials=[NSSet setWithArray:[@"b p m f d t n l g k h j q x zh ch sh r z c s y w" componentsSeparatedByString:@" "]];
        nonInitials=[NSCharacterSet characterSetWithCharactersInString:@"bcdfghjklmnpqrstwxyz"].invertedSet;
        boundaries=[NSCharacterSet characterSetWithCharactersInString:@" '"];
    });
    if (code.length>=2 && [code rangeOfCharacterFromSet:nonInitials].location==NSNotFound) return RWPG200MaximumCandidates;
    NSArray *parts=[preedit componentsSeparatedByCharactersInSet:boundaries];
    if (parts.count>1) for (NSString *part in parts) if ([initials containsObject:part]) return RWPG200MaximumCandidates;
    return 16;
}

@implementation RWPG200Result
- (instancetype)init { if ((self=[super init])) _prediction=_index=NSNotFound; return self; }
@end

static NSURL *modelFile(NSString *name) {
    return [RWModelStore.pgDirectory URLByAppendingPathComponent:name];
}
static BOOL matchesDigest(NSData *data, NSString *expected) {
    if (!data || data.length>UINT32_MAX) return NO;
    unsigned char bytes[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes,(CC_LONG)data.length,bytes);
    NSMutableString *actual=[NSMutableString string];
    for (NSUInteger i=0;i<sizeof(bytes);i++) [actual appendFormat:@"%02x",bytes[i]];
    return [actual isEqual:expected];
}
static void quietLog(enum ggml_log_level level,const char *text,void *user) {}

@interface RWPG200Model : NSObject
- (RWPG200Result *)score:(NSArray<NSString *> *)words context:(NSString *)context traditional:(BOOL)traditional operation:(NSOperation *)op;
@end

@implementation RWPG200Model {
    struct llama_model *_model;
    struct llama_context *_ctx;
    NSDictionary<NSString *,NSNumber *> *_vocab;
    int _vocabSize, _bos, _unknown;
    BOOL _nova;
}
static NSDictionary *pgVocabulary(NSURL *file) {
    NSData *weights=[NSData dataWithContentsOfURL:file options:NSDataReadingMappedAlways error:nil];
    NSData *table=[NSData dataWithContentsOfURL:modelFile(@"pg200.vocab.txt")];
    if (weights.length!=52811488 || !matchesDigest(weights,@"28782d8df7edc0b8d2bb6133a941c153a63a5f22d463411fea2aef37c7f2b67a") ||
        !matchesDigest(table,@"16a9b481d23159418c6455d76f36569a9d97d6ce1d5303f5431ce0c621e4fc7c")) return nil;
    NSString *text=[[NSString alloc] initWithData:table encoding:NSUTF8StringEncoding];
    NSMutableDictionary *vocab=[NSMutableDictionary dictionary];
    NSArray *lines=[text componentsSeparatedByString:@"\n"];
    [lines enumerateObjectsUsingBlock:^(NSString *line, NSUInteger index, BOOL *stop){
        if (line.length && !vocab[line]) vocab[line]=@(index);
    }];
    return vocab.copy;
}
- (instancetype)initWithNova:(BOOL)nova {
    if (!(self=[super init])) return nil;
    _nova=nova;
    NSURL *file=nova ? [RWModelStore installed:@"nova"] : modelFile(@"pg200.gguf");
    if (!file) return nil;
    if (!nova && !(_vocab=pgVocabulary(file))) return nil;
    static dispatch_once_t once;
    dispatch_once(&once,^{ llama_log_set(quietLog,NULL); llama_backend_init(); });
    struct llama_model_params mp=llama_model_default_params();
    mp.n_gpu_layers=0;
    _model=llama_model_load_from_file(file.fileSystemRepresentation,mp);
    if (!_model) return nil;
    _vocabSize=llama_vocab_n_tokens(llama_model_get_vocab(_model));
    if (_vocabSize!=(nova ? 21128 : 5142) || llama_model_n_ctx_train(_model)<(nova ? 64 : 32)) return nil;
    if (nova) {
        const struct llama_vocab *table=llama_model_get_vocab(_model);
        NSMutableDictionary *vocab=[NSMutableDictionary dictionaryWithCapacity:_vocabSize];
        for (int i=0;i<_vocabSize;i++) {
            const char *token=llama_vocab_get_text(table,i);
            NSString *word=token ? [NSString stringWithUTF8String:token] : nil;
            if (word) vocab[word]=@(i);
        }
        if (!vocab[@"[CLS]"] || !vocab[@"[UNK]"]) return nil;
        _vocab=vocab.copy;
        _bos=[vocab[@"[CLS]"] intValue]; _unknown=[vocab[@"[UNK]"] intValue];
    } else { _bos=2; _unknown=1; }
    struct llama_context_params cp=llama_context_default_params();
    cp.n_ctx=512; cp.n_seq_max=RWPG200MaximumCandidates+1; cp.kv_unified=true;
    cp.n_batch=64; cp.n_ubatch=64; cp.n_threads=4; cp.n_threads_batch=4;
    _ctx=llama_init_from_model(_model,cp);
    return _ctx ? self : nil;
}
- (void)dealloc { if (_ctx) llama_free(_ctx); if (_model) llama_model_free(_model); }
- (NSArray<NSNumber *> *)tokens:(NSString *)s {
    NSMutableArray *ids=[NSMutableArray array];
    [s enumerateSubstringsInRange:NSMakeRange(0,s.length) options:NSStringEnumerationByComposedCharacterSequences usingBlock:^(NSString *ch, NSRange range, NSRange enclosing, BOOL *stop) {
        [ids addObject:self->_vocab[ch] ?: @(self->_unknown)];
    }];
    return ids;
}
static void appendToken(struct llama_batch *batch, int token, int position, int seq, BOOL logits) {
    int i=batch->n_tokens++;
    batch->token[i]=token; batch->pos[i]=position; batch->n_seq_id[i]=1;
    batch->seq_id[i][0]=seq; batch->logits[i]=logits;
}
static double logPartition(const float *logits,int n) {
    float max=logits[0];
    for (int i=1;i<n;i++) max=fmaxf(max,logits[i]);
    double sum=0;
    for (int i=0;i<n;i++) sum+=expf(logits[i]-max);
    return max+log(sum);
}
- (RWPG200Result *)score:(NSArray<NSString *> *)words context:(NSString *)context traditional:(BOOL)traditional operation:(NSOperation *)op {
    RWPG200Result *result=[RWPG200Result new];
    if (words.count<2 || words.count>RWPG200MaximumCandidates || context.length<(_nova ? 1u : 2u) || op.cancelled) return result;
    if (traditional) context=[context stringByApplyingTransform:@"Traditional-Simplified" reverse:NO];
    NSArray<NSNumber *> *prefix=[self tokens:context];
    if (prefix.count<(_nova ? 1u : 2u)) return result;
    NSMutableArray<NSArray<NSNumber *> *> *branches=[NSMutableArray array];
    double scores[RWPG200MaximumCandidates]={0};
    NSUInteger depthLimit=0;
    // Compare competing readings of the same length. A short partial syllable
    // otherwise receives an artificial advantage over a fully composed word.
    for (NSString *word in words) {
        NSString *form=traditional ? [word stringByApplyingTransform:@"Traditional-Simplified" reverse:NO] : word;
        NSArray *ids=[self tokens:form];
        if (word.length!=words.firstObject.length || ids.count>(_nova ? 12u : 6u) || [ids containsObject:@(_unknown)] ||
            (_nova && [form rangeOfString:@"^[一-鿿㐀-䶿]+$" options:NSRegularExpressionSearch].location==NSNotFound)) ids=@[];
        [branches addObject:ids];
        depthLimit=MAX(depthLimit,ids.count);
    }
    if (!branches.firstObject.count || !depthLimit) return result;
    struct llama_batch batch=llama_batch_init(64,0,1);
    llama_memory_t mem=llama_get_memory(_ctx);
    llama_memory_clear(mem,false);
    appendToken(&batch,_bos,0,0,NO);
    NSUInteger count=MIN(_nova ? 48u : 24u,prefix.count);
    for (NSUInteger j=0;j<count;j++) appendToken(&batch,prefix[prefix.count-count+j].intValue,(int)j+1,0,j+1==count);
    BOOL ok=llama_decode(_ctx,batch)==0;
    const float *head=ok ? llama_get_logits_ith(_ctx,-1) : NULL;
    if (!head) ok=NO;
    double normalizer=ok ? logPartition(head,_vocabSize) : 0;
    for (NSUInteger i=0;ok && i<branches.count;i++) {
        NSArray<NSNumber *> *ids=branches[i];
        if (ids.count) {
            scores[i]=head[ids.firstObject.intValue]-normalizer;
            if (ids.count>1) llama_memory_seq_cp(mem,0,(int)i+1,-1,-1);
        }
    }
    for (NSUInteger j=1;ok && !op.cancelled && j<depthLimit;j++) {
        batch.n_tokens=0;
        NSUInteger owners[RWPG200MaximumCandidates];
        for (NSUInteger i=0;i<branches.count;i++) {
            if (branches[i].count<=j) continue;
            owners[batch.n_tokens]=i;
            appendToken(&batch,branches[i][j-1].intValue,(int)(count+j),(int)i+1,YES);
        }
        ok=llama_decode(_ctx,batch)==0;
        for (int row=0;ok && row<batch.n_tokens;row++) {
            NSUInteger i=owners[row];
            const float *logits=llama_get_logits_ith(_ctx,row);
            if (!logits) { ok=NO; break; }
            scores[i]+=logits[branches[i][j].intValue]-logPartition(logits,_vocabSize);
        }
    }
    llama_batch_free(batch);
    llama_memory_clear(mem,false);
    if (!ok) return nil;
    if (op.cancelled) return result;
    double best=-INFINITY,second=-INFINITY;
    NSInteger winner=0;
    for (NSUInteger i=0;i<branches.count;i++) {
        if (!branches[i].count) continue;
        double combined=scores[i]-(_nova ? 0.3 : 0.55)*log1p(i);
        if (combined>best) { second=best; best=combined; winner=(NSInteger)i; }
        else second=fmax(second,combined);
    }
    if (isfinite(best) && isfinite(second)) result.prediction=winner;
    if (winner && isfinite(best) && isfinite(second)) {
        result.index=winner; result.margin=best-scores[0]; result.lead=best-second;
        result.promote=result.margin>=(_nova ? 1.5 : 2.5) && result.lead>=1.5;
    }
    return result;
}
@end

@implementation RWPG200 {
    NSBlockOperation *_pending;
}
static RWPG200Model *models[2];
static NSTimeInterval retryAfter[2];
static NSOperationQueue *modelQueue(void) {
    static NSOperationQueue *queue;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        queue=[NSOperationQueue new]; queue.name=@"RimeWhale.PG200"; queue.maxConcurrentOperationCount=1;
        queue.qualityOfService=NSQualityOfServiceUserInitiated;
    });
    return queue;
}
+ (BOOL)passesInferenceCheck {
    if (![self installed]) return NO;
    RWPG200Model *model=[[RWPG200Model alloc] initWithNova:self==RWNovaGPT2.class];
    RWPG200Result *result=[model score:@[@"梨花",@"理化"] context:@"课程同时涉及物理与化学" traditional:NO operation:nil];
    return result && result.prediction!=NSNotFound;
}
+ (void)releaseRemovedModels {
    BOOL pg=![RWPG200 installed], nova=![RWNovaGPT2 installed];
    [modelQueue() addOperationWithBlock:^{
        if (pg || !models[0]) { models[0]=nil; retryAfter[0]=0; }
        if (nova || !models[1]) { models[1]=nil; retryAfter[1]=0; }
    }];
}
+ (BOOL)installed {
    return [NSFileManager.defaultManager fileExistsAtPath:modelFile(@"pg200.gguf").path] &&
        [NSFileManager.defaultManager fileExistsAtPath:modelFile(@"pg200.vocab.txt").path];
}
- (void)cancel { [_pending cancel]; _pending=nil; }
- (void)dealloc { [_pending cancel]; }
- (void)request:(NSArray<NSString *> *)words context:(NSString *)context traditional:(BOOL)traditional completion:(void (^)(RWPG200Result *))completion {
    [self cancel];
    NSBlockOperation *op=[NSBlockOperation new]; _pending=op;
    __weak NSBlockOperation *weakOp=op;
    BOOL nova=[self isKindOfClass:RWNovaGPT2.class];
    RWModelStats *stats=self.stats;
    [op addExecutionBlock:^{
        NSBlockOperation *job=weakOp;
        if (!job || job.cancelled) return;
        NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
        RWModelCall *call=(models[nova] || now>=retryAfter[nova]) ? [stats begin:nova ? @"Nova" : @"PG200"] : nil;
        if (!models[nova] && now>=retryAfter[nova]) {
            models[nova]=[[RWPG200Model alloc] initWithNova:nova];
            retryAfter[nova]=now+5;
        }
        RWPG200Result *result=[models[nova] score:words context:context traditional:traditional operation:job];
        if (job.cancelled) [call cancel]; else [call finish:result!=nil];
        dispatch_async(dispatch_get_main_queue(),^{ if (!job.cancelled) completion(result); });
    }];
    [modelQueue() addOperation:op];
}
@end

@implementation RWNovaGPT2
+ (BOOL)installed { return [RWModelStore installed:@"nova"]!=nil; }
@end
