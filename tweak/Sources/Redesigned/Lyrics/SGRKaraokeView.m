// The redesign's Apple Music style lyrics, always on: the line being sung lights up word by word, the
// rest dim and blur with distance. Lines two voices sing at once are lit together, an instrumental
// break holds three dots, and a line can show its pronunciation and its translation under it. The
// lines and the clock are Shared/Lyrics/Lyrics.h's.
//
// Only words the source timed are swept. A line timed by the line lights up whole as it starts, as
// Apple Music lights such a line, unless the Lyrics page's "Simulate word-by-word timing" asks for
// its estimated words to be swept; lyrics with no timing at all are shown as plain text, every line
// lit, nothing following the clock.
#import "SGRKaraokeView.h"
#import "SGRKaraokeInternal.h"
#import "LyricsText.h"
#import "MeaningSheet.h"
#import "LyricCardPicker.h"
#import "SongLanguage.h"
#import "SGRSingButton.h"
#import "Shared/Sing/Sing.h"
#import "Shared/LyricsSources/LyricsSources.h"
#import "Shared/LyricsPiP/LyricsPiP.h"
#import "Shared/LyricsTranslation/LyricsTranslation.h"
#import "AutoTranslation.h"
#import "TranslationStatusView.h"
#import "Settings/SGPageStyle.h"
#import "Shared/Player/PlayerEvents.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Player/SpeedPitch.h"
#import "Shared/Haptics/Haptics.h"
#import "Redesigned/Kit/SGRGlass.h"
#import "Redesigned/Kit/SGRTokens.h"

// The size of the words and the room between lines are the Lyrics page's (LyricsLook.h). The lines stand the Music
// app's 32 pt in from the sides, as the player's title and bar do (Redesigned/Player/Player.h, SGRPlayerSideMargin).
static const CGFloat kMargin = 32;
static const CGFloat kDimScale = 0.97;
static const CGFloat kAnchor = 0.28;   // where the sung line rests, as a share of the height
// A tapped line flashes a plate behind it, the Music app's line highlight (white at 0.08, corners of 16, the
// plate 16 pt out from the line): it comes
// up at once and fades as the line glides to the anchor. It is the line's own box grown by the margin, as the
// Music app's is, so in a song for two voices it is as narrow as the line is.
static const CGFloat kTapPlateAlpha = 0.08, kTapPlateRadius = 16, kTapPlateOut = 16, kTapPlateOutY = 8;
static const NSTimeInterval kTapPlateHold = 0.12, kTapPlateFade = 0.45;
// A song for two voices sets each line in this share of the width, against its voice's side, as the Music
// app's are, so the two sides stand apart and a line's plate stops short of the far edge.
static const CGFloat kVocalGroupShare = 0.85;
static const CGFloat kEdgeFade = 0.1;  // the lines fade out over this share at the top and bottom
// The Music app's, scaled by the Lyrics page's blur: no line next to what is sung is sharp. A line coming up is
// blurred by one more than its distance and a line gone by by two more, up to kMaxBlur, the radius its lyrics view
// holds every line under; the steps were measured off its
// player (2026-11-25).
static const CGFloat kBlurAhead = 1, kBlurBehind = 2, kMaxBlur = 4;
static const NSInteger kBackingRevealLead = 300, kBackingCollapseHold = 500, kBackingFallbackDuration = 1000; // ms
// The line naming the source, under the lyrics, which fade out above it and the buttons beside it. It
// wraps onto a second line rather than run under the buttons beside it, and a tap this far around it
// opens the pages it links to.
static const CGFloat kCreditSize = 12, kCreditGap = 12, kCreditSlop = 8;
// The button for the pronunciation and the translation, in the bottom leading corner as Apple Music
// has it, and the gap between it and the credit beside it. The translate glyph is half again as wide as the
// mic's across from it, so it is drawn smaller to weigh the same: 14 pt is about the mic's 17 pt in area.
static const CGFloat kExtrasSide = 44, kExtrasBottom = 12, kExtrasGlyph = 14;
// In the player, the Music app's: its translation button and Sing's slider are 38 pt across and stand 32 pt over the
// bottom of its lyrics view, as measured on its player.
static const CGFloat kPlayerExtrasSide = 38, kPlayerExtrasBottom = 32;
static char kExtrasGlassKey;
static const NSTimeInterval kRestyleFade = 0.3;
// Furigana at a third of the words' size, as print sets them over kanji; a cultural note at the size of a third line.
static const CGFloat kFuriganaShare = 0.36, kNoteShare = 0.48;
static const NSTimeInterval kAwakeAfterPause = 5;   // Keep screen on lets the screen lock this long into a pause   // the lines crossfading to a new style
static const NSTimeInterval kBrowseHold = 3;   // after scrolling by hand, how long until it follows the song again
static const double kClockSnapMs = 250, kClockPull = 0.08;
// After a tap seeks to a line, the clock holds at it until the player reports a position this near it,
// or for this long at the most: the player takes a few frames to report a seek.
static const double kSeekNearMs = 500;
static const CFTimeInterval kSeekWait = 1.5;
// Lines get views this far outside the visible part, in screen heights: half a screen above it
// and below, and a quarter more before a view is let go. Every view held is one more for the window
// to take in and let go when the lyrics come up; a line comes into view about once in three seconds,
// and a page flung by hand fills in at a few lines a frame.
static const CGFloat kSightBehind = 0.5, kSightAhead = 0.5, kSightSlack = 0.25;
// How many line views are made in one frame: the rest follow on the next, nearest the sung line first.
static const NSUInteger kLinesPerFrame = 4;
static const NSTimeInterval kTransitionSlack = 0.05;   // after the player's animation, before the link is back

// Two voices can sing at once, rarely more; past this many, the latest ones wait their turn.
enum { kMostSung = 6 };
// A pause in the singing this long is an instrumental break, and three dots hold its place: from the
// end of the last line sung before it to the start of the next, or from the top of the song to the
// first line. BiniLyrics' web player, which copies Apple Music's, draws them from seven seconds.
static const NSInteger kBreakMinMs = 7000;
// A position that has not moved for this long is a paused player, not two frames between readings.
static const CFTimeInterval kStillFor = 0.1;
// How long after the last thing set moving the page's link drops its rate: past the longest placement
// (0.3 s of delay and a 0.7 s spring) and a sung line's 0.9 s sink.
static const CFTimeInterval kCalmAfter = 1.5;

// Posted on main, with the track, as a song's line corrections change: every page showing that song shows them.
static NSNotificationName const SGRLineCorrectionsDidChangeNotification = @"SGRLineCorrectionsDidChange";

#pragma mark - the page

typedef struct {
    NSInteger ms, line;
    BOOL start, audible;
} SGRVoiceEvent;

typedef struct {
    double ms;
    NSInteger last, sung[kMostSung];
    NSUInteger count;
} SGRVoiceBoundary;

static int compareVoiceEvents(const void *a, const void *b) {
    NSInteger x = ((const SGRVoiceEvent *)a)->ms, y = ((const SGRVoiceEvent *)b)->ms;
    return (x > y) - (x < y);
}

// A pause long enough for the dots, and the line after it.
typedef struct {
    NSInteger start, end;
} SGRKaraokeBreak;

@interface SGRCreditLabel : UILabel
@property (nonatomic, copy) BOOL (^activate)(void);
@end
@implementation SGRCreditLabel
- (BOOL)accessibilityActivate { return self.activate ? self.activate() : NO; }
@end

@interface SGRKaraokeView () <UIScrollViewDelegate, SGPlayerStateObserver, UIEditMenuInteractionDelegate, UIGestureRecognizerDelegate>
@end

@implementation SGRKaraokeView {
    UIScrollView *_scroll;
    UITapGestureRecognizer *_tap;
    BOOL _browsing;
    // The anchor and the open break as they were when the page was taken by hand, which the stack keeps to
    // until it follows the song again (topOfLine:).
    CGFloat _browseAnchor;
    NSInteger _browseBreak;
    NSIndexSet *_browseRevealed, *_revealedBackings;
    double _backingFrom, _backingUntil;
    BOOL _progressiveBacking;
    CADisplayLink *_link;
    NSTimer *_boundaryWake;      // instead of polling when an advancing clock has a known static interval
    NSTimer *_plainRelease;      // the one screen-awake deadline of a stationary sheet
    BOOL _holdingAwake;
    BOOL _pendingLayout, _pendingRestyle, _pendingLook, _pendingTranslations, _pendingExtras, _pendingCreditStyle;
    CFTimeInterval _stirredAt;   // when something last set the page moving
    NSString *_track;
    NSArray<SGKaraokeLine *> *_lines;
    // The keeper's last snapshot found equivalent to _lines, so tick compares a snapshot once, not every frame.
    NSArray<SGKaraokeLine *> *_reconciled;
    // The song is placed from its lines' heights alone; views exist for the lines in and near sight.
    NSArray<NSNumber *> *_tops;   // where each line starts in the stack
    NSArray<NSNumber *> *_backingRooms;
    CGFloat _topsGap;
    CGFloat _stackEnd;            // where the last line's gap ends: the credit's place
    NSMutableDictionary<NSNumber *, SGRKaraokeLineView *> *_shown;   // the views there are, by line
    CGFloat _focusTop;            // the top of the line the stack is arranged around
    CGFloat _sightOffset, _sightFocus;   // what the views in sight were last chosen for
    NSUInteger _sightArrangement;
    NSUInteger _build;   // counts the songs and widths measured, so a measurement that is late is dropped
    UIFont *_font;
    // What is sung now. Most of the time one line, the one at the anchor; where voices overlap, every
    // line being sung, the stack arranged around the one that began first; through a break, none,
    // and the dots at the anchor with the line after them just below.
    SGRVoiceBoundary *_boundaries;
    NSUInteger _boundaryCount, _cursor;
    SGRKaraokeBreak *_breaks;
    NSInteger _sung[kMostSung];
    NSUInteger _sungCount;
    NSMutableIndexSet *_staleSung;
    BOOL _syncingSung;
    NSInteger _focus;       // the line the stack is arranged around, -1 before the first
    NSInteger _openBreak;   // the line the open break comes before, -1 while no break is open
    NSUInteger _arrangement;   // counts the changes to the three above, for the views in sight
    SGRKaraokeBreakView *_dots;
    NSInteger _dotsLine;   // the line the break the dots are timed for comes before
    CFTimeInterval _stillSince;   // when the position stopped moving, 0 while it moves
    SGRKaraokeStyle *_style;   // how the lines were laid out
    BOOL _hasSpoken, _hasTranslation;   // whether the song has any line with either
    BOOL _hasNotes;   // whether any line has a cultural note
    BOOL _untranslated;   // whether a line with words has no translation, which a translator can fill in
    BOOL _autoQueued;
    BOOL _madeTranslation;   // whether a line shows a translation made here, which the menu can make again or remove
    BOOL _foreign;        // whether the song is in a language other than the one translations are asked in
    BOOL _languageReady;
    NSUInteger _languageRequest;
    NSString *_detectedLanguage;
    UIView *_extrasBox;   // the Kit's glass and _extras over it, which holds none, so its alpha can fade
    UIButton *_extras;
    NSString *_extrasGlyph;   // the glyph _extras shows: translate while it has languages to offer, else ellipsis
    NSArray<SGKaraokeLine *> *_asking;        // the lines an AI service is writing pronunciations or notes for
    SGRSingButton *_sing;   // across from _extras
    UIView *_statusBox;     // between the two: automatic translation's note, faded with the extras
    SGRTranslationStatusView *_status;
    UIButton *_loadFailure;
    CGFloat _builtWidth, _placedHeight;
    NSArray<SGKaraokeLine *> *_voicesOf;   // the lines _twoVoices was settled for
    BOOL _twoVoices;
    BOOL _showing;
    BOOL _detached, _restoringRows;
    SGKaraokeLine *_detachedAnchor;
    CGFloat _detachedAnchorY;
    CAGradientLayer *_fade;
    SGRCreditLabel *_credit;
    NSString *_creditSource;   // the source the credit was settled on, nil until the lyrics name one
    NSArray<SGLyricsLink *> *_creditLinks;
    CGFloat _fontSize, _margin, _lineGap, _blurScale, _maxBlur;
    BOOL _crediting;   // Show source, read once: the page asks for the source on every frame until it has one
    double _clock;
    NSInteger _reported;
    CFTimeInterval _clockTime;
    NSInteger _seekTo;      // the line a tap seeked to, held by the clock until the player reports it
    CFTimeInterval _seekAt;   // when, 0 while no seek is waiting
    BOOL _sweepsEstimates;   // the Lyrics page's "Simulate word-by-word timing", read again as it changes
    BOOL _plain;             // the song has no timing at all: every line lit, nothing follows the clock
    NSArray<SGKaraokeLine *> *_sample;   // the preview's lines, nil for the player's
    NSInteger _sampleLength;
    CFTimeInterval _sampleEpoch;
    NSDictionary<NSNumber *, NSArray<SGLyricsMeaning *> *> *_meanings;   // Genius's, by line
    NSUInteger _meaningsAsked;
    UIEditMenuInteraction *_editMenu;   // a held line's Copy, Share and Meaning
    NSUInteger _translationPage;
    UIAlertController *_translationAlert;
    __weak UIView *_alertCover;
    NSString *_coverKey;
    SGRKaraokeLineView *_heldLine;   // the line the menu that is up was opened on
    id<NSCopying> _heldKey;   // that menu's configuration's identifier: its dismissal is the one that lets the line go
    // The stored corrections of _correctionsTrack's lines, by line, read for _correctionsOf (corrections).
    NSArray<SGKaraokeLine *> *_correctionsOf;
    NSString *_correctionsTrack;
    NSArray<NSString *> *_correctionKeys;
    NSDictionary<NSNumber *, NSString *> *_corrections;
    // The words made for each corrected line, by line and correction, so every copy of it shares the words the
    // layout's extras are kept under (line:correctedTo:).
    NSMapTable<SGKaraokeLine *, NSDictionary<NSString *, SGKaraokeLine *> *> *_correctedRuns;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.hidden = YES;
    _focus = _openBreak = -1;
    _progressiveBacking = SGFlag(SGRKeyLyricsProgressiveBacking, NO);
    _margin = kMargin;
    [self takeLook];
    _shown = [NSMutableDictionary dictionary];
    _staleSung = [NSMutableIndexSet indexSet];
    _sightArrangement = NSUIntegerMax;
    SGAddPlayerStateObserver(self);
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(sheetChanged:) name:SGKaraokeLinesKeptNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(correctionsChanged:) name:SGRLineCorrectionsDidChangeNotification object:nil];
    _correctedRuns = [NSMapTable weakToStrongObjectsMapTable];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(awakeSettingChanged) name:SGRKeyLyricsKeepAwake object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(frameRateChanged) name:SGRKeyLyricsFullRate object:nil];
    _fade = [CAGradientLayer layer];
    _fade.colors = @[(id)UIColor.clearColor.CGColor, (id)UIColor.whiteColor.CGColor,
                     (id)UIColor.whiteColor.CGColor, (id)UIColor.clearColor.CGColor, (id)UIColor.clearColor.CGColor];
    _fade.locations = @[@0, @(kEdgeFade), @(1 - kEdgeFade), @1, @1];
    _scroll = [[UIScrollView alloc] initWithFrame:self.bounds];
    _scroll.layer.mask = _fade;
    _scroll.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _scroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    _scroll.showsVerticalScrollIndicator = NO;
    _scroll.alwaysBounceVertical = YES;
    _scroll.scrollsToTop = NO;
    _scroll.delegate = self;
    [self addSubview:_scroll];
    _credit = [[SGRCreditLabel alloc] initWithFrame:CGRectZero];
    [self refreshCreditStyle];
    _credit.adjustsFontForContentSizeCategory = YES;
    _credit.hidden = YES;
    _credit.numberOfLines = 2;
    _crediting = SGFlag(SGKeyLyricsCredit, NO);
    _sweepsEstimates = SGFlag(SGKeyLyricsSimulateWords, NO);
    [_scroll addSubview:_credit];
    __weak SGRKaraokeView *weakSelf = self;
    _credit.activate = ^BOOL {
        SGRKaraokeView *page = weakSelf;
        if (!page || !page->_creditLinks.count) return NO;
        SGLyricsOpenCreditLinks(page->_creditLinks, page->_credit);
        return YES;
    };
    for (NSNotificationName name in @[UIContentSizeCategoryDidChangeNotification, UIAccessibilityDarkerSystemColorsStatusDidChangeNotification])
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(creditStyleChanged) name:name object:nil];
    _sing = [SGRSingButton new];
    _sing.hidden = !SGSingButtonShown();
    [self addSubview:_sing];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(singButtonChanged) name:SGSingButtonDidChangeNotification object:nil];
    _statusBox = [[UIView alloc] initWithFrame:CGRectZero];
    _status = [[SGRTranslationStatusView alloc] initWithFrame:CGRectZero];
    _status.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    __weak SGRKaraokeView *weakStatusOwner = self;
    _status.retry = ^(NSString *track, NSString *language) { [weakStatusOwner retryTranslationOf:track language:language]; };
    [_statusBox addSubview:_status];
    [self addSubview:_statusBox];
    _loadFailure = [UIButton buttonWithType:UIButtonTypeSystem];
    [_loadFailure setTitle:SGL(@"settings.lyrics.load_failed", @"Couldn't load lyrics · Retry") forState:UIControlStateNormal];
    _loadFailure.titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    _loadFailure.titleLabel.adjustsFontForContentSizeCategory = YES;
    _loadFailure.titleLabel.numberOfLines = 0;
    _loadFailure.titleLabel.textAlignment = NSTextAlignmentCenter;
    _loadFailure.tintColor = UIColor.whiteColor;
    _loadFailure.hidden = YES;
    [_loadFailure addTarget:self action:@selector(retryLyrics) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_loadFailure];
    // A snapshot changed: the note is drawn again, and nothing is asked of any translator from here.
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(translationProgressChanged:) name:SGRAutoTranslationProgressDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(wordTimingChanged) name:SGLyricsWordTimingDidChangeNotification object:nil];
    if (SGRedesignedUI() && SGLyricsPiPEnabled())
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(offerExtras) name:SGLyricsPiPDidChangeNotification object:nil];
    _tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapped:)];
    _tap.delegate = self;
    [self addGestureRecognizer:_tap];
    [self addGestureRecognizer:[[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(held:)]];
    _editMenu = [[UIEditMenuInteraction alloc] initWithDelegate:self];
    [self addInteraction:_editMenu];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(playerTransitionChanged:) name:SGPlayerTransitionNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(playerTransitionChanged:) name:SGPlayerTransitionEndedNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(restyle) name:SGRLyricsTextDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(restyle) name:SGLyricsRomanisedDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(translationsChanged) name:SGLyricsTranslationsDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(autoTranslationSettingsChanged) name:SGRAutoTranslationDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(aiResultsChanged:) name:SGLyricsAIResultDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(translationDidChange:) name:SGRTranslationNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(sourceChosen:) name:SGLyricsSourceChosenNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(lookChanged) name:SGRLyricsLookDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(restyle) name:SGRLyricsStyleDidChangeNotification object:nil];
    // The menu says the song's offsets and whether its lyrics were picked by hand.
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(offerExtras) name:SGLyricsOffsetsDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(stir) name:SGLyricsOffsetsDidChangeNotification object:nil];
    for (NSNotificationName name in @[SGPlayerSpeedDidChangeNotification, SGSingChangedNotification])
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(playbackClockChanged:) name:name object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(stir) name:UIAccessibilityReduceMotionStatusDidChangeNotification object:nil];
    // A translator switched on or off on the Lyrics page leaves or joins the menu.
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(offerExtras) name:SGLyricsTranslationServiceSettingsDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(pinChanged:) name:SGLyricsPinDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(pinChanged:) name:SGLyricsDidReloadNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(translationsChanged) name:SGLyricsLanguageDidChangeNotification object:nil];
    // A locked phone or inactive scene leaves the card in its window, so the link and layout gate
    // on the host view's own foreground-active scene and app activity.
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(sceneActivityChanged:) name:SGSceneActivityDidChangeNotification object:nil];
    return self;
}

