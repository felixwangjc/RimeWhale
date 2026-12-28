#import "Continuations.h"
#import <sqlite3.h>

static NSArray<NSString *> *lookup(NSString *prefix) {
    static sqlite3_stmt *query;
    static dispatch_once_t once;
    // Accessed only on the IMK event thread. The index is immutable.
    dispatch_once(&once,^{
        NSString *path=[NSBundle.mainBundle pathForResource:@"continuations" ofType:@"sqlite3"];
        sqlite3 *db=NULL;
        if (path && sqlite3_open_v2(path.fileSystemRepresentation,&db,SQLITE_OPEN_READONLY,NULL)==SQLITE_OK)
            sqlite3_prepare_v2(db,"SELECT words FROM continuation WHERE prefix=?",-1,&query,NULL);
        if (!query && db) sqlite3_close(db);
    });
    if (!query) return @[];
    sqlite3_bind_text(query,1,prefix.UTF8String,-1,SQLITE_TRANSIENT);
    NSArray *words=@[];
    if (sqlite3_step(query)==SQLITE_ROW) {
        NSString *row=@((const char *)sqlite3_column_text(query,0));
        words=[row componentsSeparatedByString:@" "];
    }
    sqlite3_reset(query);
    return words;
}

static NSArray<NSString *> *convertWords(NSArray<NSString *> *words, BOOL traditional) {
    if (!traditional || !words.count) return words;
    NSString *converted=[[words componentsJoinedByString:@" "] stringByApplyingTransform:@"Simplified-Traditional" reverse:NO];
    return [converted componentsSeparatedByString:@" "] ?: words;
}

NSArray<NSString *> *RWRareCharacters(NSString *code) {
    if (!code.length || code.length>6) return @[];
    return lookup([@"~" stringByAppendingString:code]);
}

NSArray<NSString *> *RWFrostCandidates(NSString *code, BOOL traditional) {
    if (code.length<3 || code.length>48) return @[];
    BOOL initials=code.length<=8;
    for (NSUInteger i=0;i<code.length;i++) {
        unichar c=[code characterAtIndex:i];
        if (c<'a' || c>'z') return @[];
        // Avoid interpreting an ordinary syllable such as shi as three initials.
        if (i && (c=='a' || c=='e' || c=='i' || c=='o' || c=='u' || c=='v')) initials=NO;
    }
    NSArray *words=lookup([@"@" stringByAppendingString:code]);
    if (!words.count && initials) words=lookup([@"#" stringByAppendingString:code]);
    return convertWords(words,traditional);
}

NSArray<NSString *> *RWContinuations(NSString *context, NSString *cue, BOOL traditional,
                                      BOOL english, NSDictionary<NSString *, NSNumber *> *history,
                                      NSUInteger limit) {
    if (!cue.length || !context.length || !limit) return @[];
    NSMutableOrderedSet<NSString *> *pool=[NSMutableOrderedSet orderedSet];
    if (english) {
        NSArray *parts=[[context.lowercaseString stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] componentsSeparatedByString:@" "];
        for (NSUInteger n=MIN(3,parts.count);n>0;n--) {
            NSString *prefix=[[parts subarrayWithRange:NSMakeRange(parts.count-n,n)] componentsJoinedByString:@" "];
            [pool addObjectsFromArray:lookup(prefix)];
        }
        [pool addObjectsFromArray:@[@"and",@"is",@"to",@"of",@"the",@"in",@"for",@"with",@"or"]];
    } else {
        NSString *tail=context.length>5 ? [context substringFromIndex:[context rangeOfComposedCharacterSequencesForRange:NSMakeRange(context.length-5,5)].location] : context;
        if (traditional) tail=[tail stringByApplyingTransform:@"Traditional-Simplified" reverse:NO];
        // Prefer a multi-word context. Avoid completing an unrelated word from
        // just the last character of a longer commit.
        for (NSUInteger n=tail.length;n>=MIN(cue.length,2);n--) {
            NSArray *words=lookup([tail substringFromIndex:tail.length-n]);
            [pool addObjectsFromArray:convertWords(words,traditional)];
            if (pool.count>=limit) break;
        }
        [pool addObjectsFromArray:traditional ? @[@"的",@"了",@"是",@"嗎",@"和",@"在",@"也",@"吧",@"呢"] :
                                                @[@"的",@"了",@"是",@"吗",@"和",@"在",@"也",@"吧",@"呢"]];
    }
    NSMutableArray *top=[NSMutableArray array];
    for (NSString *word in [history keysSortedByValueUsingSelector:@selector(compare:)].reverseObjectEnumerator) {
        double score=history[word].doubleValue;
        if (score< -0.1) [pool removeObject:word];
        if (score>0.5) { [pool removeObject:word]; [top addObject:word]; }
    }
    [top addObjectsFromArray:pool.array];
    [top removeObject:cue];
    return [top subarrayWithRange:NSMakeRange(0,MIN(top.count,limit))];
}
