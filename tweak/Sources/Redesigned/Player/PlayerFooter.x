// Player redesign: the footer as the Music app's row of three glyphs, lyrics, devices and queue, spread
// evenly across the player, and no share button.
//
// Spotify's footer is Connect with the device's name at the leading edge, share, and the queue at the
// trailing edge. Connect and the queue stay Spotify's controls (the device sheet, the remote device
// tint, the Jam avatars) and are only moved, by a translation of the arranged view that holds each: a
// transform survives the stack view laying them out again, and moving the holder keeps its touches
// inside its own bounds. The device name goes transparent, since the glyph alone sits in the middle, and
// Connect's holder takes touches only in a square over the glyph (SGRPlayerCoverConnect).
// Both draw the Music app's glyphs, AirPlay audio and a bulleted list (issue #109): a stand-in inside each of
// Spotify's glyph views, so it is hidden, faded and pulsed with Spotify's own, while Spotify's drawing goes
// clear at its source. Connect's glyph is an image Spotify draws the color into: each new one is read once for
// that color, so a device in use still lights it in the accent (or the cover's, PlayerCoverAccent.x), and is
// swapped for a clear image of its size. The queue's is an SPTEncoreIconView: its foreground colors are kept
// for the stand-in and Spotify's drawn clear. Music app icons on the Player page (SGRKeyPlayerMusicIcons) switches the
// stand-ins off and on while the player is open; the row's places, the hidden device name and the touch square stay.
// Spotify has no lyrics control down here, so that one is the Kit's glyph button, and it turns the
// lyrics in the player on and off (PlayerLyrics.x): on its disc while they are up, dimmed and dead for a
// song that has none. For an episode it opens the transcript. With Music app icons off it draws Spotify's Encore quote pair instead
// (SGRPlayerFooterGlyph), lit and dimmed the same way. In the iPad two column player (PlayerLyrics.x) Lyrics picks the
// side column's lines and a queue glyph of the Kit's, where the row puts Spotify's queue button, picks its queue; each
// is on while its side shows. The same glyph stands in a row Spotify builds without a queue button (a Free account's)
// and opens Playing Next (PlayerQueue.m), as the Music app's row always has its queue, and in place of Spotify's with the
// Music app's queue style (SGRKeyPlayerQueueStyle), where it opens the queue page in the player and is on while it shows.
//
// The bottom stack keeps the Music app's rhythm (keepRhythm): its gaps from the title row down to the footer row are
// Apple's, set as the stack's own spacing, which raises the title row into the cover's band.
//
// The row sits lower than Spotify puts it, just over the home indicator the way the Music app's does
// (issue #54): the footer unit's view is translated down, the controls follow it part of the way, and a
// band of the redesign's hands the touches below the bottom stack's bounds back to the row.
//
// Tree (trees/clean/player/01.txt:295-320): FooterElementsUnit's view 402x44 > UIStackView 382x44 >
// ElementView > ConnectButtonOutputSwitcherViewHolder id=Components.ConnectButtonOutputSwitcher 153x36
// (a 19x19 UIImageView glyph and a MarqueeLabel with the device name), a spacer, a hidden media trimmer,
// ElementView > EncoreButton id=ShareButtonNowPlayingView 44x44, ElementView > Queue control
// id=QueueButtonNowPlaying 47x32 (an 18x18 SPTEncoreIconView id=Encore.IconView glyph, out/rep/ptree.txt:1228-1279).
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Redesigned/Kit/SGRPress.h"
#import "Headers/SPTEncoreIconView.h"
#import "Player.h"
#import "PlayerQueue.h"
#import "PlayerConnectVolume.h"
#import "PlayerRouteModel.h"
#import "Shared/Navigation/TabIcons.h"
#import "Shared/Navigation/Links.h"
#import "Shared/Player/PlayerState.h"
#import <AVFoundation/AVFoundation.h>
#import <stdatomic.h>
#import <objc/message.h>

static const CGFloat kLyricsGlyphSize = 20;
// The weight of the row's glyphs. Measured against the Music app's footer at 3x (its lyrics, AirPlay and queue glyphs),
// its strokes stand 2.25 pt thick where regular's stood 1.74 pt, with the glyphs a pixel larger each way: semibold's.
static const UIImageSymbolWeight kFooterGlyphWeight = UIImageSymbolWeightSemibold;
// The platter a pressed glyph of the row sinks into (SGRPress.h), the row's touch square.
static const CGFloat kFooterPlatter = 44;
// Filled while the lyrics are up, and cut out of the disc the Music app marks the control that is on with (markActive).
static NSString *const kLyricsSymbol = @"quote.bubble", *const kLyricsSymbolOpen = @"quote.bubble.fill";
static NSString *lyricsEncore(BOOL open) { return open ? @"quoteActive" : @"quote"; }
static const CGFloat kQuoteScale = 0.875;
// Spotify's glyphs in the footer are drawn this size: the queue's SPTEncoreIconView is 18x18 (out/rep/ptree.txt:1228-1279).
static const CGFloat kEncoreGlyphSide = 18;
// Where the three glyphs sit, as parts of the footer's width.
// (The Music app's lyrics and queue glyphs stand 114 pt either side of the middle on a 402 pt screen.)
static const CGFloat kLeading = 0.216, kMiddle = 0.5, kTrailing = 0.784;
static const CGFloat kGlyphMaxWidth = 30;

// Issue #54: Spotify ends its bottom stack 61pt above the screen's bottom (01.txt:127, 576.67 + 236 of
// 874), so the row's middle sat 83pt up, well clear of the home indicator, and the controls crowded it.
// The Music app keeps that row just over the home indicator: its middle this far above the safe area's
// bottom, and never less than kRowMinBottom above the screen's on a phone without a home indicator.
// (32: measured on the Music app's player at 3x, the glyphs' middle 66 pt over the screen's bottom with a 34 pt
// home indicator, where Spotify's 20 stood 12 pt lower.)
static const CGFloat kRowAboveSafeArea = 32, kRowMinBottom = 34;
// The controls follow a share of the row's move when nothing stands between them, so the gaps above
// and below them even out instead of all the room opening under them. Not while the rhythm below holds them.
static const CGFloat kControlsShare = 0.3;
// The Music app's gaps down its player (iOS 26, design/applemusic-gap item 4), each from the middle of what is above
// unless named: from the artist's last line to the progress bar, from the bar to the play button, and from the play
// button to the volume row (SGRPlayerVolumeToRow goes on to the footer row). Spotify's own were 27, 71 and 55.
// Re-measured against the Music app's player at 3x: 35, 90 and 92 (with SGRPlayerVolumeToRow 50 on to the footer row).
// Against the Music app's player over two animated covers (402 by 874 pt, both titles and artists the same text), the
// artist's line ended 2 pt lower over the bar than its own, with the bar, the controls and the rows below in place: 37.
static const CGFloat kArtistToBar = 37, kBarToPlay = 90, kPlayToVolume = 92;

// "airplayaudio" is the name iOS 16 knows; iOS 18 calls it airplay.audio and keeps this one as its alias.
static NSString *const kConnectSymbol = @"airplayaudio", *const kQueueSymbol = @"list.bullet";

static char kConnectKey, kShareKey, kTrimmerKey, kSharedByKey, kQueueKey, kQueueIconKey, kLyricsGlyphKey, kReachKey, kRowKey;
static char kQueueGlyphKey, kModelMenuKey;
static __weak SGRGlyphButton *sg_queueGlyph;
static NSHashTable<SGRGlyphButton *> *sg_routeButtons;
// The glyphs at rest are white ADDED to the backdrop in the Music app's footer (measured 0.46 over a dark blue, a dark
// pink and a white cover: 115 to 122 of 255 above it, saturating at white over a light one). Under Increase Contrast
// they are drawn plain, at least the secondary color, rising over a lighter backdrop to what SGRInkPlainAlpha works
// out. Taken again at each new reading of the backdrop (refreshFooterInk).
static const CGFloat kFooterInkAdd = 0.46;
static NSHashTable<SGRGlyphView *> *sg_standIns;

// Drawn plain at the alpha that lands where the Music app's 0.46 added would (SGRInkFor: plusL does not reach the
// backdrop in Spotify's player), in the backdrop's hue (SGRInkPlainColor): over Coldplay's blue sky the Music app's
// glyphs stood +117/+123/+123 above it, sky blue, where plain white stood gray. White of the secondary color's alpha
// under Increase Contrast.
static UIColor *footerRest(UIView *view) {
    CGFloat floorAlpha = SGRIncreaseContrast() ? CGColorGetAlpha(SGRSecondary().CGColor) : kFooterInkAdd;
    return SGRInkPlainColor(view, floorAlpha, kFooterInkAdd);
}

// The row's own glyph buttons in the row's weight (the Kit's are regular).
static void footerWeight(SGRGlyphButton *button) {
    button.glyph.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithPointSize:kLyricsGlyphSize
                                                                                                weight:kFooterGlyphWeight];
    [button.glyph sizeToFit];
    button.largeContentImage = button.glyph.image;
    [button invalidateIntrinsicContentSize];
    [button setNeedsLayout];
}
// Spotify's queue button, taken off the row while the two columns' queue glyph (placeQueueGlyph) stands in its place.
static NSHashTable<UIView *> *sg_queueStoodIn;

// The view the footer's stack view arranges around `view`.
static UIView *arrangedAround(UIView *view, UIView *host) {
    for (UIView *v = view; v && v != host; v = v.superview) {
        if ([v.superview isKindOfClass:UIStackView.class]) return v;
    }
    return nil;
}

// Where `point` of `view` is in the host with the arranged view's own transform left out.
static CGFloat untransformedX(UIView *arranged, UIView *view, CGPoint point, UIView *host) {
    CGPoint local = [view convertPoint:point toView:arranged];
    CGPoint inRow = CGPointMake(arranged.center.x + local.x - CGRectGetMidX(arranged.bounds), arranged.center.y);
    return [arranged.superview convertPoint:inRow toView:host].x;
}

static CGFloat moveTo(UIView *arranged, UIView *view, CGPoint point, UIView *host, CGFloat x) {
    if (!arranged) return -1;
    CGFloat from = untransformedX(arranged, view, point, host);
    CGAffineTransform transform = CGAffineTransformMakeTranslation(round(x - from), 0);
    if (!CGAffineTransformEqualToTransform(arranged.transform, transform)) arranged.transform = transform;
    return from;
}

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

static void markQueueGlyph(BOOL animated);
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

#pragma mark - the disc of the control that is on

// The Music app marks the footer control that is on (its lyrics, its queue) with a disc behind the glyph and the glyph
// cut out of it, so the backdrop shows through the glyph's shape (a white disc behind the label with the label taken
// out of it; under Increase Contrast a white disc with the label in black). Here the disc is a white view masked by a
// picture of the button's glyph at its place and size, so the hole has the glyph's very shape, and the glyph itself is
// drawn clear over it, leaving the hole to show whatever is behind the button. Under Increase Contrast nothing is cut:
// the mask is the whole round and the glyph itself turns black on the disc. The disc's white lands where the Music
// app's does: measured on its player 115 of 255 over the backdrop, the footer's rest ink (kFooterInkAdd), and 38 pt
// across (its footer frame). It comes and goes with a fade, as the Music app animates it on the value.
// (Cutting it live instead, the glyph's layer drawn with the destOut filter in a button whose private allowsGroupBlending
// was off, took the backdrop out with it: the hole stood black over gray and blue backdrops on an iPhone 17 on iOS 27.2.1
// and in the iOS 26.5 Simulator, issue #83.)
static const CGFloat kActiveDisc = 38;
// The Music app's press on its footer's lyrics and queue buttons, as its player shows it: the label alone goes to 0.6
// while a finger is on it, at once, with no platter and no sink. The label is what is taken out of the disc, so with the
// disc up the hole fills back to 0.4 of it: the disc's pressed mask cuts the glyph at this alpha (footerPress).
static const CGFloat kFooterPressedAlpha = 0.6;
static char kDiscKey, kDiscDrawnKey, kDiscMasksKey, kDiscDrawnViewKey;

// `drawn`'s shape in opaque black and where it lies in `drawn`'s bounds, as it is drawn now.
static UIImage *glyphShape(UIView *drawn, CGRect *rect) {
    *rect = drawn.bounds;
    if ([drawn isKindOfClass:SGRGlyphView.class]) {
        // The symbol it shows, in its configuration: setSymbol:animated: hands the image over through the symbol
        // transition (iOS 17), so the image view's own may still be the last one. Laid out as the image view lays it out
        // (filled to its bounds, or at its size in the middle), in opaque black: the view's own drawing follows its tint,
        // which is clear while the disc shows.
        SGRGlyphView *view = (SGRGlyphView *)drawn;
        // In the view's traits too (Bold Text), as the image view resolves its own.
        UIImageSymbolConfiguration *configuration = [view.preferredSymbolConfiguration ?: UIImageSymbolConfiguration.unspecifiedConfiguration
                                                     configurationWithTraitCollection:view.traitCollection];
        UIImage *symbol = view.symbol ? [UIImage systemImageNamed:view.symbol withConfiguration:configuration] : nil;
        UIImage *image = [symbol ?: view.image imageWithTintColor:UIColor.blackColor renderingMode:UIImageRenderingModeAlwaysOriginal];
        if (!image) return nil;
        if (view.contentMode != UIViewContentModeScaleToFill) {
            CGRect bounds = view.bounds;
            CGSize size = image.size;
            *rect = CGRectMake(CGRectGetMidX(bounds) - size.width / 2, CGRectGetMidY(bounds) - size.height / 2, size.width, size.height);
        }
        return image;
    }
    if (![drawn isKindOfClass:%c(SPTEncoreIconView)] || drawn.bounds.size.width < 1 || drawn.bounds.size.height < 1) return nil;
    // Spotify's glyph draws its color in: drawn in black into a picture of its own, opaque (a press holds it at
    // kFooterPressedAlpha, and the layer's opacity goes into the picture), its color and alpha put back after, with no
    // animation of either.
    SPTEncoreIconView *encore = (SPTEncoreIconView *)drawn;
    UIColor *color = encore.foregroundColor;
    CGFloat alpha = encore.alpha;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat formatForTraitCollection:encore.traitCollection];
    format.opaque = NO;
    format.preferredRange = UIGraphicsImageRendererFormatRangeStandard;
    __block UIImage *shape;
    [UIView performWithoutAnimation:^{
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        encore.foregroundColor = UIColor.blackColor;
        encore.alpha = 1;
        [encore layoutIfNeeded];
        shape = [[[UIGraphicsImageRenderer alloc] initWithSize:encore.bounds.size format:format]
                 imageWithActions:^(UIGraphicsImageRendererContext *inner) { [encore.layer renderInContext:inner.CGContext]; }];
        encore.foregroundColor = color;
        encore.alpha = alpha;
        [CATransaction commit];
    }];
    return shape;
}

// What the shape is, for telling a new glyph from the one drawn: the symbol's name, or for Spotify's glyph its pixels,
// so a new icon in the same view is never cut with the last one's mask.
static id shapeIdentity(UIView *drawn, UIImage *shape) {
    if ([drawn isKindOfClass:SGRGlyphView.class]) return ((SGRGlyphView *)drawn).symbol ?: @"";
    CGDataProviderRef provider = shape.CGImage ? CGImageGetDataProvider(shape.CGImage) : NULL;
    CFDataRef pixels = provider ? CGDataProviderCopyData(provider) : NULL;
    return pixels ? (__bridge_transfer NSData *)pixels : @"";
}

