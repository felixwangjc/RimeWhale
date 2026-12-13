#import "English.h"
#import <JavaScriptCore/JavaScriptCore.h>
#import <sqlite3.h>

// All lookups are made on the IMK event thread, against immutable bundled resources.
static sqlite3 *dictionary(void) {
    static sqlite3 *database;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        NSString *path=[NSBundle.mainBundle pathForResource:@"words_with_frequency_and_translation_and_ipa" ofType:@"sqlite3" inDirectory:@"Hallelujah"];
        if (path && sqlite3_open_v2(path.fileSystemRepresentation,&database,SQLITE_OPEN_READONLY,NULL)!=SQLITE_OK) {
            sqlite3_close(database); database=NULL;
        }
    });
    return database;
}

static NSArray<NSString *> *lookup(const char *sql, NSString *value) {
    sqlite3 *db=dictionary();
    sqlite3_stmt *stmt=NULL;
    if (!db || sqlite3_prepare_v2(db,sql,-1,&stmt,NULL)!=SQLITE_OK) return @[];
    sqlite3_bind_text(stmt,1,value.UTF8String,-1,SQLITE_TRANSIENT);
    NSMutableArray *rows=[NSMutableArray array];
    while (sqlite3_step(stmt)==SQLITE_ROW) {
        const unsigned char *result=sqlite3_column_text(stmt,0);
        if (result && *result) [rows addObject:@((const char *)result)];
    }
    sqlite3_finalize(stmt);
    return rows;
}

NSString *RWChineseGloss(NSString *word) {
    if (!word.length || word.length>32) return @"";
    NSString *result=lookup("SELECT english FROM chinese_gloss WHERE word=?1",word).firstObject;
    if (result.length) return result;
    NSMutableString *simplified=word.mutableCopy;
    [simplified applyTransform:@"Traditional-Simplified" reverse:NO range:NSMakeRange(0,word.length) updatedRange:NULL];
    if ([simplified isEqual:word]) return @"";
    return lookup("SELECT english FROM chinese_gloss WHERE word=?1",simplified).firstObject ?: @"";
}

NSString *RWEnglishGloss(NSString *word) {
    NSString *meaning=lookup("SELECT translation FROM words WHERE word=?1",word.lowercaseString).firstObject;
    return [meaning componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet].firstObject ?: @"";
}

NSString *RWEnglishDefinition(NSString *word) {
    NSString *detail=lookup("SELECT trim(coalesce('/'||nullif(ipa,'')||'/  ','') || coalesce(translation,'')) FROM words WHERE word=?1",word.lowercaseString).firstObject;
    return [detail componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet].firstObject ?: @"";
}

// Query all single-edit neighbours in one indexed lookup, including transpositions.
static NSArray *spelling(NSString *word, BOOL transpositionsOnly) {
    NSMutableSet *variants=[NSMutableSet set];
    for (NSUInteger i=0;i<=word.length;i++) {
        NSString *left=[word substringToIndex:i], *right=[word substringFromIndex:i];
        NSString *tail=right.length ? [right substringFromIndex:1] : @"";
        if (right.length>=2) [variants addObject:[NSString stringWithFormat:@"%@%C%C%@",left,[right characterAtIndex:1],[right characterAtIndex:0],[right substringFromIndex:2]]];
        if (transpositionsOnly) continue;
        if (right.length) [variants addObject:[left stringByAppendingString:tail]];
        for (char c='a';c<='z';c++) {
            [variants addObject:[NSString stringWithFormat:@"%@%c%@",left,c,right]];
            if (right.length) [variants addObject:[NSString stringWithFormat:@"%@%c%@",left,c,tail]];
        }
    }
    NSData *data=[NSJSONSerialization dataWithJSONObject:variants.allObjects options:0 error:nil];
    return lookup("SELECT word FROM words WHERE word IN (SELECT value FROM json_each(?1)) ORDER BY frequency DESC,word LIMIT 8",
                  [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]);
}