// Lyrics picked by hand for the song shown, the pick taken off, or the song's lyrics asked for again: its lines
// go, and the ones kept for it next are built the way a new song's are.
- (void)pinChanged:(NSNotification *)note {
    if (_sample || ![note.object isEqual:_track]) return;
    [self dropLines];
}

// Karaoke's settings switched the mic off or on: hidden at once, Karaoke itself as it was.
- (void)singButtonChanged {
    _sing.hidden = !SGSingButtonShown();
    if (!SGViewForegroundActive(self)) {
        _pendingLayout = YES;
        return;
    }
    [self setNeedsLayout];   // the translation note takes the mic's room while it is gone
}

- (void)refreshCreditStyle {
    _credit.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleCaption1]
        scaledFontForFont:[UIFont systemFontOfSize:kCreditSize weight:UIFontWeightSemibold] maximumPointSize:17];
    _credit.textColor = SGRSecondary();
}

- (void)creditStyleChanged {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!SGViewForegroundActive(self)) {
            self->_pendingCreditStyle = YES;
            self->_pendingLayout = YES;
            return;
        }
        [self refreshCreditStyle];
        [self setNeedsLayout];
    });
}

- (instancetype)initWithSampleLines:(NSArray<SGKaraokeLine *> *)lines length:(NSInteger)length {
    if (!(self = [self initWithFrame:CGRectZero])) return nil;
    _sample = lines;
    _sampleLength = MAX(length, 1);
    _sampleEpoch = CACurrentMediaTime();
    _crediting = NO;
    [_sing removeFromSuperview];
    _sing = nil;
    [_statusBox removeFromSuperview];
    _statusBox = nil;
    _status = nil;
    self.userInteractionEnabled = NO;
    self.accessibilityElementsHidden = YES;   // a picture of the setting, with nothing to read or do
    return self;
}

- (void)setSampleStyleIdentifier:(NSString *)identifier {
    if (!_sample || [_sampleStyleIdentifier isEqualToString:identifier]) return;
    _sampleStyleIdentifier = [identifier copy];
    [self restyle];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [self stopWatchingTranslationCover];
    if (_holdingAwake) SGRLyricsHoldAwake(self, NO);
    free(_boundaries);
    free(_breaks);
}

// The Lyrics page's look: the size and the room are the lines' layout, the blur their placing, the glow
// and the wave every held word's, so a change is the song measured again in it and crossfaded over.
- (void)takeLook {
    SGRLyricsLook look = SGRLyricsLookNow();
    // The size chosen for the place the view shows in, the look's own until one is.
    CGFloat share = SGRLyricsSizeShare(_sizePlace);
    _fontSize = share == 1 ? look.size : round(look.size * share);
    _lineGap = look.spacing;
    _blurScale = look.blur;
    _maxBlur = kMaxBlur * look.blur;
    SGRKaraokeSetWordScales(look.glow, look.wave);
}

// A view without lines yet takes the place's size into the font its first build makes.
- (void)setSizePlace:(SGRLyricsPlace)sizePlace {
    if (_sizePlace == sizePlace) return;
    _sizePlace = sizePlace;
    if (_lines) [self lookChanged];
    else [self takeLook];
}

- (void)applyPendingLook {
    if (!_pendingLook) return;
    _pendingLook = NO;
    [self takeLook];
    _font = [UIFont systemFontOfSize:_fontSize weight:UIFontWeightBold];
    [_dots removeFromSuperview];   // made again in the new font, at the next frame with a break open
    _dots = nil;
}

- (void)lookChanged {
    if (!SGViewForegroundActive(self)) {
        _pendingLook = YES;
        _pendingRestyle = YES;
        return;
    }
    _pendingLook = NO;
    [self takeLook];
    _font = [UIFont systemFontOfSize:_fontSize weight:UIFontWeightBold];
    [_dots removeFromSuperview];   // made again in the new font, at the next frame with a break open
    _dots = nil;
    [self restyle];
}

// The preview's lines on its own clock, round and round; everything else the player's, less the
// Lyrics page's Delay (below 0 for the first moments of a song with one).
- (NSInteger)positionMs {
    if (!_sample) {
        NSInteger ms = SGKaraokePositionMs();
        return ms < 0 ? ms : ms - SGKaraokeDelayMs();
    }
    return (NSInteger)fmod((CACurrentMediaTime() - _sampleEpoch) * 1000, _sampleLength);
}

- (NSArray<SGKaraokeLine *> *)linesFor:(NSString *)track {
    return _sample ?: SGKaraokeLinesForTrack(track);
}

static BOOL cornerControlShown(UIView *view) {
    return view.superview && !view.hidden && view.userInteractionEnabled;
}

- (void)tapped:(UITapGestureRecognizer *)tap {
    [self stir];
    if (cornerControlShown(_extrasBox) && CGRectContainsPoint(_extrasBox.frame, [tap locationInView:self])) return;
    if (_status.showsNote && _statusBox.userInteractionEnabled && CGRectContainsPoint(_statusBox.frame, [tap locationInView:self])) return;
    if (cornerControlShown(_sing) && [_sing pointInside:[tap locationInView:_sing] withEvent:nil]) return;
    if (_creditLinks.count && !_credit.hidden
        && CGRectContainsPoint(CGRectInset(_credit.frame, -kCreditSlop, -MAX(kCreditSlop, (44 - _credit.frame.size.height) / 2)),
                               [tap locationInView:_scroll])) {
        SGLyricsOpenCreditLinks(_creditLinks, _credit);
        return;
    }
    CGPoint point = [self displayedScrollPoint:tap];
    for (SGRKaraokeLineView *view in _shown.allValues) {
        CGRect target = view.bubbleTarget;
        if (CGRectIsNull(target)) continue;
        CALayer *layer = view.layer.presentationLayer ?: view.layer;
        if (!CGRectContainsPoint(target, [layer convertPoint:point fromLayer:layer.superlayer])) continue;
        [self explainLine:view];
        return;
    }
    if (_plain) return;   // a line with no time has nowhere to seek to
    SGRKaraokeLineView *view = [self lineUnder:point];
    if (!view) return;
    [self flashPlateBehind:view];
    [self seekToLine:view.line];
}

// The plate is the line's own sublayer, under its words, so it rides the glide to the anchor with it.
- (void)flashPlateBehind:(SGRKaraokeLineView *)view {
    CALayer *plate = [CALayer layer];
    plate.frame = CGRectInset(view.bounds, -kTapPlateOut, -kTapPlateOutY);
    plate.cornerRadius = kTapPlateRadius;
    plate.cornerCurve = kCACornerCurveContinuous;
    plate.backgroundColor = [UIColor colorWithWhite:1 alpha:kTapPlateAlpha].CGColor;
    plate.opacity = 0;
    [view.layer insertSublayer:plate atIndex:0];
    CAKeyframeAnimation *flash = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
    NSTimeInterval total = kTapPlateHold + kTapPlateFade;
    flash.values = @[@1, @1, @0];
    flash.keyTimes = @[@0, @(kTapPlateHold / total), @1];
    flash.duration = total;
    flash.timingFunctions = @[[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear],
                              [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut]];
    [CATransaction begin];
    [CATransaction setCompletionBlock:^{ [plate removeFromSuperlayer]; }];
    [plate addAnimation:flash forKey:@"flash"];
    [CATransaction commit];
}

- (BOOL)untimed { return _plain; }

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer shouldReceiveTouch:(UITouch *)touch {
    if (recognizer == _tap && self.tapYieldsToHost && self.tapYieldsToHost(touch)) return NO;
    return YES;
}

// A tap on a line, or VoiceOver activating it.
- (void)seekToLine:(SGKaraokeLine *)line {
    // The line shows Delay later than the song, so its sound is that much past its start.
    NSInteger delay = SGKaraokeDelayMs();
    SGLog(@"lyrics: tapped the line at %ld-%ld ms, the clock at %.0f ms, %ld ms of delay", (long)line.start, (long)line.end, _clock, (long)delay);
    SGKaraokeSeek(line.start + delay);
    SGPlayFeedback(SGFeedbackSkip);
    [self glideTo:line.start];
}

- (void)held:(UILongPressGestureRecognizer *)hold {
    [self stir];
    // Changed and Ended carry on with the line the press opened the menu on: the menu keeps its anchor until it is
    // dismissed, not until the finger moves.
    if (hold.state != UIGestureRecognizerStateBegan || _sample) return;   // a preview is a picture of the page
    // The page's own controls take their own touches; a press behind them gets no menu of a line's.
    CGPoint point = [hold locationInView:self];
    SGRKaraokeLineView *view = nil;
    if (!(cornerControlShown(_extrasBox) && CGRectContainsPoint(_extrasBox.frame, point))
        && !(_status.showsNote && _statusBox.userInteractionEnabled && CGRectContainsPoint(_statusBox.frame, point))
        && !(cornerControlShown(_sing) && [_sing pointInside:[hold locationInView:_sing] withEvent:nil]))
        view = [self lineUnder:[self displayedScrollPoint:hold]];
    if (!view || !heldLineText(view.line).length) {
        // A press that offers nothing of its own takes the last menu away rather than leaving it on that line.
        [self letGoOfHeldLine];
        return;
    }
    // The line is held under this menu's own identifier: a press while this menu is up presents another one, which
    // UIKit does after telling the delegate this one is gone, and that dismissal is not the new line's to answer.
    NSString *key = [[NSUUID UUID] UUIDString];
    _heldLine = view;
    _heldKey = key;
    SGPlayFeedback(SGFeedbackGrab);
    UIEditMenuConfiguration *configuration = [UIEditMenuConfiguration configurationWithIdentifier:key
        sourcePoint:[self convertPoint:[hold locationInView:_scroll] fromView:_scroll]];
    configuration.preferredArrowDirection = UIEditMenuArrowDirectionAutomatic;
    [_editMenu presentEditMenuWithConfiguration:configuration];
}

- (CGPoint)displayedScrollPoint:(UIGestureRecognizer *)gesture {
    CGPoint point = [gesture locationInView:_scroll];
    // UIKit converts to the model bounds even while the scroll is springing home.
    CALayer *shown = _scroll.layer.presentationLayer;
    if (shown) point.y += shown.bounds.origin.y - _scroll.bounds.origin.y;
    return point;
}

// The line whose room a touch in the scroll is in: of the lines whose room holds it, the one it is nearest, so a
// line with nothing to say (an empty one) is the one held and not the line beside it.
- (SGRKaraokeLineView *)lineUnder:(CGPoint)point {
    SGRKaraokeLineView *nearest = nil;
    CGFloat distance = CGFLOAT_MAX;
    for (SGRKaraokeLineView *view in _shown.allValues) {
        CALayer *layer = view.layer.presentationLayer ?: view.layer;
        CGRect frame = layer.frame;
        if (!CGRectContainsPoint(CGRectInset(frame, -_margin, -_topsGap / 2), point)) continue;
        CGFloat away = fabs(CGRectGetMidY(frame) - point.y);
        if (away >= distance) continue;
        nearest = view;
        distance = away;
    }
    return nearest;
}

// The meanings of a line, nil for one Genius has not explained.
- (NSArray<SGLyricsMeaning *> *)meaningsOf:(SGRKaraokeLineView *)view {
    NSNumber *index = [_shown allKeysForObject:view].firstObject;
    return index ? _meanings[index] : nil;
}

- (void)explainLine:(SGRKaraokeLineView *)view {
    NSArray<SGLyricsMeaning *> *meanings = [self meaningsOf:view];
    if (!meanings.count) return;
    SGPlayFeedback(SGFeedbackSkip);
    SGRShowMeaningsRedactingQuote(SGKaraokeLineText(view.line), meanings, view.corrected);
}

#pragma mark - the held line's menu

NSString *SGRLyricsShareText(NSString *line, NSString *title, NSString *artist, NSString *trackID, BOOL playing) {
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    if (line.length) [lines addObject:line];
    if (title.length) [lines addObject:artist.length ? [NSString stringWithFormat:@"\u2014 %@ \u00B7 %@", title, artist]
                                                     : [NSString stringWithFormat:@"\u2014 %@", title]];
    // The link goes with the song it names: an episode's, a podcast's or a local file's has none of its own here.
    if (playing && [trackID hasPrefix:@"spotify:track:"]) {
        [lines addObject:[@"https://open.spotify.com/track/" stringByAppendingString:[trackID substringFromIndex:@"spotify:track:".length]]];
    }
    return [lines componentsJoinedByString:@"\n"];
}

// Copy, Share, Share as Card, Edit and, where the line has one already, Meaning: the system's edit menu on the held
// line, and the same as VoiceOver's actions on the line (markMeaning:). Nothing here asks any source for anything.
- (UIMenu *)editMenuInteraction:(UIEditMenuInteraction *)interaction menuForConfiguration:(UIEditMenuConfiguration *)configuration
                suggestedActions:(NSArray<UIMenuElement *> *)suggestedActions {
    SGRKaraokeLineView *view = [self lineOfConfiguration:configuration];
    NSString *text = view ? heldLineText(view.line) : nil;
    if (!text.length) return [UIMenu menuWithChildren:@[]];
    NSMutableArray<UIMenuElement *> *items = [NSMutableArray array];
    NSArray<SGLyricsMeaning *> *meanings = [self meaningsOf:view];
    if (meanings.count) {
        BOOL redact = view.corrected;
        [items addObject:[UIAction actionWithTitle:SGL(@"settings.lyrics.hold.meaning", @"Meaning") image:nil identifier:nil
                                           handler:^(UIAction *action) { SGRShowMeaningsRedactingQuote(text, meanings, redact); }]];
    }
    [items addObject:[UIAction actionWithTitle:SGL(@"settings.lyrics.hold.copy", @"Copy") image:nil identifier:nil
                                       handler:^(UIAction *action) { [self copyLine:text]; }]];
    __weak SGRKaraokeView *weakSelf = self;
    [items addObject:[UIAction actionWithTitle:SGL(@"settings.lyrics.hold.share", @"Share") image:nil identifier:nil
                                       handler:^(UIAction *action) { [weakSelf shareLine:text from:view]; }]];
    [items addObject:[UIAction actionWithTitle:SGL(@"settings.lyrics.hold.card", @"Share as Card") image:nil identifier:nil
                                       handler:^(UIAction *action) { [weakSelf shareCardFrom:view]; }]];
    [items addObject:[UIAction actionWithTitle:SGL(@"settings.lyrics.hold.edit", @"Edit") image:nil identifier:nil
                                       handler:^(UIAction *action) { [weakSelf editLine:view]; }]];
    return [UIMenu menuWithChildren:items];
}

- (CGRect)editMenuInteraction:(UIEditMenuInteraction *)interaction targetRectForConfiguration:(UIEditMenuConfiguration *)configuration {
    SGRKaraokeLineView *view = [self lineOfConfiguration:configuration];
    if (!view || view.superview != _scroll) return CGRectNull;
    return [view convertRect:view.bounds toView:self];
}

// The line a configuration is for: the held line, while the configuration is the held line's own menu's. Anything
// else has no line here, so a menu left over from before cannot answer for the one that replaced it.
- (SGRKaraokeLineView *)lineOfConfiguration:(UIEditMenuConfiguration *)configuration {
    return [self configurationIsHeld:configuration] ? _heldLine : nil;
}

// Whether a configuration is the held line's own menu's: its dismissal is the one that lets the line go, and it is
// the only one that offers the line's items and anchor.
- (BOOL)configurationIsHeld:(UIEditMenuConfiguration *)configuration {
    id key = configuration.identifier;
    return _heldKey != nil && (key == _heldKey || [(NSObject *)key isEqual:_heldKey]);
}

// The line is held for as long as its menu is up, its Changed and Ended included; it is let go with that menu, and
// with its own view when that goes (letGoOfLineView:). A menu replaced by another one goes too, and says so here
// before the new one is presented: only the menu that is the held line's own can let it go.
- (void)editMenuInteraction:(UIEditMenuInteraction *)interaction willDismissMenuForConfiguration:(UIEditMenuConfiguration *)configuration
                   animator:(id<UIEditMenuInteractionAnimating>)animator {
    if ([self configurationIsHeld:configuration]) {
        _heldLine = nil;
        _heldKey = nil;
    }
}

// The line's own words, and nothing else: no translation, pronunciation, title or artist.
- (void)copyLine:(NSString *)text {
    if (!text.length) return;
    UIPasteboard.generalPasteboard.string = text;
    SGLog(@"lyrics: copied the held line");
}

// What a shared line says: the line, then the song on the line after it, and the song's public link under that
// while the lines shown are the playing track's own and it is not a local file's.
- (void)shareLine:(NSString *)text from:(UIView *)view {
    if (!text.length) return;
    SPTPlayerTrack *song = SGKaraokeTrackFor(_track);
    NSString *body = SGRLyricsShareText(text, song.trackTitle, song.artistName, _track,
                                       [SGKaraokePlayingTrack() isEqualToString:_track]);
    UIViewController *top = SGTopController();
    if (!top) return;
    UIActivityViewController *sheet = [[UIActivityViewController alloc] initWithActivityItems:@[body] applicationActivities:nil];
    sheet.popoverPresentationController.sourceView = self;
    sheet.popoverPresentationController.sourceRect = view && view.superview ? [view convertRect:view.bounds toView:self]
                                                                          : CGRectMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds), 1, 1);
    SGPresentDark(sheet);
    [top presentViewController:sheet animated:YES completion:nil];
    SGLog(@"lyrics: shared the held line");
}

// A lyric card, the held line picked already: every line with something to say goes to the picker
// (LyricCardPicker.h) with the side it reads from and its pronunciation, the source's or else the reading in the
// alphabet the Lyrics page chose, whether or not the page shows it now. Readings are made off the main thread, as
// the layout's are; the card starts with them shown while the page shows them.
- (void)shareCardFrom:(SGRKaraokeLineView *)view {
    NSNumber *index = view ? [_shown allKeysForObject:view].firstObject : nil;
    if (!index || !heldLineText(view.line).length) return;
    NSUInteger heldIndex = index.unsignedIntegerValue;
    NSDictionary<NSNumber *, NSString *> *corrections = [[self corrections] copy];
    NSArray<SGKaraokeLine *> *lines = SGRKaraokeLayoutSnapshots([self shownLines]);
    NSString *track = _track;
    BOOL japanese = [[self songLanguage] isEqual:@"ja"];
    BOOL hangul = SGFlag(SGKeyLyricsPronunciationHangul, NO), hiragana = SGFlag(SGKeyLyricsJapaneseKana, NO);
    BOOL shown = _style.pronunciation != nil;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray<SGRLyricCardLine *> *cards = [NSMutableArray array];
        NSUInteger picked = NSNotFound;
        for (NSUInteger i = 0; i < lines.count; i++) {
            SGKaraokeLine *line = lines[i];
            NSString *text = heldLineText(line);
            if (!text.length) continue;
            if (i == heldIndex) picked = cards.count;
            SGKaraokeLine *spoken = line.pronunciation ?: SGLyricsPrepareExtras(line, japanese, hangul, hiragana, YES, NO).pronunciation;
            NSString *reading = spoken ? SGKaraokeLineText(spoken) : nil;
            SGRLyricCardLine *card = [SGRLyricCardLine new];
            card.text = text;
            card.pronunciation = reading.length && ![SGLyricsBareText(reading) isEqualToString:SGLyricsBareText(text)] ? reading : nil;
            card.rightToLeft = SGRKaraokeReadsRightToLeft(text);
            card.redactsDiagnosticText = corrections[@(i)] != nil;
            [cards addObject:card];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            SGLog(@"lyrics: a lyric card of %lu lines to pick from", (unsigned long)cards.count);
            SGRPresentLyricCardPicker(cards, picked, shown, track);
        });
    });
}

