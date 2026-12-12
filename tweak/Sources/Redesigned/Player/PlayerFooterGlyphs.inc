#pragma mark - Spotify's glyphs in the redesign's buttons

// With Music app icons off (SGRKeyPlayerMusicIcons), Lyrics and the AI DJ's Queue are Spotify's Encore glyphs drawn in
// the button, the button's symbol hidden (not cleared: a press puts the symbol's alpha back). Kept on the button, so the
// switch on again takes it out and shows the symbol, and off again puts the same one back.
static char kEncoreGlyphKey, kEncoreNameKey;
static char kMissingQuotePairKey;
static NSMutableSet<NSString *> *sg_missingEncore;

// Spotify's Encore glyph `name`, the size of Spotify's own glyph in the footer (the queue's), taking no touches.
static SPTEncoreIconView *updateEncoreGlyph(SPTEncoreIconView *encore, NSString *name) {
    Class icons = NSClassFromString(@"SPTEncoreIcon"), view = NSClassFromString(@"SPTEncoreIconView");
    SEL selector = NSSelectorFromString(name);
    id icon = [icons respondsToSelector:selector] ? ((id (*)(id, SEL))objc_msgSend)(icons, selector) : nil;
    BOOL quote = [name isEqual:lyricsEncore(NO)] || [name isEqual:lyricsEncore(YES)];
    SEL other = selector == @selector(quote) ? @selector(quoteActive) : @selector(quote);
    if (!icon || ![view instancesRespondToSelector:@selector(initWithIcon:)] ||
        (quote && (![icons respondsToSelector:other] || !((id (*)(id, SEL))objc_msgSend)(icons, other) ||
                   ![view instancesRespondToSelector:@selector(setIcon:)]))) {
        SGLogOnce(&sg_missingEncore, name, @"redesign player: no Encore glyph %@, the Music app's stays");
        return nil;
    }
    if (encore) [encore setIcon:icon];
    else encore = [[view alloc] initWithIcon:icon];
    CGFloat side = quote ? kEncoreGlyphSide * kQuoteScale : kEncoreGlyphSide;
    encore.bounds = CGRectMake(0, 0, side, side);
    encore.userInteractionEnabled = NO;
    encore.isAccessibilityElement = NO;
    encore.accessibilityElementsHidden = YES;
    encore.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin
                            | UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
    return encore;
}

// The Encore glyph in the color the symbol has: Lyrics lit while the lyrics are up, dimmed with the button.
static void paintEncore(SGRGlyphButton *button) {
    SPTEncoreIconView *encore = objc_getAssociatedObject(button, &kEncoreGlyphKey);
    UIColor *color = button.glyph.tintColor;
    if (encore && ![encore.foregroundColor isEqual:color]) encore.foregroundColor = color;
}

static void markQueueGlyphInk(BOOL animated, BOOL inkOnly);
static void markActive(SGRGlyphButton *button, UIView *drawn, BOOL on, BOOL animated, BOOL inkOnly);
static void tintFooterGlyph(SGRGlyphButton *button, BOOL on, BOOL animated);

// The rest color again on every glyph that wears it: Lyrics while it is off, Queue while it is not shown, the stand-ins.
static void refreshFooterInk(void) {
    // A glyph that is on keeps its glyph clear, and its disc takes the new reading.
    for (SGRGlyphButton *lyrics in sg_routeButtons.allObjects) {
        BOOL open = [lyrics.glyph.symbol isEqualToString:kLyricsSymbolOpen];
        tintFooterGlyph(lyrics, open, NO);
        markActive(lyrics, SGRPlayerFooterGlyph(lyrics, lyricsEncore(open)), open, NO, YES);
    }
    markQueueGlyphInk(NO, YES);
    for (SGRGlyphView *glyph in sg_standIns.allObjects) {
        UIColor *ink = footerRest(glyph);
        if (![glyph.tintColor isEqual:ink]) glyph.tintColor = ink;
    }
}

UIView *SGRPlayerFooterGlyph(SGRGlyphButton *button, NSString *encoreName) {
    if (!button) return nil;
    SGRGlyphView *symbol = button.glyph;
    SPTEncoreIconView *encore = objc_getAssociatedObject(button, &kEncoreGlyphKey);
    if (SGEnabled(SGRKeyPlayerMusicIcons) || objc_getAssociatedObject(button, &kMissingQuotePairKey)) {
        if (encore.superview) [encore removeFromSuperview];
        if (symbol.hidden) symbol.hidden = NO;
        return symbol;
    }
    if (!encore || ![objc_getAssociatedObject(button, &kEncoreNameKey) isEqual:encoreName]) {
        SPTEncoreIconView *previous = encore;
        encore = updateEncoreGlyph(previous, encoreName);
        if (!encore) {
            if ([encoreName isEqual:lyricsEncore(YES)] || [encoreName isEqual:lyricsEncore(NO)])
                objc_setAssociatedObject(button, &kMissingQuotePairKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [previous removeFromSuperview];
            symbol.hidden = NO;
        }
        objc_setAssociatedObject(button, &kEncoreGlyphKey, encore, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(button, &kEncoreNameKey, encoreName, OBJC_ASSOCIATION_COPY_NONATOMIC);
        if (!encore) return symbol;
    }
    if (encore.superview != button) [button addSubview:encore];
    CGPoint middle = CGPointMake(CGRectGetMidX(button.bounds), CGRectGetMidY(button.bounds));
    if (!CGPointEqualToPoint(encore.center, middle)) encore.center = middle;
    if (!symbol.hidden) symbol.hidden = YES;
    paintEncore(button);
    return encore;
}
