// Spotify's new Connect glyph: its color onto the stand-in, drawn into the stand-in's image so Follow the cover
// repaints it the way it did Spotify's, and a clear image of the same size in its place, so nothing moves.
static void takeConnectImage(UIImageView *drawn) {
    UIImage *image = drawn.image;
    UIImage *clear = objc_getAssociatedObject(drawn, &kClearKey);
    SGRGlyphView *glyph = shownStandIn(drawn);
    // Whatever Spotify sets while the stand-in shows, nil or an image with no bitmap included, is what goes back when the
    // Music app's glyphs are switched off. The clear placeholder must never replace that record.
    if (!glyph || (clear && image == clear)) return;
    objc_setAssociatedObject(drawn, &kSpotifyImageKey, image, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!routeActive()) {
        objc_setAssociatedObject(drawn, &kConnectImageDeferredKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        sg_connectDrawDeferred = YES;
        return;
    }
    objc_setAssociatedObject(drawn, &kConnectImageDeferredKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UIColor *token = SGRAccentImageSource(image).color;
    if (!image || (!image.isSymbolImage && !image.CGImage && !token) || CGRectIsEmpty((CGRect){.size = image.size})) {
        // Leave an unsupported image to Spotify. An empty assignment clears both glyphs.
        glyph.image = nil;
        objc_setAssociatedObject(drawn, &kConnectLitKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    setConnectInk(drawn, connectUsesTint(image) ? drawn.tintColor : token ?: SGRPlayerImageInk(image) ?: SGRPrimary());
    dispatch_async(dispatch_get_main_queue(), ^{ updateRemote(); });
    if (!clear || !CGSizeEqualToSize(clear.size, image.size) || clear.scale != image.scale) {
        UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
        format.scale = image.scale;
        clear = [[[UIGraphicsImageRenderer alloc] initWithSize:image.size format:format] imageWithActions:^(UIGraphicsImageRendererContext *context) {}];
        objc_setAssociatedObject(drawn, &kClearKey, clear, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    drawn.image = clear;
}

// Spotify draws a new glyph when the device changes, with no layout pass of the footer to tell it, so its setImage:
// tells the stand-in; the clear image set back in reports too, and stops there. Each pass looks too, at the cost of a
// compare, for a view the image cannot be watched on.
// Off, an image Spotify sets reaches takeConnectImage with no stand-in shown and stays.
@interface SGRConnectTintObserver : UIView
@end
@implementation SGRConnectTintObserver
- (void)tintColorDidChange {
    [super tintColorDidChange];
    UIImageView *drawn = (UIImageView *)self.superview;
    UIImage *source = objc_getAssociatedObject(drawn, &kSpotifyImageKey);
    if (source && connectUsesTint(source) && shownStandIn(drawn) && objc_getAssociatedObject(drawn, &kConnectLitKey))
        setConnectInk(drawn, drawn.tintColor);
}
@end

static void standInForConnect(UIImageView *drawn) {
    if (!SGEnabled(SGRKeyPlayerMusicIcons)) {
        SGRGlyphView *glyph = shownStandIn(drawn);
        if (!glyph) return;
        [glyph removeFromSuperview];
        objc_setAssociatedObject(drawn, &kConnectImageDeferredKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        // Recorded on every image Spotify set since the stand-in went in, the first included (takeConnectImage below).
        UIImage *spotify = objc_getAssociatedObject(drawn, &kSpotifyImageKey);
        // The stored image was outside the view tree during any intervening accent changes.
        if (drawn.image != spotify) drawn.image = SGRAccentTintedImage(spotify, nil);
        return;
    }
    BOOL made = objc_getAssociatedObject(drawn, &kStandInKey) != nil;
    if (!standIn(drawn, kConnectSymbol)) return;
    takeConnectImage(drawn);
    if (!made) {
        if (!sg_connectViews) sg_connectViews = NSHashTable.weakObjectsHashTable;
        [sg_connectViews addObject:drawn];
        SGRConnectTintObserver *watch = [SGRConnectTintObserver new];
        watch.userInteractionEnabled = NO;
        watch.accessibilityElementsHidden = YES;
        [drawn addSubview:watch];
        SGRObserveImage(drawn, ^(UIImageView *view) { takeConnectImage(view); });
    }
}