#pragma mark - lines corrected by hand

// Which line of a song a correction is for: its start, its words as the source has them, and how many lines before it
// share both, so a line repeated in lyrics with no timing, where every start is 0, is told apart from its repeats.
static NSArray<NSString *> *correctionKeys(NSArray<SGKaraokeLine *> *lines) {
    NSCountedSet<NSString *> *seen = [NSCountedSet set];
    NSMutableArray<NSString *> *keys = [NSMutableArray arrayWithCapacity:lines.count];
    for (SGKaraokeLine *line in lines) {
        NSString *said = [NSString stringWithFormat:@"%ld|%@", (long)line.start, SGKaraokeLineText(line) ?: @""];
        [keys addObject:[NSString stringWithFormat:@"%@|%lu", said, (unsigned long)[seen countForObject:said]]];
        [seen addObject:said];
    }
    return keys;
}

static NSDictionary<NSString *, NSString *> *storedCorrections(NSString *track) {
    if (!track.length) return nil;
    id stored = [NSUserDefaults.standardUserDefaults dictionaryForKey:SGRKeyLyricsLineCorrections][track];
    return [stored isKindOfClass:NSDictionary.class] ? stored : nil;
}

// What a typed correction keeps: the text without the space around it; nil where nothing in it could be held, as an
// empty line or a break's mark cannot, since a line showing that would offer no Edit to take it back.
static NSString *correctionText(NSString *typed) {
    return holdableText([typed stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]);
}

// Shows `text` in place of the words of the line `key` names in `track`'s lyrics; nil, or the line's own words, takes
// the correction away.
static void storeCorrection(NSString *track, NSString *key, NSString *original, NSString *text) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSMutableDictionary *all = [[defaults dictionaryForKey:SGRKeyLyricsLineCorrections] mutableCopy] ?: [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSString *> *song = [storedCorrections(track) mutableCopy] ?: [NSMutableDictionary dictionary];
    if (text && ![text isEqualToString:original]) song[key] = text;
    else [song removeObjectForKey:key];
    if (song.count) all[track] = song;
    else [all removeObjectForKey:track];
    if (all.count) [defaults setObject:all forKey:SGRKeyLyricsLineCorrections];
    else [defaults removeObjectForKey:SGRKeyLyricsLineCorrections];
    [NSNotificationCenter.defaultCenter postNotificationName:SGRLineCorrectionsDidChangeNotification object:track];
}

// A correction's words at the line's own times: estimated across the line where it is timed, as a line timed only by
// its start is (KaraokeTiming.m), and untimed where it is not.
static SGKaraokeLine *correctedRun(SGKaraokeLine *line, NSString *text) {
    if (line.timing == SGKaraokeTimingNone) return SGKaraokeStaticLines(@[text]).firstObject;
    return SGKaraokeEstimatedLines(@[@(line.start), @(MAX(line.end, line.start))], @[text, @""]).firstObject;
}

// The stored corrections of the song's lines, by line; nil without any, and for a preview.
- (NSDictionary<NSNumber *, NSString *> *)corrections {
    if (_sample || !_lines) return nil;
    if (_correctionsOf != _lines || !(_correctionsTrack == _track || [_correctionsTrack isEqualToString:_track])) {
        _correctionsOf = _lines;
        _correctionsTrack = _track;
        _correctionKeys = nil;
        NSDictionary<NSString *, NSString *> *stored = storedCorrections(_track);
        NSMutableDictionary<NSNumber *, NSString *> *byLine = stored.count ? [NSMutableDictionary dictionary] : nil;
        NSArray<NSString *> *keys = stored.count ? (_correctionKeys = correctionKeys(_lines)) : nil;
        for (NSUInteger i = 0; i < keys.count; i++) {
            NSString *text = stored[keys[i]];
            if ([text isKindOfClass:NSString.class] && correctionText(text)) byLine[@(i)] = text;
        }
        _corrections = byLine;
    }
    return _corrections;
}

- (NSArray<NSString *> *)correctionKeys {
    if (_sample || !_lines) return nil;
    [self corrections];
    if (!_correctionKeys) _correctionKeys = correctionKeys(_lines);
    return _correctionKeys;
}

// A line as the page shows it: a copy in its correction's words at its own start and end, without the pronunciation
// the source gave its own words; its translation, note and backing stay. A new copy each time, so a translation set
// on the line since is in it, sharing the words made for the correction the first time.
- (SGKaraokeLine *)line:(SGKaraokeLine *)line correctedTo:(NSString *)text {
    SGKaraokeLine *run = [_correctedRuns objectForKey:line][text];
    if (!run) {
        run = correctedRun(line, text);
        [_correctedRuns setObject:@{text: run} forKey:line];
    }
    SGKaraokeLine *copy = [line copy];
    copy.words = run.words;
    copy.timing = run.timing;
    copy.pronunciation = nil;
    copy.pronunciationMade = NO;
    return copy;
}

- (SGKaraokeLine *)shownLine:(NSUInteger)index {
    NSString *text = [self corrections][@(index)];
    return text ? [self line:_lines[index] correctedTo:text] : _lines[index];
}

// _lines as the page lays them out and shows them, each corrected line in its correction's words. Everything that
// leaves the page (translators, Genius, the lyrics kept) is given _lines.
- (NSArray<SGKaraokeLine *> *)shownLines {
    NSDictionary<NSNumber *, NSString *> *corrections = [self corrections];
    if (!corrections.count) return _lines;
    NSMutableArray<SGKaraokeLine *> *shown = [_lines mutableCopy];
    for (NSNumber *index in corrections) shown[index.unsignedIntegerValue] = [self shownLine:index.unsignedIntegerValue];
    return shown;
}

// The held line's words to correct, as the page shows them. The song and the line are settled as the editor opens, so
// a save after the page has moved on still corrects that line of that song and no other.
- (BOOL)editLine:(SGRKaraokeLineView *)view {
    UIViewController *top = SGTopController();
    if (_sample || !view || ![_shown.allValues containsObject:view] || !view.sourceTrack.length ||
        !view.correctionKey.length || !heldLineText(view.line).length || !top) return NO;
    NSString *track = view.sourceTrack, *key = view.correctionKey, *original = view.sourceText;
    NSString *shown = SGKaraokeLineText(view.line);
    BOOL corrected = view.corrected;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:SGL(@"settings.lyrics.hold.edit.title", @"Edit Line")
        message:SGL(@"settings.lyrics.hold.edit.message", @"Changes how this line shows here, for this song only. The lyrics and their files stay as they came.")
        preferredStyle:UIAlertControllerStyleAlert];
    SGPresentDark(alert);
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = shown;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
        SGViewSetRedactsDiagnosticText(field, YES);
    }];
    __weak UITextField *field = alert.textFields.firstObject;
    UIAlertAction *save = [UIAlertAction actionWithTitle:SGL(@"common.save", @"Save") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSString *text = correctionText(field.text);
        if (text) storeCorrection(track, key, original, text);
    }];
    __weak UIAlertAction *weakSave = save;
    [field addAction:[UIAction actionWithHandler:^(UIAction *action) { weakSave.enabled = correctionText(field.text) != nil; }]
    forControlEvents:UIControlEventEditingChanged];
    [alert addAction:[UIAlertAction actionWithTitle:SGL(@"common.cancel", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:save];
    if (corrected) {
        [alert addAction:[UIAlertAction actionWithTitle:SGL(@"settings.lyrics.hold.edit.restore", @"Restore Original")
                                                  style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
            storeCorrection(track, key, original, nil);
        }]];
    }
    alert.preferredAction = save;
    [top presentViewController:alert animated:YES completion:nil];
    return YES;
}

- (void)correctionsChanged:(NSNotification *)note {
    if (_sample || ![note.object isEqual:_track]) return;
    _correctionsOf = nil;
    if (_lines) [self restyle];
}

#pragma mark - Genius's meanings

// Genius is asked once the song's lines are in; lines that change under it are matched again.
- (void)askMeanings {
    _meanings = nil;
    if (_sample) return;
    NSUInteger asked = ++_meaningsAsked;
    NSArray<SGKaraokeLine *> *lines = _lines;
    NSString *track = _track, *language = [self songLanguage] ?: @"";
    __weak SGRKaraokeView *weakSelf = self;
    SGLyricsMeaningsFor(_track, lines, ^(NSDictionary<NSNumber *, NSArray<SGLyricsMeaning *> *> *byLine) {
        SGRKaraokeView *page = weakSelf;
        if (!page || asked != page->_meaningsAsked || lines != page->_lines || ![track isEqual:page->_track] ||
            ![language isEqual:([page songLanguage] ?: @"")]) return;
        page->_meanings = byLine;
        for (NSNumber *key in page->_shown) [page->_shown[key] markMeaning:byLine[key]];
    });
}

#pragma mark - scrolling by hand

// Lines are placed for a content offset of 0, so following the song means scrolling back to 0.
// While the user browses, placement stands still and every line is sharp.
- (void)scrollViewWillBeginDragging:(UIScrollView *)scrollView {
    [self stir];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(followSong) object:nil];
    if (!_browsing) {
        _browseAnchor = [self restingAnchor];
        _browseBreak = _openBreak;
        _browseRevealed = _revealedBackings;
    }
    _browsing = YES;
    if (self.browsingBegan) self.browsingBegan();
    for (SGRKaraokeLineView *view in _shown.allValues) view.blur = 0;
}

- (void)updateExtrasGlass {
    UIView *shape = SGRGlassInside(_extrasBox, &kExtrasGlassKey, _sizePlace == SGRLyricsPlacePlayer ? kPlayerExtrasSide : kExtrasSide);
    SGRGlassBacks(shape, _extras);
    SGRShowGlass(shape, !_extrasHidden);
}

- (void)refreshGlass {
    if (_extrasBox && !_extrasHidden) SGRRefreshGlass(objc_getAssociatedObject(_extrasBox, &kExtrasGlassKey));
    [_sing refreshGlass];
}

// In the caller's animation: the glass dematerializes by its effect and the glyph fades by its alpha, the
// one view of the two with no glass in it.
- (void)setExtrasHidden:(BOOL)hidden {
    [self stir];
    _extrasHidden = hidden;
    if (_extrasBox) {
        [self updateExtrasGlass];
        _extras.alpha = hidden ? 0 : 1;
        _extrasBox.userInteractionEnabled = !hidden;
    }
    _statusBox.alpha = hidden ? 0 : 1;
    _statusBox.userInteractionEnabled = !hidden;
    _sing.tucked = hidden && !_keepsSing;
    [self clearBottomRow];
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    [self stir];    // follow the presentation-layer offset and finish any budgeted rows
    [self showLinesInSight];
}

// The Music app decides on its controls here, by the flick the finger leaves: toward the lines to come hides them, back toward the ones sung brings them back.
- (void)scrollViewWillEndDragging:(UIScrollView *)scrollView withVelocity:(CGPoint)velocity targetContentOffset:(inout CGPoint *)target {
    if (self.browsingFlicked) self.browsingFlicked(velocity.y);
}

// Plain text has no song to follow back to: it stays where it was scrolled to, as a page of text does.
- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView willDecelerate:(BOOL)decelerate {
    if (!decelerate && !_plain) [self performSelector:@selector(followSong) withObject:nil afterDelay:kBrowseHold];
}

- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView {
    if (!_plain) [self performSelector:@selector(followSong) withObject:nil afterDelay:kBrowseHold];
}

- (void)followSong {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(followSong) object:nil];
    if (!_browsing || _renderingSuspended) return;
    _browsing = NO;
    _browseRevealed = nil;
    _sightArrangement = NSUIntegerMax;
    [UIView animateWithDuration:0.7 delay:0 usingSpringWithDamping:0.9 initialSpringVelocity:0
                        options:UIViewAnimationOptionAllowUserInteraction
                     animations:^{ self->_scroll.contentOffset = CGPointZero; } completion:nil];
    NSUInteger arrangement = _arrangement;
    double now = [self clockMs];
    _syncingSung = YES;
    if (_backingRooms) [self arrangeAt:now glide:YES];
    if (arrangement == _arrangement) [self placeLinesAnimated:YES];
    [self syncSungRowsAt:now];
    _syncingSung = NO;
    if (self.browsingEnded) self.browsingEnded();
}

// A tapped line glides to the anchor at once, and the stack with it: the clock is held at the line until
// the player reports the seek, which takes a few frames. Read before then, the position still on the line
// being sung put the stack back on it, and the seek's arrival then jumped it over to the tapped one.
- (void)glideTo:(NSInteger)ms {
    [self stir];
    _seekTo = ms;
    _seekAt = CACurrentMediaTime();
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(followSong) object:nil];
    if (_browsing) {
        _browsing = NO;
        _browseRevealed = nil;
        _sightArrangement = NSUIntegerMax;
        [UIView animateWithDuration:0.7 delay:0 usingSpringWithDamping:0.9 initialSpringVelocity:0
                            options:UIViewAnimationOptionAllowUserInteraction
                         animations:^{ self->_scroll.contentOffset = CGPointZero; } completion:nil];
        if (self.browsingEnded) self.browsingEnded();
    }
    if (!_tops) return;
    NSUInteger arrangement = _arrangement;
    double now = [self clockMs];
    _syncingSung = YES;
    [self arrangeAt:now glide:YES];
    // The line sung tapped again, off a page scrolled by hand: nothing moved on, so the stack is put back.
    if (_arrangement == arrangement) [self placeLinesAnimated:YES];
    [self syncSungRowsAt:now];
    _syncingSung = NO;
}

- (void)reconcilePresentation {
    if (!SGViewForegroundActive(self) || _renderingSuspended) return;
    BOOL hadPendingRestyle = _pendingRestyle;
    BOOL hadPendingTranslations = _pendingTranslations;
    BOOL hadPendingExtras = _pendingExtras;
    _pendingRestyle = NO;
    _pendingTranslations = NO;
    [self applyPendingLook];
    if (_pendingCreditStyle) {
        _pendingCreditStyle = NO;
        [self refreshCreditStyle];
    }
    BOOL detached = _detached;
    if (detached) {
        _detached = NO;
        _restoringRows = YES;
        if (_browsing && _detachedAnchor && _tops) {
            NSString *currentTrack = _sample ? @"sample" : SGKaraokePlayingTrack();
            BOOL sameTrack = (currentTrack == _track || [currentTrack isEqualToString:_track]);
            if (sameTrack) {
                NSUInteger index = [_lines indexOfObjectIdenticalTo:_detachedAnchor];
                if (index == NSNotFound) {
                    // A provider translation can replace the line objects without replacing the lyrics.
                    NSString *text = SGKaraokeLineText(_detachedAnchor);
                    index = [_lines indexOfObjectPassingTest:^BOOL(SGKaraokeLine *line, NSUInteger i, BOOL *stop) {
                        return line.start == self->_detachedAnchor.start && [SGKaraokeLineText(line) isEqual:text];
                    }];
                }
                if (index != NSNotFound) [self restoreAnchor:index viewportY:_detachedAnchorY];
            }
        }
        _detachedAnchor = nil;
    }
    BOOL widthChanged = _lines && _builtWidth > 0 && self.bounds.size.width > 0 && self.bounds.size.width != _builtWidth;
    if (widthChanged) [self dropMeasuredLines];
    NSArray<SGKaraokeLine *> *linesBefore = _lines;
    _clockTime = CACurrentMediaTime();
    _clock = [self positionMs];
    [self tick];
    BOOL trackReloaded = (_lines != linesBefore);
    if (detached) {
        if (_tops && !hadPendingRestyle && !widthChanged) {
            [self showLinesInSight];
            for (SGRKaraokeLineView *row in _shown.allValues) [row.layer removeAnimationForKey:@"blur"];
        }
        _restoringRows = NO;
        _sightOffset = -CGFLOAT_MAX;
    }
    if (!trackReloaded) {
        if (hadPendingRestyle) {
            if (_lines) {
                if (hadPendingTranslations) [self timeLines];
                [self restyle];
            } else {
                [self offerExtras];
            }
        } else if (widthChanged && _lines) {
            [self rebuild];
        } else if (hadPendingExtras) {
            [self offerExtras];
        }
    }
    if (_pendingLayout) {
        _pendingLayout = NO;
        [self setNeedsLayout];
    }
    [self refreshTranslationStatus];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (!self.window) {
        NSNumber *anchor = [self browseAnchorAt:&_detachedAnchorY];
        _detachedAnchor = anchor ? _lines[anchor.unsignedIntegerValue] : nil;
        _detached = YES;
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(followSong) object:nil];
        [self leaveTranslationPage];
        [self dropLineViews];
        [self scheduleLink];
        [self refreshTranslationStatus];
        return;
    }
    if (!SGViewForegroundActive(self)) {
        [self scheduleLink];
        return;
    }
    [self reconcilePresentation];
    [self resumeBrowseReturn];
    [self scheduleLink];
}

- (void)resumeBrowseReturn {
    if (!_browsing || _plain || _renderingSuspended || !SGViewForegroundActive(self) || _scroll.isTracking || _scroll.isDecelerating) return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(followSong) object:nil];
    [self performSelector:@selector(followSong) withObject:nil afterDelay:kBrowseHold];
}

- (void)setRenderingSuspended:(BOOL)suspended {
    if (_renderingSuspended == suspended) return;
    _renderingSuspended = suspended;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(followSong) object:nil];
    if (!suspended && SGViewForegroundActive(self)) {
        // The next link may be delayed by the transition. Reconcile the current song position
        // and any deferred presentation work before the reveal.
        [self reconcilePresentation];
        [self resumeBrowseReturn];
    }
    [self scheduleLink];
}

// The player opens and closes in animations that run at 120 Hz, and while a display link asked
// for 30 to 60, the range Apple's ProMotion guide says Core Animation gives priority to, those
// animations ran rough; the player and the lyrics themselves were smooth throughout. The card's
// link now asks for 60 but takes 120, and is put down for as long as the player animates, which
// NowPlayingBar.x announces as each animation starts and again as it ends. The timer is for an end
// that is never announced.
//
// The link is also put down whenever the app is not in front. Spotify keeps playing there, and a
// phone locked on the player kept the card ticking at 120 Hz against a screen that was off: 117 of
// the 137 wake ups a second the mod cost over stock Spotify were this one link, measured with
// scripts/battery-probe.sh. Nothing of the card is seen from the background, so nothing is drawn.
- (void)scheduleLink {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(startLink) object:nil];
    [_boundaryWake invalidate];
    _boundaryWake = nil;
    [self cancelAwakeDeadline];
    [_link invalidate];
    _link = nil;
    [self holdAwake:NO];   // held again by the next frame, while the song plays
    if (_renderingSuspended || !self.window) return;
    NSTimeInterval wait = SGPlayerTransitionEnds() - CACurrentMediaTime();
    if (wait <= 0) [self startLink];
    else [self performSelector:@selector(startLink) withObject:nil afterDelay:wait + kTransitionSlack inModes:@[NSRunLoopCommonModes]];
}