static NSUInteger distance(NSString *a, NSString *b) {
    NSUInteger previous[65], current[65];
    if (a.length>64 || b.length>64) return NSUIntegerMax;
    for (NSUInteger j=0;j<=b.length;j++) previous[j]=j;
    for (NSUInteger i=1;i<=a.length;i++) {
        current[0]=i;
        for (NSUInteger j=1;j<=b.length;j++)
            current[j]=MIN(MIN(current[j-1]+1,previous[j]+1),previous[j-1]+([a characterAtIndex:i-1]!=[b characterAtIndex:j-1]));
        memcpy(previous,current,(b.length+1)*sizeof(NSUInteger));
    }
    return previous[b.length];
}

static NSArray *phonetic(NSString *word) {
    static NSDictionary *groups;
    static JSValue *encoder;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        NSBundle *bundle=NSBundle.mainBundle;
        NSURL *url=[bundle URLForResource:@"phonex_encoded_words" withExtension:@"json" subdirectory:@"Hallelujah"];
        NSData *data=url ? [NSData dataWithContentsOfURL:url] : nil;
        groups=data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        NSURL *script=[bundle URLForResource:@"phonex" withExtension:@"js" subdirectory:@"Hallelujah"];
        NSString *source=script ? [NSString stringWithContentsOfURL:script encoding:NSUTF8StringEncoding error:nil] : nil;
        if (source) {
            JSContext *context=[JSContext new];
            [context evaluateScript:source];
            encoder=context[@"phonex"];
        }
    });
    NSString *key=[[encoder callWithArguments:@[word]] toString];
    NSArray *matches=key ? groups[key] : nil;
    // Equal edit distances keep the dictionary's frequency order.
    return [matches sortedArrayWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        NSUInteger x=distance(word,a), y=distance(word,b);
        return x<y ? NSOrderedAscending : x>y ? NSOrderedDescending : NSOrderedSame;
    }] ?: @[];
}

NSString *RWEnglishCaseLike(NSString *word, NSString *token) {
    if ([token isEqual:token.uppercaseString] && token.length>1) return word.uppercaseString;
    if ([[token substringToIndex:1] isEqual:[token substringToIndex:1].uppercaseString])
        return [[[word substringToIndex:1] uppercaseString] stringByAppendingString:[word substringFromIndex:1]];
    return word;
}

NSArray<NSString *> *RWSmartEnglishChoices(NSString *token, NSDictionary *expansions) {
    if (!token.length) return @[];
    NSString *key=token.lowercaseString;
    NSMutableOrderedSet *results=[NSMutableOrderedSet orderedSet];
    NSString *expansion=expansions[key];
    if ([expansion isKindOfClass:NSString.class] && expansion.length) [results addObject:expansion];
    NSArray *prefix=lookup("SELECT word FROM words WHERE word>=?1 AND word < ?1||char(127) ORDER BY frequency DESC,word LIMIT 12",key);
    BOOL exact=lookup("SELECT word FROM words WHERE word=?1",key).count>0;
    BOOL mixedCase=![token isEqual:key] && ![token isEqual:token.uppercaseString] && ![token isEqual:token.capitalizedString];
    if (exact || key.length<3 || mixedCase) [results addObject:token];
    for (NSString *word in prefix) [results addObject:RWEnglishCaseLike(word,token)];
    if (key.length>=3 && key.length<=32) {
        if (!exact) {
            for (NSString *word in spelling(key,prefix.count>=3)) [results addObject:RWEnglishCaseLike(word,token)];
        }
        NSString *entries=lookup("SELECT words FROM cedict_pinyin WHERE pinyin=?1",key).firstObject;
        NSUInteger glossCount=0;
        for (NSString *entry in [entries componentsSeparatedByString:@"\n"]) {
            if (!entry.length || entry.length>70 || ![entry canBeConvertedToEncoding:NSASCIIStringEncoding]) continue;
            [results addObject:RWEnglishCaseLike(entry,token)];
            if (++glossCount==8) break;
        }
        if (!exact && !prefix.count)
            for (NSString *word in phonetic(key)) [results addObject:RWEnglishCaseLike(word,token)];
    }
    if (![results containsObject:token]) [results insertObject:token atIndex:MIN(1,results.count)];
    return results.array;
}
