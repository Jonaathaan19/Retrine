// Text, never a web view or HTML attributed-string importer. Strip markup before
// decoding entities, so an escaped "<..." remains literal text. Block boundaries
// survive, including notes with several paragraphs.
NSString *SGMotionEditorialText(id html) {
    if (![html isKindOfClass:NSString.class] || [html length] > 65536) return nil;
    static NSArray *replacements;
    static NSDictionary *entities;
    static NSRegularExpression *entity;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        replacements = @[
            @[[NSRegularExpression regularExpressionWithPattern:@"(?is)<(script|style)\\b[^>]*>.*?</\\1\\s*>" options:0 error:nil], @""],
            @[[NSRegularExpression regularExpressionWithPattern:@"(?is)<!--.*?-->" options:0 error:nil], @""],
            @[[NSRegularExpression regularExpressionWithPattern:@"(?i)</?(p|div|br|li|h[1-6])\\b[^>]*>" options:0 error:nil], @"\n"],
            @[[NSRegularExpression regularExpressionWithPattern:@"(?s)<[^>]*>" options:0 error:nil], @""],
        ];
        entities = @{@"amp": @"&", @"lt": @"<", @"gt": @">", @"quot": @"\"", @"apos": @"'",
            @"nbsp": @" ", @"ndash": @"–", @"mdash": @"—", @"hellip": @"…", @"lsquo": @"‘", @"rsquo": @"’",
            @"ldquo": @"“", @"rdquo": @"”"};
        entity = [NSRegularExpression regularExpressionWithPattern:@"&(#x[0-9a-fA-F]+|#[0-9]+|[A-Za-z]+);" options:0 error:nil];
    });
    NSString *text = html;
    for (NSArray *replacement in replacements) {
        text = [(NSRegularExpression *)replacement[0] stringByReplacingMatchesInString:text options:0
                                                                               range:NSMakeRange(0, text.length)
                                                                        withTemplate:replacement[1]];
    }
    NSMutableString *decoded = [text mutableCopy];
    for (NSTextCheckingResult *match in [[entity matchesInString:text options:0 range:NSMakeRange(0, text.length)] reverseObjectEnumerator]) {
        NSString *name = [text substringWithRange:[match rangeAtIndex:1]];
        NSString *value = entities[name];
        if ([name hasPrefix:@"#"]) {
            BOOL hex = [name hasPrefix:@"#x"];
            unsigned long code = strtoul([[name substringFromIndex:hex ? 2 : 1] UTF8String], NULL, hex ? 16 : 10);
            if (code > 0 && code <= 0x10ffff && !(code >= 0xd800 && code <= 0xdfff)) {
                UTF32Char scalar = (UTF32Char)code;
                value = [[NSString alloc] initWithBytes:&scalar length:sizeof(scalar) encoding:NSUTF32LittleEndianStringEncoding];
            }
        }
        if (value) [decoded replaceCharactersInRange:match.range withString:value];
    }
    NSRegularExpression *space = whitespaceRegex();
    NSMutableArray *paragraphs = [NSMutableArray array];
    for (NSString *line in [decoded componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        NSString *clean = [space stringByReplacingMatchesInString:line options:0 range:NSMakeRange(0, line.length) withTemplate:@" "];
        clean = [clean stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (clean.length) [paragraphs addObject:clean];
    }
    return paragraphs.count ? [paragraphs componentsJoinedByString:@"\n\n"] : nil;
}

static NSNumber *albumExplicit(id rating) {
    if ([rating isEqual:@"explicit"]) return @YES;
    if (!rating || rating == NSNull.null || [rating isEqual:@"clean"]) return @NO;
    return nil;
}

static NSNumber *releaseDateYear(id date) {
    if (![date isKindOfClass:NSString.class]) return nil;
    static NSRegularExpression *regex;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        regex = [NSRegularExpression regularExpressionWithPattern:@"^[0-9]{4}(-[0-9]{2}(-[0-9]{2})?)?$" options:0 error:nil];
    });
    if ([regex rangeOfFirstMatchInString:date options:0 range:NSMakeRange(0, [date length])].location == NSNotFound) return nil;
    return @([[date substringToIndex:4] integerValue]);
}

