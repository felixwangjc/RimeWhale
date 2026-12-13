#import "Reranker.h"

BOOL RWContainsHan(NSString *s) {
    return s.length && [s rangeOfString:@"\\p{Han}" options:NSRegularExpressionSearch].location!=NSNotFound;
}
static BOOL matchesPinyin(NSString *word, NSString *code) {
    if ([word rangeOfString:@"^\\p{Han}+$" options:NSRegularExpressionSearch].location==NSNotFound) return NO;
    NSString *reading=[word stringByApplyingTransform:NSStringTransformMandarinToLatin reverse:NO];
    // Preserve ü (typed as v) while removing tone marks.
    reading=reading.decomposedStringWithCanonicalMapping;
    reading=[reading stringByReplacingOccurrencesOfString:@"u\u0308" withString:@"v" options:NSLiteralSearch range:NSMakeRange(0,reading.length)];
    reading=[reading stringByApplyingTransform:NSStringTransformStripCombiningMarks reverse:NO].lowercaseString;
    NSMutableString *joined=[NSMutableString string];
    NSMutableIndexSet *boundaries=[NSMutableIndexSet indexSet];
    for (NSString *part in [reading componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]) {
        [joined appendString:part]; [boundaries addIndex:joined.length];
    }
    NSArray *parts=[code componentsSeparatedByString:@"'"];
    if (![joined isEqual:[parts componentsJoinedByString:@""]]) return NO;
    NSUInteger offset=0;
    for (NSString *part in parts) {
        offset+=part.length;
        if (!part.length || ![boundaries containsIndex:offset]) return NO;
    }
    return YES;
}
NSString *RWValidatedGeneration(NSString *answer, RWGenerationKind kind, NSString *source, BOOL traditional) {
    if (![answer isKindOfClass:NSString.class] || !source.length) return nil;
    NSString *word=[answer stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!word.length || word.length>192 || [word rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location!=NSNotFound ||
        [word containsString:@"`"] || [word isEqual:source]) return nil;
    if (kind==RWTranslation && RWContainsHan(source)) {
        if (RWContainsHan(word) || [word rangeOfString:@"[A-Za-z]" options:NSRegularExpressionSearch].location==NSNotFound) return nil;
        return word;
    }
    if (!RWContainsHan(word)) return nil;
    if (kind==RWSentence) word=[word stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"。！？.!?"]];

    word=[word stringByApplyingTransform:traditional ? @"Hans-Hant" : @"Hant-Hans" reverse:NO];
    return kind==RWSentence && !matchesPinyin(word,source) ? nil : word;
}
