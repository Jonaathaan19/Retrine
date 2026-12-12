#pragma mark - lyrics

// The queue glyph of the redesign's own, on while the player shows the queue (the two columns' side column, the one
// column's queue page), the way Lyrics is on while it shows the lines; never on where it opens a sheet.
static void markQueueGlyph(BOOL animated) {
    markQueueGlyphInk(animated, NO);
}

// `inkOnly` for a new reading of the backdrop (markActive).
static void markQueueGlyphInk(BOOL animated, BOOL inkOnly) {
    SGRGlyphButton *queue = sg_queueGlyph;
    if (!queue) return;
    BOOL shown = SGRPlayerQueueShown();
    animated = animated && queue.window && !SGRPlayerIsTransitioning();
    tintFooterGlyph(queue, shown, animated);
    queue.accessibilityTraits = UIAccessibilityTraitButton | (shown ? UIAccessibilityTraitSelected : 0);
    markActive(queue, SGRPlayerFooterGlyph(queue, @"queue"), shown, animated, inkOnly);
}

SGRGlyphButton *SGRPlayerQueueGlyphIn(UIView *host, BOOL djFooter) {
    SGRGlyphButton *glyph = objc_getAssociatedObject(host, &kQueueGlyphKey);
    if (!glyph) {
        glyph = [SGRGlyphButton buttonWithSymbol:kQueueSymbol pointSize:kLyricsGlyphSize title:SGL(@"settings.player.ipad.queue", @"Queue")];
        footerWeight(glyph);
        glyph.accessibilityIdentifier = @"retrine.player.queue";
        __weak SGRGlyphButton *weakGlyph = glyph;
        glyph.onTap = ^{
            if (SGRPlayerTwoColumns()) SGRPlayerToggleQueueSide();
            else if (SGRPlayerQueueStyle() == SGRPlayerQueueStyleMusic) SGRPlayerToggleQueuePage();
            else if (djFooter) SGOpenSpotifyURI([NSURL URLWithString:@"spotify:now-playing:queue"]);
            else SGRPlayerShowQueue(weakGlyph, NO);
        };
        footerPress(glyph);
        objc_setAssociatedObject(host, &kQueueGlyphKey, glyph, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (glyph.superview != host) [host addSubview:glyph];
    glyph.bounds = CGRectMake(0, 0, kFooterPlatter, kFooterPlatter);
    sg_queueGlyph = glyph;
    markQueueGlyph(NO);
    return glyph;
}

static NSString *playingEpisode(void) {
    NSString *uri = SGURIString(SGPlayerState().track.URI), *prefix = @"spotify:episode:";
    return [uri hasPrefix:prefix] && uri.length > prefix.length ? [uri substringFromIndex:prefix.length] : nil;
}

static void updateLyricsButton(SGRGlyphButton *glyph) {
    BOOL episode = playingEpisode() != nil, open = SGRPlayerLyricsOpen();
    glyph.accessibilityLabel = glyph.largeContentTitle = episode ? SGL(@"settings.player.transcript", @"Transcript")
                                                                 : SGL(@"settings.main.lyrics.title", @"Lyrics");
    BOOL enabled = episode || open || SGRPlayerLyricsAvailable();
    BOOL wasOpen = [glyph.glyph.symbol isEqualToString:kLyricsSymbolOpen];
    if (glyph.enabled == enabled && wasOpen == open) {
        // Nothing to animate, but the glyph may be another (a new reading of the backdrop does not look, markActive).
        markActive(glyph, SGRPlayerFooterGlyph(glyph, lyricsEncore(open)), open, NO, NO);
        return;
    }
    // Lyrics turn up once the player has fetched them, well after the footer laid out: a fade, not a pop.
    // While the player opens or closes the glyph and the lyrics come and go together, so nothing animates.
    BOOL animated = glyph.window && !SGRPlayerIsTransitioning();
    [glyph.glyph setSymbol:open ? kLyricsSymbolOpen : kLyricsSymbol animated:animated];
    if (animated) SGRAnimate(SGRMotionFade, ^{ glyph.enabled = enabled; }, nil);
    else glyph.enabled = enabled;
    tintFooterGlyph(glyph, open, animated);
    markActive(glyph, SGRPlayerFooterGlyph(glyph, lyricsEncore(open)), open, animated, NO);
}

void SGRPlayerLyricsChanged(void) {
    SGRPlayerMotionLyricsChanged();
    SGRPlayerVisualiserUpdate();
    SGRShownTitleRestyle();
    markQueueGlyph(YES);
    for (SGRGlyphButton *button in sg_routeButtons.allObjects) updateLyricsButton(button);
}

@interface SGRLyricsFooterButton : SGRGlyphButton
@end

static void routeWindowChanged(SGRGlyphButton *button);
@implementation SGRLyricsFooterButton
- (void)didMoveToWindow {
    [super didMoveToWindow];
    routeWindowChanged(self);
    if (self.window) updateLyricsButton(self);
}
- (UIContextMenuConfiguration *)contextMenuInteraction:(UIContextMenuInteraction *)interaction
                         configurationForMenuAtLocation:(CGPoint)location {
    UIMenu *menu = SGRPlayerLyricsHoldMenu(self);
    if (!menu) return nil;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil
        actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) { return menu; }];
}
@end

SGRGlyphButton *SGRPlayerLyricsGlyphIn(UIView *host) {
    SGRGlyphButton *glyph = objc_getAssociatedObject(host, &kLyricsGlyphKey);
    if (!glyph) {
        glyph = [SGRLyricsFooterButton buttonWithSymbol:kLyricsSymbol pointSize:kLyricsGlyphSize title:SGL(@"settings.main.lyrics.title", @"Lyrics")];
        glyph.contextMenuInteractionEnabled = YES;
        footerWeight(glyph);
        glyph.glyph.tintColor = footerRest(glyph);
        glyph.onTap = ^{
            NSString *episode = playingEpisode();
            if (episode && !SGRPlayerLyricsOpen())
                SGOpenSpotifyURI([NSURL URLWithString:[@"spotify:readalong:" stringByAppendingString:episode]]);
            else SGRPlayerToggleLyrics();
        };
        footerPress(glyph);
        objc_setAssociatedObject(host, &kLyricsGlyphKey, glyph, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (glyph.superview != host) [host addSubview:glyph];
    if (!glyph.window) updateLyricsButton(glyph);
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [NSNotificationCenter.defaultCenter addObserverForName:SGRBackdropInkDidChangeNotification object:nil queue:nil
                                                    usingBlock:^(NSNotification *note) {
            dispatch_async(dispatch_get_main_queue(), ^{ refreshFooterInk(); });
        }];
    });
    refreshFooterInk();
    return glyph;
}