// The disc's mask: opaque round, the glyph's shape taken out at `punch` (1 at rest; pressed, kFooterPressedAlpha, which
// leaves 1 - punch of the disc in the hole).
static UIImage *discMask(UIView *drawn, UIView *disc, UIImage *shape, CGRect rect, CGFloat punch) {
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat formatForTraitCollection:drawn.traitCollection];
    format.opaque = NO;
    format.preferredRange = UIGraphicsImageRendererFormatRangeStandard;
    CGRect round = disc.bounds;
    CGRect cut = [disc convertRect:rect fromView:drawn];
    __block UIImage *mask;
    [drawn.traitCollection performAsCurrentTraitCollection:^{
        mask = [[[UIGraphicsImageRenderer alloc] initWithSize:round.size format:format] imageWithActions:^(UIGraphicsImageRendererContext *context) {
            [UIColor.blackColor setFill];
            [[UIBezierPath bezierPathWithOvalInRect:round] fill];
            // drawInRect: alone draws in the normal blend mode, whatever the context was set to, which filled the hole
            // back in: the glyph is taken out of the disc with the blend given here.
            [shape drawInRect:cut blendMode:kCGBlendModeDestinationOut alpha:punch];
        }];
    }];
    return mask;
}

// The disc's mask at rest or pressed; under Increase Contrast there is no hole to fill back in.
static void pressDisc(SGRGlyphButton *button, BOOL pressed) {
    UIView *disc = objc_getAssociatedObject(button, &kDiscKey);
    NSArray<UIImage *> *masks = objc_getAssociatedObject(disc, &kDiscMasksKey);
    CALayer *mask = disc.layer.mask;
    if (!mask || masks.count != 2 || SGRIncreaseContrast()) return;
    id contents = (id)masks[pressed ? 1 : 0].CGImage;
    if (mask.contents == contents) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [mask removeAnimationForKey:@"contents"];
    mask.contents = contents;
    [CATransaction commit];
}