- (void)sceneActivityChanged:(NSNotification *)note {
    if (note.object && (!self.window || self.window.windowScene != note.object)) return;
    if (SGViewForegroundActive(self)) [self becomeActive];
    else [self resignActive];
}

- (void)resignActive {
    [self scheduleLink];
}

- (void)becomeActive {
    [self reconcilePresentation];
    [self resumeBrowseReturn];
    [self scheduleLink];
    [self presentPendingTranslationAlert];
}

- (void)frameRateChanged {
    // Reinstall an open break's animations on the same timeline with the new range.
    _dotsLine = -1;
    if (_dots.superview && SGViewForegroundActive(self)) [self placeBreak];
    [self scheduleLink];
}

// Smooth lyrics asks for 80–120 Hz by default; switching it off asks for 30–60 Hz, preferring 60.
- (void)startLink {
    if (_renderingSuspended || _link || !SGViewForegroundActive(self)) return;
    _link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick)];
    _link.preferredFrameRateRange = lyricsFrameRate();
    _stirredAt = CACurrentMediaTime();
    [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    [self queueAutomaticTranslation];
}

// The frame being drawn, or now while the link is paused.
- (CFTimeInterval)frameTime {
    return _link && !_link.paused ? _link.targetTimestamp : CACurrentMediaTime();
}

// Something is about to move: the link back at the display's rate before its next frame.
- (void)stir {
    _stirredAt = CACurrentMediaTime();
    [self resumeFrames];
}

- (void)resumeFrames {
    if (!_link.paused) return;
    [_boundaryWake invalidate];
    _boundaryWake = nil;
    _link.paused = NO;
}

// Play, pause, a new track: the clock is about to move, or the page to change.
- (void)playerStateDidChange:(SPTPlayerState *)state {
    [self renewAwakeForPlayback:state];
    [self stir];
}

- (void)sheetChanged:(NSNotification *)note {
    if ([_track isEqual:note.object]) [self stir];
}

- (void)playbackClockChanged:(NSNotification *)note {
    if (!_sample && !_plain) [self resumeFrames];
}

- (void)awakeSettingChanged {
    // The row has applied its setting. Each view releases or reacquires its own
    // hold synchronously, including a plain page whose display link is paused.
    if (!_link || _sample) return;
    if (_plain) [self plainAwake];
    else if (!SGRLyricsKeepAwakeOn()) [self holdAwake:NO];
    else [self tick];
}

// A rate-only report can stop the clock without pausing Spotify (SpeedProbe.x).
static NSInteger plainRestPosition(SPTPlayerState *state) {
    if (state.isPaused) return (NSInteger)(state.positionAsOfTimestamp * 1000);
    if (!state.isPlaying || state.playbackSpeed == 0) return (NSInteger)(state.position * 1000);
    return NSNotFound;
}

- (void)renewAwakeForPlayback:(SPTPlayerState *)state {
    if (_holdingAwake && plainRestPosition(state) == NSNotFound)
        SGRLyricsHoldAwake(self, YES);
}

// A seek while paused, from Spotify's own scrubber: a report that moves the position. A report that
// leaves it where it was lets the link stay calm.
- (void)playerStateDidReport:(SPTPlayerState *)state {
    [self renewAwakeForPlayback:state];
    if (_plain) {
        if (_sample || !_link) return;
        NSInteger rest = plainRestPosition(state);
        if (rest == NSNotFound ? _stillSince != 0 : !_stillSince || rest != _reported) [self plainAwake];
        return;
    }
    // The player's position less the Delay, as positionMs reads it, from the state reported.
    NSInteger ms = _sample ? [self positionMs]
                           : (NSInteger)((state.isPaused ? state.positionAsOfTimestamp : state.position) * 1000) - SGKaraokeDelayMs();
    if (!_link.paused) return;
    if (_stillSince) {
        if (ms != _reported || plainRestPosition(state) == NSNotFound) [self stir];
    } else {
        // A normal advancing report confirms the deadline rather than buying a display callback.
        // Both samples were truncated to milliseconds. A correction, stall or seek rechecks it.
        double expected = _clock + (CACurrentMediaTime() - _clockTime) * 1000;
        if (state.isPaused || !state.isPlaying || state.playbackSpeed != 1 || fabs(ms - expected) > 2)
            [self resumeFrames];
    }
}

- (void)playerTransitionChanged:(NSNotification *)note {
    [self scheduleLink];
}

// The mask sits in the scroll view's own coordinates, which move with the content as it scrolls, so
// it is put back over the visible part on every frame, where the presentation layer says the
// content is: that holds through a drag and through the animated scroll home alike. Left where
// layout put it, it covered the first screenful of lines only, and a scroll past them showed nothing.
- (void)alignFade {
    CALayer *shown = (CALayer *)_scroll.layer.presentationLayer ?: _scroll.layer;
    CGRect frame = CGRectMake(0, shown.bounds.origin.y, self.bounds.size.width, self.bounds.size.height);
    if (CGRectEqualToRect(frame, _fade.frame)) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _fade.frame = frame;
    [CATransaction commit];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (!SGViewForegroundActive(self)) {
        _pendingLayout = YES;
        return;
    }
    _pendingLayout = NO;
    [self applyPendingLook];
    if (_pendingCreditStyle) {
        _pendingCreditStyle = NO;
        [self refreshCreditStyle];
    }
    [self alignFade];
    CGFloat failureWidth = MAX(0, self.bounds.size.width - 2 * _margin);
    CGFloat failureHeight = MAX(44, [_loadFailure sizeThatFits:CGSizeMake(failureWidth, CGFLOAT_MAX)].height + 24);
    _loadFailure.frame = CGRectMake(_margin, (self.bounds.size.height - failureHeight) / 2, failureWidth, failureHeight);
    _scroll.contentSize = self.bounds.size;
    BOOL player = _sizePlace == SGRLyricsPlacePlayer;
    CGFloat side = player ? kPlayerExtrasSide : kExtrasSide, bottom = player ? kPlayerExtrasBottom : kExtrasBottom;
    _sing.frame = CGRectMake(self.bounds.size.width - _margin - side, self.bounds.size.height - side - bottom, side, side);
    if (_extrasBox && !_extrasBox.hidden) {
        _extrasBox.frame = CGRectMake(_margin, self.bounds.size.height - side - bottom, side, side);
        [self updateExtrasGlass];
    }
    if (_statusBox) {
        CGFloat left = _margin + side + 8;
        CGFloat right = _sing && !_sing.hidden ? CGRectGetMinX(_sing.frame) - 8 : self.bounds.size.width - _margin;
        _statusBox.frame = CGRectMake(left, self.bounds.size.height - side - bottom, MAX(0, right - left), side);
    }
    [self clearBottomRow];
    if (_lines && self.bounds.size.width != _builtWidth) {
        BOOL hadTranslations = _pendingTranslations;
        BOOL hadRestyle = _pendingRestyle;
        _pendingTranslations = NO;
        _pendingRestyle = NO;
        if (hadTranslations) [self timeLines];
        if (hadRestyle) {
            _progressiveBacking = SGFlag(SGRKeyLyricsProgressiveBacking, NO);
            [self queueAutomaticTranslation];
            [self offerExtras];
        }
        [self rebuild];
    } else if (_pendingRestyle) {
        BOOL hadTranslations = _pendingTranslations;
        _pendingTranslations = NO;
        if (hadTranslations && _lines) [self timeLines];
        [self restyle];
    } else if (_tops && self.bounds.size.height != _placedHeight) {
        // A new height moves the anchor (the player's lines going alone and back): the stack is placed for it
        // here, inside whatever animation resized the page, so the sung line rides along with it rather than
        // springing to the new anchor at the next line, and the band the height opens is filled in.
        _sightOffset = -CGFLOAT_MAX;
        [self placeLinesAnimated:NO];
    }
    _placedHeight = self.bounds.size.height;
}

// The lines fade out above the bottom row (the mic and the extras button) and stay clear under
// it, so none is read through the credit; with nothing there they fade out at the bottom edge.
- (void)clearBottomRow {
    CGFloat height = self.bounds.size.height;
    if (height <= 0) return;
    CGFloat floor = height;
    // In the player the Music app's lines run on behind its translate and Sing buttons, fading only at the bottom edge.
    BOOL behind = _sizePlace == SGRLyricsPlacePlayer;
    if (!behind && cornerControlShown(_sing)) floor = MIN(floor, CGRectGetMinY(_sing.frame) - 8);
    if (!behind && cornerControlShown(_extrasBox)) floor = MIN(floor, CGRectGetMinY(_extrasBox.frame) - 8);
    CGFloat clear = MAX(0, MIN(1, (height - floor) / height));
    NSArray *locations = @[@0, @(kEdgeFade), @(MAX(kEdgeFade, 1 - clear - kEdgeFade)), @(1 - clear), @1];
    if ([_fade.locations isEqualToArray:locations]) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _fade.locations = locations;
    [CATransaction commit];
    [self updateScrollExtent];
}

// A line's view going away takes the menu with it: the menu's arrow points at a view that is gone otherwise, and
// its Copy and Share would offer a line the page no longer shows. Every removal path goes through here or through
// dropLineViews, which goes through it.
- (void)letGoOfLineView:(SGRKaraokeLineView *)view {
    if (view == _heldLine) [self letGoOfHeldLine];
    [view removeFromSuperview];
}

- (void)letGoOfHeldLine {
    _heldLine = nil;
    _heldKey = nil;
    [_editMenu dismissMenu];
}

- (void)dropLineViews {
    for (UIView *view in _shown.allValues) [self letGoOfLineView:(SGRKaraokeLineView *)view];
    [self letGoOfHeldLine];
    [_shown removeAllObjects];
    [_staleSung removeAllIndexes];
    _sightArrangement = NSUIntegerMax;
}

- (void)dropMeasuredLines {
    [self cancelAwakeDeadline];
    [self holdAwake:NO];
    [self dropLineViews];
    _detachedAnchor = nil;
    _tops = nil;
    _backingRooms = nil;
    _revealedBackings = _browseRevealed = nil;
    _build++;
    [self forgetSung];
}

// Nothing sung, no break open: the state a song starts from, before the clock places it. The dots
// are made again for the next, in case it is laid out in another font.
- (void)forgetSung {
    _sungCount = 0;
    [_staleSung removeAllIndexes];
    _focus = _openBreak = -1;
    _arrangement++;
    [_dots removeFromSuperview];
    _dots = nil;
}

// A way to translate a song: the lines, the track and the language in, one translation per line out, or a
// message to show. Main queue.
typedef SGRAutoTranslated SGRTranslated;

// The lines' text for a translator, "" for a line with no words or a translation already.
static NSArray<NSString *> *textsOf(NSArray<SGKaraokeLine *> *lines) {
    NSMutableArray<NSString *> *texts = [NSMutableArray arrayWithCapacity:lines.count];
    for (SGKaraokeLine *line in lines) [texts addObject:SGRLyricsHasWords(line) && !line.translation.length ? SGKaraokeLineText(line) ?: @"" : @""];
    return texts;
}

// The lines with what was made here taken off, as copies: a translator skips a line with a translation, and the
// page's lines keep theirs until the new one is in.
static NSArray<SGKaraokeLine *> *withoutMade(NSArray<SGKaraokeLine *> *lines) {
    NSMutableArray<SGKaraokeLine *> *sent = [NSMutableArray arrayWithCapacity:lines.count];
    for (SGKaraokeLine *line in lines) {
        if (!line.translationMade) {
            [sent addObject:line];
            continue;
        }
        SGKaraokeLine *copy = [line copy];
        copy.translation = nil;
        copy.translationMade = NO;
        [sent addObject:copy];
    }
    return sent;
}

- (void)loadSavedTranslationThen:(void (^)(void))done {
    NSString *track = _track, *language = SGLyricsGeminiLanguage();
    NSArray *lines = _lines;
    __weak SGRKaraokeView *weakSelf = self;
    SGLyricsLoadTranslation(track, language, lines, ^BOOL {
        SGRKaraokeView *view = weakSelf;
        return view && view->_lines == lines && [view->_track isEqual:track] &&
            [SGLyricsGeminiLanguage() isEqual:language];
    }, done);
}

// When each line is sung and where the breaks are, worked out once per song for the frames to read.
- (void)timeLines {
    free(_boundaries);
    free(_breaks);
    NSUInteger count = _lines.count;
    _boundaries = calloc(2 * count + 2, sizeof(SGRVoiceBoundary));
    _boundaries[0] = (SGRVoiceBoundary){.ms = -INFINITY, .last = -1};
    _boundaryCount = 1;
    _cursor = 0;
    _breaks = calloc(count + 1, sizeof(SGRKaraokeBreak));
    _hasSpoken = _hasTranslation = _untranslated = _hasNotes = NO;
    BOOL plain = _lines.count && SGKaraokeLinesTiming(_lines) == SGKaraokeTimingNone;
    [self cancelAwakeDeadline];
    if (_plain && !plain) [self stir];
    _plain = plain;
    __block BOOL timing = YES;
    if (!_sample) [self loadSavedTranslationThen:^{
        [self countTranslations];
        if (!timing) [self restyle];
    }];
    timing = NO;
    [self analyzeLanguage];
    if (!_sample) [self takeSavedAI];
    NSInteger sungTo = 0;   // the top of the song counts as where the singing before the first line ends
    SGRVoiceEvent *events = calloc(2 * count + 1, sizeof(SGRVoiceEvent));
    NSUInteger used = 0;
    for (NSUInteger i = 0; i < count; i++) {
        SGKaraokeLine *line = _lines[i];
        NSInteger end = SGKaraokeSungEnd(line);
        events[used++] = (SGRVoiceEvent){line.start, (NSInteger)i, YES, end > line.start};
        if (end > line.start) events[used++] = (SGRVoiceEvent){end, (NSInteger)i, NO, NO};
        if (!_plain && line.start - sungTo >= kBreakMinMs) _breaks[i] = (SGRKaraokeBreak){sungTo, line.start};
        sungTo = MAX(sungTo, end);
        _hasSpoken = _hasSpoken || line.pronunciation || line.backing.pronunciation;
        _hasNotes = _hasNotes || line.note.length;
    }
    qsort(events, used, sizeof(*events), compareVoiceEvents);
    NSMutableIndexSet *active = [NSMutableIndexSet indexSet];
    NSInteger last = -1;
    for (NSUInteger i = 0; i < used;) {
        SGRVoiceBoundary *b = &_boundaries[_boundaryCount++];
        b->ms = events[i].ms;
        do {
            SGRVoiceEvent event = events[i++];
            if (event.start) last = MAX(last, event.line);
            if (event.audible) [active addIndex:event.line];
            else [active removeIndex:event.line];
        } while (i < used && events[i].ms == b->ms);
        b->last = last;
        for (NSUInteger j = active.firstIndex; j != NSNotFound && b->count < kMostSung; j = [active indexGreaterThanIndex:j])
            b->sung[b->count++] = (NSInteger)j;
        if (b->count < kMostSung && last >= 0 && ![active containsIndex:last]) b->sung[b->count++] = last;
    }
    _boundaries[_boundaryCount].ms = INFINITY;
    free(events);
    [self countTranslations];
    [self offerExtras];
    if (_languageReady) [self askMeanings];
    [self queueAutomaticTranslation];
}

- (void)countTranslations {
    _hasTranslation = _untranslated = _madeTranslation = NO;
    for (SGKaraokeLine *line in _lines) {
        _hasTranslation = _hasTranslation || line.translation.length;
        _untranslated = _untranslated || (!line.translation.length && SGRLyricsHasWords(line));
        _madeTranslation = _madeTranslation || (line.translationMade && line.translation.length);
    }
}

// Measures the song for the width and, once that is in, places it; Spotify's own lines stay in view
// until then, since the page shows nothing of its own before it has lines to show.
- (void)rebuild {
    if (!_languageReady) return;
    if (!SGViewForegroundActive(self)) {
        _pendingLayout = YES;
        return;
    }
    [self dropMeasuredLines];
    _browsing = NO;
    _scroll.contentOffset = CGPointZero;
    _builtWidth = self.bounds.size.width;
    CGFloat width = [self lineWidth];
    if (width <= 0) return;
    _font = [UIFont systemFontOfSize:_fontSize weight:UIFontWeightBold];
    SGRKaraokeStyle *style = _style = [self styleNow];
    NSArray<SGKaraokeLine *> *lines = SGRKaraokeLayoutSnapshots([self shownLines]);
    CGFloat gap = _lineGap;
    NSUInteger build = _build;
    BOOL progressive = _progressiveBacking && !_plain;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
        NSArray<NSNumber *> *rooms;
        NSArray<NSNumber *> *tops = SGRKaraokeLineTops(lines, width, style, gap, progressive, &rooms);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (build != self->_build) return;   // the song or the width moved on meanwhile
            if (!SGViewForegroundActive(self)) {
                self->_builtWidth = 0;
                self->_pendingLayout = YES;
                return;
            }
            [self takeTops:tops rooms:rooms gap:gap];
            [self placeLinesAnimated:NO];
        });
    });
}

#pragma mark - the pronunciation and the translation

// What a line shows besides its words: what the song has, of what the lyrics menu has switched on.
- (SGRKaraokeStyle *)styleNow {
    BOOL romanised = SGFlag(SGKeyLyricsRomanised, NO);
    // A preview shows whatever its sample lines have, the menu's switches being for songs.
    SGRKaraokeStyle *style = [[SGRKaraokeStyle alloc] initWithSize:_fontSize order:SGRLyricsTextOrder()
                                                     pronunciation:_hasSpoken && (_sample || SGFlag(SGRKeyLyricsPronunciation, NO))
                                                       translation:_hasTranslation && (_sample || SGFlag(SGRKeyLyricsTranslation, NO))
                                                         romanised:romanised];
    style.drawingStyle = SGRLyricsDrawingStyleForID(_sampleStyleIdentifier ?: SGRLyricsStyleNow());
    BOOL japanese = [[self songLanguage] isEqual:@"ja"];
    style.japanese = japanese;
    style.hangul = SGFlag(SGKeyLyricsPronunciationHangul, NO);
    style.hiragana = SGFlag(SGKeyLyricsJapaneseKana, NO);
    if (japanese && SGFlag(SGKeyLyricsFurigana, NO)) style.furigana = [style furiganaAt:round(_fontSize * kFuriganaShare)];
    if (_hasNotes && SGFlag(SGKeyLyricsCulturalNotes, NO)) style.note = [style noteAt:round(_fontSize * kNoteShare)];
    return style;
}

// A switch of the menu or the Lyrics page's order: the song is measured again in the new style off
// the main thread, as for a new width, but the lines on the page stay until it is in, and then the
// new ones crossfade over them where they were, so nothing blinks and nothing is lost of the place.
- (void)restyle {
    if (!SGViewForegroundActive(self)) {
        _pendingRestyle = YES;
        return;
    }
    _pendingRestyle = NO;
    _progressiveBacking = SGFlag(SGRKeyLyricsProgressiveBacking, NO);
    [self queueAutomaticTranslation];
    [self offerExtras];
    if (!_languageReady || !_lines || _builtWidth <= 0) return;
    if (!_tops || self.bounds.size.width != _builtWidth) {
        [self rebuild];   // invalidate the pending measurement, which captured the previous style or width
        return;
    }
    SGRKaraokeStyle *style = [self styleNow];
    NSArray<SGKaraokeLine *> *lines = SGRKaraokeLayoutSnapshots([self shownLines]);
    CGFloat width = [self lineWidth], gap = _lineGap;
    CGFloat builtWidth = self.bounds.size.width;
    NSUInteger build = ++_build;
    BOOL progressive = _progressiveBacking && !_plain;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
        NSArray<NSNumber *> *rooms;
        NSArray<NSNumber *> *tops = SGRKaraokeLineTops(lines, width, style, gap, progressive, &rooms);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (build != self->_build) return;
            if (!SGViewForegroundActive(self)) {
                self->_pendingRestyle = YES;
                return;
            }
            self->_builtWidth = builtWidth;
            [self showStyle:style tops:tops rooms:rooms gap:gap];
        });
    });
}

