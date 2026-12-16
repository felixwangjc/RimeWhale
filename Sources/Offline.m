#import "ModelStore.h"
#import "Offline.h"
#import "Reranker.h"
#import <math.h>

@implementation RWOffline {
    NSData *_mapping;
    const uint32_t *_units;
    NSUInteger _count;
}
static RWOffline *model;
+ (void)releaseIfRemoved { if (![RWModelStore installed:@"wanxiang"]) model=nil; }
+ (instancetype)installedModel {
    if (!model) {
        NSURL *url=[RWModelStore installed:@"wanxiang"];
        if (url) model=[[RWOffline alloc] initWithURL:url];
    }
    return model;
}
- (instancetype)initWithURL:(NSURL *)url {
    if (!(self=[super init])) return nil;
    _mapping=[NSData dataWithContentsOfURL:url options:NSDataReadingMappedAlways error:nil];
    const unsigned char *bytes=_mapping.bytes;
    if (_mapping.length<44 || memcmp(bytes,"Rime::Grammar/1.0",18)) return nil;
    // Grammar/1.0 stores a unit count and an offset relative to the offset field.
    uint32_t count=0,relative=0;
    memcpy(&count,bytes+36,4); memcpy(&relative,bytes+40,4);
    NSUInteger offset=40+(NSUInteger)CFSwapInt32LittleToHost(relative);
    _count=CFSwapInt32LittleToHost(count);
    if (offset<44 || offset%4 || offset>_mapping.length || !_count || _count>(_mapping.length-offset)/4) return nil;
    _units=(const uint32_t *)(bytes+offset);
    return self;
}
// Darts-clone stores transitions by XOR of the current index, offset and next byte.
static uint32_t nodeOffset(uint32_t unit) { return (unit>>10)<<((unit&(1u<<9))>>6); }
- (double)weight:(NSString *)phrase {
    NSUInteger index=0;
    uint32_t unit=_units[0];
    for (NSUInteger i=0;i<phrase.length;i++) {
        unsigned int c=[phrase characterAtIndex:i];
        unsigned char encoded[2]; NSUInteger length;
        if (c>0 && c<128) { encoded[0]=(unsigned char)c; length=1; }
        else if (c>=0x4000 && c<0xa000) {
            unsigned char lead=(unsigned char)((c>>8)+0x40);
            encoded[0]=(c&255) ? lead : 0xe1;
            encoded[1]=(c&255) ? (unsigned char)c : lead; length=2;
        } else return -INFINITY;
        for (NSUInteger j=0;j<length;j++) {
            index^=nodeOffset(unit)^encoded[j];
            if (index>=_count) return -INFINITY;
            unit=_units[index];
            if ((unit&0x800000ffu)!=encoded[j]) return -INFINITY;
        }
    }
    index^=nodeOffset(unit);
    if (!(unit&256u) || index>=_count || !(_units[index]&0x80000000u)) return -INFINITY;
    return (_units[index]&0x7fffffffu)/10000.0;
}
- (NSInteger)suggestion:(NSArray<NSString *> *)words context:(NSString *)context traditional:(BOOL)traditional {
    return [self suggestion:words context:context traditional:traditional prediction:NULL];
}
- (NSInteger)suggestion:(NSArray<NSString *> *)words context:(NSString *)context traditional:(BOOL)traditional prediction:(NSInteger *)prediction {
    if (prediction) *prediction=NSNotFound;
    if (words.count<2 || !context.length) return NSNotFound;
    if (traditional) context=[context stringByApplyingTransform:@"Traditional-Simplified" reverse:NO];
    double best=-INFINITY, first=-INFINITY;
    NSUInteger chosen=0;
    for (NSUInteger i=0;i<MIN(words.count,RWModelCandidateLimit);i++) {
        NSString *word=words[i];
        if (traditional) word=[word stringByApplyingTransform:@"Traditional-Simplified" reverse:NO];
        if (word.length==0 || word.length>5) continue;
        BOOL chinese=YES;
        for (NSUInteger p=0;p<word.length;p++) {
            unichar c=[word characterAtIndex:p]; if (c<0x4000 || c>=0xa000) { chinese=NO; break; }
        }
        if (!chinese) continue;
        double score=-INFINITY;
        for (NSUInteger n=1;n<=MIN(5,context.length);n++) {
            NSString *suffix=[context substringFromIndex:context.length-n];
            double weight=[self weight:[suffix stringByAppendingString:word]];
            score=fmax(score,weight+0.75*(n-1));
        }
        score-=0.5*log1p(i);
        if (!i) first=score;
        if (score>best) { best=score; chosen=i; }
    }
    if (prediction && best>0) *prediction=chosen;
    return chosen && best>fmax(0,first+1) ? (NSInteger)chosen : NSNotFound;
}
@end
