#import "Learning.h"
#import "English.h"
#import <sqlite3.h>
#import <math.h>
#import <CommonCrypto/CommonDigest.h>

static void bindString(sqlite3_stmt *stmt, int index, NSString *text) {
    sqlite3_bind_text(stmt,index,text.UTF8String,-1,SQLITE_TRANSIENT);
}
static BOOL shortWord(NSString *word) {
    return word.length && word.length<=12 &&
        [word rangeOfCharacterFromSet:NSCharacterSet.letterCharacterSet.invertedSet].location==NSNotFound;
}
static BOOL allowedWord(NSString *word, NSString *code) {
    return shortWord(word) && code.length && code.length<=32;
}
static BOOL englishWordPair(NSString *word, NSString *code) {
    static NSCharacterSet *invalid;
    static dispatch_once_t once;
    dispatch_once(&once,^{ invalid=[[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ'-"] invertedSet]; });
    return word.length && word.length<=64 && code.length && code.length<=64 &&
        [word rangeOfCharacterFromSet:invalid].location==NSNotFound &&
        [code rangeOfCharacterFromSet:invalid].location==NSNotFound;
}
// Use the same decay for ranking, deletion refunds and the next write. Old
// corrections must not reappear when the user selects a recovered word.
static double effectiveScore(double score, double updated, double now) {
    double age=MAX(0,now-updated);
    return score<0 ? score*MAX(0,1-age/(14*86400.)) : score/(1+age/2592000.);
}
static void sqliteScore(sqlite3_context *ctx, int argc, sqlite3_value **v) {
    sqlite3_result_double(ctx,effectiveScore(sqlite3_value_double(v[0]),sqlite3_value_double(v[1]),sqlite3_value_double(v[2])));
}
// Match a short preceding word locally without storing it alongside the next word.
static NSString *cueKey(NSString *cue) {
    if (!shortWord(cue)) return @"";
    NSData *bytes=[cue dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(bytes.bytes,(CC_LONG)bytes.length,digest);
    return [[NSData dataWithBytes:digest length:sizeof(digest)] base64EncodedStringWithOptions:0];
}

// A key that cannot be typed as a pinyin or smart English spelling.
NSString * const RWContinuationCode=@"-next-";
@implementation RWLearning {
    sqlite3 *_db;
    NSUInteger _pairWrites;
}
- (instancetype)initWithPath:(NSString *)path {
    if (!(self=[super init])) return nil;
    if (sqlite3_open(path.fileSystemRepresentation,&_db)!=SQLITE_OK) return nil;
    sqlite3_busy_timeout(_db,100);
    if (sqlite3_create_function(_db,"rw_score",3,SQLITE_UTF8|SQLITE_DETERMINISTIC,NULL,sqliteScore,NULL,NULL)!=SQLITE_OK) return nil;
    const char *schema=
        "CREATE TABLE IF NOT EXISTS daily_pair(script INTEGER,cue TEXT,token TEXT,word TEXT,weight REAL NOT NULL,updated REAL NOT NULL,PRIMARY KEY(script,cue,token)) WITHOUT ROWID;"
        "CREATE TABLE IF NOT EXISTS retained_word(script INTEGER,code TEXT,word TEXT,PRIMARY KEY(script,code,word));"
        "CREATE TABLE IF NOT EXISTS preference (script INTEGER, code TEXT, word TEXT, score REAL NOT NULL, repairs INTEGER NOT NULL, updated REAL NOT NULL, PRIMARY KEY(script,code,word));"
        "CREATE TABLE IF NOT EXISTS choice_evidence (script INTEGER, code TEXT, cue TEXT, word TEXT, score REAL NOT NULL, repairs INTEGER NOT NULL, updated REAL NOT NULL, PRIMARY KEY(script,code,cue,word));"
        "CREATE INDEX IF NOT EXISTS next_choice ON choice_evidence(script,cue) WHERE cue<>'' AND cue<>'*';"
        "CREATE INDEX IF NOT EXISTS english_choice_word ON choice_evidence(word,code) WHERE script=2 AND cue=''";
    if (sqlite3_exec(_db,schema,NULL,NULL,NULL)!=SQLITE_OK) return nil;
    return self;
}
// Passive observations must not reinforce the default spelling in choice_evidence.
// Only repeated pairs expose their second word. The first word stays hashed.
static BOOL pairWord(NSString *word, NSInteger script) {
    if (script==RWEnglishLearningScope)
        return word.length<=12 && englishWordPair(word,word) && RWEnglishWord(word) && shortWord(word);
    if (!word.length || word.length>6) return NO;
    for (NSUInteger i=0;i<word.length;i++) {
        unichar c=[word characterAtIndex:i];
        if (c<0x4e00 || c>0x9fff) return NO;
    }
    return YES;
}
- (BOOL)recordPair:(NSString *)word after:(NSString *)cue script:(NSInteger)script undo:(BOOL)undo {
    if (!pairWord(word,script) || !pairWord(cue,script)) return NO;
    if (script==RWEnglishLearningScope) { word=word.lowercaseString; cue=cue.lowercaseString; }
    if ([word isEqual:cue]) return NO;
    const char *sql=undo ?
        "UPDATE daily_pair SET weight=max(0,weight/(1+max(0,?4-updated)/2592000)-1),updated=?4 "
        "WHERE script=?1 AND cue=?2 AND token=?3" :
        "INSERT INTO daily_pair(script,cue,token,word,weight,updated) VALUES(?1,?2,?3,NULL,1,?4) "
        "ON CONFLICT(script,cue,token) DO UPDATE SET "
        "word=CASE WHEN weight/(1+max(0,?4-updated)/2592000)>=0.5 THEN ?5 END,"
        "weight=min(6,weight/(1+max(0,?4-updated)/2592000)+1),updated=?4";
    sqlite3_stmt *stmt=NULL;
    if (sqlite3_prepare_v2(_db,sql,-1,&stmt,NULL)!=SQLITE_OK) return NO;
    sqlite3_bind_int(stmt,1,script); bindString(stmt,2,cueKey(cue)); bindString(stmt,3,cueKey(word));
    sqlite3_bind_double(stmt,4,NSDate.date.timeIntervalSince1970);
    if (!undo) bindString(stmt,5,word);
    BOOL ok=sqlite3_step(stmt)==SQLITE_DONE;
    sqlite3_finalize(stmt);
    // Bound the passive history independently from explicitly learned words.
    if (ok && !undo && (_pairWrites++ % 256)==0) {
        sqlite3_exec(_db,"DELETE FROM daily_pair WHERE updated<strftime('%s','now')-7776000 OR weight<=0;"
                         "DELETE FROM daily_pair WHERE (script,cue,token) IN "
                         "(SELECT script,cue,token FROM daily_pair ORDER BY updated DESC LIMIT -1 OFFSET 8192);",NULL,NULL,NULL);
    }
    return ok;
}
- (NSDictionary<NSString *,NSNumber *> *)habitScores:(NSString *)cue script:(NSInteger)script {
    if (!pairWord(cue,script)) return @{};
    if (script==RWEnglishLearningScope) cue=cue.lowercaseString;
    const char *sql="SELECT word,weight/(1+max(0,?3-updated)/2592000) AS score FROM daily_pair "
        "WHERE script=?1 AND cue=?2 AND word IS NOT NULL AND updated>=?3-7776000 AND score>=1.5 ORDER BY score DESC,updated DESC LIMIT 12";
    sqlite3_stmt *stmt=NULL;
    if (sqlite3_prepare_v2(_db,sql,-1,&stmt,NULL)!=SQLITE_OK) return @{};
    sqlite3_bind_int(stmt,1,script); bindString(stmt,2,cueKey(cue));
    sqlite3_bind_double(stmt,3,NSDate.date.timeIntervalSince1970);
    NSMutableDictionary *result=[NSMutableDictionary dictionary];
    while (sqlite3_step(stmt)==SQLITE_ROW) {
        NSString *word=@((const char *)sqlite3_column_text(stmt,0));
        if (pairWord(word,script)) result[word]=@(sqlite3_column_double(stmt,1));
    }
    sqlite3_finalize(stmt);
    return result;
}
- (NSDictionary<NSString *,NSNumber *> *)continuationScores:(NSString *)cue script:(NSInteger)script {
    NSString *key=cueKey(cue);
    if (!key.length) return @{};
    sqlite3_stmt *stmt=NULL;
    const char *sql="SELECT word,sum(rw_score(score,updated,?3)) AS weight FROM choice_evidence "
        "WHERE script=?1 AND cue=?2 AND cue<>'' AND cue<>'*' GROUP BY word ORDER BY abs(weight) DESC, word LIMIT 32";
    if (sqlite3_prepare_v2(_db,sql,-1,&stmt,NULL)!=SQLITE_OK) return @{};
    sqlite3_bind_int(stmt,1,script); bindString(stmt,2,key);
    sqlite3_bind_double(stmt,3,NSDate.date.timeIntervalSince1970);
    NSMutableDictionary *result=[NSMutableDictionary dictionary];
    while (sqlite3_step(stmt)==SQLITE_ROW) {
        const char *text=(const char *)sqlite3_column_text(stmt,0);
        if (!text) continue;
        NSString *word=@(text);
        if (script==RWEnglishLearningScope ? englishWordPair(word,word) :
            (shortWord(word) && [word rangeOfString:@"^\\p{Han}+$" options:NSRegularExpressionSearch].location!=NSNotFound))
            result[word]=@(sqlite3_column_double(stmt,1));
    }
    sqlite3_finalize(stmt);
    return result;
}
- (BOOL)changeRetainedWord:(NSString *)word code:(NSString *)code script:(BOOL)script sql:(const char *)sql {
    if (!allowedWord(word,code) || word.length<2) return NO;
    sqlite3_stmt *stmt=NULL;
    if (sqlite3_prepare_v2(_db,sql,-1,&stmt,NULL)!=SQLITE_OK) return NO;
    sqlite3_bind_int(stmt,1,script); bindString(stmt,2,code); bindString(stmt,3,word);
    BOOL changed=sqlite3_step(stmt)==SQLITE_DONE && sqlite3_changes(_db)>0;
    sqlite3_finalize(stmt); return changed;
}
- (BOOL)rememberWord:(NSString *)word code:(NSString *)code script:(BOOL)script {
    return [self changeRetainedWord:word code:code script:script sql:"INSERT OR IGNORE INTO retained_word VALUES(?,?,?)"];
}
- (void)forgetRetainedWord:(NSString *)word code:(NSString *)code script:(BOOL)script {
    [self changeRetainedWord:word code:code script:script sql:"DELETE FROM retained_word WHERE script=? AND code=? AND word=?"];
}
- (void)dealloc { if (_db) sqlite3_close(_db); }
- (BOOL)update:(NSString *)word code:(NSString *)code script:(NSInteger)script cueKey:(NSString *)key delta:(double)delta repairs:(int)repairs {
    sqlite3_stmt *stmt=NULL;
    const char *sql="INSERT INTO choice_evidence(script,code,cue,word,score,repairs,updated) VALUES(?,?,?,?,?,?,?) "
        "ON CONFLICT(script,code,cue,word) DO UPDATE SET score=max(-6,min(6,rw_score(score,updated,excluded.updated)+excluded.score)), "
        "repairs=min(5,repairs+excluded.repairs), updated=excluded.updated";
    if (sqlite3_prepare_v2(_db,sql,-1,&stmt,NULL)!=SQLITE_OK) return NO;
    sqlite3_bind_int(stmt,1,script); bindString(stmt,2,code); bindString(stmt,3,key); bindString(stmt,4,word);
    sqlite3_bind_double(stmt,5,delta); sqlite3_bind_int(stmt,6,repairs);
    sqlite3_bind_double(stmt,7,NSDate.date.timeIntervalSince1970);
    BOOL ok=sqlite3_step(stmt)==SQLITE_DONE;
    sqlite3_finalize(stmt);
    return ok;
}
// Return the effective debit so that a verified retype can undo exactly this
// edit, including a debit limited by the existing score floor.
- (double)recordDeletion:(NSString *)word code:(NSString *)code script:(NSInteger)script cue:(NSString *)cue {
    BOOL english=script==RWEnglishLearningScope;
    if (english) { word=word.lowercaseString; code=code.lowercaseString; }
    if (!(english ? englishWordPair(word,code) : allowedWord(word,code)) || sqlite3_exec(_db,"BEGIN IMMEDIATE",NULL,NULL,NULL)!=SQLITE_OK) return 0;
    NSString *key=cueKey(cue);
    double previous=0;
    sqlite3_stmt *stmt=NULL;
    BOOL ok=sqlite3_prepare_v2(_db,"SELECT score,updated FROM choice_evidence WHERE script=? AND code=? AND cue=? AND word=?",-1,&stmt,NULL)==SQLITE_OK;
    if (ok) {
        sqlite3_bind_int(stmt,1,script); bindString(stmt,2,code); bindString(stmt,3,key); bindString(stmt,4,word);
        int rc=sqlite3_step(stmt);
        if (rc==SQLITE_ROW) {
            previous=effectiveScore(sqlite3_column_double(stmt,0),sqlite3_column_double(stmt,1),NSDate.date.timeIntervalSince1970);
        } else ok=rc==SQLITE_DONE;
    }
    sqlite3_finalize(stmt);
    // A deletion alone is weak evidence. Undo the automatic credit for a
    // continuation, but never deepen or refresh an existing correction.
    double debit=MIN([code isEqual:RWContinuationCode] ? 1.05 : 0.25,MAX(0,previous+0.5));
    if (ok && debit>0) ok=[self update:word code:code script:script cueKey:key delta:-debit repairs:0];
    if (ok && sqlite3_exec(_db,"COMMIT",NULL,NULL,NULL)==SQLITE_OK) return debit;
    sqlite3_exec(_db,"ROLLBACK",NULL,NULL,NULL);
    return 0;
}
- (void)accept:(NSString *)word code:(NSString *)code script:(NSInteger)script cue:(NSString *)cue explicit:(BOOL)explicitChoice generated:(BOOL)generated oldWord:(NSString *)oldWord oldCode:(NSString *)oldCode deletionDebit:(double)debit {
    BOOL english=script==RWEnglishLearningScope;
    if (english) {
        word=word.lowercaseString; code=code.lowercaseString;
        oldWord=oldWord.lowercaseString; oldCode=oldCode.lowercaseString;
    }
    BOOL validOld=english ? englishWordPair(oldWord,oldCode) : allowedWord(oldWord,oldCode);
    BOOL changed=validOld && ![word isEqual:oldWord];
    if ((!english && !explicitChoice && !changed && !debit) || !(english ? englishWordPair(word,code) : allowedWord(word,code))) return;
    NSString *key=cueKey(cue);
    if (sqlite3_exec(_db,"BEGIN IMMEDIATE",NULL,NULL,NULL)!=SQLITE_OK) return;
    BOOL ok=YES;
    if (!changed && debit>0 && validOld)
        ok=[self update:oldWord code:oldCode script:script cueKey:key delta:debit repairs:0];
    if (ok && (english ? (changed || !validOld) : (explicitChoice || changed)))
        ok=[self update:word code:code script:script cueKey:key delta:changed ? 4 : (explicitChoice ? 0.8 : 0.2) repairs:(explicitChoice && generated ? 1 : 0)];
    if (ok && changed) {
        ok=[self update:oldWord code:oldCode script:script cueKey:key delta:-4+debit repairs:0];
        if (ok && ![oldCode isEqual:RWContinuationCode] && ![code isEqual:oldCode])
            ok=[self update:word code:oldCode script:script cueKey:@"*" delta:2 repairs:1];
    }
    if (!ok || sqlite3_exec(_db,"COMMIT",NULL,NULL,NULL)!=SQLITE_OK)
        sqlite3_exec(_db,"ROLLBACK",NULL,NULL,NULL);
}
- (NSArray<RWCandidate *> *)rankEnglish:(NSArray<RWCandidate *> *)items token:(NSString *)token expansion:(NSString *)expansion {
    // Query learned alternatives even when the dictionary returned none.
    // The session inserts the verbatim spelling after all suggestion ranking.
    NSString *code=token.lowercaseString;
    NSMutableArray<RWCandidate *> *choices=items.mutableCopy;
    NSMutableArray *words=[NSMutableArray arrayWithObject:code];
    for (RWCandidate *item in items) [words addObject:item.text.lowercaseString];
    // Bring back personal completions beyond the static prefix list, after repeated use.
    sqlite3_stmt *prefix=NULL;
    const char *find="SELECT word FROM choice_evidence WHERE script=2 AND cue='' AND word>=?1 AND word < ?1||char(127) "
        "GROUP BY word HAVING sum(rw_score(score,updated,?2))>=1.4 ORDER BY sum(rw_score(score,updated,?2)) DESC,word LIMIT 8";
    double now=NSDate.date.timeIntervalSince1970;
    if (code.length>=3 && sqlite3_prepare_v2(_db,find,-1,&prefix,NULL)==SQLITE_OK) {
        bindString(prefix,1,code); sqlite3_bind_double(prefix,2,now);
        while (sqlite3_step(prefix)==SQLITE_ROW) {
            NSString *word=@((const char *)sqlite3_column_text(prefix,0));
            if ([words containsObject:word]) continue;
            RWCandidate *added=[RWCandidate word:RWEnglishCaseLike(word,token) index:-1];
            added.english=YES; [choices addObject:added]; [words addObject:word];
        }
    }
    sqlite3_finalize(prefix);
    NSMutableDictionary<NSString *,NSNumber *> *scores=[NSMutableDictionary dictionary];
    NSData *json=[NSJSONSerialization dataWithJSONObject:words options:0 error:nil];
    NSString *list=[[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
    // The central evidence table also holds Chinese. Both indexed branches isolate English.
    const char *sql=
        "SELECT word,code,score,updated,0 FROM choice_evidence WHERE script=2 AND cue='' AND word IN (SELECT value FROM json_each(?1)) "
        "UNION ALL SELECT word,code,score,updated,1 FROM choice_evidence WHERE script=2 AND code=?2 AND cue='*' AND repairs>=2";
    sqlite3_stmt *stmt=NULL;
    if (sqlite3_prepare_v2(_db,sql,-1,&stmt,NULL)!=SQLITE_OK) return items;
    bindString(stmt,1,list); bindString(stmt,2,code);
    NSMutableDictionary<NSString *,NSNumber *> *other=[NSMutableDictionary dictionary];
    while (sqlite3_step(stmt)==SQLITE_ROW) {
        NSString *word=@((const char *)sqlite3_column_text(stmt,0));
        NSString *usedCode=@((const char *)sqlite3_column_text(stmt,1));
        BOOL alias=sqlite3_column_int(stmt,4)!=0;
        double value=effectiveScore(sqlite3_column_double(stmt,2),sqlite3_column_double(stmt,3),now);
        if (alias && ![words containsObject:word]) {
            RWCandidate *added=[RWCandidate word:RWEnglishCaseLike(word,token) index:-1];
            added.english=YES; [choices addObject:added]; [words addObject:word];
        }
        if ([usedCode isEqual:code]) scores[word]=@(scores[word].doubleValue+value);
        else other[word]=@(other[word].doubleValue+value);
    }
    sqlite3_finalize(stmt);
    if (!scores.count && !other.count) return items;
    NSString *first=items.firstObject.text;
    NSMutableDictionary *priorityByText=[NSMutableDictionary dictionary];
    for (RWCandidate *item in choices) {
        NSString *word=item.text.lowercaseString;
        double local=scores[word].doubleValue;
        double shared=token.length<3 ? 0 : MAX(-1.2,MIN(1.2,0.4*other[word].doubleValue));
        double priority=local+shared;
        item.habitual=priority>=1.4; item.disfavored=local<0;
        if ([item.text isEqual:first]) priority+=0.9;
        if ([item.text isEqual:expansion]) priority+=20;
        priorityByText[item.text]=@(priority);
    }
    return [choices sortedArrayWithOptions:NSSortStable usingComparator:^NSComparisonResult(RWCandidate *a,RWCandidate *b){
        return [priorityByText[b.text] compare:priorityByText[a.text]];
    }];
}
- (NSArray<RWCandidate *> *)rank:(NSArray<RWCandidate *> *)items code:(NSString *)code script:(BOOL)script cue:(NSString *)cue {
    if (!items.count) return items;
    NSMutableArray *choices=items.mutableCopy;
    NSMutableSet *known=[NSMutableSet setWithArray:[items valueForKey:@"text"]];
    sqlite3_stmt *saved=NULL;
    if (sqlite3_prepare_v2(_db,"SELECT word FROM retained_word WHERE script=? AND code=? ORDER BY rowid DESC LIMIT 32",-1,&saved,NULL)==SQLITE_OK) {
        sqlite3_bind_int(saved,1,script); bindString(saved,2,code);
        NSUInteger position=MIN(3,choices.count);
        while (sqlite3_step(saved)==SQLITE_ROW) {
            NSString *word=@((const char *)sqlite3_column_text(saved,0));
            if (![known containsObject:word]) {
                [choices insertObject:[RWCandidate word:word index:-2] atIndex:position++];
                [known addObject:word];
            }
        }
    }
    sqlite3_finalize(saved);
    NSString *first=items.firstObject.text;
    NSString *ganj=script ? @"感覺" : @"感觉";
    if ([code isEqual:@"ganj"] && [known containsObject:ganj]) first=ganj;
    NSMutableDictionary<NSString *,NSNumber *> *scores=[@{first:@1} mutableCopy];
    NSMutableDictionary<NSString *,NSNumber *> *evidence=[NSMutableDictionary dictionary];

    // The legacy score pooled space confirmations and deliberate selections.
    // Keep its tie-breaking value and independently verified correction aliases.
    const char *sql="SELECT word,score,repairs,updated,0 FROM preference WHERE script=?1 AND code=?2 "
        "UNION ALL SELECT word,score,repairs+CASE WHEN cue='*' THEN coalesce((SELECT p.repairs FROM preference p "
        "WHERE p.script=e.script AND p.code=e.code AND p.word=e.word),0) ELSE 0 END, updated,CASE cue WHEN '' THEN 1 WHEN '*' THEN 3 ELSE 2 END "
        "FROM choice_evidence e WHERE script=?1 AND code=?2 AND cue IN ('','*',?3)";
    sqlite3_stmt *stmt=NULL;
    if (sqlite3_prepare_v2(_db,sql,-1,&stmt,NULL)==SQLITE_OK) {
        sqlite3_bind_int(stmt,1,script); bindString(stmt,2,code); bindString(stmt,3,cueKey(cue));
        NSTimeInterval now=NSDate.date.timeIntervalSince1970;
        while (sqlite3_step(stmt)==SQLITE_ROW) {
            const char *raw=(const char *)sqlite3_column_text(stmt,0);
            if (!raw) continue;
            NSString *word=@(raw);
            double score=effectiveScore(sqlite3_column_double(stmt,1),sqlite3_column_double(stmt,3),now);
            int repairs=sqlite3_column_int(stmt,2), source=sqlite3_column_int(stmt,4);
            if (source==3 && repairs<2) continue;
            if (repairs>=2 && score>0 && ![known containsObject:word]) {
                [known addObject:word];
                [choices addObject:[RWCandidate word:word index:-2]];
            }
            if (source==0 && repairs<2) {
                score=score>0 ? 0.35*score/(1+score) : MAX(-0.9,score);
            } else {
                score=MAX(-2.5,MIN(2.5,score));
                if (source==2 && fabs(score)>=1.4) score*=3;
                evidence[word]=@(evidence[word].doubleValue+score);
            }
            scores[word]=@(scores[word].doubleValue+score);
        }
    }
    sqlite3_finalize(stmt);
    for (RWCandidate *item in choices) {
        double strength=evidence[item.text].doubleValue;
        item.habitual=strength>=1.4;
        item.disfavored=strength<0;
    }
    if (scores.count==1 && scores[first].doubleValue>=0 && [first isEqual:items.firstObject.text]) return choices;
    // Even stacked penalties can move a choice behind at most two neutral
    // neighbours. Positive evidence still promotes deliberate choices.
    NSDictionary<NSString *,NSNumber *> *ordering=scores;
    for (NSNumber *value in scores.allValues) if (value.doubleValue<0) {
        NSMutableDictionary *keys=[NSMutableDictionary dictionaryWithCapacity:choices.count];
        [choices enumerateObjectsUsingBlock:^(RWCandidate *item, NSUInteger i, BOOL *stop){
            double score=scores[item.text].doubleValue;
            if (!keys[item.text]) keys[item.text]=score>0 ? @(score) : @(-(double)i-1+MAX(-2.5,6*score));
        }];
        ordering=keys; break;
    }
    [choices sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(RWCandidate *a,RWCandidate *b){
        return [(ordering[b.text] ?: @0) compare:(ordering[a.text] ?: @0)];
    }];
    // Keep the original leading single character visible even on a three-row page.
    RWCandidate *original=items.firstObject;
    if (original.text.length==1 && scores[original.text].doubleValue<0 && [choices indexOfObjectIdenticalTo:original]>2) {
        [choices removeObjectIdenticalTo:original];
        [choices insertObject:original atIndex:2];
    }
    return choices;
}
@end

@implementation RWRepair {
    NSUInteger _start;
    NSTimeInterval _expires;
}
- (instancetype)initWithWord:(NSString *)word code:(NSString *)code start:(NSUInteger)start {
    if (!(self=[super init]) || start==NSNotFound || (!allowedWord(word,code) && !englishWordPair(word,code))) return nil;
    _word=word.copy; _code=code.copy; _start=start; _remainingText=word.copy;
    _expires=NSProcessInfo.processInfo.systemUptime+15;
    return self;
}
- (NSRange)remainingRange { return NSMakeRange(_start,_remainingText.length); }
- (void)applyDeletion:(NSRange)range {
    NSRange overlap=NSIntersectionRange(range,self.remainingRange);
    if (overlap.length) {
        _remainingText=[_remainingText stringByReplacingCharactersInRange:NSMakeRange(overlap.location-_start,overlap.length) withString:@""];
        if (!_remainingText.length) _expires=NSProcessInfo.processInfo.systemUptime+15;
    }
    if (range.location<_start) _start-=MIN(range.length,_start-range.location);
}
- (BOOL)expectBackspaceAt:(NSRange)caret remainingText:(NSString *)text {
    if (NSProcessInfo.processInfo.systemUptime>_expires || !_remainingText.length ||
        !NSEqualRanges(caret,NSMakeRange(NSMaxRange(self.remainingRange),0)) || ![text isEqual:_remainingText]) return NO;
    NSRange last=[_remainingText rangeOfComposedCharacterSequenceAtIndex:_remainingText.length-1];
    [self applyDeletion:NSMakeRange(_start+last.location,last.length)];
    return YES;
}
- (BOOL)readyAt:(NSRange)caret {
    return NSProcessInfo.processInfo.systemUptime<=_expires && !_remainingText.length && NSEqualRanges(caret,NSMakeRange(_start,0));
}
@end