// SGRKaraokeLineTops's answer: the lines' tops, and the stack's end apart from them.
- (void)takeTops:(NSArray<NSNumber *> *)tops rooms:(NSArray<NSNumber *> *)rooms gap:(CGFloat)gap {
    _topsGap = gap;
    _stackEnd = tops.lastObject.doubleValue;
    _tops = tops.count ? [tops subarrayWithRange:NSMakeRange(0, tops.count - 1)] : tops;
    BOOL keepBrowse = _browsing && rooms && _backingRooms;
    _backingRooms = rooms;
    _backingUntil = -INFINITY;
    _revealedBackings = rooms ? [self revealedBackingsAt:[self clockMs]] : nil;
    if (!keepBrowse) _browseRevealed = _browsing ? _revealedBackings : nil;
    if (!_sample && !_plain) {
        NSInteger now = [self positionMs];
        if (now >= 0) {
            _sungCount = [self sungAt:now into:_sung focus:&_focus openBreak:&_openBreak];
            _arrangement++;
            if (_openBreak < 0) [_dots removeFromSuperview];
        }
    }
}

- (NSNumber *)browseAnchorAt:(CGFloat *)viewportY {
    NSNumber *anchor = nil;
    *viewportY = CGFLOAT_MAX;
    if (_browsing) {
        CGRect viewport = _scroll.bounds;
        for (NSNumber *key in _shown) {
            CGRect frame = _shown[key].frame;
            CGFloat y = CGRectGetMinY(frame) - CGRectGetMinY(viewport);
            if (y >= 0 && y < *viewportY && CGRectGetMaxY(frame) <= CGRectGetMaxY(viewport)) {
                anchor = key;
                *viewportY = y;
            }
        }
    }
    return anchor;
}

- (void)restoreAnchor:(NSUInteger)index viewportY:(CGFloat)y {
    UIView *line = [self viewForLine:index];
    _scroll.contentOffset = CGPointMake(_scroll.contentOffset.x, CGRectGetMinY(line.frame) - y);
}

- (void)showStyle:(SGRKaraokeStyle *)style tops:(NSArray<NSNumber *> *)tops rooms:(NSArray<NSNumber *> *)rooms gap:(CGFloat)gap {
    CGFloat viewportY;
    NSNumber *anchor = [self browseAnchorAt:&viewportY];
    if (!_detached) {
        CATransition *fade = [CATransition animation];
        fade.type = kCATransitionFade;
        fade.duration = kRestyleFade;
        [_scroll.layer addAnimation:fade forKey:@"restyle"];
    }
    for (UIView *view in _shown.allValues) [self letGoOfLineView:(SGRKaraokeLineView *)view];
    [_shown removeAllObjects];
    [_staleSung removeAllIndexes];
    _style = style;
    [self takeTops:tops rooms:rooms gap:gap];
    _sightArrangement = NSUIntegerMax;
    [self placeLinesAnimated:NO];
    if (anchor) [self restoreAnchor:anchor.unsignedIntegerValue viewportY:viewportY];
    [self showLinesInSight];   // placing stands still while the page is scrolled by hand; the views do not
    // A restyle's blur starts in place rather than easing in from sharp.
    for (SGRKaraokeLineView *view in _shown.allValues) [view.layer removeAnimationForKey:@"blur"];
}

// The button shows only for a song with a pronunciation or a translation to show, and its menu only
// what the song has: a switch for each, reading what tapping it will do.
- (void)offerExtras {
    if (!SGViewForegroundActive(self)) {
        _pendingExtras = YES;
        return;
    }
    _pendingExtras = NO;
    NSString *language = SGLyricsGeminiLanguage();
    BOOL gemini = SGGeminiKeySet(), onDevice = SGFlag(SGKeyLyricsTranslateOnDevice, YES) && SGOnDeviceTranslation.translationAvailable;
    BOOL intelligence = SGFlag(SGKeyLyricsAppleIntelligence, YES) && [SGOnDeviceTranslation appleIntelligenceAvailable:language];
    // A translator is offered only for a song in another language than the one it would translate into.
    BOOL deepl = SGDeepLKeySet(), google = SGFlag(SGKeyLyricsGoogleTranslate, NO), openai = SGOpenAIKeySet();
    BOOL bing = SGFlag(SGKeyLyricsBingTranslate, NO), claude = SGClaudeKeySet();
    BOOL anyTranslator = gemini || onDevice || intelligence || deepl || google || bing || openai || claude;
    BOOL translatable = SGRLyricsShouldTranslate(_foreign) && _untranslated && anyTranslator;
    // Sync and Search LRCLIB are there for every song with lines, so the button is too; its glyph says
    // translate only while it has a pronunciation or a translation to offer.
    BOOL pipOffered = SGRedesignedUI() && SGLyricsPiPEnabled() && !_sample;
    BOOL offered = (_lines || pipOffered) && !_sample && _track.length;
    BOOL languages = _hasSpoken || _hasTranslation || translatable;
    if (!offered) {
        _extrasBox.hidden = YES;
        [self refreshTranslationStatus];
        [self setNeedsLayout];
        return;
    }
    if (!_extras) {
        // The Kit's glass, as the mic across from it has (setExtrasHidden:), which turns solid under Reduce
        // Transparency, with a plain button over it.
        _extrasBox = [[UIView alloc] initWithFrame:CGRectMake(0, 0, kExtrasSide, kExtrasSide)];
        _extrasBox.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        UIButtonConfiguration *config = [UIButtonConfiguration plainButtonConfiguration];
        config.image = [UIImage systemImageNamed:@"translate"];
        config.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration configurationWithPointSize:kExtrasGlyph weight:UIImageSymbolWeightSemibold];
        config.baseForegroundColor = UIColor.whiteColor;
        _extras = [UIButton buttonWithConfiguration:config primaryAction:nil];
        _extras.frame = _extrasBox.bounds;
        _extras.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _extras.showsMenuAsPrimaryAction = YES;
        _extras.preferredMenuElementOrder = UIContextMenuConfigurationElementOrderFixed;
        _extras.accessibilityLabel = SGL(@"settings.lyricstools.menu.label", @"Lyrics options");
        [_extrasBox addSubview:_extras];
        [self addSubview:_extrasBox];
        self.extrasHidden = _extrasHidden;
    }
    // While a translation is worked out the glyph turns into a spinner, and the menu has nothing to ask a second time.
    BOOL translating = SGRTranslationJobRunning(_track, language) || (_asking && _asking == _lines);
    UIButtonConfiguration *config = _extras.configuration;
    NSString *glyph = languages ? @"translate" : @"ellipsis";
    if (config.showsActivityIndicator != translating || ![_extrasGlyph isEqualToString:glyph]) {
        config.showsActivityIndicator = translating;
        config.image = [UIImage systemImageNamed:glyph];
        _extrasGlyph = glyph;
        _extras.configuration = config;
        _extras.accessibilityValue = translating ? SGL(@"settings.lyricstools.menu.translating", @"Translating") : nil;
    }
    NSMutableArray<UIMenuElement *> *items = [NSMutableArray array];
    if (pipOffered) {
        BOOL close = SGLyricsPiPActive() || SGLyricsPiPStarting();
        __weak SGRKaraokeView *weakSelf = self;
        [items addObject:[UIAction actionWithTitle:close ? SGL(@"settings.lyrics.pip.close", @"Close Picture in Picture")
                                                        : SGL(@"settings.lyrics.pip.show", @"Show in Picture in Picture")
            image:[UIImage systemImageNamed:close ? @"pip.exit" : @"pip.enter"] identifier:nil
            handler:^(UIAction *action) { SGLyricsPiPToggle(weakSelf); }]];
    }
    // With readings enabled the style already shows the provider's pronunciation in that slot.
    if (_hasSpoken && !SGFlag(SGKeyLyricsRomanised, NO)) {
        BOOL on = SGFlag(SGRKeyLyricsPronunciation, NO);
        [items addObject:[UIAction actionWithTitle:on ? SGL(@"settings.lyricstools.menu.pronunciation.hide", @"Hide Pronunciation")
                                                      : SGL(@"settings.lyricstools.menu.pronunciation.show", @"Show Pronunciation")
                                             image:[UIImage systemImageNamed:@"character.phonetic"] identifier:nil
                                           handler:^(UIAction *action) { SGRSetLyricsTextShown(SGRLyricsTextPronunciation, !on); }]];
    }
    // A switch of what shows, for every song; Remove Translation below is what takes this song's away.
    if (_hasTranslation || (SGRAutoTranslationEnabled() && SGRLyricsShouldTranslate(_foreign))) {
        BOOL on = SGFlag(SGRKeyLyricsTranslation, NO);
        UIAction *shown = [UIAction actionWithTitle:on ? SGL(@"settings.lyricstools.menu.translation.hide", @"Hide Translation")
                                                       : SGL(@"settings.lyricstools.menu.translation.show", @"Show Translation")
                                              image:[UIImage systemImageNamed:@"character.bubble"] identifier:nil
                                            handler:^(UIAction *action) { SGRSetLyricsTextShown(SGRLyricsTextTranslation, !on); }];
        shown.subtitle = SGL(@"settings.lyricstools.menu.translation.scope", @"For all songs");
        [items addObject:shown];
    }
    // Also for a song a source translated in part, as Musixmatch's community often has: the rest is filled in.
    // Said in each item: whether the song's words stay on the phone. Once a translation was made here, the same
    // items go under Translate Again, which replaces it with another service's.
    // Each item keeps the song and language it was offered for: a menu left open while the song changes acts on
    // that song or not at all.
    BOOL again = _madeTranslation;
    NSString *menuTrack = _track;
    if (!translating && (again ? anyTranslator : translatable)) {
        __weak SGRKaraokeView *weakSelf = self;
        NSMutableArray<UIMenuElement *> *translators = [NSMutableArray array];
        void (^offer)(NSString *, NSString *, NSString *, SGRTranslator) = ^(NSString *title, NSString *glyph, NSString *subtitle, SGRTranslator translator) {
            UIAction *action = [UIAction actionWithTitle:title image:[UIImage systemImageNamed:glyph] identifier:nil
                                                 handler:^(UIAction *action) { [weakSelf translateWith:translator again:again track:menuTrack language:language]; }];
            action.subtitle = subtitle;
            [translators addObject:action];
        };
        if (onDevice) {
            offer(SGL(@"settings.translation.ondevice.title", @"Translate on iPhone"), @"translate", SGL(@"settings.lyricstools.menu.ondevice.subtitle", @"Apple's Translate, on this iPhone"),
                  ^(NSArray<SGKaraokeLine *> *lines, NSString *track, NSString *to, SGRTranslated progress, SGRTranslated done) {
                [SGOnDeviceTranslation translate:textsOf(lines) to:to from:weakSelf done:done];
            });
        }
        if (intelligence) {
            offer(SGL(@"settings.lyricstools.menu.intelligence", @"Translate with Apple Intelligence"), @"apple.intelligence", SGL(@"settings.lyrics.auto_translation.intelligence.note", @"On this iPhone"),
                  ^(NSArray<SGKaraokeLine *> *lines, NSString *track, NSString *to, SGRTranslated progress, SGRTranslated done) {
                [SGOnDeviceTranslation translateWithAppleIntelligence:textsOf(lines) to:to song:SGLyricsSongName(track) progress:^(NSArray<NSString *> *soFar) { progress(soFar, nil); } done:done];
            });
        }
        if (gemini) offer(SGL(@"settings.lyricstools.menu.gemini", @"Translate with Gemini"), @"sparkles", SGL(@"settings.lyricstools.menu.gemini.subtitle", @"Sends the lyrics to Google"), ^(NSArray<SGKaraokeLine *> *lines, NSString *track, NSString *to, SGRTranslated progress, SGRTranslated done) {
            SGLyricsTranslateWithGemini(track, lines, to, done);
        });
        if (deepl) offer(SGL(@"settings.lyricstools.menu.deepl", @"Translate with DeepL"), @"character.book.closed",
                         SGL(@"settings.lyricstools.menu.deepl.subtitle", @"Sends the lyrics to DeepL"),
                         ^(NSArray<SGKaraokeLine *> *lines, NSString *track, NSString *to, SGRTranslated progress, SGRTranslated done) {
            SGLyricsTranslateWithDeepL(track, lines, to, done);
        });
        if (google) offer(SGL(@"settings.lyricstools.menu.google", @"Translate with Google"), @"globe",
                          SGL(@"settings.lyricstools.menu.google.subtitle", @"Sends the lyrics to Google Translate"),
                          ^(NSArray<SGKaraokeLine *> *lines, NSString *track, NSString *to, SGRTranslated progress, SGRTranslated done) {
            SGLyricsTranslateWithGoogle(track, lines, to, done);
        });
        if (bing) offer(SGL(@"settings.lyricstools.menu.bing", @"Translate with Bing"), @"globe.americas",
                        SGL(@"settings.lyricstools.menu.bing.subtitle", @"Sends the lyrics to Bing Translator"),
                        ^(NSArray<SGKaraokeLine *> *lines, NSString *track, NSString *to, SGRTranslated progress, SGRTranslated done) {
            SGLyricsTranslateWithBing(track, lines, to, done);
        });
        if (claude) offer(SGL(@"settings.lyricstools.menu.claude", @"Translate with Claude"), @"sparkle",
                          SGL(@"settings.lyricstools.menu.claude.subtitle", @"Sends the lyrics to Anthropic"),
                          ^(NSArray<SGKaraokeLine *> *lines, NSString *track, NSString *to, SGRTranslated progress, SGRTranslated done) {
            SGLyricsTranslateWithClaude(track, lines, to, done);
        });
        if (openai) offer(SGL(@"settings.lyricstools.menu.openai", @"Translate with your AI service"), @"cpu",
                          SGL(@"settings.lyricstools.menu.openai.subtitle", @"Sends the lyrics to the service you set"),
                          ^(NSArray<SGKaraokeLine *> *lines, NSString *track, NSString *to, SGRTranslated progress, SGRTranslated done) {
            SGLyricsTranslateWithOpenAI(track, lines, to, done);
        });
        if (again) {
            UIMenu *menu = [UIMenu menuWithTitle:SGL(@"settings.lyricstools.menu.retranslate", @"Translate Again")
                                           image:[UIImage systemImageNamed:@"arrow.triangle.2.circlepath"] identifier:nil options:0 children:translators];
            menu.subtitle = SGL(@"settings.lyricstools.menu.retranslate.subtitle", @"Replaces the translation made here");
            [items addObject:menu];
        } else [items addObjectsFromArray:translators];
    }
    // Also while a translation is worked out, which it stops.
    if (_madeTranslation) {
        __weak SGRKaraokeView *weakSelf = self;
        UIAction *remove = [UIAction actionWithTitle:SGL(@"settings.lyricstools.menu.translation.remove", @"Remove Translation")
                                               image:[UIImage systemImageNamed:@"trash"] identifier:nil
                                             handler:^(UIAction *action) { [weakSelf removeTranslationOf:menuTrack language:language]; }];
        remove.attributes = UIMenuElementAttributesDestructive;
        remove.subtitle = SGL(@"settings.lyricstools.menu.translation.remove.subtitle", @"This song only");
        [items addObject:remove];
    }
    // An AI service the user set up writes how each line sounds, or explains the lines a listener would miss.
    NSArray<NSNumber *> *services = SGLyricsAIAvailable();
    BOOL asking = _asking && _asking == _lines;
    if (services.count && !asking) {
        __weak SGRKaraokeView *weakSelf = self;
        NSMutableArray<UIMenuElement *> *pronounce = [NSMutableArray array], *explain = [NSMutableArray array];
        for (NSNumber *service in services) {
            SGLyricsAI ai = service.integerValue;
            NSString *name = SGLyricsAIName(ai);
            [pronounce addObject:[UIAction actionWithTitle:name image:nil identifier:nil handler:^(UIAction *action) {
                [weakSelf askAI:ai notes:NO track:menuTrack language:language];
            }]];
            [explain addObject:[UIAction actionWithTitle:name image:nil identifier:nil handler:^(UIAction *action) {
                [weakSelf askAI:ai notes:YES track:menuTrack language:language];
            }]];
        }
        UIMenu *spoken = [UIMenu menuWithTitle:SGL(@"settings.lyricstools.menu.pronounce", @"Write Pronunciation") image:[UIImage systemImageNamed:@"waveform"]
                                    identifier:nil options:0 children:pronounce];
        spoken.subtitle = [NSString stringWithFormat:SGL(@"settings.lyricstools.menu.pronounce.subtitle", @"Sends the lyrics to %@"),
                           services.count == 1 ? SGLyricsAIName(services.firstObject.integerValue) : SGL(@"settings.lyricstools.menu.ai.service", @"the service you pick")];
        [items addObject:spoken];
        if (SGFlag(SGKeyLyricsCulturalNotes, NO)) {
            if (_hasNotes) {
                [items addObject:[UIAction actionWithTitle:SGL(@"settings.lyricstools.menu.notes.hide", @"Hide Cultural Notes") image:[UIImage systemImageNamed:@"text.bubble"]
                                                identifier:nil handler:^(UIAction *action) {
                    SGSetEnabled(SGKeyLyricsCulturalNotes, NO);
                    [NSNotificationCenter.defaultCenter postNotificationName:SGLyricsTranslationsDidChangeNotification object:nil];
                }]];
            } else {
                UIMenu *notes = [UIMenu menuWithTitle:SGL(@"settings.lyricstools.menu.notes", @"Explain References") image:[UIImage systemImageNamed:@"text.bubble"]
                                           identifier:nil options:0 children:explain];
                notes.subtitle = SGL(@"settings.lyricstools.menu.notes.subtitle", @"Notes under the lines that need them");
                [items addObject:notes];
            }
        }
    }
    // The song's own tools, under the languages: its timing, and which lyrics it gets. Asked as the menu opens, so
    // the heading names the timing and the source as they are then, which settle after the lines come in.
    NSString *track = _track;
    __weak SGRKaraokeView *weakSelf = self;
    UIDeferredMenuElement *tools = [UIDeferredMenuElement elementWithUncachedProvider:^(void (^completion)(NSArray<UIMenuElement *> *)) {
        completion(@[[SGRKaraokeView songToolsFor:track view:weakSelf]]);
    }];
    UIMenu *songLanguage = SGRSongLanguageMenu(track, _detectedLanguage, ^{ [weakSelf translationsChanged]; });
    NSMutableArray<UIMenuElement *> *groups = [NSMutableArray array];
    if (items.count) [groups addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:items]];
    [groups addObject:songLanguage];
    [groups addObject:tools];
    _extras.menu = [UIMenu menuWithChildren:groups];
    _extrasBox.hidden = NO;
    [self refreshTranslationStatus];
    [self setNeedsLayout];
}

