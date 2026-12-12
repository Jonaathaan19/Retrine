#pragma mark - names

static NSRegularExpression *whitespaceRegex(void) {
    static NSRegularExpression *regex;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        regex = [NSRegularExpression regularExpressionWithPattern:@"\\s+" options:0 error:nil];
    });
    return regex;
}

static NSRegularExpression *editionRegex(void) {
    static NSRegularExpression *regex;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        regex = [NSRegularExpression regularExpressionWithPattern:@"\\([^)]*\\)|\\[[^\\]]*\\]" options:0 error:nil];
    });
    return regex;
}

static NSString *plain(NSString *name) {
    NSString *key = [name stringByFoldingWithOptions:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch | NSWidthInsensitiveSearch
                                              locale:nil].lowercaseString;
    if (!key.length) return key;
    static NSRegularExpression *punctuation;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        punctuation = [NSRegularExpression regularExpressionWithPattern:@"[^\\p{L}\\p{N}\\s]" options:0 error:nil];
    });
    // Punctuation goes without leaving a gap, so "n’" and "n'" both become "n".
    key = [punctuation stringByReplacingMatchesInString:key options:0 range:NSMakeRange(0, key.length) withTemplate:@""];
    key = [whitespaceRegex() stringByReplacingMatchesInString:key options:0 range:NSMakeRange(0, key.length) withTemplate:@" "];
    return [key stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
}

NSString *SGMotionNameKey(NSString *name) {
    if (![name isKindOfClass:NSString.class]) return @"";
    // Apple Music adds " - Single" and " - EP" to names Spotify gives bare.
    NSRange dash = [name rangeOfString:@" - "];
    if (dash.location != NSNotFound) name = [name substringToIndex:dash.location];
    NSString *bare = plain([editionRegex() stringByReplacingMatchesInString:name options:0 range:NSMakeRange(0, name.length) withTemplate:@" "]);
    // A name that is all brackets keeps them, so it still has a key.
    return bare.length ? bare : plain(name);
}

// The name as it is searched for: without what Spotify adds for an edition ("(Deluxe)", "[Remastered]",
// " - 2011 Remaster"), so edition lookups share candidate records. Selection still checks the full title.
NSString *SGMotionSearchName(NSString *name) {
    if (![name isKindOfClass:NSString.class]) return @"";
    NSString *bare = name;
    NSRange dash = [bare rangeOfString:@" - "];
    if (dash.location != NSNotFound) bare = [bare substringToIndex:dash.location];
    bare = [editionRegex() stringByReplacingMatchesInString:bare options:0 range:NSMakeRange(0, bare.length) withTemplate:@" "];
    bare = [whitespaceRegex() stringByReplacingMatchesInString:bare options:0 range:NSMakeRange(0, bare.length) withTemplate:@" "];
    bare = [bare stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    return bare.length ? bare : name;
}