// The disc behind `button`'s glyph while `on`; gone again while off. Called on every change of the glyph's state and of
// the backdrop's reading; the masks are drawn again only when the glyph, its traits or the contrast changed. `inkOnly`
// for a new reading of the backdrop, which changes only the disc's fill: Spotify's glyph, whose shape is known only by
// drawing it, is not drawn again while the view, its place, its traits and the contrast are those its masks were made
// for (a reading comes several times a second). Everything else that may change the glyph passes NO.
static void markActive(SGRGlyphButton *button, UIView *drawn, BOOL on, BOOL animated, BOOL inkOnly) {
    if (!button || !drawn) return;
    // A button made a moment ago has not laid its glyph out yet (it stands at the button's corner): the disc and its cut
    // are placed by where the glyph is drawn, in the button's middle.
    [button layoutIfNeeded];
    UIView *disc = objc_getAssociatedObject(button, &kDiscKey);
    if (!disc && !on) return;
    if (!disc) {
        disc = [[UIView alloc] initWithFrame:CGRectMake(0, 0, kActiveDisc, kActiveDisc)];
        disc.userInteractionEnabled = NO;
        disc.isAccessibilityElement = NO;
        disc.alpha = 0;
        disc.layer.mask = [CALayer layer];
        objc_setAssociatedObject(button, &kDiscKey, disc, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (disc.superview != button) [button insertSubview:disc atIndex:0];
    else if (button.subviews.firstObject != disc) [button sendSubviewToBack:disc];
    // Placed by the glyph's middle while it stands still (a press sinks the glyph, not the disc).
    if (CGAffineTransformIsIdentity(drawn.transform)) {
        CGPoint middle = [button convertPoint:CGPointMake(CGRectGetMidX(drawn.bounds), CGRectGetMidY(drawn.bounds)) fromView:drawn];
        if (!CGPointEqualToPoint(disc.center, middle)) disc.center = middle;
    }
    if (on) {
        BOOL contrast = SGRIncreaseContrast();
        UIColor *fill = contrast ? UIColor.whiteColor : SGRInkPlainColor(button, kFooterInkAdd, kFooterInkAdd);
        if (![disc.backgroundColor isEqual:fill]) disc.backgroundColor = fill;
        CALayer *mask = disc.layer.mask;
        if (mask && CGAffineTransformIsIdentity(drawn.transform)) {
            NSArray *drawnKey = objc_getAssociatedObject(disc, &kDiscDrawnKey);
            NSArray<UIImage *> *masks = objc_getAssociatedObject(disc, &kDiscMasksKey);
            UIView *(^maskedFor)(void) = objc_getAssociatedObject(disc, &kDiscDrawnViewKey);
            NSArray *(^keyFor)(id) = ^NSArray *(id identity) {
                return @[identity, @(contrast), @(drawn.traitCollection.displayScale), @(drawn.traitCollection.legibilityWeight),
                         NSStringFromCGRect([disc convertRect:drawn.bounds fromView:drawn])];
            };
            CGRect rect = CGRectZero;
            UIImage *shape = nil;
            NSArray *key;
            if (inkOnly && !contrast && [drawn isKindOfClass:%c(SPTEncoreIconView)] && maskedFor && maskedFor() == drawn &&
                drawnKey.count == 5 && masks.count == 2 && [drawnKey isEqual:keyFor(drawnKey.firstObject)]) {
                key = drawnKey;
            } else {
                shape = contrast ? nil : glyphShape(drawn, &rect);
                key = keyFor(contrast || !shape ? @"" : shapeIdentity(drawn, shape));
            }
            BOOL stale = ![drawnKey isEqual:key] || (!contrast && masks.count != 2);
            if (stale) {
                __weak UIView *weakDrawn = drawn;
                objc_setAssociatedObject(disc, &kDiscDrawnViewKey, ^UIView *{ return weakDrawn; }, OBJC_ASSOCIATION_COPY_NONATOMIC);
                masks = shape ? @[discMask(drawn, disc, shape, rect, 1), discMask(drawn, disc, shape, rect, kFooterPressedAlpha)] : nil;
                objc_setAssociatedObject(disc, &kDiscMasksKey, masks, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                objc_setAssociatedObject(disc, &kDiscDrawnKey, key, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            // A press in progress keeps its mask through a new reading of the backdrop.
            BOOL pressed = button.highlighted && button.pressedAlpha > 0;
            id contents = contrast || masks.count != 2 ? nil : (id)masks[pressed ? 1 : 0].CGImage;
            if (stale || mask.contents != contents) {
                // A new symbol on a disc that shows (Lyrics' bubble filling as it opens) crossfades, as the glyph would.
                BOOL newSymbol = drawnKey && ![drawnKey.firstObject isEqual:key.firstObject] && [drawnKey[1] isEqual:key[1]];
                [CATransaction begin];
                [CATransaction setDisableActions:YES];
                mask.frame = disc.bounds;
                mask.contentsScale = drawn.traitCollection.displayScale ?: UIScreen.mainScreen.scale;
                // A crossfade still running from the last change would otherwise end on the picture it started for.
                [mask removeAnimationForKey:@"contents"];
                mask.contents = contents;
                // Under Increase Contrast the disc is whole and the glyph itself is black on it.
                mask.backgroundColor = contrast ? UIColor.blackColor.CGColor : nil;
                mask.cornerRadius = contrast ? kActiveDisc / 2 : 0;
                if (newSymbol && animated && disc.alpha > 0.5 && !SGRReduceMotion()) {
                    CATransition *fade = [CATransition animation];
                    fade.type = kCATransitionFade;
                    fade.duration = SGRCrossfade;
                    [mask addAnimation:fade forKey:@"contents"];
                }
                [CATransaction commit];
            }
        }
    }
    CGFloat alpha = on ? 1 : 0;
    if (disc.alpha == alpha) return;
    if (animated) SGRAnimate(SGRMotionFade, ^{ disc.alpha = alpha; }, nil);
    else disc.alpha = alpha;
}

// The glyph's color while its disc shows: clear, the mask's hole being the glyph; black on the disc under Increase
// Contrast, as the Music app draws it. The rest ink otherwise. Changed with a crossfade when animated, as the disc fades.
static void tintFooterGlyph(SGRGlyphButton *button, BOOL on, BOOL animated) {
    UIColor *tint = on ? (SGRIncreaseContrast() ? UIColor.blackColor : UIColor.clearColor) : footerRest(button);
    if ([button.glyph.tintColor isEqual:tint]) return;
    void (^paint)(void) = ^{
        button.glyph.tintColor = tint;
        paintEncore(button);
    };
    if (animated && !SGRReduceMotion()) {
        [UIView transitionWithView:button duration:SGRCrossfade options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction
                        animations:paint completion:nil];
    } else {
        paint();
    }
}

#pragma mark - the press

// The label goes to kFooterPressedAlpha (SGRGlyphButton's pressedAlpha), Spotify's Encore glyph, drawn instead with Music
// app icons off, with it. While the disc is up the label is clear and the hole is what fills back in: the disc's mask
// is swapped for its pressed one at once and back on release. Under Increase Contrast the black label dims instead.
static void footerPress(SGRGlyphButton *button) {
    button.pressedAlpha = kFooterPressedAlpha;
    __weak SGRGlyphButton *weakButton = button;
    button.onPress = ^(BOOL pressed) {
        SGRGlyphButton *strong = weakButton;
        if (!strong) return;
        pressDisc(strong, pressed);
        SPTEncoreIconView *encore = objc_getAssociatedObject(strong, &kEncoreGlyphKey);
        if (!encore) return;
        [encore.layer removeAnimationForKey:@"opacity"];
        encore.alpha = pressed ? kFooterPressedAlpha : 1;
    };
}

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

#pragma mark - the Music app's glyphs

// Switched off on the Player page (SGRKeyPlayerMusicIcons), the stand-ins come out of Spotify's glyph views and what
// Spotify drew is given back: Connect's last image, the queue's two colors. Each is kept on its view while a stand-in
// covers it. Switched on again, the next pass of the footer puts the stand-ins back over whatever Spotify draws then.
static char kStandInKey, kClearKey, kSpotifyImageKey, kQueueRestColorKey, kQueueActiveColorKey;
static char kConnectLitKey, kConnectInkKey, kConnectNameKey, kConnectImageDeferredKey;
static NSHashTable<UIImageView *> *sg_connectViews;
static __weak UIView *sg_routeOwner;
static NSString *sg_portID;
static NSString *sg_lastBluetoothUID;
static NSUInteger sg_routeGeneration, sg_holdTicket;
static BOOL sg_connectDrawDeferred;
static NSString *sg_portSymbol, *sg_remoteSymbol;
static NSString *sg_portType;
static NSString *portSymbol(NSString *port);
// StoredSource is a product read before or named by the person (SGRAppleKnownProductSymbol): above the name, which a
// renamed accessory's says nothing about, and below every source that identifies the device now.
typedef NS_ENUM(NSUInteger, ProductSource) {
    PortSource, FlagSource, NameSource, StoredSource, SystemRouteSource, AVOutputSource, BLESource, DirectSource, RouteKindSource
};
static ProductSource sg_portSource;
static NSString *sg_sheetSymbol;
static NSUInteger sg_sheetSymbolEpoch;
static _Atomic BOOL sg_backgrounded;
static _Atomic BOOL sg_routeActive;

static BOOL routeActive(void) {
    BOOL active = !atomic_load(&sg_backgrounded) && UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
    atomic_store(&sg_routeActive, active);
    return active;
}

static BOOL routeNotificationActive(void) {
    if (atomic_load(&sg_backgrounded)) return NO;
    return NSThread.isMainThread ? routeActive() : atomic_load(&sg_routeActive);
}
static __weak UIViewController *sg_sheet;
NSNotificationName const SGRLocalProductChanged = @"SGRLocalProductChanged";

// The stand-in over `drawn`, while one is shown there; nil once the Music app's glyphs are switched off.
static SGRGlyphView *shownStandIn(UIView *drawn) {
    SGRGlyphView *glyph = objc_getAssociatedObject(drawn, &kStandInKey);
    return glyph.superview == drawn ? glyph : nil;
}

// The Kit's glyph centered inside `drawn`: it takes `drawn`'s hidden, alpha and animations with it.
static SGRGlyphView *standIn(UIView *drawn, NSString *symbol) {
    if (!drawn) return nil;
    SGRGlyphView *glyph = objc_getAssociatedObject(drawn, &kStandInKey);
    if (!glyph) {
        glyph = [[SGRGlyphView alloc] initWithSymbol:symbol pointSize:kLyricsGlyphSize weight:kFooterGlyphWeight];
        glyph.userInteractionEnabled = NO;
        glyph.isAccessibilityElement = NO;
        glyph.tintColor = footerRest(glyph);   // at rest, as the Lyrics glyph while it is off
        if (!sg_standIns) sg_standIns = [NSHashTable weakObjectsHashTable];
        [sg_standIns addObject:glyph];
        // Kept centered when Spotify resizes the view between the footer's passes (a new Connect image of another size).
        glyph.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin
                               | UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
        objc_setAssociatedObject(drawn, &kStandInKey, glyph, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (glyph.superview != drawn) [drawn addSubview:glyph];
    CGPoint middle = CGPointMake(CGRectGetMidX(drawn.bounds), CGRectGetMidY(drawn.bounds));
    if (!CGPointEqualToPoint(glyph.center, middle)) glyph.center = middle;
    return glyph;
}

static BOOL connectUsesTint(UIImage *image) {
    return image.renderingMode == UIImageRenderingModeAlwaysTemplate ||
           (image.isSymbolImage && image.renderingMode == UIImageRenderingModeAutomatic);
}

// UIKit's complete tint keeps the symbol as the base and records a token if the input owns one.
static void setStandInInk(SGRGlyphView *glyph, UIImage *symbol, UIColor *lit) {
    if (lit) {
        glyph.image = [symbol imageWithTintColor:lit renderingMode:UIImageRenderingModeAlwaysOriginal];
        SGRPlayerPaintCover(glyph);
    } else {
        glyph.tintColor = footerRest(glyph);
        glyph.image = symbol;
    }
}

// What the footer draws before the route is asked: the player opening after a hidden route check (which clears the
// port's symbol) drew the generic speaker for a frame (issue #131). A Bluetooth output draws its stored product, or the
// neutral glyph while it is read for the first time.
static BOOL bluetoothPort(NSString *port);
static NSString *restingSymbol(void) {
    if (!bluetoothPort(sg_portType) || !SGEnabled(SGRKeyPlayerMusicIcons)) return portSymbol(sg_portType);
    if (!routeActive() || (!sg_routeOwner.window && !sg_sheet))
        return (sg_lastBluetoothUID ? SGRAppleKnownProductSymbol(sg_lastBluetoothUID) : nil) ?: kConnectSymbol;
    AVAudioSessionPortDescription *device = AVAudioSession.sharedInstance.currentRoute.outputs.firstObject;
    return (bluetoothPort(device.portType) ? SGRAppleKnownProductSymbol(device.UID) : nil) ?: kConnectSymbol;
}

static void drawConnect(UIImageView *drawn) {
    if (!routeActive()) {
        sg_connectDrawDeferred = YES;
        return;
    }
    sg_connectDrawDeferred = NO;
    SGRGlyphView *glyph = shownStandIn(drawn);
    NSNumber *lit = objc_getAssociatedObject(drawn, &kConnectLitKey);
    if (!glyph || !lit) return;
    NSString *target = (lit.boolValue ? sg_remoteSymbol : nil) ?: sg_portSymbol ?: restingSymbol();
    UIImage *image = SGSymbolImage(target);
    if (!image) {
        target = kConnectSymbol;
        image = [UIImage systemImageNamed:target];
    }
    [glyph setSymbol:target animated:NO];
    image = [image imageByApplyingSymbolConfiguration:glyph.preferredSymbolConfiguration] ?: image;
    image = [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    UIColor *ink = lit.boolValue && SGEnabled(SGRKeyPlayerLitDevice) ? objc_getAssociatedObject(drawn, &kConnectInkKey) : nil;
    setStandInInk(glyph, image, ink);
    if (glyph.image) {
        [glyph sizeToFit];
        glyph.center = CGPointMake(CGRectGetMidX(drawn.bounds), CGRectGetMidY(drawn.bounds));
    }
}

static void takeConnectImage(UIImageView *drawn);

void SGRPlayerRefreshConnect(void) {
    if (!routeActive()) {
        sg_connectDrawDeferred = YES;
        return;
    }
    sg_connectDrawDeferred = NO;
    for (UIImageView *drawn in sg_connectViews.allObjects) {
        if (objc_getAssociatedObject(drawn, &kConnectImageDeferredKey)) takeConnectImage(drawn);
        else drawConnect(drawn);
    }
}

static void setConnectInk(UIImageView *drawn, UIColor *ink) {
    objc_setAssociatedObject(drawn, &kConnectLitKey, @(SGRPlayerAccentLike(ink)), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(drawn, &kConnectInkKey, ink, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    drawConnect(drawn);
}

static NSString *remoteSymbol(id entity) {
    if (![entity respondsToSelector:@selector(deviceType)]) return nil;
    if ([entity respondsToSelector:@selector(isGroup)] && ((BOOL (*)(id, SEL))objc_msgSend)(entity, @selector(isGroup)))
        return @"hifispeaker.2.fill";
    // ConnectAggregatorEntityDeviceType declaration order.
    static NSString *const types[] = {@"hifispeaker.fill", @"laptopcomputer", @"ipad", @"iphone", @"hifispeaker.fill",
        @"tv", @"tv.and.hifispeaker.fill", @"tv.and.mediabox", @"hifispeaker.fill", @"gamecontroller.fill",
        @"tv", @"hifispeaker.fill", @"car.fill", @"applewatch"};
    NSUInteger type = ((NSUInteger (*)(id, SEL))objc_msgSend)(entity, @selector(deviceType));
    return type < sizeof(types) / sizeof(*types) ? types[type] : types[0];
}

static BOOL bluetoothPort(NSString *port) {
    return [port isEqual:AVAudioSessionPortBluetoothA2DP] || [port isEqual:AVAudioSessionPortBluetoothLE] ||
           [port isEqual:AVAudioSessionPortBluetoothHFP];
}

static NSString *drawable(NSArray<NSString *> *names);
static NSString *portSymbol(NSString *port) {
    if (bluetoothPort(port)) return @"hifispeaker.fill";
    if ([port isEqual:AVAudioSessionPortHeadphones]) return @"headphones";
    // CarPlay's own glyph, which the system's route lookup also gives: the quick answer matches it, so a tap shows no car.
    if ([port isEqual:AVAudioSessionPortCarAudio]) return drawable(@[@"carplay", @"car.fill"]) ?: @"car.fill";
    if ([port isEqual:AVAudioSessionPortHDMI] || [port isEqual:AVAudioSessionPortDisplayPort]) return @"tv";
    if ([port isEqual:AVAudioSessionPortUSBAudio] || [port isEqual:AVAudioSessionPortLineOut]) return @"cable.connector";
    return kConnectSymbol;
}

// The output's own glyph, as the Music app's player shows it: AirPods and Beats by their model, a HomePod, a car.
// Which of the system's answers carries the model differs between iOS versions, and the active route often reaches
// this app without it (iOS then names a generic Bluetooth speaker), so every source is asked, each only if this iOS
// has it: the routes, the system's output devices, Apple's Bluetooth product ID, and last the device's name.
static id sendTo(id target, NSString *selector, id argument) {
    SEL sel = NSSelectorFromString(selector);
    if (![target respondsToSelector:sel]) return nil;
    return argument ? ((id (*)(id, SEL, id))objc_msgSend)(target, sel, argument) : ((id (*)(id, SEL))objc_msgSend)(target, sel);
}

static BOOL askFlag(id target, NSString *selector) {
    SEL sel = NSSelectorFromString(selector);
    return [target respondsToSelector:sel] && ((BOOL (*)(id, SEL))objc_msgSend)(target, sel);
}

static NSString *drawable(NSArray<NSString *> *names) {
    for (NSString *name in names) if ([name isKindOfClass:NSString.class] && SGSymbolImage(name)) return name;
    return nil;
}

// A glyph that names the kind of device, not the generic speaker iOS falls back to. Apple's own devices the Music app's
// player draws by their model are here too (EarPods, AirPods as a hearing aid, an iPhone, iPad, Mac or Studio Display
// played to), so the Connect sheet gets them as it gets AirPods.
static BOOL namesDevice(NSString *name) {
    if (![name isKindOfClass:NSString.class]) return NO;
    NSString *lower = name.lowercaseString;
    for (NSString *kind in @[@"airpods", @"beats", @"homepod", @"appletv", @"earbuds", @"car", @"tv", @"vision", @"earpods",
                             @"hearingdevice", @"iphone", @"ipad", @"macbook", @"macmini", @"macstudio", @"macpro", @"imac", @"display"])
        if ([lower containsString:kind]) return YES;
    return NO;
}

// Apple's Bluetooth product ID in "0x2014", "76,8212", "Device1,8212" or "8212".
static NSUInteger appleProduct(id text) {
    if (![text isKindOfClass:NSString.class]) return 0;
    NSString *string = text;
    for (NSString *prefix in @[@"76,", @"Device1,"])
        if ([string hasPrefix:prefix]) { string = [string substringFromIndex:prefix.length]; break; }
    BOOL hex = [string.lowercaseString hasPrefix:@"0x"];
    if (hex) string = [string substringFromIndex:2];
    NSCharacterSet *digits = [NSCharacterSet characterSetWithCharactersInString:hex ? @"0123456789abcdefABCDEF" : @"0123456789"];
    if (!string.length || [string rangeOfCharacterFromSet:digits.invertedSet].location != NSNotFound) return 0;
    unsigned long value = strtoul(string.UTF8String, NULL, hex ? 16 : 10);
    return value >= 0x2000 && value <= 0x20FF ? value : 0;
}

// Only for an iOS whose own table (bluetoothSymbol) lacks a model: newest symbol name first, older names after it for
// the iOS versions that lack it, and only names this iOS draws are used. A new model is one more case: its Bluetooth
// product ID (the log's "Bluetooth LE ... product" line) and its names, listed before iOS ships them if they are known.
static NSArray<NSString *> *productSymbols(NSUInteger product) {
    switch (product) {
        case 0x2002: return @[@"airpods"];
        case 0x200F: return @[@"airpods.gen2", @"airpods"];
        case 0x2013: return @[@"airpods.gen3", @"airpods"];
        case 0x2019: case 0x201B: case 0x201C: return @[@"airpods.gen4", @"airpods.gen3", @"airpods"];
        case 0x200E: case 0x2014: case 0x2024: case 0x2027: return @[@"airpods.pro", @"airpodspro"];
        case 0x200A: case 0x201F: return @[@"airpods.max", @"airpodsmax"];
        case 0x200B: return @[@"beats.powerbeatspro", @"beats.powerbeats", @"beats.earphones"];
        case 0x2003: return @[@"beats.powerbeats3", @"beats.powerbeats", @"beats.earphones"];
        case 0x200D: return @[@"powerbeats", @"beats.headphones"];
        case 0x2011: case 0x2016: return @[@"beats.studiobuds", @"beats.earphones"];
        case 0x2012: return @[@"beats.fitpro", @"beats.earphones"];
        case 0x2005: case 0x2010: return @[@"beats.earphones"];
        case 0x2006: case 0x2009: case 0x2017: return @[@"beats.headphones", @"headphones"];
    }
    return nil;
}

// The device's name, which this app can read when the system keeps the model from it: iOS names AirPods "Kim's
// AirPods Pro", and a name given in Korean says 에어팟. Its generation is the first number after the product's name
// ("AirPods 4th gen", "에어팟 프로 3"), and the glyph that generation's or the newest older one this iOS draws, so a
// future "AirPods 5" draws airpods.gen5 once iOS has it and AirPods 4 until then. A name without one draws plain AirPods.
static NSArray<NSString *> *generations(NSString *format, NSString *rest, NSInteger oldest, NSArray<NSString *> *then) {
    NSScanner *scanner = [NSScanner scannerWithString:rest];
    [scanner scanUpToCharactersFromSet:NSCharacterSet.decimalDigitCharacterSet intoString:nil];
    NSInteger generation = 0;
    [scanner scanInteger:&generation];
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (NSInteger n = MIN(generation, 20); n >= oldest; n--) [names addObject:[NSString stringWithFormat:format, (long)n]];
    [names addObjectsFromArray:then];
    return names;
}

static NSString *nameSymbol(NSString *name) {
    if (![name isKindOfClass:NSString.class]) return nil;
    NSString *lower = name.lowercaseString;
    NSRange product = [lower rangeOfString:@"airpods"];
    if (product.location == NSNotFound) product = [lower rangeOfString:@"에어팟"];
    if (product.location != NSNotFound) {
        NSString *rest = [lower substringFromIndex:NSMaxRange(product)];
        if ([rest containsString:@"max"] || [rest containsString:@"맥스"]) return drawable(productSymbols(0x200A));
        if ([rest containsString:@"pro"] || [rest containsString:@"프로"])
            return drawable(generations(@"airpods.pro.gen%ld", rest, 3, @[@"airpods.pro", @"airpodspro"]));
        return drawable(generations(@"airpods.gen%ld", rest, 2, @[@"airpods"]));
    }
    if ([lower containsString:@"powerbeats"]) return drawable(productSymbols(0x200B));
    if ([lower containsString:@"beats fit pro"]) return drawable(productSymbols(0x2012));
    if ([lower containsString:@"beats"]) return drawable(@[@"beats.headphones", @"headphones"]);
    return nil;
}

static NSString *modelSymbol(Class controller, id product, NSString *byProduct) {
    if (![product isKindOfClass:NSString.class] || ![product length]) return nil;
    NSString *name = sendTo(controller, byProduct, product);
    if ((namesDevice(name) || [name isEqual:@"desktopcomputer"]) && drawable(@[name])) return name;
    return drawable(productSymbols(appleProduct(product)));
}

static NSString *routeSymbol(Class controller, id route) {
    for (NSString *name in @[sendTo(controller, @"_symbolNameForRoutes:", @[route]) ?: @"",
                             sendTo(controller, @"_symbolNameForRoute:", route) ?: @""])
        if (namesDevice(name) && drawable(@[name])) return name;
    return modelSymbol(controller, sendTo(route, @"productIdentifier", nil), @"_symbolNameForProductIdentifier:");
}

// Only the kind of device, not its generation: the last guess before the name.
static NSString *flagSymbol(id route) {
    if (askFlag(route, @"isAirpodsRoute")) return drawable(@[@"airpods"]);
    if (askFlag(route, @"isPowerbeatsRoute")) return drawable(productSymbols(0x200B));
    if (askFlag(route, @"isBeatsXRoute")) return drawable(@[@"beats.earphones"]);
    if (askFlag(route, @"isBeatsRoute") || askFlag(route, @"isBeatsSoloRoute") || askFlag(route, @"isBeatsStudioRoute") ||
        askFlag(route, @"isBeatsStudioProRoute") || askFlag(route, @"isBeatsLegacyRoute"))
        return drawable(@[@"beats.headphones", @"headphones"]);
    return nil;
}

static NSString *outputDevicesSymbol(Class controller) {
    id system = sendTo(NSClassFromString(@"AVOutputContext"), @"sharedSystemAudioContext", nil);
    NSArray *devices = sendTo(system, @"outputDevices", nil);
    for (id device in [devices isKindOfClass:NSArray.class] ? devices : @[]) {
        NSString *name = modelSymbol(controller, sendTo(device, @"modelID", nil), @"_symbolNameForModelID:")
                      ?: modelSymbol(controller, sendTo(device, @"productID", nil), @"_symbolNameForProductIdentifier:");
        if (name) return name;
    }
    return nil;
}

static void addDevices(NSMutableArray *into, id devices) {
    if ([devices isKindOfClass:NSArray.class]) [into addObjectsFromArray:devices];
    else if (devices) [into addObject:devices];
}

// MediaRemote's own records of the devices behind a route, whichever kind of route this iOS hands back: the device
// it is about to play to first, else every device it plays to.
static NSArray *mediaRemoteDevices(id route) {
    NSMutableArray *devices = [NSMutableArray array];
    id endpoint = sendTo(route, @"endpointObject", nil);
    addDevices(devices, sendTo(endpoint, @"predictedOutputDevice", nil));
    if (!devices.count) addDevices(devices, sendTo(endpoint, @"outputDevices", nil));
    if (!devices.count) addDevices(devices, sendTo(sendTo(route, @"predictedOutputDevice", nil), @"outputDevices", nil));
    if (!devices.count) addDevices(devices, sendTo(route, @"outputDevices", nil));
    if (!devices.count) addDevices(devices, sendTo(route, @"outputDevice", nil));
    return devices;
}

// The glyph MediaRemote draws for those devices. It knows each by its model and Bluetooth identity, not by its name,
// so renamed AirPods still draw as their own generation, as they do in the Music app's player. Each device's model
// is asked too, for an iOS whose MediaRemote has no such answer.
static NSString *mediaRemoteSymbol(Class controller, NSArray *devices) {
    if (!devices.count) return nil;
    NSString *name = sendTo(NSClassFromString(@"MRAVOutputDeviceSymbolProvider"), @"symbolNameForOutputDevices:", devices);
    if (namesDevice(name) && drawable(@[name])) return name;
    for (id device in devices) {
        name = sendTo(NSClassFromString(@"MRAVOutputDeviceSymbolProvider"), @"symbolNameForOutputDevice:", device);
        if (namesDevice(name) && drawable(@[name])) return name;
        name = modelSymbol(controller, sendTo(device, @"modelID", nil), @"_symbolNameForModelID:");
        if (name) return name;
    }
    return nil;
}

// The accessory's product as it reports it over Bluetooth LE, looked up in the system's own table of Apple's and
// Beats' products ("76,<product>"), so every model has its glyph, as the Music app's player shows it.
NSString *SGRPlayerBluetoothProductSymbol(NSUInteger product) {
    NSString *name = sendTo(NSClassFromString(@"MPAVRoutingController"), @"_symbolNameForProductIdentifier:",
                            [NSString stringWithFormat:@"76,%lu", (unsigned long)product]);
    if (namesDevice(name) && drawable(@[name])) return name;
    NSString *fallback = drawable(productSymbols(product));
    return [fallback isEqual:@"headphones"] ? nil : fallback;
}

static NSString *directSymbol(Class controller, id route) {
    return mediaRemoteSymbol(controller, mediaRemoteDevices(route)) ?: routeSymbol(controller, route);
}

static NSString *deviceSymbol(id active, AVAudioSessionPortDescription *device, ProductSource *source) {
    Class controller = NSClassFromString(@"MPAVRoutingController");
    NSString *name;
    *source = DirectSource;
    if (active && (name = directSymbol(controller, active))) return name;
    BOOL bluetooth = bluetoothPort(device.portType);
    if (bluetooth && (name = SGRAppleProductSymbolForUID(device.UID))) { *source = BLESource; return name; }
    if ((name = outputDevicesSymbol(controller))) { *source = AVOutputSource; return name; }
    id system = sendTo(controller, @"systemRoute", nil);
    if (bluetooth && askFlag(system, @"isDeviceSpeakerRoute")) system = nil;
    if (system && system != active && (name = directSymbol(controller, system))) { *source = SystemRouteSource; return name; }
    if (bluetooth && (name = SGRAppleKnownProductSymbol(device.UID))) { *source = StoredSource; return name; }
    if ((name = nameSymbol(device.portName))) { *source = NameSource; return name; }
    NSMutableArray *routes = [NSMutableArray array];
    if (active) [routes addObject:active];
    if (system && system != active) [routes addObject:system];
    for (id route in routes) if ((name = flagSymbol(route))) { *source = FlagSource; return name; }
    *source = PortSource;
    for (id route in routes) {
        name = sendTo(controller, @"_symbolNameForRoute:", route);
        if ([name isKindOfClass:NSString.class] && ![name isEqual:kConnectSymbol] && ![name isEqual:@"airplay.audio"] && drawable(@[name])) return name;
    }
    return portSymbol(device.portType);
}

static NSString *quickProduct(AVAudioSessionPortDescription *device, ProductSource *source) {
    NSString *port = device.portType;
    if ([port isEqual:AVAudioSessionPortBuiltInSpeaker] || [port isEqual:AVAudioSessionPortBuiltInReceiver]) return nil;
    NSString *name = bluetoothPort(port) ? SGRAppleProductSymbolForUID(device.UID) : nil;
    if (name) { *source = BLESource; return name; }
    name = bluetoothPort(port) ? SGRAppleKnownProductSymbol(device.UID) : nil;
    if (name) { *source = StoredSource; return name; }
    name = nameSymbol(device.portName);
    if (name) *source = NameSource;
    return name;
}

NSString *SGRPlayerLocalProductSymbol(void) {
    return sg_sheetSymbolEpoch == SGRAppleProductsEpoch() ? sg_sheetSymbol : nil;
}

// CarPlay's glyph goes to the sheet too: Spotify's card draws a car there.
static BOOL carPlayPort(NSString *port) {
    return [port isEqual:AVAudioSessionPortCarAudio];
}

static void publishSymbol(NSString *symbol, NSString *port, NSUInteger epoch) {
    if (epoch != SGRAppleProductsEpoch()) return;
    if (([symbol isEqual:portSymbol(port)] && !carPlayPort(port)) || [symbol isEqual:@"headphones"] || [symbol isEqual:kConnectSymbol] ||
        [symbol isEqual:@"person.2.fill"]) symbol = nil;
    BOOL sameEpoch = sg_sheetSymbolEpoch == epoch;
    sg_sheetSymbolEpoch = epoch;
    if ((!symbol || sameEpoch) && (symbol == sg_sheetSymbol || [symbol isEqual:sg_sheetSymbol])) return;
    sg_sheetSymbol = [symbol copy];
    [NSNotificationCenter.defaultCenter postNotificationName:SGRLocalProductChanged object:nil];
}

static void clearPort(NSUInteger epoch) {
    sg_portID = nil;
    sg_portSymbol = nil;
    sg_portSource = PortSource;
    publishSymbol(nil, nil, epoch);
    SGRPlayerRefreshConnect();
}

static void stopHiddenProducts(NSUInteger epoch) {
    SGRAppleProductsStop();
    if (bluetoothPort(sg_portType)) clearPort(epoch);
}

static NSString *sheetProduct(void) {
    // CarPlay's glyph goes to the sheet too: Spotify's card draws a car there.
    return (sg_portSource != PortSource && sg_portSource != RouteKindSource) || carPlayPort(sg_portType) ? sg_portSymbol : nil;
}

static void requestRoute(BOOL resolveProduct);

// An output read for the first time draws the neutral glyph, not the generic speaker, until the read answers or the hold
// (SGRAppleProductHold) runs out: then the route is asked again and the speaker drawn if nothing named the device.
static BOOL holdFirstSight(AVAudioSessionPortDescription *device) {
    NSTimeInterval hold = bluetoothPort(device.portType) ? SGRAppleProductHold(device.UID) : 0;
    if (hold <= 0) return NO;
    NSUInteger ticket = ++sg_holdTicket;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(hold * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (ticket == sg_holdTicket) requestRoute(YES);
    });
    return YES;
}

static void requestRoute(BOOL resolveProduct) {
    if (!routeActive()) return;
    NSUInteger generation = ++sg_routeGeneration;
    NSUInteger epoch = SGRAppleProductsEpoch();
    id remote;
    BOOL elsewhere = SGRConnectObserve(&remote);
    if (epoch != SGRAppleProductsEpoch() || generation != sg_routeGeneration) return;
    sg_remoteSymbol = remoteSymbol(remote);
    if (!SGEnabled(SGRKeyPlayerMusicIcons)) {
        SGRAppleProductsStop();
        sg_portType = nil;
        sg_lastBluetoothUID = nil;
        clearPort(epoch);
        return;
    }
    AVAudioSessionPortDescription *device = AVAudioSession.sharedInstance.currentRoute.outputs.firstObject;
    NSString *port = device.portType;
    sg_portType = port;
    BOOL bluetooth = bluetoothPort(port);
    sg_lastBluetoothUID = bluetooth ? [device.UID copy] : nil;
    NSString *currentUID = bluetooth ? (device.UID.length ? device.UID : nil) : (device.UID ?: port);
    BOOL visible = sg_routeOwner.window || sg_sheet;
    if (bluetooth && !visible) { stopHiddenProducts(epoch); return; }
    // Bluetooth no longer answers (access denied or off): nothing is read, but the stored product (read before or named
    // by the person) and the name still draw the device.
    BOOL terminal = !elsewhere && resolveProduct && bluetooth && SGRAppleProductsTerminal(epoch);
    if (elsewhere || terminal) resolveProduct = NO;
    if (resolveProduct && bluetooth) SGRAppleProductsSelect(device.portName, device.UID, epoch, visible);
    else SGRAppleProductsStop();
    BOOL local = [port isEqual:AVAudioSessionPortBuiltInSpeaker] || [port isEqual:AVAudioSessionPortBuiltInReceiver];
    ProductSource quickSource = PortSource;
    NSString *specific = resolveProduct || terminal ? quickProduct(device, &quickSource) : nil;
    if (!resolveProduct || epoch != sg_sheetSymbolEpoch || !sg_portSymbol || !currentUID ||
        ![sg_portID isEqual:currentUID] || quickSource > sg_portSource ||
        // A fresh read that names another product than the stored one replaces it (issue #131), and a product forgotten
        // or changed in the model menu goes at once.
        ((sg_portSource == BLESource || sg_portSource == StoredSource) &&
         (quickSource != sg_portSource || ![specific isEqual:sg_portSymbol])) ||
        // The first sight's neutral glyph is never kept: past its hold the port's glyph replaces it.
        [sg_portSymbol isEqual:kConnectSymbol]) {
        sg_portSource = quickSource;
        sg_portSymbol = specific ?: (resolveProduct && holdFirstSight(device) ? kConnectSymbol : portSymbol(port));
    }
    sg_portID = [currentUID copy];
    publishSymbol(elsewhere ? nil : sheetProduct(), port, epoch);
    SGRPlayerRefreshConnect();
    if (!resolveProduct || !visible || local) return;
    Class controller = NSClassFromString(@"MPAVRoutingController");
    SEL get = NSSelectorFromString(@"getActiveRouteWithCompletion:");
    if (![controller respondsToSelector:get]) return;
    void (^reply)(id) = ^(id route) {
        // The completion's own queue: the system's routes and output devices may wait on the media server.
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            // Switched off since it was asked: no device is looked up, its Bluetooth product included.
            if (atomic_load(&sg_backgrounded) || !SGEnabled(SGRKeyPlayerMusicIcons)) return;
            NSString *name;
            ProductSource source = PortSource;
            BOOL split = askFlag(route, @"isSplitRoute");
            if (split || askFlag(route, @"isDeviceSpeakerRoute")) {
                source = RouteKindSource;
                name = split ? @"person.2.fill" : portSymbol(port);
            }
            // CarPlay's glyph is its port's: the route's devices sometimes name a Bluetooth speaker for a moment.
            else if (carPlayPort(port)) name = portSymbol(port);
            else name = deviceSymbol(route, device, &source);
            NSString *line = [NSString stringWithFormat:@"%@ %@ product %@ -> %@ from %lu", NSStringFromClass([route class]),
                              port, sendTo(route, @"productIdentifier", nil), name, (unsigned long)source];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!routeActive() || generation != sg_routeGeneration || SGRConnectIsPlayingRemotely() ||
                    epoch != SGRAppleProductsEpoch() || (!sg_routeOwner.window && !sg_sheet)) return;
                if (sg_portSource == RouteKindSource ? !route : (currentUID && source < sg_portSource)) return;
                // AirPods coming back from their case: the session already plays to Bluetooth while the system still
                // hands back the iPhone's speaker route, which drew it over the AirPods for 3.5 s on an iPhone 17
                // until the next route notice (issue #131). The next notice asks again.
                if (source == RouteKindSource && !split && bluetoothPort(port)) return;
                if (source == PortSource && holdFirstSight(device)) return;
                static NSString *logged;
                if (![logged isEqual:line]) SGLog(@"redesign player: route %@", logged = line);
                sg_portSymbol = [name copy];
                sg_portSource = source;
                publishSymbol(sheetProduct(), port, epoch);
                SGRPlayerRefreshConnect();
            });
        });
    };
    ((void (*)(id, SEL, id))objc_msgSend)(controller, get, reply);
}

void SGRPlayerWatchProduct(UIViewController *sheet, BOOL visible) {
    if (visible) { sg_sheet = sheet; requestRoute(YES); }
    else if (sg_sheet == sheet) {
        sg_sheet = nil;
        if (!sg_routeOwner.window) stopHiddenProducts(SGRAppleProductsEpoch());
    }
}

static void updateRemote(void) {
    if (!routeActive()) return;
    NSString *remote = remoteSymbol(SGRRemoteConnectEntity());
    if (remote != sg_remoteSymbol && ![remote isEqual:sg_remoteSymbol]) requestRoute(YES);
}

void SGRPlayerMusicIconsChanged(void) {
    if (!SGRedesignedUI()) return;
    SGRAppleProductsInvalidate();
    requestRoute(YES);
}

static void routeWindowChanged(SGRGlyphButton *button) {
    if (button.window) {
        if (!sg_routeButtons) sg_routeButtons = NSHashTable.weakObjectsHashTable;
        [sg_routeButtons addObject:button];
        sg_routeOwner = button;
    } else {
        [sg_routeButtons removeObject:button];
        if (button != sg_routeOwner) return;
        sg_routeOwner = sg_routeButtons.anyObject;
    }
    NSUInteger generation = ++sg_routeGeneration;
    if (!sg_routeOwner.window && !sg_sheet) stopHiddenProducts(SGRAppleProductsEpoch());
    else dispatch_async(dispatch_get_main_queue(), ^{
        if (generation == sg_routeGeneration) requestRoute(YES);
    });
}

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

// The queue's state as Spotify sets it, for the stand-in; Spotify's own glyph is drawn in clear.
static void tintQueueStandIn(SPTEncoreIconView *icon) {
    SGRGlyphView *glyph = shownStandIn(icon);
    if (!glyph) return;
    UIColor *active = objc_getAssociatedObject(icon, &kQueueActiveColorKey);
    setStandInInk(glyph, [UIImage systemImageNamed:glyph.symbol withConfiguration:glyph.preferredSymbolConfiguration], icon.isActive ? active : nil);
}

static void standInForQueue(SPTEncoreIconView *icon) {
    if (![icon isKindOfClass:%c(SPTEncoreIconView)]) return;
    BOOL on = SGEnabled(SGRKeyPlayerMusicIcons);
    SGRGlyphView *shown = shownStandIn(icon);
    if (on == (shown != nil)) return;
    // Spotify's colors: read while Spotify's drawing is its own, before the stand-in goes in; kept from then on by the
    // setters below, and handed back through them once it is out again.
    UIColor *color, *active;
    if (on) {
        color = icon.foregroundColor;
        active = icon.activeForegroundColor;
        standIn(icon, kQueueSymbol);
    } else {
        color = objc_getAssociatedObject(icon, &kQueueRestColorKey);
        active = objc_getAssociatedObject(icon, &kQueueActiveColorKey);
        [shown removeFromSuperview];
    }
    // Both always, nil included: going in, so each is recorded afresh (a record from an earlier time on would otherwise
    // come back); going out, so a color Spotify reset to nil meanwhile is nil again, not the clear put in its place.
    icon.foregroundColor = color;
    icon.activeForegroundColor = active;
    tintQueueStandIn(icon);
}

%hook SPTEncoreIconView
// The stand-in does not take the color at rest, only the active one; both are kept to give back.
- (void)setForegroundColor:(UIColor *)color {
    BOOL ours = shownStandIn(self) != nil;
    if (ours) objc_setAssociatedObject(self, &kQueueRestColorKey, color, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    %orig(ours ? UIColor.clearColor : color);
}
- (void)setActiveForegroundColor:(UIColor *)color {
    BOOL ours = shownStandIn(self) != nil;
    if (ours) objc_setAssociatedObject(self, &kQueueActiveColorKey, color, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    %orig(ours ? UIColor.clearColor : color);
    if (ours) tintQueueStandIn(self);
}
- (void)setIsActive:(BOOL)active {
    %orig;
    tintQueueStandIn(self);
}
%end

#pragma mark - the row

static UIView *connectGlyphIn(UIView *holder) {
    __block UIView *glyph = nil;
    SGForEachView(holder, ^(UIView *view) {
        if (!glyph && [view isKindOfClass:UIImageView.class] && ![view isKindOfClass:SGRGlyphView.class]
            && view.bounds.size.width > 0 && view.bounds.size.width <= kGlyphMaxWidth) glyph = view;
    });
    return glyph;
}

// Connect is Spotify's control as wide as the device's name, with the glyph near its leading edge. With the
// name hidden and the glyph in the middle, its touches would reach far past the glyph, over the queue, and
// hardly before it. So the row's view that holds it takes touches only in a square over the glyph, the size
// of the row's other two; Spotify's own views inside still handle them. The square is kept on that view, and
// its class answers from it, as it does for every other view of the class.
static char kConnectHitKey;
static NSMutableDictionary<NSString *, NSValue *> *sg_origPointInside;   // class name -> original IMP

static BOOL connectPointInside(UIView *self, SEL _cmd, CGPoint point, UIEvent *event) {
    NSValue *square = objc_getAssociatedObject(self, &kConnectHitKey);
    if (square) return CGRectContainsPoint(square.CGRectValue, point);
    // The nearest hooked class up the chain holds the original this view would have run.
    for (Class cls = self.class; cls; cls = class_getSuperclass(cls)) {
        NSValue *orig = sg_origPointInside[NSStringFromClass(cls)];
        // A subclass hooked after its parent got the parent's hook as its original; that one is skipped.
        if (orig && orig.pointerValue != (void *)connectPointInside)
            return ((BOOL (*)(UIView *, SEL, CGPoint, UIEvent *))orig.pointerValue)(self, _cmd, point, event);
    }
    return NO;
}

void SGRPlayerCoverConnect(UIView *arranged, UIView *glyph) {
    if (!arranged || !glyph) return;
    // The ordinary footer and the DJ's can hand over views of different classes; each class is hooked once.
    if (!sg_origPointInside) sg_origPointInside = [NSMutableDictionary new];
    NSString *name = NSStringFromClass(arranged.class);
    if (!sg_origPointInside[name]) {
        IMP orig = NULL;
        _logos_register_hook(arranged.class, @selector(pointInside:withEvent:), (IMP)connectPointInside, &orig);
        sg_origPointInside[name] = [NSValue valueWithPointer:(void *)orig];
    }
    CGRect drawn = [glyph convertRect:glyph.bounds toView:arranged];
    CGRect square = CGRectMake(CGRectGetMidX(drawn) - 22, CGRectGetMidY(drawn) - 22, 44, 44);
    objc_setAssociatedObject(arranged, &kConnectHitKey, [NSValue valueWithCGRect:square], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// Connect's glyph, ready to be moved: Connect laid out first, since the glyph is unsized until it is (the first time the
// player opens), and its device name hidden. The name is a MarqueeLabel on the phone's speaker and a plain Encore label
// on AirPods; Connect holds nothing else that draws text. With no glyph yet the caller leaves Connect where Spotify put
// it, and `host` looks again on the next turn of the run loop.
// Bluetooth headphones iOS does not identify to apps: AirPods 2 and older answer no Bluetooth LE read, and a renamed
// pair's name says nothing either (no other source names the model to a third-party app on iOS 27.2.1, checked on
// device). Held, the output button lists the models; the one the person picks is kept by the output's UID like a read
// one. The list shows only when no source found the device: a fresh read, the system's route, the name or the route's
// kind flags each draw their own glyph and are never second-guessed. Its glyph is then the port's, or a stored product
// (one named before, so it can be changed).
// Product names, the same in every language: not SGL strings.
static const struct { NSUInteger product; const char *name; } kModelChoices[] = {
    {0x2002, "AirPods"}, {0x200F, "AirPods 2"}, {0x2013, "AirPods 3"}, {0x2019, "AirPods 4"},
    {0x200E, "AirPods Pro"}, {0x2014, "AirPods Pro 2"}, {0x2027, "AirPods Pro 3"}, {0x200A, "AirPods Max"},
    {0x200B, "Powerbeats Pro"}, {0x2012, "Beats Fit Pro"}, {0x2011, "Beats Studio Buds"},
};

static AVAudioSessionPortDescription *eligibleModelOutput(void) {
    if (!routeActive() || !SGEnabled(SGRKeyPlayerMusicIcons) || SGRConnectIsPlayingRemotely()) return nil;
    AVAudioSessionPortDescription *device = AVAudioSession.sharedInstance.currentRoute.outputs.firstObject;
    NSString *uid = device.UID;
    if (!bluetoothPort(device.portType) || !uid.length || SGRAppleProductSymbolForUID(uid) || ![sg_portID isEqual:uid] ||
        (sg_portSource != PortSource && sg_portSource != StoredSource)) return nil;
    return device;
}

static void chooseModel(NSString *uid, NSNumber *product) {
    NSUInteger epoch = SGRAppleProductsEpoch();
    if ([eligibleModelOutput().UID isEqual:uid]) SGRAppleProductChooseForEpoch(uid, product, epoch);
}

static UIMenu *modelMenu(void) {
    AVAudioSessionPortDescription *device = eligibleModelOutput();
    if (!device) return nil;
    NSString *uid = [device.UID copy];
    NSNumber *chosen = SGRAppleKnownProduct(uid);
    NSUInteger selected = chosen.unsignedIntegerValue;
    if (selected == 0x201B || selected == 0x201C) selected = 0x2019;
    NSMutableArray<UIMenuElement *> *items = [NSMutableArray array];
    for (size_t i = 0; i < sizeof kModelChoices / sizeof *kModelChoices; i++) {
        NSUInteger product = kModelChoices[i].product;
        NSString *symbol = SGRPlayerBluetoothProductSymbol(product);
        if (!symbol) continue;
        UIAction *action = [UIAction actionWithTitle:@(kModelChoices[i].name) image:SGSymbolImage(symbol) identifier:nil
                                             handler:^(__kindof UIAction *a) {
            chooseModel(uid, @(product));
        }];
        if (selected == product) action.state = UIMenuElementStateOn;
        [items addObject:action];
    }
    if (chosen) {
        UIAction *forget = [UIAction actionWithTitle:SGL(@"settings.player.model.forget", @"Don't Specify")
                                               image:SGSymbolImage(@"arrow.uturn.backward") identifier:nil
                                             handler:^(__kindof UIAction *a) {
            chooseModel(uid, nil);
        }];
        [items addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[forget]]];
    }
    NSString *title = [NSString stringWithFormat:SGL(@"settings.player.model.title", @"Model of %@"), device.portName ?: @""];
    return [UIMenu menuWithTitle:title children:items];
}

@interface SGRModelMenu : NSObject <UIContextMenuInteractionDelegate>
@end

@implementation SGRModelMenu
- (UIContextMenuConfiguration *)contextMenuInteraction:(UIContextMenuInteraction *)interaction
                         configurationForMenuAtLocation:(CGPoint)location {
    UIMenu *menu = modelMenu();
    if (!menu) return nil;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil
        actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) { return menu; }];
}
@end

static void attachModelMenu(UIView *connect) {
    if (!connect || objc_getAssociatedObject(connect, &kModelMenuKey)) return;
    SGRModelMenu *menu = [SGRModelMenu new];
    // The interaction holds its delegate weakly.
    objc_setAssociatedObject(connect, &kModelMenuKey, menu, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [connect addInteraction:[[UIContextMenuInteraction alloc] initWithDelegate:menu]];
}

UIView *SGRPlayerConnectGlyphIn(UIView *host, UIView *connect) {
    attachModelMenu(connect);
    [connect layoutIfNeeded];
    UIView *glyph = connectGlyphIn(connect);
    static NSUInteger lookedAgain;   // a Connect with no glyph at all is left alone after this many
    if (glyph) lookedAgain = 0;
    if (connect && !glyph && routeActive() && lookedAgain++ < 20) {
        __weak UIView *weakHost = host;
        dispatch_async(dispatch_get_main_queue(), ^{ if (routeActive()) [weakHost setNeedsLayout]; });
    }
    SGForEachView(connect, ^(UIView *view) {
        if ([view isKindOfClass:UILabel.class] || [NSStringFromClass(view.class) containsString:@"MarqueeLabel"]) {
            if ([view respondsToSelector:@selector(text)]) {
                NSString *text = ((UILabel *)view).text, *last = objc_getAssociatedObject(view, &kConnectNameKey);
                if (text != last && ![text isEqual:last]) {
                    objc_setAssociatedObject(view, &kConnectNameKey, text, OBJC_ASSOCIATION_COPY_NONATOMIC);
                    dispatch_async(dispatch_get_main_queue(), ^{ updateRemote(); });
                }
            }
            SGRVanish(view);
        }
    });
    if (glyph) standInForConnect((UIImageView *)glyph);
    return glyph;
}

#pragma mark - lower down

// Moved down, the row is drawn partly below the bottom stack it is arranged in, and UIKit does not look
// into a view for a touch outside its bounds. This band over the part that hangs out hands such a touch
// to the row itself, and lets every other one through.
@interface SGRFooterReach : UIView
@property (nonatomic, weak) UIView *row;
@end

@implementation SGRFooterReach
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *row = self.row;
    // Its own band only: lifted back on top (placeReach), it is over views that take the touches elsewhere.
    if (![self pointInside:point withEvent:event] || !row.window || row.alpha < 0.01 || row.hidden) return nil;
    UIView *hit = [row hitTest:[row convertPoint:point fromView:self] withEvent:event];
    return hit == row ? nil : hit;
}
@end

// The band of `row`, in `stack`, over `band` of `player`. Spotify holds a podcast episode's player and a track's in units
// of their own, each row in a bottom stack of its own, and on every switch between them takes its views out of the player
// and puts the new kind's back on top: the bottom stack and, after it, a plain view over the strip under it, the band's
// strip (Spotify 9.2.0, music, an episode, music again). A band put in before stays under them, its touches taken by that
// view, and the band of a row that has left stays in the player. So a band whose row is no longer in the player goes,
// a row that does not hang out of its stack by a pixel has none, and a band its stack has come over goes back on top.
static void placeReach(UIView *row, UIView *stack, UIView *player, CGRect band, CGFloat scale) {
    SGRFooterReach *reach = objc_getAssociatedObject(row, &kReachKey);
    for (UIView *view in player.subviews) {
        if ([view isKindOfClass:SGRFooterReach.class] && view != reach && ![((SGRFooterReach *)view).row isDescendantOfView:player])
            [view removeFromSuperview];
    }
    if (band.size.height * scale < 1) {
        [reach removeFromSuperview];
        return;
    }
    if (!reach) {
        reach = [SGRFooterReach new];
        reach.row = row;
        objc_setAssociatedObject(row, &kReachKey, reach, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSArray<UIView *> *siblings = player.subviews;
    if (reach.superview != player) [player addSubview:reach];
    else if ([siblings indexOfObject:reach] < [siblings indexOfObject:stack]) [player bringSubviewToFront:reach];
    if (!CGRectEqualToRect(reach.frame, band)) reach.frame = band;
}

static UIViewController *unitOf(UIView *view) {
    UIResponder *next = view.nextResponder;
    return [next isKindOfClass:UIViewController.class] && ((UIViewController *)next).viewIfLoaded == view ? (UIViewController *)next : nil;
}

// The arranged view drawn right above `row` in its stack, by where the stack put them.
static UIView *rowAbove(UIView *row) {
    UIView *best = nil;
    CGFloat top = row.center.y - row.bounds.size.height / 2, bestBottom = -CGFLOAT_MAX;
    // The volume row lives in the same stack, between the controls and the footer: it is not what is above, or the
    // controls would be taken for something else whenever it ends within a point of the footer (the AI DJ's gap does).
    static Class volumeRow;
    if (!volumeRow) volumeRow = NSClassFromString(@"SGRVolumeRow");
    for (UIView *sibling in row.superview.subviews) {
        if (sibling == row || sibling.hidden || sibling.alpha < 0.01 || sibling.bounds.size.height < 1) continue;
        if (volumeRow && [sibling isKindOfClass:volumeRow]) continue;
        CGFloat bottom = sibling.center.y + sibling.bounds.size.height / 2;
        if (bottom <= top + 1 && bottom > bestBottom) {
            best = sibling;
            bestBottom = bottom;
        }
    }
    return best;
}

#pragma mark - margins and rhythm

static char kMarginInsetKey, kMarginOriginalsKey, kMarginContentKey;

// +1 for a constraint on the leading side of `view` that moves it in as its constant grows, -1 for one that moves it
// out, and on the trailing side the other way round; 0 for any other.
static CGFloat insetSign(NSLayoutConstraint *constraint, UIView *view) {
    BOOL first = constraint.firstItem == view;
    if (!first && constraint.secondItem != view) return 0;
    NSLayoutAttribute attribute = first ? constraint.firstAttribute : constraint.secondAttribute;
    CGFloat side = attribute == NSLayoutAttributeLeading || attribute == NSLayoutAttributeLeft ? 1
                 : attribute == NSLayoutAttributeTrailing || attribute == NSLayoutAttributeRight ? -1 : 0;
    return first ? side : -side;
}

// The inset goes into the constants of Spotify's constraints that hold the view's sides in its superview, so the
// constraints inside it lay its content out for the new width. Each constraint's own constant is kept to add to, and a
// constraint Spotify makes anew is taken up on the next pass. For a row pinned to the unit, its native margin is
// in the pin, not in the frame (which can still be the reused row's last adjusted frame). Where the content starts in
// the view is Spotify's only until the view is inset: the narrowed title row lays its content out anew (the title 8 pt
// in for 12 on the next pass, 9.2.0), and an inset measured from that changed pass by pass, the row left 24, 32 or
// 36 pt in by where the passes stopped (issue #35). So it is read once the view is inset and kept for as long as it is.
// A view not inset still shows Spotify's own layout and is read on every pass: a title row first read while it held
// a video podcast's thumbnail (the title 60 pt in, so no inset) is read again without it.
void SGRPlayerHoldMargin(UIView *view, CGFloat contentX) {
    UIView *unit = view.superview;
    if (!unit) return;
    NSNumber *content = objc_getAssociatedObject(view, &kMarginContentKey);
    if (!content || [objc_getAssociatedObject(view, &kMarginInsetKey) doubleValue] <= 0)
        objc_setAssociatedObject(view, &kMarginContentKey, content = @(contentX), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    contentX = content.doubleValue;
    NSMapTable<NSLayoutConstraint *, NSNumber *> *originals = objc_getAssociatedObject(view, &kMarginOriginalsKey);
    BOOL rtl = unit.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    NSNumber *inset = nil;
    for (NSLayoutConstraint *pin in unit.constraints) {
        if (!pin.active || pin.relation != NSLayoutRelationEqual || pin.multiplier != 1 ||
            pin.firstAttribute != pin.secondAttribute ||
            (pin.firstAttribute != NSLayoutAttributeLeading && pin.firstAttribute != (rtl ? NSLayoutAttributeRight : NSLayoutAttributeLeft))) continue;
        id edge = pin.firstItem == view ? pin.secondItem : pin.secondItem == view ? pin.firstItem : nil;
        CGRect anchor = unit.bounds;
        if ([edge isKindOfClass:UILayoutGuide.class] && [(UILayoutGuide *)edge owningView] == unit)
            anchor = [(UILayoutGuide *)edge layoutFrame];
        else if (edge != unit) continue;
        NSNumber *original = [originals objectForKey:pin] ?: @(pin.constant);
        CGFloat from = original.doubleValue * insetSign(pin, view)
            + (rtl ? CGRectGetMaxX(unit.bounds) - CGRectGetMaxX(anchor) : CGRectGetMinX(anchor) - CGRectGetMinX(unit.bounds));
        CGFloat wanted = SGRPlayerSideMargin - from - contentX;
        inset = @(wanted > 0 && view.bounds.size.width > 2 * wanted ? round(wanted) : 0);
        break;
    }
    // Unknown pin arrangements keep the previously measured native margin.
    NSNumber *lastInset = objc_getAssociatedObject(view, &kMarginInsetKey);
    if (!inset) inset = lastInset;
    else if (![inset isEqual:lastInset])
        objc_setAssociatedObject(view, &kMarginInsetKey, inset, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!inset) {
        CGRect frame = view.frame;
        CGFloat from = rtl ? CGRectGetMaxX(unit.bounds) - CGRectGetMaxX(frame) : CGRectGetMinX(frame) - CGRectGetMinX(unit.bounds);
        CGFloat wanted = SGRPlayerSideMargin - (from + contentX);
        inset = @(wanted > 0 && frame.size.width > 2 * wanted ? round(wanted) : 0);
        objc_setAssociatedObject(view, &kMarginInsetKey, inset, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSUInteger sides = 0;
        for (NSLayoutConstraint *constraint in unit.constraints) sides += insetSign(constraint, view) != 0;
        SGLog(@"redesign player: %@ inset %@ pt to the player's margin through %lu constraints", NSStringFromClass(view.class), inset, (unsigned long)sides);
    }
    if (!originals) {
        originals = [NSMapTable weakToStrongObjectsMapTable];
        objc_setAssociatedObject(view, &kMarginOriginalsKey, originals, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    for (NSLayoutConstraint *constraint in unit.constraints) {
        CGFloat sign = insetSign(constraint, view);
        if (!sign || !constraint.active) continue;
        NSNumber *original = [originals objectForKey:constraint];
        if (!original) [originals setObject:(original = @(constraint.constant)) forKey:constraint];
        CGFloat constant = original.doubleValue + sign * inset.doubleValue;
        if (constraint.constant != constant) constraint.constant = constant;
    }
}

// The Music app's rhythm in Spotify's bottom stack, by the stack's own spacing after the title row, the progress bar
// and the controls: Spotify pins the stack's bottom, so room added there raises everything over it, the title row into
// the cover's band, and the room inside the stack opens as the Music app's. Measured from where Spotify's layout puts
// each, the moves this file and PlayerLyrics.x add left out, so a pass that finds the gaps right changes nothing.
// Only in a player taller than wide with one column, and only the ordinary player's units (found by Spotify's ids);
// elsewhere, or when one is missing, Spotify's own spacing comes back.
static char kArtistKey, kSliderKey, kChapterSliderKey, kPlayKey, kRhythmKey;

static UIView *arrangedIn(UIStackView *stack, UIView *view, BOOL visibleOnly) {
    for (UIView *v = view; v; v = v.superview) {
        if (visibleOnly && v.hidden) return nil;
        if (v.superview == stack) return [stack.arrangedSubviews containsObject:v] ? v : nil;
    }
    return nil;
}

static BOOL sliderInnerBranchVisible(UIView *slider, UIView *arranged) {
    if (!slider || !arranged || arranged.hidden) return NO;
    // Check inner wrappers strictly below the arranged unit so lyrics fadeControls (arranged.alpha = 0) keeps rhythm.
    for (UIView *v = slider; v && v != arranged; v = v.superview) {
        if (v.hidden || v.alpha <= 0.01) return NO;
    }
    return YES;
}

static UIView *rhythmSliderIn(UIStackView *stack) {
    UIView *standard = SGRFindByIdentifier(stack, @"SPTNowPlayingSliderV2", &kSliderKey);
    BOOL standardVisible = sliderInnerBranchVisible(standard, arrangedIn(stack, standard, YES));
    if (standardVisible && standard.bounds.size.height >= 1) return standard;
    UIView *chapter = SGRFindByIdentifier(stack, @"ProgressBar.AudioScrubberView.Slider", &kChapterSliderKey);
    BOOL chapterVisible = sliderInnerBranchVisible(chapter, arrangedIn(stack, chapter, YES));
    if (chapterVisible && chapter.bounds.size.height >= 1) return chapter;
    // Retain a mounted slider from a visible branch before its first non-zero frame so pending.slider discovers it;
    // rhythmReady enforces bounds.size.height >= 1 for measurement.
    if (standardVisible) return standard;
    if (chapterVisible) return chapter;
    return nil;
}

static BOOL isDJPlayer(UIView *row, UIView *controls) {
    NSString *rowClass = NSStringFromClass(row.class);
    if ([rowClass containsString:@"DJMFooterUnitView"]) return YES;
    NSString *rowUnit = NSStringFromClass(unitOf(row).class);
    if ([rowUnit containsString:@"DJMFooterUnitViewController"]) return YES;
    NSString *controlsUnit = NSStringFromClass(unitOf(controls).class);
    return [controlsUnit containsString:@"DJMHeadUnitViewController"];
}

static BOOL videoSurfaceActive(UIView *view) {
    SEL sel = @selector(isAttached);
    if (![view respondsToSelector:sel]) return NO;
    IMP imp = [view methodForSelector:sel];
    return imp ? ((BOOL (*)(id, SEL))imp)(view, sel) : NO;
}

static void refreshVideoRhythmForSurface(UIView *surface);

@interface SGRInlinePlacement : NSObject
@property(nonatomic, weak) UIView *container;
@property(nonatomic, strong) CALayer *layer;
@property(nonatomic) CGAffineTransform native, applied;
@end
@implementation SGRInlinePlacement
- (void)setContainer:(UIView *)container {
    if (_layer == container.layer) return;
    [_layer removeObserver:self forKeyPath:@"position"];
    _container = container;
    _layer = container.layer;
    [_layer addObserver:self forKeyPath:@"position" options:0 context:NULL];
}
- (void)observeValueForKeyPath:(NSString *)path ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    refreshVideoRhythmForSurface(_container);
}
- (void)dealloc {
    [_layer removeObserver:self forKeyPath:@"position"];
}
@end
static char kInlinePlacement;

static void placeInlineContainer(UIView *player, UIView *container, CGFloat delta) {
    SGRInlinePlacement *placement = objc_getAssociatedObject(player, &kInlinePlacement);
    UIView *old = placement.container;
    BOOL owns = old && CGAffineTransformEqualToTransform(old.transform, placement.applied);
    if (old != container && owns) old.transform = placement.native;
    if (!container) {
        if (placement) objc_setAssociatedObject(player, &kInlinePlacement, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    if (!placement) {
        placement = [SGRInlinePlacement new];
        objc_setAssociatedObject(player, &kInlinePlacement, placement, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (old != container || !owns) placement.native = container.transform;
    placement.container = container;
    CGAffineTransform target = container.transform;
    target.ty += delta;
    placement.applied = target;
    if (!CGAffineTransformEqualToTransform(container.transform, target)) container.transform = target;
}

typedef struct {
    __unsafe_unretained UIView *surface, *cell;
    CGFloat otherBottom;
    BOOL horizontalPage, ordinaryPage;
} SGRVideoGeometry;

static void scanVideoBottom(UIView *root, UIView *player, UIView *skip, UIView *cell, CGFloat stackTop, SGRVideoGeometry *video) {
    if (!root || root == skip || root.hidden || root.alpha <= 0.01) return;
    NSString *name = NSStringFromClass(root.class);
    if ([name containsString:@"VerticalVideoCellImplementation"]) return;
    BOOL horizontal = [name containsString:@"HorizontalVideoCellImpl"];
    if (horizontal) cell = root;
    if (horizontal || [name containsString:@"CoverArtCellImpl"]) {
        CGRect visible = CGRectIntersection([root convertRect:root.bounds toView:player], player.bounds);
        if (!CGRectIsEmpty(visible) && CGRectContainsPoint(visible, CGPointMake(CGRectGetMidX(player.bounds), CGRectGetMidY(visible)))) {
            if (horizontal) video->horizontalPage = YES;
            else video->ordinaryPage = YES;
        }
    }
    if ([name containsString:@"SPTVideoSurfaceImpl"]) {
        if (videoSurfaceActive(root)) {
            CGRect rect = [root convertRect:root.bounds toView:player];
            CGRect visible = CGRectIntersection(rect, player.bounds);
            if (!CGRectIsNull(visible) && visible.size.width >= 1 && visible.size.height >= 1) {
                CGFloat top = CGRectGetMinY(visible);
                CGFloat bottom = CGRectGetMaxY(visible);
                // Full-bleed background/vertical surfaces sit behind the stack and cannot be cleared by removing spacing.
                if (!(top <= 1 && bottom > stackTop)) {
                    if (!video->surface && cell && rect.size.width > rect.size.height &&
                        player.window.traitCollection.userInterfaceIdiom == UIUserInterfaceIdiomPhone &&
                        CGRectContainsPoint(visible, CGPointMake(CGRectGetMidX(player.bounds), CGRectGetMidY(visible)))) {
                        video->surface = root;
                        video->cell = cell;
                    } else video->otherBottom = MAX(video->otherBottom, bottom);
                }
            }
        }
        return;
    }
    for (UIView *child in root.subviews) {
        scanVideoBottom(child, player, skip, cell, stackTop, video);
    }
}

static CGFloat placeInlineVideo(UIView *player, SGRVideoGeometry video, CGFloat baseStackTop, CGFloat controlsExtra) {
    UIView *surface = video.surface, *cell = video.cell;
    CGFloat surfaceBottom = video.otherBottom;
    if (cell) {
        // The page is inside a clipped collection. Move its enclosing player layer, including Spotify's overlays.
        UIView *container = cell;
        while (container.superview != player) container = container.superview;
        CGRect rect = [surface convertRect:surface.bounds toView:player];
        CGFloat top = MAX(player.window.safeAreaInsets.top, SGRPlayerLiveRowBottomIn(player));
        CGFloat mid = MAX(top + rect.size.height / 2, MIN(SGRPlayerPlayingSlotY(player),
                          baseStackTop - controlsExtra - rect.size.height / 2));
        if (container.bounds.size.width > container.bounds.size.height)
            placeInlineContainer(player, container, mid - CGRectGetMidY(rect));
        else placeInlineContainer(player, nil, 0);
        surfaceBottom = MAX(surfaceBottom, CGRectGetMaxY([surface convertRect:surface.bounds toView:player]));
    } else placeInlineContainer(player, nil, 0);
    return surfaceBottom;
}

// Where `y` of `view` is in `player`, its arranged view's transform left out.
static CGFloat untransformedY(UIStackView *stack, UIView *arranged, UIView *view, CGFloat y, UIView *player) {
    CGFloat local = [view convertPoint:CGPointMake(0, y) toView:arranged].y - CGRectGetMinY(arranged.bounds);
    CGFloat top = arranged.center.y - arranged.bounds.size.height / 2;
    return [stack convertPoint:CGPointMake(0, top + local) toView:player].y;
}

// YES when the spacing changed.
static BOOL spaceAfter(UIStackView *stack, UIView *view, CGFloat spacing) {
    if (fabs([stack customSpacingAfterView:view] - spacing) < 0.5) return NO;
    [stack setCustomSpacing:spacing afterView:view];
    NSHashTable<UIView *> *spaced = objc_getAssociatedObject(stack, &kRhythmKey);
    if (!spaced) {
        spaced = [NSHashTable weakObjectsHashTable];
        objc_setAssociatedObject(stack, &kRhythmKey, spaced, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [spaced addObject:view];
    return YES;
}

typedef struct {
    __unsafe_unretained UIView *view;
    CGFloat laidOut, extra;
    BOOL valid;
} SGRRhythmGap;

// From `gap` to `target`, by the spacing after `view`. The spacing the measured frames were laid out with is read from
// the frames themselves (the room between `view` and the arranged view after it), not from the stack's setting, which
// may be ahead of a layout still to come: a pass before it would add the same room again. Never under Spotify's own
// spacing, and never more than the target over it.
static SGRRhythmGap measureGap(UIStackView *stack, UIView *view, CGFloat gap, CGFloat target) {
    NSArray<UIView *> *arranged = stack.arrangedSubviews;
    NSUInteger index = [arranged indexOfObject:view];
    UIView *next = nil;
    for (NSUInteger i = index + 1; index != NSNotFound && i < arranged.count && !next; i++) {
        if (!arranged[i].hidden) next = arranged[i];
    }
    if (!next) return (SGRRhythmGap){0};
    CGFloat laidOut = (next.center.y - next.bounds.size.height / 2) - (view.center.y + view.bounds.size.height / 2);
    CGFloat desired = round(MIN(MAX(stack.spacing, laidOut + target - gap), stack.spacing + target));
    return (SGRRhythmGap){ view, laidOut, MAX(0, desired - stack.spacing), YES };
}

static void clampGapsForVideo(UIStackView *stack, UIView *player, SGRRhythmGap *gaps, NSUInteger count, SGRVideoGeometry video) {
    CGFloat currentStackTop = CGRectGetMinY([stack convertRect:stack.bounds toView:player]);
    CGFloat baseStackTop = currentStackTop;
    CGFloat idealTotal = 0;
    for (NSUInteger i = 0; i < count; i++) {
        if (!gaps[i].valid) continue;
        baseStackTop += gaps[i].laidOut - stack.spacing;
        idealTotal += gaps[i].extra;
    }
    CGFloat videoBottom = placeInlineVideo(player, video, baseStackTop, gaps[count - 1].extra);
    if (videoBottom == -CGFLOAT_MAX) return;
    CGFloat maxExtra = MAX(0, floor(baseStackTop - videoBottom));
    if (idealTotal <= maxExtra) return;
    if (maxExtra <= 0) {
        for (NSUInteger i = 0; i < count; i++) gaps[i].extra = 0;
        return;
    }
    // Spend clearance above transport first; volume and transport share the footer's audio anchor.
    NSUInteger controls = count - 1;
    CGFloat upper = idealTotal - gaps[controls].extra;
    gaps[controls].extra = MIN(gaps[controls].extra, maxExtra);
    CGFloat scale = upper > 0 ? (maxExtra - gaps[controls].extra) / upper : 0;
    for (NSUInteger i = 0; i < controls; i++) {
        if (gaps[i].valid) gaps[i].extra = floor(gaps[i].extra * scale);
    }
}

static BOOL applyGap(UIStackView *stack, SGRRhythmGap gap) {
    if (!gap.valid) return NO;
    CGFloat spacing = stack.spacing + gap.extra;
    if (gap.extra == 0 && [stack customSpacingAfterView:gap.view] == UIStackViewSpacingUseDefault) return NO;
    return spaceAfter(stack, gap.view, spacing);
}

static BOOL dropSpacingExcept(UIStackView *stack, UIView *keep) {
    NSHashTable<UIView *> *spaced = objc_getAssociatedObject(stack, &kRhythmKey);
    BOOL changed = NO;
    for (UIView *view in spaced.allObjects) {
        if (view == keep) continue;
        if ([stack customSpacingAfterView:view] != UIStackViewSpacingUseDefault) {
            [stack setCustomSpacing:UIStackViewSpacingUseDefault afterView:view];
            changed = YES;
        }
        [spaced removeObject:view];
    }
    return changed;
}

static BOOL dropRhythm(UIStackView *stack) {
    return dropSpacingExcept(stack, nil);
}

typedef struct {
    __unsafe_unretained UIView *artist, *slider, *play, *info, *duration, *controls;
} SGRRhythmUnits;

typedef NS_ENUM(NSUInteger, SGRRhythmState) {
    SGRRhythmNone,
    SGRRhythmControls,
    SGRRhythmFull,
};

static BOOL rhythmReady(UIStackView *stack, SGRRhythmUnits *u) {
    if (stack.hidden || u->artist.bounds.size.height < 1 || u->slider.bounds.size.height < 1 || u->play.bounds.size.height < 1) return NO;
    u->info = arrangedIn(stack, u->artist, YES);
    u->duration = arrangedIn(stack, u->slider, YES);
    u->controls = arrangedIn(stack, u->play, YES);
    if (!sliderInnerBranchVisible(u->slider, u->duration)) return NO;
    NSArray<UIView *> *arranged = stack.arrangedSubviews;
    return u->info && u->duration && u->controls && [arranged indexOfObject:u->info] < [arranged indexOfObject:u->duration]
        && [arranged indexOfObject:u->duration] < [arranged indexOfObject:u->controls];
}

static BOOL controlsRhythmReady(UIStackView *stack, UIView *row, SGRRhythmUnits *u) {
    if (stack.hidden || u->play.bounds.size.height < 1) return NO;
    u->controls = arrangedIn(stack, u->play, YES);
    UIView *footer = arrangedIn(stack, row, YES);
    if (!u->controls || !footer) return NO;
    NSArray<UIView *> *arranged = stack.arrangedSubviews;
    return [arranged indexOfObject:u->controls] < [arranged indexOfObject:footer] && isDJPlayer(row, u->controls);
}

// Which rhythm holds the stack: `rowMiddle` is where the footer row's middle ends up in `player`. `respaced`
// says whether a spacing changed, which moves the stack's views only once the player lays the stack out again.
static SGRRhythmState keepRhythm(UIStackView *stack, UIView *player, UIView *row, CGFloat rowMiddle, BOOL wanted, SGRRhythmUnits u, SGRVideoGeometry video, BOOL *respaced) {
    *respaced = NO;
    BOOL full = wanted && rhythmReady(stack, &u);
    SGRPlayerStackWithoutVolume(player, full && !SGRPlayerVolumeOn());
    if (!wanted) {
        *respaced = dropRhythm(stack);
        return SGRRhythmNone;
    }
    CGFloat toRow = kPlayToVolume + (SGRPlayerVolumeOn() ? SGRPlayerVolumeToRow : 0);
    if (full) {
        CGFloat artistBottom = untransformedY(stack, u.info, u.artist, CGRectGetMaxY(u.artist.bounds), player);
        CGFloat bar = untransformedY(stack, u.duration, u.slider, CGRectGetMidY(u.slider.bounds), player);
        CGFloat playMiddle = untransformedY(stack, u.controls, u.play, CGRectGetMidY(u.play.bounds), player);
        SGRRhythmGap gaps[3] = {
            measureGap(stack, u.info, bar - artistBottom, kArtistToBar),
            measureGap(stack, u.duration, playMiddle - bar, kBarToPlay),
            measureGap(stack, u.controls, rowMiddle - playMiddle, toRow),
        };
        clampGapsForVideo(stack, player, gaps, 3, video);
        BOOL afterInfo = applyGap(stack, gaps[0]);
        BOOL afterBar = applyGap(stack, gaps[1]);
        BOOL afterControls = applyGap(stack, gaps[2]);
        *respaced = afterInfo || afterBar || afterControls;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            SGLog(@"redesign player: rhythm from gaps %.0f, %.0f and %.0f to the Music app's %.0f, %.0f and %.0f", bar - artistBottom,
                  playMiddle - bar, rowMiddle - playMiddle, kArtistToBar, kBarToPlay, toRow);
        });
        return SGRRhythmFull;
    }
    if (controlsRhythmReady(stack, row, &u)) {
        BOOL cleared = dropSpacingExcept(stack, u.controls);
        CGFloat playMiddle = untransformedY(stack, u.controls, u.play, CGRectGetMidY(u.play.bounds), player);
        SGRRhythmGap gap = measureGap(stack, u.controls, rowMiddle - playMiddle, toRow);
        clampGapsForVideo(stack, player, &gap, 1, video);
        BOOL afterControls = applyGap(stack, gap);
        *respaced = cleared || afterControls;
        return SGRRhythmControls;
    }
    *respaced = dropRhythm(stack);
    return SGRRhythmNone;
}

// The stack moves its views for new spacing only when the player lays it out, a pass the footer's own is part of and
// must not run again from inside: measured before it, the volume row stood against the controls' old place, over them,
// and nothing laid the footer out again (its size had not changed). So one pass of the player's, out of every layout, on
// the next turn of the run loop. A native mode switch can also move the bottom pin during that pass. Measure again
// outside layout so newly changed spacing is applied; callbacks during layout cannot start a competing pass.
static char kRhythmPendingKey, kVideoRefreshPendingKey;
static BOOL sg_rhythmSettling;
static NSMapTable<UIView *, UIView *> *sg_playerRows;

static void settleRhythm(UIView *player, UIView *row) {
    if (sg_rhythmSettling || objc_getAssociatedObject(player, &kRhythmPendingKey)) return;
    objc_setAssociatedObject(player, &kRhythmPendingKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UIView *weakPlayer = player, *weakRow = row;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *settledPlayer = weakPlayer, *settledRow = weakRow;
        if (!settledPlayer) return;
        objc_setAssociatedObject(settledPlayer, &kRhythmPendingKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (!settledPlayer.window || settledRow.superview.superview != settledPlayer) return;
        sg_rhythmSettling = YES;
        [settledPlayer setNeedsLayout];
        [settledPlayer layoutIfNeeded];
        sg_rhythmSettling = NO;
        SGRPlayerLowerRow(settledRow);
    });
}

static BOOL hasAttachedVideoSurface(UIView *view) {
    if ([NSStringFromClass(view.class) containsString:@"SPTVideoSurfaceImpl"]) return videoSurfaceActive(view);
    for (UIView *child in view.subviews) {
        if (hasAttachedVideoSurface(child)) return YES;
    }
    return NO;
}

static void refreshVideoRhythmForSurface(UIView *surface) {
    if (!surface) return;
    if (!NSThread.isMainThread) {
        __weak UIView *weakSurface = surface;
        dispatch_async(dispatch_get_main_queue(), ^{
            UIView *liveSurface = weakSurface;
            if (liveSurface) refreshVideoRhythmForSurface(liveSurface);
        });
        return;
    }
    if (sg_rhythmSettling || !sg_playerRows) return;
    UIView *player = nil, *row = nil;
    for (UIView *v = surface; v; v = v.superview) {
        UIView *candidate = [sg_playerRows objectForKey:v];
        if (candidate) {
            player = v;
            row = candidate;
            break;
        }
    }
    if (!player || !row || !player.window || row.superview.superview != player) return;
    if (objc_getAssociatedObject(player, &kVideoRefreshPendingKey)) return;
    objc_setAssociatedObject(player, &kVideoRefreshPendingKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UIView *weakPlayer = player, *weakRow = row;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *livePlayer = weakPlayer, *liveRow = weakRow;
        if (!livePlayer) return;
        objc_setAssociatedObject(livePlayer, &kVideoRefreshPendingKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (!livePlayer.window || liveRow.superview.superview != livePlayer) return;
        SGRPlayerLowerRow(liveRow);
    });
}

@interface SGRPendingRhythm : NSObject <SGRRhythmReporter>
@property(nonatomic, weak) UIView *row;
@property(nonatomic, weak) UIView *artist, *slider, *play;
@property(nonatomic) BOOL checkQueued, controlsSettled;
- (void)queueCheckIn:(UIStackView *)stack;
@end

static BOOL wantsRhythm(UIView *player, BOOL columns) {
    return !columns && player.bounds.size.height > player.bounds.size.width;
}

@implementation SGRPendingRhythm
- (UIView *)mountedRowIn:(UIStackView *)stack {
    UIView *row = self.row;
    if (row.window && row.superview == stack && stack.superview && wantsRhythm(stack.superview, SGRPlayerTwoColumns())) return row;
    objc_setAssociatedObject(stack, @selector(sgr_noteRhythmLeaf:role:inStack:), nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return nil;
}

- (void)sgr_noteRhythmLeaf:(UIView *)leaf role:(SGRRhythmLeaf)role inStack:(UIStackView *)stack {
    if (![self mountedRowIn:stack]) return;
    switch (role) {
        case SGRRhythmArtist: self.artist = leaf; break;
        case SGRRhythmSlider: self.slider = leaf; break;
        case SGRRhythmPlay:
            if (self.play != leaf) self.controlsSettled = NO;
            self.play = leaf;
            break;
    }
    [self queueCheckIn:stack];
}

- (BOOL)hasMountedLeavesIn:(UIStackView *)stack {
    if (!arrangedIn(stack, self.artist, NO)) self.artist = nil;
    if (!arrangedIn(stack, self.slider, NO)) self.slider = nil;
    if (!arrangedIn(stack, self.play, NO)) self.play = nil;
    return self.artist && self.slider && self.play;
}

- (BOOL)hasDJControlsLeafIn:(UIStackView *)stack row:(UIView *)row {
    if (!arrangedIn(stack, self.play, NO)) self.play = nil;
    UIView *controls = arrangedIn(stack, self.play, NO);
    return controls && isDJPlayer(row, controls);
}

- (void)queueCheckIn:(UIStackView *)stack {
    UIView *row = [self mountedRowIn:stack];
    if (!row || self.checkQueued) return;
    BOOL full = [self hasMountedLeavesIn:stack];
    BOOL djControls = !full && !self.controlsSettled && [self hasDJControlsLeafIn:stack row:row];
    if (!full && !djControls) return;
    self.checkQueued = YES;
    __weak UIStackView *weakStack = stack;
    dispatch_async(dispatch_get_main_queue(), ^{
        self.checkQueued = NO;
        UIStackView *live = weakStack;
        if (objc_getAssociatedObject(live, @selector(sgr_noteRhythmLeaf:role:inStack:)) != self) return;
        UIView *liveRow = [self mountedRowIn:live];
        if (!liveRow) return;
        SGRRhythmUnits u = {self.artist, self.slider, self.play};
        if ([self hasMountedLeavesIn:live] && rhythmReady(live, &u)) {
            objc_setAssociatedObject(live, @selector(sgr_noteRhythmLeaf:role:inStack:), nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            SGRPlayerLowerRow(liveRow);
            return;
        }
        if (!self.controlsSettled && [self hasDJControlsLeafIn:live row:liveRow] && controlsRhythmReady(live, liveRow, &u)) {
            self.controlsSettled = YES;
            SGRPlayerLowerRow(liveRow);
        }
    });
}
@end

@interface SGRRowReference : NSObject
@property(nonatomic) CGFloat fromBottom;
@property(nonatomic) CGSize viewport;
@property(nonatomic) UIEdgeInsets insets;
@end
@implementation SGRRowReference
@end
static char kRowReference;

void SGRPlayerLowerRow(UIView *row) {
    UIView *stack = row.superview, *player = stack.superview;
    UIWindow *window = row.window;
    if (![stack isKindOfClass:UIStackView.class] || !player || !window) return;
    if (!sg_playerRows) sg_playerRows = [NSMapTable weakToWeakObjectsMapTable];
    [sg_playerRows setObject:row forKey:player];
    // Where the stack put the row, the row's own transform left out, and where it belongs.
    CGFloat middle = [stack convertPoint:row.center toView:player].y;
    CGFloat height = player.bounds.size.height;
    CGFloat target = height - MAX(window.safeAreaInsets.bottom + kRowAboveSafeArea, kRowMinBottom);
    BOOL columns = SGRPlayerTwoColumns();
    BOOL wanted = wantsRhythm(player, columns);
    CGFloat stackTop = CGRectGetMinY([stack convertRect:stack.bounds toView:player]);
    SGRVideoGeometry video = {nil, nil, -CGFLOAT_MAX};
    if (wanted) scanVideoBottom(player, player, stack, nil, stackTop, &video);
    BOOL portrait = wanted && window.traitCollection.userInterfaceIdiom == UIUserInterfaceIdiomPhone;
    BOOL alternate = portrait && (video.horizontalPage || video.cell || isDJPlayer(row, rowAbove(row)));
    BOOL anchored = alternate;
    if (portrait) {
        CGRect viewport = player.bounds;
        SGRRowReference *ref = objc_getAssociatedObject(player, &kRowReference);
        if (ref && CGSizeEqualToSize(ref.viewport, viewport.size) && UIEdgeInsetsEqualToEdgeInsets(ref.insets, window.safeAreaInsets)) {
            target = CGRectGetMaxY(viewport) - ref.fromBottom;
            anchored = YES;
        } else if (!alternate && (video.ordinaryPage || middle <= target) && !CGRectIsEmpty(row.bounds) && !CGRectIsEmpty(stack.bounds)) {
            if (!ref) {
                ref = [SGRRowReference new];
                objc_setAssociatedObject(player, &kRowReference, ref, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            ref.viewport = viewport.size;
            ref.insets = window.safeAreaInsets;
            ref.fromBottom = CGRectGetMaxY(viewport) - MAX(middle, target);
        }
    }
    if (columns) target = CGRectGetMaxY(SGRPlayerVisibleSafeArea(player)) - row.bounds.size.height / 2 - kRowAboveSafeArea;
    CGFloat move = round(target - middle);
    if (!columns && !anchored) move = MAX(0, move);
    CGAffineTransform down = CGAffineTransformMakeTranslation(0, move);
    if (!CGAffineTransformEqualToTransform(row.transform, down)) row.transform = down;
    BOOL respaced;
    SGRPendingRhythm *pending = objc_getAssociatedObject(stack, @selector(sgr_noteRhythmLeaf:role:inStack:));
    SGRRhythmUnits u = {};
    if (wanted) {
        u.artist = SGRFindByIdentifier(stack, @"now-playing-subtitle-label", &kArtistKey);
        u.slider = rhythmSliderIn((UIStackView *)stack);
        u.play = SGRFindByIdentifier(stack, @"SPTNowPlayingPlayButton", &kPlayKey);
    }
    SGRRhythmState state = keepRhythm((UIStackView *)stack, player, row, middle + move, wanted, u, video, &respaced);
    BOOL rhythm = state != SGRRhythmNone;
    if (!rhythm) placeInlineVideo(player, video, stackTop, 0);
    if (wanted && state != SGRRhythmFull) {
        if (pending.row != row) {
            pending = [SGRPendingRhythm new];
            pending.row = row;
            objc_setAssociatedObject(stack, @selector(sgr_noteRhythmLeaf:role:inStack:), pending, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        pending.controlsSettled = (state == SGRRhythmControls);
        if (u.artist) pending.artist = u.artist;
        if (u.slider) pending.slider = u.slider;
        if (u.play) pending.play = u.play;
        [pending queueCheckIn:(UIStackView *)stack];
    } else if (pending) {
        objc_setAssociatedObject(stack, @selector(sgr_noteRhythmLeaf:role:inStack:), nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (respaced) settleRhythm(player, row);

    // Only the controls, and only straight above: a volume row between them keeps its place and theirs.
    UIView *above = rowAbove(row);
    // The ordinary player's controls unit, or the AI DJ's head unit (DJPlayer.x), which holds the same buttons.
    NSString *unit = NSStringFromClass(unitOf(above).class);
    BOOL controls = [unit containsString:@"PlaybackControlsElementsUnit"] || [unit containsString:@"DJMHeadUnitViewController"];
    // With the volume row, the controls stay where Spotify put them and the row takes the room the footer leaves.
    // The volume row is placed against the controls where they would stand for it; one that does not show leaves them
    // following the footer as they do without it. The rhythm has placed them already.
    BOOL volume = SGRPlayerVolumeOn() && controls;
    CGFloat share = volume || rhythm ? 0 : kControlsShare;
    CGAffineTransform follow = CGAffineTransformMakeTranslation(0, controls ? round(move * share) : 0);
    if (above && controls && !CGAffineTransformEqualToTransform(above.transform, follow)) above.transform = follow;
    SGRPlayerPaintCover(stack);
    if (volume && !SGRPlayerPlaceVolume(stack, above, row, SGRPlayerSideMargin, rhythm) && !rhythm) {
        share = kControlsShare;
        follow = CGAffineTransformMakeTranslation(0, round(move * share));
        if (!CGAffineTransformEqualToTransform(above.transform, follow)) above.transform = follow;
    } else if (!volume) {
        SGRPlayerPlaceVolume(stack, nil, row, SGRPlayerSideMargin, rhythm);
    }

    CGRect stackFrame = [stack convertRect:stack.bounds toView:player];
    CGRect drawn = [row convertRect:row.bounds toView:player];
    CGFloat from = CGRectGetMaxY(stackFrame);
    CGRect band = CGRectMake(CGRectGetMinX(drawn), from, drawn.size.width, MAX(0, CGRectGetMaxY(drawn) - from));
    placeReach(row, stack, player, band, window.traitCollection.displayScale);

    static dispatch_once_t once;
    dispatch_once(&once, ^{
        SGLog(@"redesign player: footer row from %.0f to %.0f of %.0f (safe area %.0f), controls %@ %.0f, volume %@", middle, middle + move, height,
              window.safeAreaInsets.bottom, controls ? @"follow" : @"stay", controls ? round(move * share) : 0, SGRPlayerVolumeOn() ? @"on" : @"off");
    });
}

// The queue glyph of the redesign's own, where the row puts Spotify's queue button. In the two columns (PlayerLyrics.x)
// it picks the side column's queue rather than a sheet of its own: 9.1.90's iPad player has no queue button in its row,
// and one that a row does have is taken off it for as long as the glyph stands there, and given back with the one
// column. In the one column it stands only in a row Spotify gives no queue button (a Free account's, 9.1.90), the
// Music app's row having one always, and opens Playing Next (PlayerQueue.m); a row with Spotify's keeps Spotify's.
static void placeQueueGlyph(UIView *host, UIView *spotifyQueue, CGPoint center) {
    if (!sg_queueStoodIn) sg_queueStoodIn = [NSHashTable weakObjectsHashTable];
    BOOL columns = SGRPlayerTwoColumns();
    // The Music app's queue (SGRKeyPlayerQueueStyle) is the player's own page, which Spotify's button cannot open: the
    // redesign's glyph stands in its place as in the two columns.
    BOOL ours = columns || SGRPlayerQueueStyle() == SGRPlayerQueueStyleMusic;
    if (!ours) {
        for (UIView *view in sg_queueStoodIn) {
            view.alpha = 1;
            view.userInteractionEnabled = YES;
            view.accessibilityElementsHidden = NO;
        }
        [sg_queueStoodIn removeAllObjects];
    }
    if (!ours && spotifyQueue) {
        SGRGlyphButton *glyph = objc_getAssociatedObject(host, &kQueueGlyphKey);
        [glyph removeFromSuperview];
        return;
    }
    SGRGlyphButton *glyph = SGRPlayerQueueGlyphIn(host, NO);
    glyph.center = center;
    if (ours && spotifyQueue) {
        SGRVanish(spotifyQueue);
        [sg_queueStoodIn addObject:spotifyQueue];
    }
}

%hook _TtC20NowPlaying_ModesImpl18FooterElementsUnit
- (void)viewDidLayoutSubviews {
    %orig;
    UIView *host = ((UIViewController *)self).viewIfLoaded;
    if (!host) return;
    SGRPlayerWatchLook(host);
    // The unit lays out before its row does, and the moves are measured from where the row put things.
    [SGFindRemembered(host, &kRowKey, ^BOOL(UIView *v) { return SGIsRow(v); }) layoutIfNeeded];
    CGFloat width = host.bounds.size.width, middleY = CGRectGetMidY(host.bounds);
    BOOL rtl = host.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;

    UIView *share = SGRFindByIdentifier(host, @"ShareButtonNowPlayingView", &kShareKey);
    // The arranged view goes too: a view that takes touches swallows them even with nothing on it.
    SGRVanish(share);
    SGRVanish(arrangedAround(share, host));
    // Spotify's clip button, hidden in every clean tree, would turn up where the queue moves to.
    UIView *trimmer = SGRFindByIdentifier(host, @"nowplaying-npv-media-trimmer-navigation-button", &kTrimmerKey);
    SGRVanish(trimmer);
    SGRVanish(arrangedAround(trimmer, host));
    // "From <friend>" on a track a friend shared sits in the middle of the row, over Connect, which the
    // row moves there; the Music app has no such chip.
    UIView *sharedBy = SGRFindByIdentifier(host, @"Components.UI.SharedByChip", &kSharedByKey);
    SGRVanish(sharedBy);
    SGRVanish(arrangedAround(sharedBy, host));

    UIView *queue = SGRFindByIdentifier(host, @"QueueButtonNowPlaying", &kQueueKey);
    CGPoint queueMiddle = CGPointMake(CGRectGetMidX(queue.bounds), CGRectGetMidY(queue.bounds));
    // The Agent prompt adds height below the row. The queue only moves sideways, so its y stays on the row.
    CGFloat rowY = queue.window ? round([queue convertPoint:queueMiddle toView:host].y) : middleY;
    SGRGlyphButton *lyrics = SGRPlayerLyricsGlyphIn(host);
    lyrics.bounds = CGRectMake(0, 0, 44, 44);
    lyrics.center = CGPointMake(round(width * (rtl ? kTrailing : kLeading)), rowY);
    SGRPlayerLyricsChanged();

    UIView *connect = SGRFindByIdentifier(host, @"Components.ConnectButtonOutputSwitcher", &kConnectKey);
    UIView *glyph = SGRPlayerConnectGlyphIn(host, connect);
    CGFloat connectFrom = glyph ? moveTo(arrangedAround(connect, host), glyph, CGPointMake(CGRectGetMidX(glyph.bounds), CGRectGetMidY(glyph.bounds)), host, round(width * kMiddle)) : -1;

    UIView *queueIcon = SGRFindByIdentifier(queue, @"Encore.IconView", &kQueueIconKey);
    standInForQueue((SPTEncoreIconView *)queueIcon);
    CGFloat queueX = round(width * (rtl ? kLeading : kTrailing));
    CGFloat queueFrom = moveTo(arrangedAround(queue, host), queue, queueMiddle, host, queueX);
    placeQueueGlyph(host, arrangedAround(queue, host), CGPointMake(queueX, rowY));

    SGRPlayerLowerRow(host);
    SGRPlayerCoverConnect(arrangedAround(connect, host), glyph);

    // Lyrics and the redesign's queue glyph dim as the Music app's footer buttons do (footerPress). Connect and Spotify's
    // own queue button keep the platter under the row in the unit's view; their glyphs are Spotify's image views.
    if (connect && glyph) SGRPressGlyph(connect, glyph, host, kFooterPlatter, SGRPressScale);
    // Under Spotify's glyph, not the middle of its control: the control is wider and taller than the glyph, which it does
    // not center, so a platter at its middle stood off the glyph, down and toward the leading side.
    UIView *queueGlyph = queueIcon ?: connectGlyphIn(queue);
    if (queue) SGRPressGlyph(queue, queueGlyph ?: queue, host, kFooterPlatter, queueGlyph ? SGRPressScale : 0);

    static dispatch_once_t once;
    dispatch_once(&once, ^{
        SGLog(@"redesign player: footer lyrics at %.0f,%.0f (unit middle %.0f), connect %.0f (%@) to %.0f, queue %.0f to %.0f, share %@", lyrics.center.x, lyrics.center.y, middleY,
              connectFrom, glyph ? @"glyph" : @"button", round(width * kMiddle), queueFrom, queueX, share ? @"gone" : @"not found");
    });
}
%end

%group SGRFooterVideoHooks
%hook SPTVideoSurfaceImpl
- (void)willMoveToSuperview:(UIView *)newSuperview {
    if (!newSuperview) refreshVideoRhythmForSurface((UIView *)self);
    %orig;
}

- (void)didMoveToSuperview {
    %orig;
    refreshVideoRhythmForSurface((UIView *)self);
}

- (void)willMoveToWindow:(UIWindow *)newWindow {
    if (!newWindow) refreshVideoRhythmForSurface((UIView *)self);
    %orig;
}

- (void)didMoveToWindow {
    %orig;
    refreshVideoRhythmForSurface((UIView *)self);
}

- (void)setHidden:(BOOL)hidden {
    BOOL was = ((UIView *)self).hidden;
    %orig;
    if (was != hidden) refreshVideoRhythmForSurface((UIView *)self);
}

- (void)setAlpha:(CGFloat)alpha {
    CGFloat was = ((UIView *)self).alpha;
    %orig;
    if ((was <= 0.01) != (alpha <= 0.01)) refreshVideoRhythmForSurface((UIView *)self);
}

- (void)layoutSubviews {
    %orig;
    refreshVideoRhythmForSurface((UIView *)self);
}
%end

%hook _TtC28NowPlaying_ContentLayersImpl23HorizontalVideoCellImpl
- (void)setHidden:(BOOL)hidden {
    BOOL was = ((UIView *)self).hidden;
    %orig;
    if (was != hidden && hasAttachedVideoSurface((UIView *)self)) refreshVideoRhythmForSurface((UIView *)self);
}

- (void)setAlpha:(CGFloat)alpha {
    CGFloat was = ((UIView *)self).alpha;
    %orig;
    if ((was <= 0.01) != (alpha <= 0.01) && hasAttachedVideoSurface((UIView *)self)) refreshVideoRhythmForSurface((UIView *)self);
}

- (void)layoutSubviews {
    %orig;
    if (hasAttachedVideoSurface((UIView *)self)) refreshVideoRhythmForSurface((UIView *)self);
}
%end

%hook _TtC28NowPlaying_ContentLayersImpl24HorizontalVideoViewModel
- (void)videoSurfaceDidAttachVideo:(id)surface {
    %orig;
    if ([surface isKindOfClass:UIView.class]) refreshVideoRhythmForSurface((UIView *)surface);
}
- (void)videoSurfaceDidDetachVideo:(id)surface {
    %orig;
    if ([surface isKindOfClass:UIView.class]) refreshVideoRhythmForSurface((UIView *)surface);
}
%end

%hook _TtC22NowPlaying_ElementsKit14VideoElementUI
- (void)videoSurfaceDidAttachVideo:(id)surface {
    %orig;
    if ([surface isKindOfClass:UIView.class]) refreshVideoRhythmForSurface((UIView *)surface);
}
- (void)videoSurfaceDidDetachVideo:(id)surface {
    %orig;
    if ([surface isKindOfClass:UIView.class]) refreshVideoRhythmForSurface((UIView *)surface);
}
%end
%end

%group SGRFooterVideoAttachedHook
%hook SPTVideoSurfaceImpl
- (void)setIsAttached:(BOOL)attached {
    %orig;
    refreshVideoRhythmForSurface((UIView *)self);
}
%end
%end

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
    %init(SGRFooterVideoHooks);
    Class surfaceClass = NSClassFromString(@"SPTVideoSurfaceImpl");
    if (surfaceClass && class_getInstanceMethod(surfaceClass, @selector(setIsAttached:))) %init(SGRFooterVideoAttachedHook);
    [NSNotificationCenter.defaultCenter addObserverForName:SGRConnectEntityChanged object:nil queue:nil usingBlock:^(NSNotification *note) {
        if (!routeNotificationActive()) return;
        if (NSThread.isMainThread) requestRoute(YES);
        else dispatch_async(dispatch_get_main_queue(), ^{ requestRoute(YES); });
    }];
    [NSNotificationCenter.defaultCenter addObserverForName:SGRAppleProductChangedNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        if (!routeNotificationActive()) return;
        requestRoute(YES);
    }];
    [NSNotificationCenter.defaultCenter addObserverForName:SGRAppleProductResetNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        if (!routeNotificationActive()) return;
        if (sg_routeOwner.window || sg_sheet) requestRoute(YES);
    }];
    for (NSString *name in @[UIApplicationWillResignActiveNotification, UIApplicationDidEnterBackgroundNotification])
        [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
            atomic_store(&sg_routeActive, NO);
            if (atomic_exchange(&sg_backgrounded, YES)) return;
            void (^stop)(void) = ^{
                ++sg_routeGeneration;
                ++sg_holdTicket;
                SGRAppleProductsInvalidate();
                SGRAppleProductsStop();
            };
            if (NSThread.isMainThread) stop();
            else dispatch_async(dispatch_get_main_queue(), stop);
        }];
    for (NSString *name in @[AVAudioSessionRouteChangeNotification, SGPlayerPlaybackLocationDidChangeNotification,
                             UIApplicationDidBecomeActiveNotification, @"MPAVRoutingControllerActiveSystemRouteDidChangeNotification"])
        [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
            BOOL foreground = [note.name isEqual:UIApplicationDidBecomeActiveNotification];
            if (foreground) {
                atomic_store(&sg_backgrounded, NO);
                if (NSThread.isMainThread) routeActive();
                else atomic_store(&sg_routeActive, YES);
            } else {
                if (!routeNotificationActive()) return;
                BOOL unchanged = NO;
                if ([note.name isEqual:AVAudioSessionRouteChangeNotification] &&
                    [note.userInfo[AVAudioSessionRouteChangeReasonKey] unsignedIntegerValue] == AVAudioSessionRouteChangeReasonRouteConfigurationChange) {
                    AVAudioSessionRouteDescription *previous = note.userInfo[AVAudioSessionRouteChangePreviousRouteKey];
                    AVAudioSessionPortDescription *before = previous.outputs.firstObject;
                    AVAudioSessionPortDescription *now = AVAudioSession.sharedInstance.currentRoute.outputs.firstObject;
                    unchanged = before.portType.length && [before.portType isEqual:now.portType] &&
                                before.UID.length && [before.UID isEqual:now.UID];
                }
                if (!unchanged) SGRAppleProductsInvalidate();
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!foreground || sg_routeOwner.window || sg_sheet) requestRoute(YES);
                else if (sg_connectDrawDeferred) SGRPlayerRefreshConnect();
            });
        }];
    SGRequireClasses(@[@"_TtC20NowPlaying_ModesImpl18FooterElementsUnit", @"SPTEncoreIconView"]);
}