// Sync, Search LRCLIB and Reload Lyrics as they always were, under a heading of how the lines shown are timed and
// where they came from; for lines timed by the line, the word estimate's switch above them, which applies at once.
+ (UIMenu *)songToolsFor:(NSString *)track view:(SGRKaraokeView *)view {
    UIAction *sync = [UIAction actionWithTitle:SGL(@"settings.lyricstools.menu.sync", @"Sync") image:[UIImage systemImageNamed:@"timer"] identifier:nil
                                       handler:^(UIAction *action) { SGRShowLyricsSync(track); }];
    sync.subtitle = SGRLyricsSyncSummary(track);
    UIAction *search = [UIAction actionWithTitle:SGL(@"settings.lyricstools.menu.search", @"Search LRCLIB") image:[UIImage systemImageNamed:@"magnifyingglass"] identifier:nil
                                         handler:^(UIAction *action) { SGRShowLyricsSearch(track); }];
    if (SGLyricsPinnedID(track)) search.subtitle = SGL(@"settings.lyricstools.menu.search.pinned", @"Picked by hand");
    UIAction *reload = [UIAction actionWithTitle:SGL(@"settings.lyricstools.menu.reload", @"Reload Lyrics") image:[UIImage systemImageNamed:@"arrow.clockwise"] identifier:nil
                                         handler:^(UIAction *action) { SGLyricsReload(track); }];
    NSMutableArray<UIMenuElement *> *children = [NSMutableArray array];
    // Only the lines this view shows for the same song say anything about timing.
    NSArray<SGKaraokeLine *> *lines = view && [view->_track isEqual:track] ? view->_lines : nil;
    NSString *heading = @"";
    if (lines.count) {
        SGKaraokeTiming timing = SGKaraokeLinesTiming(lines);
        BOOL estimates = SGFlag(SGKeyLyricsSimulateWords, NO);
        NSString *kind = timing == SGKaraokeTimingWords ? SGL(@"settings.lyricstools.menu.timing.words", @"Synced word by word")
            : timing == SGKaraokeTimingLine ? (estimates ? SGL(@"settings.lyricstools.menu.timing.estimated", @"Synced by line, words estimated")
                                                         : SGL(@"settings.lyricstools.menu.timing.line", @"Synced by line"))
            : SGL(@"settings.lyricstools.menu.timing.plain", @"Not synced");
        NSString *source = SGLyricsCreditFor(track);
        heading = source.length ? [NSString stringWithFormat:SGL(@"settings.lyricstools.menu.timing.source", @"%@ · from %@"), kind, source] : kind;
        if (timing == SGKaraokeTimingLine) {
            UIAction *estimate = [UIAction actionWithTitle:SGL(@"settings.lyricstools.menu.simulate_words", @"Simulate Word Timing")
                                                     image:[UIImage systemImageNamed:@"wand.and.rays"] identifier:nil handler:^(UIAction *action) {
                SGSetEnabled(SGKeyLyricsSimulateWords, !estimates);
                [NSNotificationCenter.defaultCenter postNotificationName:SGLyricsWordTimingDidChangeNotification object:nil];
            }];
            estimate.state = estimates ? UIMenuElementStateOn : UIMenuElementStateOff;
            estimate.subtitle = SGL(@"settings.lyricstools.menu.simulate_words.scope", @"For all songs");
            [children addObject:estimate];
        }
    }
    [children addObjectsFromArray:@[sync, search, reload]];
    return [UIMenu menuWithTitle:heading image:nil identifier:nil options:UIMenuOptionsDisplayInline children:children];
}

// The Lyrics page's switch or the menu's: the lines are measured again and crossfaded, the estimated words swept or not.
- (void)wordTimingChanged {
    BOOL sweeps = SGFlag(SGKeyLyricsSimulateWords, NO);
    if (sweeps == _sweepsEstimates) return;
    _sweepsEstimates = sweeps;
    [self restyle];
}

#pragma mark - automatic translation's note

// Only for the song and language on screen, with translations shown; nothing for the preview or a restored result,
// which has no snapshot. A finished translation needs no note, and neither does an ended one whose lines are all
// translated by now (a source's translations coming in late): the lines are read again here rather than trusting
// _untranslated, since lines shared with the other view can take translations without this view recounting.
- (void)refreshTranslationStatus {
    if (!_status) return;
    NSString *language = SGLyricsGeminiLanguage();
    SGRAutoTranslationProgress *progress = nil;
    if (!_sample && self.window && _lines.count && _track.length && language.length && SGFlag(SGRKeyLyricsTranslation, NO))
        progress = SGRAutoTranslationProgressFor(_track, language);
    if (progress.phase == SGRAutoTranslationPhaseComplete) progress = nil;
    if (progress && progress.phase != SGRAutoTranslationPhaseRunning) {
        BOOL untranslated = NO;
        for (SGKaraokeLine *line in _lines) {
            if (!line.translation.length && SGRLyricsHasWords(line)) { untranslated = YES; break; }
        }
        if (!untranslated) progress = nil;
    }
    [_status showProgress:progress track:_track language:language];
}

- (void)translationProgressChanged:(NSNotification *)note {
    if (_sample || !_status || !SGViewForegroundActive(self)) return;
    if (note.object && ![note.object isEqual:_track]) return;
    NSString *language = note.userInfo[@"language"];
    if (language && ![language isEqual:SGLyricsGeminiLanguage()]) return;
    [self refreshTranslationStatus];
}

// The note's Retry, for the song and language it was drawn for: a note left from another song or language does nothing.
- (void)retryTranslationOf:(NSString *)track language:(NSString *)language {
    if (!_sample && [track isEqual:_track] && [language isEqual:SGLyricsGeminiLanguage()] && SGRAutoTranslationRetry(track, language))
        [self queueAutomaticTranslation];
    [self refreshTranslationStatus];
}

// Settle source/rule updates before requesting. No work is scheduled by the display link's per-frame path.
- (void)queueAutomaticTranslation {
    if (_autoQueued || _sample || !SGViewForegroundActive(self) || !_lines.count || !SGRAutoTranslationEnabled()) return;
    SGRAutoTranslationRevision(); // Install settings/store observers even while translation display is hidden.
    _autoQueued = YES;
    __weak SGRKaraokeView *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        SGRKaraokeView *view = weakSelf;
        if (!view) return;
        view->_autoQueued = NO;
        [view automaticTranslationIfNeeded];
    });
}
- (void)autoTranslationSettingsChanged {
    [self offerExtras];
    [self queueAutomaticTranslation];
}
- (UIView *)translationCover {
    for (UIView *view = self; view; view = view.superview) if (view.hidden || view.alpha < 0.01) return view;
    return nil;
}

- (BOOL)visibleForTranslationOf:(NSString *)track {
    if (!SGViewForegroundActive(self) || ![_track isEqual:track] || ![track isEqual:SGKaraokePlayingTrack()]) return NO;
    return ![self translationCover];
}

static char kTranslationCoverContext;

- (void)stopWatchingTranslationCover {
    if (_alertCover) [_alertCover removeObserver:self forKeyPath:_coverKey context:&kTranslationCoverContext];
    _alertCover = nil;
    _coverKey = nil;
}

- (void)leaveTranslationPage {
    ++_translationPage;
    _translationAlert = nil;
    [self stopWatchingTranslationCover];
}

- (void)presentPendingTranslationAlert {
    if (!_translationAlert) return;
    [self stopWatchingTranslationCover];
    if (!self.window || ![_track isEqual:SGKaraokePlayingTrack()]) {
        _translationAlert = nil;
        return;
    }
    if (!SGViewForegroundActive(self)) return;
    UIView *cover = [self translationCover];
    if (cover) {
        // Only an outstanding error watches visibility; no display tick or retry timer.
        _alertCover = cover;
        _coverKey = cover.hidden ? @"hidden" : @"alpha";
        [cover addObserver:self forKeyPath:_coverKey options:0 context:&kTranslationCoverContext];
        return;
    }
    UIAlertController *alert = _translationAlert;
    _translationAlert = nil;
    SGPresentDark(alert);
    [SGTopController() presentViewController:alert animated:YES completion:nil];
}

- (void)observeValueForKeyPath:(NSString *)path ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (context == &kTranslationCoverContext) [self presentPendingTranslationAlert];
    else [super observeValueForKeyPath:path ofObject:object change:change context:context];
}
- (BOOL)automaticTranslationVisible {
    return _languageReady && !_sample && _lines.count && SGFlag(SGRKeyLyricsTranslation, NO) &&
        [self visibleForTranslationOf:_track] && SGRLyricsTranslationAllowed(_track, _detectedLanguage);
}
- (void)automaticTranslationIfNeeded {
    if (![self automaticTranslationVisible]) return;
    if (!SGRLyricsShouldTranslate(_foreign)) return;
    [self loadSavedTranslationThen:^{ [self automaticTranslationAfterSavedLoad]; }];
}
- (void)automaticTranslationAfterSavedLoad {
    if (![self automaticTranslationVisible] || !SGRLyricsShouldTranslate(_foreign)) return;
    NSString *language = SGLyricsGeminiLanguage();
    [self countTranslations];
    if (!SGRAutoTranslationEnabled() || !_untranslated || SGRTranslationJobRunning(_track, language)) return;
    BOOL available = NO;
    for (NSNumber *provider in SGRAutoTranslationOrder()) available = available || SGRAutoTranslationAvailable(provider.integerValue, language);
    if (!available) {
        SGRAutoTranslationUnavailable(_track, language);
        return;
    }
    NSUInteger revision = SGRAutoTranslationClaim(_track, language);
    if (!revision) return;
    __weak SGRKaraokeView *weakSelf = self;
    [self translateWith:^(NSArray *lines, NSString *track, NSString *to, SGRTranslated progress, SGRTranslated done) {
        SGRAutoTranslateInOrder(lines, track, to, revision, ^BOOL {
            SGRKaraokeView *view = weakSelf;
            return view && [view->_track isEqual:track] && [view automaticTranslationVisible];
        }, progress, done);
    } again:NO track:_track language:language automaticRevision:revision];
}

// The song's lines into the Lyrics page's language, or the phone's: each line without a translation, or with one
// made here, takes the translator's. The whole song goes, for the sense; asked again, with what was made here taken
// off, and the page keeps that until the new one is in. Translations are switched on as it is asked, and only then,
// so hiding them while it works stands. An answer a newer one, a removal or another language overtook changes nothing.
- (void)translateWith:(SGRTranslator)translator again:(BOOL)again track:(NSString *)asked language:(NSString *)askedIn {
    if (![_track isEqual:asked] || ![SGLyricsGeminiLanguage() isEqual:askedIn]) return;
    SGRAutoTranslationSuppress(asked, askedIn); // An explicit manual choice owns this song for the session.
    [self translateWith:translator again:again track:asked language:askedIn automaticRevision:0];
}
- (void)translateWith:(SGRTranslator)translator again:(BOOL)again track:(NSString *)asked language:(NSString *)askedIn automaticRevision:(NSUInteger)automaticRevision {
    NSArray<SGKaraokeLine *> *lines = _lines;
    NSString *track = _track, *language = SGLyricsGeminiLanguage();
    if (![track isEqualToString:asked] || ![language isEqualToString:askedIn]) return;   // a menu from before the song or the language changed
    BOOL had = SGLyricsHasTranslations(lines);
    __weak SGRKaraokeView *origin = self;
    NSUInteger page = _translationPage;
    SGRTranslateLyrics(lines, track, language, automaticRevision,
    ^(NSArray *sent, NSString *song, NSString *to, SGRTranslated progress, SGRTranslated done) {
        translator(again ? withoutMade(sent) : sent, song, to, progress, done);
    }, ^{
        if (!automaticRevision && !SGFlag(SGRKeyLyricsTranslation, NO)) SGRSetLyricsTextShown(SGRLyricsTextTranslation, YES);
    }, ^(NSArray<NSString *> *translations, NSString *error) {
        SGRKaraokeView *view = origin;
        if (error && !automaticRevision && view && view->_translationPage == page && [view->_track isEqual:track]) {
            BOOL needsDownload = [error isEqualToString:@"retrine.translation.languagesMissing"];
            NSString *detail = needsDownload ? SGL(@"settings.translation.download.message", @"Download the song's language and your translation language in Settings > Apps > Translate > Languages, then try again.") : error;
            NSString *message = had ? [NSString stringWithFormat:@"%@\n\n%@", detail, SGL(@"settings.lyricstools.translation.kept", @"Lines that could not be translated keep their previous translation.")] : detail;
            NSString *title = needsDownload ? SGL(@"settings.translation.download.title", @"Language not downloaded") : (translations ? SGL(@"settings.translation.partial.title", @"Partly translated") : SGL(@"settings.translation.none.title", @"No translation"));
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                           message:message preferredStyle:UIAlertControllerStyleAlert];
            if (needsDownload) {
                [alert addAction:[UIAlertAction actionWithTitle:SGL(@"common.cancel", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
                UIAlertAction *open = [UIAlertAction actionWithTitle:SGL(@"settings.translation.download.open", @"Open Settings") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
                    [SGOnDeviceTranslation openTranslateSettings];
                }];
                [alert addAction:open];
                alert.preferredAction = open;
            } else {
                [alert addAction:[UIAlertAction actionWithTitle:SGL(@"common.ok", @"OK") style:UIAlertActionStyleCancel handler:nil]];
            }
            view->_translationAlert = alert;
            [view presentPendingTranslationAlert];
        }
    });
}

// The translation made here for the song and language the menu was offered for deleted, and any job for it with it:
// in every lyrics view of that song the lines go back to what the lyrics came with.
- (void)removeTranslationOf:(NSString *)track language:(NSString *)language {
    if (!track.length || !language.length) return;
    SGRAutoTranslationSuppress(track, language);
    SGLyricsDeleteTranslationWithCompletion(track, language, ^(NSError *error) {
        if (error) {
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:SGL(@"settings.lyricstools.menu.translation.remove", @"Remove Translation")
                message:error.localizedDescription preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:SGL(@"common.ok", @"OK") style:UIAlertActionStyleCancel handler:nil]];
            SGPresentDark(alert);
            [SGTopController() presentViewController:alert animated:YES completion:nil];
        }
    });
    SGRForgetTranslationJob(track, language);
    SGRTranslationChanged(track, language, kTranslationRemoved);
}

// A translation of this song started, stopped, was saved or was removed, from this view or the other. Its lines are
// synced only for the language this view asks in; the menu follows either way.
- (void)translationDidChange:(NSNotification *)note {
    if (!_lines || _sample || ![note.object isEqual:_track]) return;
    NSString *language = SGLyricsGeminiLanguage();
    if (![note.userInfo[kTranslationLanguage] isEqual:language]) [self offerExtras];
    else if (note.userInfo[kTranslationRemoved]) {
        // Removal owns the live state immediately; disk completion must not clear a newer answer.
        for (SGKaraokeLine *line in _lines) {
            if (!line.translationMade) continue;
            line.translation = nil;
            line.translationMade = NO;
        }
        [self countTranslations];
        [self offerExtras];
        [self restyle];
    } else if (note.userInfo[kTranslationLines]) {
        [self loadSavedTranslationThen:^{
            [self countTranslations];
            [self restyle];
        }];
    } else [self offerExtras];
}

// A rule kept for the song's language sets the translation and pronunciation switches as the song comes in,
// once per song, so a pick made from the menu afterwards stands until the next one.
- (NSString *)songLanguage {
    return (_sample ? nil : SGLyricsTrackLanguage(_track)) ?: _detectedLanguage;
}

- (void)analyzeLanguage {
    NSUInteger request = ++_languageRequest;
    NSArray *lines = _lines;
    NSString *track = _track, *target = SGLyricsGeminiLanguage();
    _languageReady = NO;
    _foreign = YES; // Too little evidence counts as foreign; no automatic request starts before the answer.
    _detectedLanguage = nil;
    __block BOOL immediate = YES;
    __weak SGRKaraokeView *weakSelf = self;
    SGRAnalyzeLyricsLanguage(lines, target, ^(BOOL foreign, NSString *detected) {
        SGRKaraokeView *view = weakSelf;
        if (!view || request != view->_languageRequest || lines != view->_lines ||
            ![track isEqual:view->_track] || ![target isEqual:SGLyricsGeminiLanguage()]) return;
        view->_foreign = foreign;
        view->_detectedLanguage = detected;
        view->_languageReady = YES;
        if (!view->_sample) [view followLanguageRule];
        if (immediate) return;
        // First presentation waits for the same language/style the synchronous path used.
        // Already rendered lines remain in place; language work never clears them or resets scrolling.
        if (!view->_tops) [view rebuild];
        else [view restyle];
        [view offerExtras];
        [view askMeanings];
        [view queueAutomaticTranslation];
    });
    immediate = NO;
}

- (void)followLanguageRule {
    // Once per song for every lyrics view there is: the player's and the full screen page's each have one, and the
    // second opened must not undo a switch flipped by hand in the first.
    static NSString *ruled;
    // Only the view showing the song that plays: one left behind on another song must not mark that song applied.
    if (!_track || ![_track isEqualToString:SGKaraokePlayingTrack()] || [ruled isEqualToString:_track]) return;
    ruled = _track;
    NSString *track = _track;
    NSString *language = [self songLanguage];
    BOOL translation = NO, pronunciation = NO;
    if (!language || !SGLyricsLanguageRule(language, &translation, &pronunciation)) return;
    SGLog(@"karaoke: %@ is in %@, which shows %@translation and %@pronunciation", _track, language,
          translation ? @"" : @"no ", pronunciation ? @"" : @"no ");
    // Posted after this pass, so the restyle the switches ask for measures the lines this pass has timed.
    dispatch_async(dispatch_get_main_queue(), ^{
        if (![SGKaraokePlayingTrack() isEqualToString:track]) return;   // the song moved on meanwhile
        if (SGFlag(SGRKeyLyricsTranslation, NO) != translation) SGRSetLyricsTextShown(SGRLyricsTextTranslation, translation);
        if (SGFlag(SGRKeyLyricsPronunciation, NO) != pronunciation) SGRSetLyricsTextShown(SGRLyricsTextPronunciation, pronunciation);
    });
}

// What an AI service wrote for the song before, in the notation and the language asked now, laid back over its
// lines: a pronunciation where the source has none, a note where the line has one.
- (void)takeSavedAI {
    NSString *notation = [NSString stringWithFormat:@"%ld", (long)SGInt(SGKeyLyricsPronunciationNotation, 0)];
    NSString *language = SGLyricsGeminiLanguage();
    NSDictionary<NSString *, NSString *> *spoken = SGLyricsAIValues(@"pronunciation", _track, notation);
    NSDictionary<NSString *, NSString *> *notes = !SGFlag(SGKeyLyricsCulturalNotes, NO) ? nil
        : SGLyricsAIValues(@"notes", _track, language);
    for (SGKaraokeLine *line in _lines) {
        NSString *text = SGKaraokeLineText(line);
        if (!text.length) continue;
        // A source's own pronunciation stays; one an AI service wrote follows what is saved now, in the notation set
        // now, and goes with it when the saved answers are deleted.
        NSString *sound = spoken[text];
        if (line.pronunciation && !line.pronunciationMade) {
        } else if (sound.length) {
            SGKaraokeLine *made = SGLyricsPronunciation(nil, sound, line);
            if (made && ![SGKaraokeLineText(made) isEqualToString:SGKaraokeLineText(line.pronunciation)]) {
                line.pronunciation = made;
                line.pronunciationMade = YES;
            }
        } else if (line.pronunciationMade) {
            // Taken off once nothing for the song in the notation set covers the line any more: the saved answers
            // were deleted, or the notation changed.
            line.pronunciation = nil;
            line.pronunciationMade = NO;
        }
        NSString *note = notes[text];
        if (note.length && ![line.note isEqualToString:note]) {
            line.note = note;
        }
        if (!note.length && line.note) {
            line.note = nil;
        }
    }
    _hasSpoken = _hasNotes = NO;
    for (SGKaraokeLine *line in _lines) {
        _hasSpoken = _hasSpoken || line.pronunciation || line.backing.pronunciation;
        _hasNotes = _hasNotes || line.note.length;
    }
}

