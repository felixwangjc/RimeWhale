#import "English.h"
static NSSet *words, *syllables, *commonShortcodes;
static NSDictionary<NSString *,NSString *> *canonical;
static NSSet *wordList(NSString *name) {
    NSString *file=[NSBundle.mainBundle pathForResource:name ofType:@"txt"];
    NSString *list=file ? [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:nil] : nil;
    NSMutableSet *set=[NSMutableSet setWithArray:[list componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @[]];
    [set removeObject:@""];
    return set.copy;
}
static void loadLexicon(void) {
    static dispatch_once_t once;
    dispatch_once(&once,^{
        NSString *dict=[NSString stringWithContentsOfFile:@"/usr/share/dict/words" encoding:NSUTF8StringEncoding error:nil];
        NSMutableSet *set=[NSMutableSet setWithArray:[dict.lowercaseString componentsSeparatedByString:@"\n"] ?: @[]];
        [set addObjectsFromArray:[@"api app build cache chat cli code commit debug deploy docker email git github hello http ios javascript json linux mac macos markdown meeting ollama openai pr python release report review sdk server swift terminal test token url wifi word world zoom" componentsSeparatedByString:@" "]];
        NSMutableDictionary *forms=[NSMutableDictionary dictionary];
        for (NSString *word in [@"API HTTP HTTPS SQL JSON HTML CSS XML CSV YAML URL SDK PDF USB CPU GPU RAM DNS TCP UDP SSH TLS UUID ASCII IDE CLI GUI UI UX JVM VPN WiFi GitHub JavaScript TypeScript Python Docker PostgreSQL MySQL SQLite Markdown macOS iOS OpenAI" componentsSeparatedByString:@" "])
            forms[word.lowercaseString]=word;
        canonical=forms.copy; [set addObjectsFromArray:canonical.allKeys]; [set removeObject:@""]; words=set.copy;
        syllables=wordList(@"syllables");
        commonShortcodes=wordList(@"common-shortcodes");
    });
}
BOOL RWEnglishWord(NSString *token) { loadLexicon(); return token.length && [words containsObject:token.lowercaseString]; }
NSString *RWCanonicalEnglish(NSString *token) {
    loadLexicon(); NSString *form=canonical[token];
    return form && ![form isEqual:token] ? form : nil;
}
static BOOL completePinyin(NSString *token) {
    if (token.length>64) return NO;
    // Keep a complete pinyin sequence Chinese-first when its English spelling is ambiguous.
    BOOL possible[65]={YES};
    for (NSUInteger end=1;end<=token.length;end++) {
        for (NSUInteger n=1;n<=MIN(6,end);n++) {
            if (possible[end-n] && [syllables containsObject:[token substringWithRange:NSMakeRange(end-n,n)]]) { possible[end]=YES; break; }
        }
    }
    return possible[token.length];
}

BOOL RWPreferEnglish(NSString *token,BOOL englishContext) {
    if (![token isEqual:token.lowercaseString]) return YES;
    if (token.length<2 || token.length>64 || !RWEnglishWord(token)) return NO;
    if (englishContext) return YES;
    // A spelling like wen + t is ambiguous too. Let the Chinese ranker choose the word.
    return ![commonShortcodes containsObject:token] && !completePinyin(token);
}

// Prefer a whole English word whose two neighbours are complete pinyin.
// Bail out early for ordinary Chinese, acronyms and standalone English.
NSRange RWMixedEnglishSpan(NSString *token) {
    NSRange none=NSMakeRange(NSNotFound,0);
    if (token.length<4 || token.length>64 || ![token isEqual:token.lowercaseString] || RWEnglishWord(token) || completePinyin(token)) return none;
    BOOL left[65]={YES}, right[65]={NO};
    right[token.length]=YES;
    for (NSUInteger i=1;i<=token.length;i++) {
        for (NSUInteger n=1;n<=MIN(6,i);n++) {
            if (!left[i] && left[i-n]) left[i]=[syllables containsObject:[token substringWithRange:NSMakeRange(i-n,n)]];
            NSUInteger j=token.length-i;
            if (!right[j] && right[j+n]) right[j]=[syllables containsObject:[token substringWithRange:NSMakeRange(j,n)]];
        }
    }
    for (NSUInteger n=MIN(24,token.length-1);n>=3;n--) {
        for (NSUInteger i=0;i+n<=token.length;i++) {
            if (!left[i] || !right[i+n]) continue;
            NSRange span=NSMakeRange(i,n);
            NSString *word=[token substringWithRange:span];
            if (RWEnglishWord(word) && !completePinyin(word)) return span;
        }
    }
    return none;
}

NSArray<NSString *> *RWFuzzySpellings(NSString *token) {
    if (!token.length || token.length>24 || ![token isEqual:token.lowercaseString] || RWEnglishWord(token)) return @[];
    static NSDictionary *variants;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        loadLexicon();
        NSMutableDictionary *map=[NSMutableDictionary dictionary];
        NSArray *initials=@[@[@"zh",@"z"],@[@"ch",@"c"],@[@"sh",@"s"],@[@"n",@"l"]];
        NSArray *finals=@[@[@"ang",@"an"],@[@"eng",@"en"],@[@"ing",@"in"]];
        for (NSString *exact in [syllables.allObjects sortedArrayUsingSelector:@selector(compare:)]) {
            if (!exact.length) continue;
            NSMutableSet *forms=[NSMutableSet set];
            for (NSArray<NSString *> *pair in initials)
                for (NSUInteger i=0;i<2;i++) {
                    NSString *from=pair[i], *to=pair[1-i];
                    if ([exact hasPrefix:from] && exact.length>from.length &&
                        !(from.length==1 && [exact hasPrefix:[from stringByAppendingString:@"h"]]))
                        [forms addObject:[to stringByAppendingString:[exact substringFromIndex:from.length]]];
                }
            for (NSArray<NSString *> *pair in finals)
                for (NSUInteger i=0;i<2;i++) {
                    NSString *from=pair[i], *to=pair[1-i];
                    if ([exact hasSuffix:from]) [forms addObject:[[exact substringToIndex:exact.length-from.length] stringByAppendingString:to]];
                }
            for (NSString *form in forms) {
                if (!map[form]) map[form]=[NSMutableArray array];
                [map[form] addObject:exact];
            }
        }
        variants=map.copy;
    });
    // Keep bounded paths for zero, one and two substitutions. Apostrophes mark syllable boundaries.
    NSMutableArray *paths=[NSMutableArray arrayWithCapacity:token.length+1];
    for (NSUInteger i=0;i<=token.length;i++)
        [paths addObject:@[[NSMutableOrderedSet orderedSet],[NSMutableOrderedSet orderedSet],[NSMutableOrderedSet orderedSet]]];
    [paths[0][0] addObject:@""];
    for (NSUInteger start=0;start<token.length;start++) {
        for (NSUInteger len=MIN(6,token.length-start);len>0;len--) {
            NSString *part=[token substringWithRange:NSMakeRange(start,len)];
            BOOL separator=[part isEqual:@"'"];
            NSArray *alternatives=variants[part] ?: @[];
            BOOL exact=separator || [syllables containsObject:part];
            for (NSUInteger edits=0;edits<=2;edits++) {
                for (NSString *prefix in paths[start][edits]) {
                    if (exact && [paths[start+len][edits] count]<6)
                        [paths[start+len][edits] addObject:separator ? prefix :
                         (prefix.length ? [NSString stringWithFormat:@"%@'%@",prefix,part] : part)];
                    if (edits==2) continue;
                    for (NSString *alt in alternatives) {
                        if ([paths[start+len][edits+1] count]>=6) break;
                        [paths[start+len][edits+1] addObject:prefix.length ? [NSString stringWithFormat:@"%@'%@",prefix,alt] : alt];
                    }
                }
            }
        }
    }
    NSMutableOrderedSet *result=[NSMutableOrderedSet orderedSet];
    [result unionOrderedSet:paths.lastObject[1]];
    [result unionOrderedSet:paths.lastObject[2]];
    return [result.array subarrayWithRange:NSMakeRange(0,MIN(6,result.count))];
}