static NSDictionary *albumNotesIn(NSArray *records, NSString *artist, NSString *album, NSDictionary *edition, BOOL *conclusiveMiss) {
    if (conclusiveMiss) *conclusiveMiss = NO;
    NSString *artistKey = plain(artist), *editionKey = plain(album);
    NSString *identity = [NSString stringWithFormat:@"notes %@ by %@", album, artist];
    NSString *missing = !artistKey.length || !editionKey.length ? @"missing identity" : nil;
    for (NSString *key in @[@"trackCount", @"releaseYear"])
        if (![edition[key] isKindOfClass:NSNumber.class] || [edition[key] integerValue] <= 0)
            missing = [@"missing Spotify " stringByAppendingString:key];
    if (![edition[@"explicit"] isKindOfClass:NSNumber.class]) missing = @"unknown Spotify rating";
    if (missing) {
        catalogDiagnostic(identity, missing, [@"refuse: " stringByAppendingString:missing]);
        return nil;
    }
    catalogDiagnostic(identity, records.count ? @"records-present" : @"records-absent",
        [NSString stringWithFormat:@"records=%lu (%@)", (unsigned long)records.count, records ? @"catalog answered" : @"unavailable/error"]);
    NSDictionary *match = nil;
    NSString *reason = @"no exact artist/title edition";
    for (id record in records) {
        id attributes = dig(record, @"attributes");
        id name = dig(attributes, @"name"), creator = dig(attributes, @"artistName");
        if (![name isKindOfClass:NSString.class] || ![creator isKindOfClass:NSString.class]) continue;
        // Do not use SGMotionNameKey here: it deliberately discards edition qualifiers.
        if (![plain(name) isEqual:editionKey] || ![plain(creator) isEqual:artistKey]) continue;
        id count = dig(attributes, @"trackCount"), date = dig(attributes, @"releaseDate"), rating = dig(attributes, @"contentRating");
        catalogDiagnostic(identity, [NSString stringWithFormat:@"record-%@", dig(record, @"id")],
            [NSString stringWithFormat:@"Apple id=%@ trackCount=%@ releaseDate=%@ contentRating=%@ editorialNotes.short=%d standard=%d",
                dig(record, @"id"), count, date, rating ?: @"absent (clean)",
                dig(attributes, @"editorialNotes/short") != nil, dig(attributes, @"editorialNotes/standard") != nil]);
        NSNumber *explicit = albumExplicit(rating), *year = releaseDateYear(date);
        if (![count isKindOfClass:NSNumber.class] || ![edition[@"trackCount"] isEqualToNumber:count] ||
            !year || ![edition[@"releaseYear"] isEqualToNumber:year]) {
            reason = @"trackCount/releaseYear missing or mismatch";
            continue;
        }
        if (!explicit || ![edition[@"explicit"] isEqualToNumber:explicit]) {
            reason = @"contentRating missing/unsupported or mismatch";
            continue;
        }
        if (match) {
            catalogDiagnostic(identity, @"ambiguous", @"refuse: multiple edition matches");
            return nil;
        }
        match = attributes;
    }
    if (!match) {
        if (conclusiveMiss && records) *conclusiveMiss = YES;
        catalogDiagnostic(identity, reason, [@"refuse: " stringByAppendingString:reason]);
        return nil;
    }
    NSString *shortText = SGMotionEditorialText(dig(match, @"editorialNotes/short"));
    NSString *standard = SGMotionEditorialText(dig(match, @"editorialNotes/standard"));
    BOOL accepted = shortText.length && standard.length;
    if (!accepted) reason = @"short/standard editorial text missing or empty after cleanup";
    catalogDiagnostic(identity, accepted ? @"accepted" : reason,
        accepted ? @"accept: exact edition and editorial text" : [@"refuse: " stringByAppendingString:reason]);
    return accepted ? @{@"short": shortText, @"standard": standard} : nil;
}

NSDictionary *SGMotionAlbumNotesIn(NSArray *records, NSString *artist, NSString *album, NSDictionary *edition) {
    return albumNotesIn(records, artist, album, edition, NULL);
}

static NSString *artistFold(NSString *text) {
    if (![text isKindOfClass:NSString.class]) return @"";
    static NSRegularExpression *formatChars;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        formatChars = [NSRegularExpression regularExpressionWithPattern:@"\\p{Cf}" options:0 error:nil];
    });
    NSString *folded = [text stringByFoldingWithOptions:NSCaseInsensitiveSearch | NSWidthInsensitiveSearch locale:nil].lowercaseString;
    return [formatChars stringByReplacingMatchesInString:folded options:0 range:NSMakeRange(0, folded.length) withTemplate:@""];
}

static NSString *artistNameKey(NSString *name) { return plain(artistFold(name)); }

static NSString *artistReleaseKey(NSString *title) {
    NSString *key = artistFold(title);
    // Bare "with" is part of a title ("Stay with Me"), never proof of a credit.
    static NSRegularExpression *suffix;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        suffix = [NSRegularExpression regularExpressionWithPattern:@"(?:\\s+-\\s+(?:single|ep)|\\s*\\(deluxe(?: edition)?\\)|\\s*\\((?:with|feat\\.|ft\\.)\\s+[^()]+\\)|\\s*\\[(?:with|feat\\.|ft\\.)\\s+[^\\[\\]]+\\]|\\s+(?:feat\\.|ft\\.)\\s+.+)\\s*$" options:0 error:nil];
    });
    while (YES) {
        NSRange range = [suffix rangeOfFirstMatchInString:key options:0 range:NSMakeRange(0, key.length)];
        if (range.location == NSNotFound) break;
        key = [key substringToIndex:range.location];
    }
    return plain(key);
}

NSDictionary *SGMotionArtistMatch(NSArray *records, NSString *artist, NSArray<NSString *> *titles) {
    NSMutableSet *evidence = [NSMutableSet set];
    for (NSString *title in titles) {
        NSString *key = artistReleaseKey(title);
        if (key.length) [evidence addObject:key];
    }
    if (evidence.count < 2) return nil;
    NSDictionary *match = nil;
    for (id record in records) {
        id name = dig(record, @"attributes/name");
        if (![name isKindOfClass:NSString.class] || ![artistNameKey(name) isEqual:artistNameKey(artist)]) continue;
        id albums = dig(record, @"relationships/albums/data");
        if (![albums isKindOfClass:NSArray.class]) continue;
        NSMutableSet *overlap = [NSMutableSet set];
        for (id album in albums) {
            NSString *key = artistReleaseKey(dig(album, @"attributes/name"));
            if ([evidence containsObject:key]) [overlap addObject:key];
        }
        NSMutableArray *sample = [NSMutableArray array];
        for (id album in albums) {
            id title = dig(album, @"attributes/name");
            if ([title isKindOfClass:NSString.class] && sample.count < 4) [sample addObject:title];
        }
        SGLog(@"catalog artist %@: candidate id=%@ name=%@ releases=%lu overlap=%lu first=%@",
            artist, dig(record, @"id"), name, (unsigned long)[albums count], (unsigned long)overlap.count,
            [sample componentsJoinedByString:@" | "]);
        if (overlap.count < 2) continue;
        if (match) return nil;
        match = record;
    }
    return match;
}