- (void)aiResultsChanged:(NSNotification *)note {
    if (_sample || !_lines || (note.object && ![note.object isEqual:_track])) return;
    [self takeSavedAI];   // Recount even when another view already mutated these same objects.
    [self restyle];
}

// Asks the service for the song's pronunciation or its notes, keeps the answer for the song, and shows it.
- (void)askAI:(SGLyricsAI)service notes:(BOOL)notes track:(NSString *)asked language:(NSString *)askedIn {
    if (![_track isEqualToString:asked] || ![SGLyricsGeminiLanguage() isEqualToString:askedIn]) return;
    NSArray<SGKaraokeLine *> *lines = _lines;
    NSString *track = _track, *language = SGLyricsGeminiLanguage();
    NSString *notation = [NSString stringWithFormat:@"%ld", (long)SGInt(SGKeyLyricsPronunciationNotation, 0)];
    if (!lines.count || _asking == lines) return;
    _asking = lines;
    [self offerExtras];
    // The service keeps what it was given for the song (AIServices.m); the lines read it back from there.
    void (^answered)(NSArray<NSString *> *, NSString *) = ^(NSArray<NSString *> *values, NSString *error) {
        if (self->_asking == lines) self->_asking = nil;
        NSString *currentNotation = [NSString stringWithFormat:@"%ld", (long)SGInt(SGKeyLyricsPronunciationNotation, 0)];
        BOOL sameContext = lines == self->_lines && [track isEqual:self->_track] &&
            [language isEqual:SGLyricsGeminiLanguage()] && (notes || [notation isEqual:currentNotation]);
        if (values.count == lines.count && sameContext) {
            [self takeSavedAI];
            [self restyle];
        }
        [self offerExtras];
        if (!sameContext || !error) return;
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:notes ? SGL(@"settings.lyricstools.notes.failed", @"No Notes")
                                                                                     : SGL(@"settings.lyricstools.pronounce.failed", @"No Pronunciation")
                                                                       message:error preferredStyle:UIAlertControllerStyleAlert];
        SGPresentDark(alert);
        [alert addAction:[UIAlertAction actionWithTitle:SGL(@"common.ok", @"OK") style:UIAlertActionStyleCancel handler:nil]];
        [SGTopController() presentViewController:alert animated:YES completion:nil];
    };
    if (!notes && !SGFlag(SGRKeyLyricsPronunciation, NO)) SGRSetLyricsTextShown(SGRLyricsTextPronunciation, YES);
    if (notes) SGLyricsAINotes(service, track, lines, language, answered);
    else SGLyricsAIPronounce(service, track, lines, answered);
}

// A source picked from the player's ⋯ replaces the lines of the song playing, which the page otherwise keeps
// through any later answer: they are dropped as on a change of track, and the next tick takes the new ones.
- (void)sourceChosen:(NSNotification *)note {
    if (_sample || ![note.object isEqual:_track]) return;
    [self dropLines];
}

- (void)dropLines {
    [self stir];
    _plain = NO;
    _lines = nil;
    _builtWidth = 0;
    [self creditTo:nil];
    [self dropMeasuredLines];
    [self offerExtras];
}

// Saved translations deleted, the target language changed, or Translate any song switched: sync and redraw.
- (void)translationsChanged {
    if (!_lines) return;
    if (!SGViewForegroundActive(self)) {
        _pendingTranslations = YES;
        _pendingRestyle = YES;
        return;
    }
    [self timeLines];
    [self restyle];
}

- (NSIndexSet *)revealedBackingsAt:(double)ms {
    if (!_backingRooms || (ms >= _backingFrom && ms < _backingUntil)) return _revealedBackings;
    _backingFrom = -INFINITY;
    _backingUntil = INFINITY;
    NSMutableIndexSet *revealed = [NSMutableIndexSet indexSet];
    for (NSUInteger i = 0; i < _backingRooms.count; ++i) {
        if (!_backingRooms[i].doubleValue) continue;
        SGKaraokeLine *line = _lines[i], *child = line.backing;
        NSInteger start = child.start - kBackingRevealLead;
        NSInteger end = (child.end > child.start ? child.end : MAX(line.end, child.start + kBackingFallbackDuration)) + kBackingCollapseHold;
        if (ms < start) _backingUntil = MIN(_backingUntil, start);
        else if (ms < end) {
            [revealed addIndex:i];
            _backingFrom = MAX(_backingFrom, start);
            _backingUntil = MIN(_backingUntil, end);
        } else _backingFrom = MAX(_backingFrom, end);
    }
    return revealed;
}

- (NSIndexSet *)activeBackings {
    return _browsing ? _browseRevealed : _revealedBackings;
}

// The sentinel after the last row is the credit's top before its gap.
- (CGFloat)effectiveTopOfLine:(NSUInteger)index {
    CGFloat top = index == _tops.count ? _stackEnd : _tops[index].doubleValue;
    NSIndexSet *active = [self activeBackings];
    if (active.count) {
        for (NSUInteger i = active.firstIndex; i < index; i = [active indexGreaterThanIndex:i])
            top += _backingRooms[i].doubleValue;
    }
    return top;
}

- (CGFloat)heightOfLine:(NSUInteger)index {
    CGFloat next = index + 1 == _tops.count ? _stackEnd : _tops[index + 1].doubleValue;
    return next - _tops[index].doubleValue - _topsGap + ([[self activeBackings] containsIndex:index] ? _backingRooms[index].doubleValue : 0);
}

// Where a line starts on the page, for the stack as it is arranged now: an open break holds the room
// of one row at the anchor, and the lines from the one after it on are moved down by it.
//
// While the page is scrolled by hand the stack stands still, and so does what places it: the room can
// change meanwhile (the player's controls go as a scroll starts, and the anchor moves with the height)
// and a break can open or close, and a line made for the view then went by the new anchor while the
// lines beside it kept the old one, the two running into each other.
- (CGFloat)topOfLine:(NSInteger)index {
    CGFloat anchor = _browsing ? _browseAnchor : [self restingAnchor];
    NSInteger openBreak = _browsing ? _browseBreak : _openBreak;
    CGFloat top = anchor + [self effectiveTopOfLine:index] - _focusTop;
    return openBreak >= 0 && index >= openBreak ? top + [self breakRoom] : top;
}

- (CGFloat)breakRoom {
    return ceil(_font.lineHeight) + _topsGap;
}

- (BOOL)isSung:(NSInteger)index {
    for (NSUInteger i = 0; i < _sungCount; i++) {
        if (_sung[i] == index) return YES;
    }
    return NO;
}

// Where the sung line rests: anchorTop when set, else kAnchor of the height.
- (CGFloat)restingAnchor {
    return _anchorTop > 0 ? _anchorTop : self.bounds.size.height * kAnchor;
}

- (CGFloat)lineAscent {
    return _font.ascender;
}

- (void)setAnchorTop:(CGFloat)anchorTop {
    if (_anchorTop == anchorTop) return;
    _anchorTop = anchorTop;
    if (!SGViewForegroundActive(self)) {
        _pendingLayout = YES;
        return;
    }
    [self setNeedsLayout];
}

// How many lines away from what is sung a line is, which is what dims, shrinks and blurs it: from the
// nearest line being sung, from an open break as if it were a line of its own, and before the first
// line from the line before it, as ever.
- (NSInteger)distanceOf:(NSInteger)index {
    if (_plain) return 0;   // nothing is sung, so every line reads as clearly as the rest
    if (_openBreak >= 0) return index >= _openBreak ? index - _openBreak + 1 : _openBreak - index;
    if (!_sungCount) return labs(index - _focus);
    NSInteger nearest = NSIntegerMax;
    for (NSUInteger i = 0; i < _sungCount; i++) nearest = MIN(nearest, labs(index - _sung[i]));
    return nearest;
}

// The width a line is set in: the page's, less its margins, or kVocalGroupShare of that in a song where a second voice
// keeps to the far side.
- (CGFloat)lineWidth {
    CGFloat width = _builtWidth - 2 * _margin;
    if (_voicesOf != _lines) {
        _voicesOf = _lines;
        _twoVoices = NO;
        for (SGKaraokeLine *line in _lines) {
            if (line.align != SGKaraokeAlignTrailing) continue;
            _twoVoices = YES;
            break;
        }
    }
    return _twoVoices ? floor(width * kVocalGroupShare) : width;
}

// The view of a line, made the first time it is asked for and placed where the stack has it.
- (SGRKaraokeLineView *)viewForLine:(NSInteger)index {
    __block SGRKaraokeLineView *view = _shown[@(index)];
    if (view || _detached || !_tops || index < 0 || index >= (NSInteger)_tops.count) return view;
    // Made where it belongs even inside an animation of the page's (a new height), not flown in from the corner.
    [UIView performWithoutAnimation:^{
        BOOL corrected = !self->_sample && [self corrections][@(index)] != nil;
        view = [[SGRKaraokeLineView alloc] initWithLine:[self shownLine:(NSUInteger)index] width:[self lineWidth] style:self->_style under:nil
                                                blurred:self->_maxBlur > 0 && !self->_plain sweepsEstimates:self->_sweepsEstimates];
        __weak SGRKaraokeView *page = self;
        __weak SGRKaraokeLineView *weakView = view;
        SGKaraokeLine *line = view.line, *source = self->_lines[index];
        if (!self->_sample) {
            view.sourceTrack = self->_track;
            view.correctionKey = [self correctionKeys][(NSUInteger)index];
            view.sourceText = SGKaraokeLineText(source);
            view.corrected = corrected;
            if (corrected) SGViewSetRedactsDiagnosticText(view, YES);
        }
        view.activate = ^BOOL {
            SGRKaraokeView *owner = page;
            if (!owner || owner->_plain || ![owner->_lines containsObject:source]) return NO;
            [owner seekToLine:line];
            return YES;
        };
        // A preview is a picture of the page: nothing on it is held for a menu or a share.
        if (!self->_sample) {
            view.copyText = ^BOOL {
                SGRKaraokeView *owner = page;
                NSString *text = heldLineText(line);
                if (!owner || !text.length) return NO;
                [owner copyLine:text];
                return YES;
            };
            view.shareText = ^BOOL {
                SGRKaraokeView *owner = page;
                NSString *text = heldLineText(line);
                if (!owner || !text.length) return NO;
                [owner shareLine:text from:owner->_shown[@(index)]];
                return YES;
            };
            view.shareCard = ^BOOL {
                SGRKaraokeView *owner = page;
                if (!owner || !heldLineText(line).length) return NO;
                [owner shareCardFrom:weakView];
                return YES;
            };
            view.editText = ^BOOL {
                return [page editLine:weakView];
            };
        }
        if (self->_plain) [view showPlain];
        else view.active = [self isSung:index];
        [view markMeaning:self->_meanings[@(index)]];
        [self->_scroll addSubview:view];
        self->_shown[@(index)] = view;
        [self placeLine:view at:index animated:NO];
        if (!self->_plain && [self isSung:index] && !self->_syncingSung) {
            if ([self sungRowInPresentedViewport:view index:index]) {
                [self->_staleSung removeIndex:(NSUInteger)index];
                [view showTime:[self clockMs]];
            } else {
                [self->_staleSung addIndex:(NSUInteger)index];
            }
        }
    }];
    return view;
}

- (BOOL)sungRowInPresentedViewport:(SGRKaraokeLineView *)row index:(NSInteger)index {
    if (!_browsing || _restoringRows || !row || row.superview != _scroll) return YES;
    CALayer *scrollLayer = _scroll.layer;
    CALayer *scrollShown = (CALayer *)scrollLayer.presentationLayer;
    if (!scrollShown) {
        if (scrollLayer.animationKeys.count) return YES;
        scrollShown = scrollLayer;
    }
    CGRect viewport = scrollShown.bounds;
    if (CGRectIsEmpty(viewport)) return YES;
    CALayer *rowLayer = row.layer;
    CALayer *rowShown = (CALayer *)rowLayer.presentationLayer;
    if (!rowShown) {
        if (rowLayer.animationKeys.count) return YES;
        rowShown = rowLayer;
    }
    CGFloat marginY = kGlowReach + ceil(_font.lineHeight) + kLift + 16;
    if (_backingRooms && index >= 0 && index < (NSInteger)_backingRooms.count) {
        marginY += _backingRooms[(NSUInteger)index].doubleValue;
    }
    CGRect paddedViewport = CGRectInset(viewport, -kGlowReach, -marginY);
    return CGRectIntersectsRect(paddedViewport, rowShown.frame) || CGRectIntersectsRect(paddedViewport, row.frame);
}

- (void)syncSungRowsAt:(double)now {
    if (_plain) return;
    for (NSUInteger i = 0; i < _sungCount; i++) {
        NSInteger index = _sung[i];
        SGRKaraokeLineView *row = _shown[@(index)];
        if (!row) continue;
        if ([self sungRowInPresentedViewport:row index:index]) {
            [_staleSung removeIndex:(NSUInteger)index];
            [row showTime:now];
        } else {
            [_staleSung addIndex:(NSUInteger)index];
        }
    }
}

- (void)syncReenteredSungRows {
    if (_plain || _syncingSung || !_staleSung.count) return;
    double now = NAN;
    for (NSUInteger i = 0; i < _sungCount; i++) {
        NSInteger index = _sung[i];
        if (![_staleSung containsIndex:(NSUInteger)index]) continue;
        SGRKaraokeLineView *row = _shown[@(index)];
        if (!row) {
            [_staleSung removeIndex:(NSUInteger)index];
            continue;
        }
        if (![self sungRowInPresentedViewport:row index:index]) continue;
        if (isnan(now)) now = [self clockMs];
        [_staleSung removeIndex:(NSUInteger)index];
        [row showTime:now];
    }
}

// Views for the lines just outside the visible part as well as in it, wherever that is: around the
// sung line while following the song, around wherever the page has been scrolled to while browsing.
// The ones further off are let go, so a long song costs a couple of dozen line views rather than
// one for every line, and the lines in sight are the only ones the compositor has to draw.
- (CFTimeInterval)lineCreationClock {
    return CACurrentMediaTime();
}

- (void)showLinesInSight {
    CFTimeInterval started = [self lineCreationClock];
    const CFTimeInterval creationBudgetSeconds = 0.001;
    if (_detached || !_tops.count) return;
    [self syncReenteredSungRows];
    CGFloat offset = ((CALayer *)_scroll.layer.presentationLayer ?: _scroll.layer).bounds.origin.y;
    if (_restoringRows) offset = _scroll.contentOffset.y;
    if (offset == _sightOffset && _focusTop == _sightFocus && _arrangement == _sightArrangement) return;
    _sightOffset = offset;
    _sightFocus = _focusTop;
    _sightArrangement = _arrangement;
    CGFloat height = self.bounds.size.height;
    CGFloat from = offset - kSightBehind * height, to = offset + (1 + kSightAhead) * height, slack = kSightSlack * height;
    if (_restoringRows) { from = offset; to = offset + height; }
    NSMutableArray<NSNumber *> *gone = [NSMutableArray array];
    id focusedElement = UIAccessibilityIsVoiceOverRunning() ? UIAccessibilityFocusedElement(UIAccessibilityNotificationVoiceOverIdentifier) : nil;
    for (NSNumber *key in _shown) {
        NSInteger index = key.integerValue;
        CGFloat top = [self topOfLine:index], bottom = top + [self heightOfLine:index];
        // Keep the element VoiceOver is reading even when playback moves it out of sight.
        BOOL focused = focusedElement == _shown[key];
        if (!focused && ![self isSung:index] && (bottom < from - slack || top > to + slack)) [gone addObject:key];
    }
    for (NSNumber *key in gone) {
        [self letGoOfLineView:_shown[key]];
        [_shown removeObjectForKey:key];
    }
    NSInteger count = (NSInteger)_tops.count;
    CGFloat middle = offset + height / 2;
    NSInteger lo = 0, hi = count;
    while (lo < hi) {
        NSInteger mid = lo + (hi - lo) / 2;
        if ([self topOfLine:mid] < middle) lo = mid + 1;
        else hi = mid;
    }
    NSInteger left = lo - 1, right = lo;
    NSUInteger made = 0;
    while (left >= 0 || right < count) {
        CGFloat l = left >= 0 ? [self topOfLine:left] : -INFINITY;
        CGFloat r = right < count ? [self topOfLine:right] : INFINITY;
        if (left >= 0 && l + [self heightOfLine:left] < from) {
            left = -1;
            l = -INFINITY;
        }
        if (r > to) { right = count; r = INFINITY; }
        if (left < 0 && right >= count) break;
        NSInteger index = middle - l <= r - middle ? left-- : right++;
        if (_shown[@(index)]) continue;
        if (!_restoringRows && (made == kLinesPerFrame || (made && [self lineCreationClock] - started >= creationBudgetSeconds))) {
            _sightOffset = -CGFLOAT_MAX;
            break;
        }
        [self viewForLine:index];
        made++;
    }
}

// One line's place in the stack: the anchor sits on the edge its text is aligned to, so it scales
// toward its own text, and it dims and blurs with its distance from what is sung.
- (void)placeLine:(SGRKaraokeLineView *)view at:(NSInteger)index animated:(BOOL)animated {
    CGFloat height = self.bounds.size.height;
    NSInteger distance = [self distanceOf:index], below = index - _focus;
    CGFloat left = view.right ? _builtWidth - _margin - view.bounds.size.width : _margin;
    CGFloat room = _backingRooms[index].doubleValue;
    BOOL revealed = [[self activeBackings] containsIndex:index];
    CGFloat rowHeight = view.bounds.size.height + [view backingShiftForReveal:revealed room:room];
    CGRect frame = CGRectMake(left, [self topOfLine:index], view.bounds.size.width, rowHeight);
    CGPoint center = CGPointMake(view.right ? CGRectGetMaxX(frame) : _margin, CGRectGetMidY(frame));
    CGFloat scale = distance == 0 ? 1 : kDimScale;
    CGAffineTransform transform = CGAffineTransformMakeScale(scale, scale);
    CGFloat steps = distance == 0 ? 0 : distance + (below < 0 ? kBlurBehind : kBlurAhead);
    view.blur = _browsing ? 0 : MIN(_maxBlur, steps * _blurScale);
    BOOL near = CGRectIntersectsRect(CGRectInset(self.bounds, 0, -height / 2), frame)
             || CGRectIntersectsRect(CGRectInset(self.bounds, 0, -height / 2), view.frame);
    void (^place)(void) = ^{
        if (room) [view setBackingRevealed:revealed room:room];
        view.center = center;
        view.transform = transform;
    };
    if (!animated || !near) {
        place();
        return;
    }
    NSTimeInterval delay = below > 0 ? MIN(0.3, below * 0.04) : 0;
    [UIView animateWithDuration:0.7 delay:delay usingSpringWithDamping:0.86 initialSpringVelocity:0
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:place completion:nil];
}

// The sung line rests at the anchor and the rest stack around it; lines below it follow a beat
// later, the further down the later, as Apple Music's do. A line sung over it stays where it is
// below, lit; the stack moves on to it once the line at the anchor is sung out.
- (void)placeLinesAnimated:(BOOL)animated {
    [self stir];
    if (!_tops.count) return;
    if (_browsing) {
        [self placeCreditAnimated:NO];
        [self updateScrollExtent];
        [self syncReenteredSungRows];
        return;
    }
    _focusTop = [self effectiveTopOfLine:(NSUInteger)MAX(_focus, 0)];
    [self showLinesInSight];
    for (NSNumber *key in _shown) [self placeLine:_shown[key] at:key.integerValue animated:animated];
    [self placeBreak];
    [self placeCreditAnimated:animated];
    [self updateScrollExtent];
}

