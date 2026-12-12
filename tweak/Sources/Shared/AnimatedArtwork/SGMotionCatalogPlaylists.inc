#pragma mark - playlists

static NSArray<NSString *> *linesOf(NSString *playlist) {
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (NSString *line in [playlist componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (trimmed.length) [lines addObject:trimmed];
    }
    return lines;
}

static NSString *firstGroup(NSRegularExpression *regex, NSString *text) {
    if (!text.length) return nil;
    NSTextCheckingResult *match = [regex firstMatchInString:text options:0 range:NSMakeRange(0, text.length)];
    return match ? [text substringWithRange:[match rangeAtIndex:1]] : nil;
}

NSString *SGMotionStreamIn(NSString *master, CGFloat pixels) {
    if (![master isKindOfClass:NSString.class]) return nil;
    static NSRegularExpression *resolutionRegex, *codecsRegex;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        resolutionRegex = [NSRegularExpression regularExpressionWithPattern:@"RESOLUTION=(\\d+)x\\d+" options:0 error:nil];
        codecsRegex = [NSRegularExpression regularExpressionWithPattern:@"CODECS=\"([^\"]*)\"" options:0 error:nil];
    });
    NSArray<NSString *> *lines = linesOf(master);
    NSString *best = nil;
    NSInteger bestWidth = 0;
    BOOL bestHEVC = NO;
    for (NSUInteger i = 0; i + 1 < lines.count; i++) {
        if (![lines[i] hasPrefix:@"#EXT-X-STREAM-INF:"] || [lines[i + 1] hasPrefix:@"#"]) continue;
        NSInteger width = [firstGroup(resolutionRegex, lines[i]) integerValue];
        if (width <= 0) continue;
        NSString *codecs = firstGroup(codecsRegex, lines[i]);
        BOOL hevc = [codecs hasPrefix:@"hvc1"] || [codecs hasPrefix:@"hev1"];
        BOOL wide = width >= pixels, bestWide = bestWidth >= pixels;
        BOOL better = !best || (wide != bestWide ? wide
                              : width != bestWidth ? (wide ? width < bestWidth : width > bestWidth)
                              : hevc && !bestHEVC);
        if (!better) continue;
        best = lines[i + 1];
        bestWidth = width;
        bestHEVC = hevc;
    }
    return best;
}

NSString *SGMotionWholeFileIn(NSString *media) {
    if (![media isKindOfClass:NSString.class]) return nil;
    static NSRegularExpression *uriRegex;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        uriRegex = [NSRegularExpression regularExpressionWithPattern:@"URI=\"([^\"]*)\"" options:0 error:nil];
    });
    NSMutableSet<NSString *> *uris = [NSMutableSet set];
    for (NSString *line in linesOf(media)) {
        NSString *uri = [line hasPrefix:@"#"] ? firstGroup(uriRegex, line) : line;
        if (uri) [uris addObject:uri];
    }
    return uris.count == 1 ? uris.anyObject : nil;
}