- (void)updateScrollExtent {
    if (!_tops.count) return;
    CGFloat height = self.bounds.size.height;
    CGFloat anchor = _browsing ? _browseAnchor : [self restingAnchor];
    NSInteger openBreak = _browsing ? _browseBreak : _openBreak;
    CGFloat bottom = anchor + [self effectiveTopOfLine:_tops.count] - _focusTop + (openBreak >= 0 ? [self breakRoom] : 0);
    if (_credit.text.length) bottom = MAX(bottom, CGRectGetMaxY(_credit.frame));
    // The third mask stop is the last fully opaque point, before the fade and bottom controls.
    CGFloat visibleBottom = height * [_fade.locations[2] doubleValue];
    CGFloat lastTop = [self effectiveTopOfLine:_tops.count - 1] + (openBreak >= 0 ? [self breakRoom] : 0);
    _scroll.contentInset = UIEdgeInsetsMake(_focusTop, 0, MAX(MAX(0, lastTop - _focusTop), bottom - visibleBottom), 0);
}

// The credit, under the last line as Spotify's and Apple Music's are: it moves with the stack, so it is seen at the
// song's end or scrolled to, rather than over every line.
- (void)placeCreditAnimated:(BOOL)animated {
    if (!_tops.count || !_credit.text.length) return;
    CGFloat anchor = _browsing ? _browseAnchor : [self restingAnchor];
    NSInteger openBreak = _browsing ? _browseBreak : _openBreak;
    CGFloat width = MAX(self.bounds.size.width - 2 * _margin, 0);
    CGSize size = [_credit sizeThatFits:CGSizeMake(width, CGFLOAT_MAX)];
    CGFloat top = anchor + [self effectiveTopOfLine:_tops.count] - _focusTop + (openBreak >= 0 ? [self breakRoom] : 0) + kCreditGap;
    CGRect frame = CGRectMake(_margin, top, MIN(ceil(size.width), width), ceil(size.height));
    if (CGRectEqualToRect(_credit.frame, frame)) return;
    if (!animated || _credit.hidden) {
        _credit.frame = frame;
        return;
    }
    [UIView animateWithDuration:0.7 delay:0.3 usingSpringWithDamping:0.86 initialSpringVelocity:0
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:^{ self->_credit.frame = frame; } completion:nil];
}

// What a break is called: before the first line the intro; before a last line with no words, which some
// sources end a song with to mark where the singing stops, the outro; anywhere else an interlude.
static NSString *breakName(NSInteger line, NSArray<SGKaraokeLine *> *lines) {
    if (line <= 0) return SGL(@"settings.lyrics.break.intro", @"Intro");
    BOOL last = line == (NSInteger)lines.count - 1;
    if (last && !SGRLyricsHasWords(lines[(NSUInteger)line])) return SGL(@"settings.lyrics.break.outro", @"Outro");
    return SGL(@"settings.lyrics.break.interlude", @"Interlude");
}

// The dots, at the anchor for as long as a break is open, against the edge the line after it is on.
// They are only ever where they belong: they come and go by their own timeline, not by moving.
- (void)placeBreak {
    if (_openBreak < 0) {
        [_dots removeFromSuperview];
        return;
    }
    if (!_dots) {
        _dots = [[SGRKaraokeBreakView alloc] initWithFont:_font];
        _dotsLine = -1;
    }
    if (_dotsLine != _openBreak) {
        _dots.rightToLeft = SGRKaraokeReadsRightToLeft(SGKaraokeLineText(_lines[(NSUInteger)_openBreak]));
        _dots.label = SGFlag(SGRKeyLyricsBreakLabels, NO) ? breakName(_openBreak, _lines) : nil;
        [_dots playFrom:_breaks[_openBreak].start to:_breaks[_openBreak].end];
        _dotsLine = _openBreak;
    }
    if (_dots.superview != _scroll) [_scroll addSubview:_dots];
    _dots.right = alignsRight(_lines[(NSUInteger)_openBreak]);
    CGFloat top = [self topOfLine:_openBreak] - [self breakRoom];
    _dots.frame = CGRectMake(_margin, top, _builtWidth - 2 * _margin, _dots.bounds.size.height);
}

// A credit the source's terms require shows whatever Show source says (Shared/LyricsSources/SpicyLyrics.m).
- (void)creditTo:(NSString *)source {
    _creditSource = source;
    BOOL shown = source.length && (_crediting || SGLyricsCreditRequired(source));
    NSString *text = shown ? [NSString stringWithFormat:SGL(@"settings.lyrics.credit.from", @"Lyrics from %@"), source] : nil;
    _creditLinks = shown ? SGLyricsCreditLinks(source) : nil;
    _credit.accessibilityTraits = _creditLinks.count ? UIAccessibilityTraitLink : UIAccessibilityTraitStaticText;
    if (text == _credit.text || [text isEqualToString:_credit.text]) return;
    _credit.text = text;
    _credit.hidden = !_showing || !text.length;
    [self placeCreditAnimated:NO];
    [self updateScrollExtent];
}

- (NSArray *)accessibilityElements {
    NSMutableArray *elements = [NSMutableArray array];
    for (NSNumber *key in [[_shown allKeys] sortedArrayUsingSelector:@selector(compare:)]) [elements addObject:_shown[key]];
    if (_extrasBox && !_extrasBox.hidden) [elements addObject:_extrasBox];
    if (_status.showsNote && _statusBox.alpha > 0) [elements addObject:_status];
    if (!_credit.hidden) [elements addObject:_credit];
    if (_sing && !_sing.hidden) [elements addObject:_sing];
    return elements;
}

- (void)syncSiblings {
    if (_sample) return;
    for (UIView *sibling in self.superview.subviews) {
        if (sibling != self && _showing) sibling.alpha = 0;
    }
}

- (void)setShowing:(BOOL)showing {
    if (showing == _showing) return;
    _showing = showing;
    self.hidden = !showing;
    if (showing) [self queueAutomaticTranslation];
    if (showing && !_browsing) _scroll.contentOffset = CGPointZero;
    _credit.hidden = !showing || !_credit.text.length;
    if (!_sample) for (UIView *sibling in self.superview.subviews) {
        if (sibling != self) sibling.alpha = showing ? 0 : 1;
    }
}

static SPTPlayerState *lyricsPlayerState(void) {
    SPTPlayerState *state = SGPlayerState();
    if (state) return state;
    id player = SGKaraokePlayer();
    return [player respondsToSelector:@selector(state)] ? [(id<SPTPlayer>)player state] : nil;
}

// The player's position run on by the frame times the display will show and eased toward each new
// reading, so the sweep follows neither the callback's jitter nor the small jumps of the core's
// corrections. A seek or a new track is too far off to ease and is taken at once.
- (double)clockMs {
    NSInteger raw = [self positionMs];
    CFTimeInterval shown = [self frameTime];
    if (_seekAt) {
        // A paused player never moves, so the hold ends by the position or the time, not by motion.
        BOOL reported = raw >= 0 && labs(raw - _seekTo) <= kSeekNearMs;
        if (!reported && CACurrentMediaTime() - _seekAt < kSeekWait) {
            _clock = _seekTo;
            _reported = raw;
            _clockTime = shown;
            return _clock;
        }
        _seekAt = 0;
    }
    BOOL paused = _backingRooms != nil && !_sample && lyricsPlayerState().isPaused;
    BOOL running = !paused && raw != _reported;
    if (running) {
        _stillSince = 0;
    }
    else if (!_stillSince || raw != _reported) _stillSince = shown;
    double reported = raw + (running ? (shown - CACurrentMediaTime()) * 1000 : 0);
    double predicted = _clock + (running ? (shown - _clockTime) * 1000 : 0);
    double error = reported - predicted;
    // Easing toward a stationary scrub exactly on a cue could leave it just short of the boundary forever.
    _clock = paused || raw < 0 || fabs(error) > kClockSnapMs || (_backingRooms && !running) ? reported : predicted + error * kClockPull;
    _reported = raw;
    _clockTime = shown;
    return _clock;
}

- (void)holdAwake:(BOOL)wanted {
    if (_holdingAwake == wanted) return;
    _holdingAwake = wanted;
    SGRLyricsHoldAwake(self, wanted);
}

- (void)plainAwake {
    if (_sample || !_link) return;
    SPTPlayerState *state = lyricsPlayerState();
    CFTimeInterval now = CACurrentMediaTime();
    CFTimeInterval previousPause = _stillSince;
    NSInteger rest = plainRestPosition(state);
    if (rest != NSNotFound) {
        if (!_stillSince || rest != _reported) _stillSince = now;
        _reported = rest;
    } else _stillSince = 0;
    [self updateAwakeDeadline:previousPause];
}

- (void)cancelAwakeDeadline {
    [_plainRelease invalidate];
    _plainRelease = nil;
}

- (void)updateAwakeDeadline:(CFTimeInterval)previousPause {
    double left = _stillSince ? _stillSince + kAwakeAfterPause - CACurrentMediaTime() : kAwakeAfterPause;
    BOOL hold = _link && _showing && _tops.count && _lines.count && SGRLyricsKeepAwakeOn() && left > 0;
    [self holdAwake:hold];
    if (hold && _stillSince == previousPause && _plainRelease.valid) return;
    // A seek, resume, or a change of visibility replaces the pending release, not the pause epoch.
    [self cancelAwakeDeadline];
    if (hold && _stillSince) {
        __weak typeof(self) weakSelf = self;
        _plainRelease = [NSTimer timerWithTimeInterval:left repeats:NO block:^(NSTimer *timer) {
            SGRKaraokeView *view = weakSelf;
            if (!view || view->_plainRelease != timer) return;
            view->_plainRelease = nil;
            if (view->_plain && view->_link && view->_tops.count) [view plainAwake];
            else [view holdAwake:NO];
        }];
        [NSRunLoop.mainRunLoop addTimer:_plainRelease forMode:NSRunLoopCommonModes];
    }
}

- (void)tick {
    if (_seekAt || _scroll.isTracking || _scroll.isDecelerating) [self stir];
    NSString *track = _sample ? @"sample" : SGKaraokePlayingTrack();
    if (!(track == _track || [track isEqualToString:_track])) {
        SGLog(@"karaoke: page shows track %@, lyrics %@", track, [self linesFor:track] ? @"captured" : @"not captured yet");
        _track = track;
        [self leaveTranslationPage];
        _seekAt = 0;
        _seekTo = 0;
        _stillSince = 0;   // the last song's pause says nothing of this one's
        [self stir];   // a new song is drawn at full rate, paused or not
        [self dropLines];
    }
    NSArray<SGKaraokeLine *> *kept = _lines && track ? [self linesFor:track] : nil;
    if (kept && kept != _lines && kept != _reconciled) {
        if (SGRKaraokeSamePresentedLines(_lines, kept)) {
            // Pending analysis, prepared extras and row actions belong to this snapshot's object identities.
            _reconciled = kept;
            [self creditTo:SGLyricsCreditFor(track)];
        } else if (SGRKaraokeSameSourceLines(_lines, kept) && SGRKaraokeTranslationsDiffer(_lines, kept)) {
            // The keeper replaces provider translations on a target change. Adopt removals and
            // replacements through the same in-place restyle as the first community reply.
            SGLog(@"karaoke: translations of %@ changed", track);
            if (_tops) {
                _lines = kept;
                [self timeLines];
                [self restyle];
            } else {
                // Nothing placed yet, and a measure may be in flight in the old style: it is dropped, and
                // the translated lines are built below as new ones.
                _lines = nil;
                _builtWidth = 0;
                [self dropMeasuredLines];
            }
        } else {
            // Selection and deferred replacements belong to the keeper, not the view.
            SGLog(@"karaoke: authoritative lines of %@ replaced what was shown", track);
            _lines = nil;
            _builtWidth = 0;
            [self creditTo:nil];
            [self dropMeasuredLines];
        }
    }
    if (!_lines && track && (_lines = [self linesFor:track])) {
        SGLog(@"karaoke: showing %lu lines of %@", (unsigned long)_lines.count, track);
        [self timeLines];
        [self setNeedsLayout];
    }
    BOOL failed = !_sample && !_lines.count && SGLyricsLoadFailed(track);
    _loadFailure.hidden = !failed;
    _loadFailure.enabled = failed && !SGKaraokeLooking(track);
    [self setShowing:_tops != nil || failed];
    // Keep screen on: held while lines are shown and the song moves, let go a few seconds into a pause.
    if (_plain && _lines.count) [self plainAwake];
    else if (!_sample && !_tops.count) {
        [self cancelAwakeDeadline];
        [self holdAwake:NO];
    }
    // The source is settled a moment after the lines are, so it is asked for until it answers.
    if (!_sample && _lines && !_creditSource) [self creditTo:SGLyricsCreditFor(track)];
    if (_plain && _lines.count) {
        [self alignFade];
        [self showLinesInSight];
        if (!_tops || _sightOffset == _scroll.contentOffset.y) {
            _link.paused = YES;
        }
        return;
    }
    if (!_tops.count) {
        if ([self frameTime] - _stirredAt > kCalmAfter) _link.paused = YES;
        return;
    }
    [self alignFade];

    CFTimeInterval previousPause = _stillSince;
    double now = [self clockMs];
    if (!_sample) [self updateAwakeDeadline:previousPause];
    _syncingSung = YES;
    [self arrangeAt:now glide:_sample != nil];   // the preview coming round glides back to its first line
    [self syncSungRowsAt:now];
    _syncingSung = NO;
    CFTimeInterval frame = [self frameTime];
    if (_dots.superview) [_dots showTime:now running:!_stillSince || frame - _stillSince < kStillFor at:frame];
    if (!_link || _link.paused || frame - _stirredAt <= kCalmAfter || _sightOffset != _scroll.contentOffset.y) return;
    if (_stillSince) {
        if (frame - _stillSince > kCalmAfter) _link.paused = YES;
        return;
    }
    [self parkUntilMotionAt:now frame:frame];
}

// Called after drawing so the decision includes the presented pronunciation and backing, not just
// the source's timing category.
- (void)parkUntilMotionAt:(double)now frame:(CFTimeInterval)frame {
    double next = _sample ? _sampleLength : INFINITY;
    for (NSUInteger i = 0; i < _sungCount; i++) {
        SGRKaraokeLineView *row = _shown[@(_sung[i])];
        if (!row) return;
        next = MIN(next, [row nextMotionAt:now]);
        if (next <= now) return;
    }
    // clockMs predicts at 1x, as does the CA timeline for the dots. At another speed keep
    // their per-frame corrections rather than projecting that clock across a sleep.
    // Sing can acquire lead while on, and retain it after switch-off. An output flush can
    // then advance this same state without a report; no wall-clock deadline is safe.
    if (!_sample && (SGPlayerState().playbackSpeed != 1 || SGSingOn() || SGSingHeldLead() > 0)) return;
    if (fabs(now - (_reported + (frame - CACurrentMediaTime()) * 1000)) > 2) return;
    next = MIN(next, _boundaries[_cursor + 1].ms);
    if (_backingRooms) next = MIN(next, _backingUntil);
    SGRKaraokeBreak b = _breaks[_boundaries[_cursor].last + 1];
    if (b.end > b.start && b.start > now) next = MIN(next, b.start);
    double collapse = b.end - kBreakCollapse * 1000;
    if (b.end > b.start && collapse > now) next = MIN(next, collapse);
    // Resume in time to receive the display callback targeting the boundary, not one frame later.
    double lead = _link.targetTimestamp - _link.timestamp;
    double wait = frame - CACurrentMediaTime() + (next - now) / 1000.0 - lead;
    if (wait <= lead) return;
    _link.paused = YES;
    if (!isfinite(next)) return;   // last line: reports and UI events still wake the page
    __weak typeof(self) weakSelf = self;
    _boundaryWake = [NSTimer timerWithTimeInterval:wait repeats:NO block:^(NSTimer *timer) {
        [weakSelf resumeFrames];
    }];
    [NSRunLoop.mainRunLoop addTimer:_boundaryWake forMode:NSRunLoopCommonModes];
}

// The keeper retires stale requests; retry never creates a separate UI-only lookup.
- (void)retryLyrics {
    SGLyricsRetry(_track);
    [self tick];
}

// What is sung at `now` lit and the stack arranged around it; a jump of more than a couple of lines is
// placed at once, unless it is a tapped line gliding over.
- (void)arrangeAt:(double)now glide:(BOOL)glide {
    NSInteger sung[kMostSung], focus, openBreak;
    NSUInteger count = [self sungAt:now into:sung focus:&focus openBreak:&openBreak];
    NSIndexSet *revealed = [self revealedBackingsAt:now];
    BOOL backingChanged = revealed != _revealedBackings && ![revealed isEqualToIndexSet:_revealedBackings];
    _revealedBackings = revealed;
    if (backingChanged || focus != _focus || openBreak != _openBreak || count != _sungCount || memcmp(sung, _sung, count * sizeof(NSInteger))) {
        // Lines sung out go back to dim, lines coming in light up, the ones sung throughout carry on.
        for (NSUInteger i = 0; i < _sungCount; i++) {
            BOOL still = NO;
            for (NSUInteger j = 0; j < count; j++) still = still || sung[j] == _sung[i];
            if (!still) {
                _shown[@(_sung[i])].active = NO;
                [_staleSung removeIndex:(NSUInteger)_sung[i]];
            }
        }
        for (NSUInteger j = 0; j < count; j++) {
            if (![self isSung:sung[j]]) [self viewForLine:sung[j]].active = YES;
        }
        BOOL jump = labs(focus - _focus) > 2;   // a seek, not the song moving on
        memcpy(_sung, sung, count * sizeof(NSInteger));
        _sungCount = count;
        _focus = focus;
        _openBreak = openBreak;
        _arrangement++;
        if (openBreak < 0) [_dots removeFromSuperview];
        [self placeLinesAnimated:glide || !jump];
    } else {
        [self showLinesInSight];   // the page may be scrolling by hand, or springing back
    }
}

// What is sung at `now`: each line from its start until it is sung out, so two voices over each
// other are both lit, and the last line begun on through the pause after it, as Apple Music keeps a
// line lit until the next one comes. A pause that is a break is the dots' instead, until the moment
// before its end when the line after it moves up to the anchor, sharp but not yet lit.
- (NSUInteger)sungAt:(double)now into:(NSInteger *)sung focus:(NSInteger *)focus openBreak:(NSInteger *)openBreak {
    if (_boundaries[_cursor + 1].ms <= now) ++_cursor;
    if (_boundaries[_cursor].ms > now || _boundaries[_cursor + 1].ms <= now) {
        NSUInteger lo = 0, hi = _boundaryCount;
        while (lo + 1 < hi) {
            NSUInteger mid = lo + (hi - lo) / 2;
            if (_boundaries[mid].ms <= now) lo = mid;
            else hi = mid;
        }
        _cursor = lo;
    }
    SGRVoiceBoundary *at = &_boundaries[_cursor];
    NSInteger nextLine = at->last + 1;
    SGRKaraokeBreak pause = _breaks[nextLine];
    *openBreak = -1;
    if (now >= pause.start && now < pause.end) {
        *focus = nextLine;
        if (now < pause.end - kBreakCollapse * 1000) *openBreak = nextLine;
        return 0;
    }
    memcpy(sung, at->sung, at->count * sizeof(*sung));
    *focus = at->count ? sung[0] : at->last;
    return at->count;
}

@end
