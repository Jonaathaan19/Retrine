#import "Core/SGCore.h"
#import "LyricsLook.h"
#import "LyricsTools.h"

@class SGLyricsMeaning;

static const CGFloat kDimAlpha = 0.3, kLift = 2.5;
static const CGFloat kBackingGap = 4;
// The translation and the romanized line of a line being sung, brighter than a line waiting but never
// as bright as the words.
static const CGFloat kTranslationLit = 0.6;
static const CGFloat kGlowRadius = 9;
// The room the sweep's mask leaves around the lit part of a word for its glow: past the widest shadow's
// visible tail, so the glow is cut nowhere but at the sweep's feathered edge (issue #68).
static const CGFloat kGlowReach = kGlowRadius * 4;
static const double kBreakCollapse = 0.5;

// Which of a line's texts are shown and how big, from the Lyrics page's order of the three and the
// lyrics menu's switches: the first shown is set at the lyrics' own size, and the next two keep the
// sizes of their places whatever is hidden above them, so a translation stays the smallest with the
// pronunciation off. A song is laid out and measured by one of these, so a change of it is a new one.
@interface SGRKaraokeStyle : NSObject
@property (nonatomic) SGRLyricsDrawingStyle drawingStyle;
@property (nonatomic, readonly) NSArray<NSNumber *> *order;   // SGRLyricsText, largest first, shown ones only
@property (nonatomic, readonly) UIFont *lyrics, *pronunciation, *translation;   // nil for a text not shown
@property (nonatomic, readonly) SGRKaraokeStyle *backing;   // the backing row's: smaller, its translation read with the line's
@property (nonatomic, readonly) BOOL generatesReading;
@property (nonatomic) BOOL hangul, hiragana;
// Filled on the layout worker before publication; source words are immutable and shared by snapshots.
@property (nonatomic, copy) NSDictionary<NSArray *, SGLyricsPreparedExtras *> *extras;
// How bright the pronunciation's waiting words and a romanized line are, waiting and sung, and the same for the
// translation and a cultural note: the usual ones times the Text sizes page's brightness, never above white.
@property (nonatomic, readonly) CGFloat spokenDim, spokenLit, translationDim, translationLit, noteDim, noteLit;
@property (nonatomic, readonly) CGFloat spokenSung;   // the pronunciation's words as they are sung, white at 100% and above
@property (nonatomic) BOOL japanese;   // the song has kana, so its kanji are read the Japanese way
// Furigana over the kanji of a Japanese song's words, nil while the Lyrics page has it off or the song has
// no kana. Set at a third of the lyrics' size, in the room that much more leading gives each row.
@property (nonatomic, strong) UIFont *furigana;
// Under each line its cultural note, if it has one, in the translation's place's size, dimmer.
@property (nonatomic, strong) UIFont *note;
- (instancetype)initWithSize:(CGFloat)size order:(NSArray<NSNumber *> *)order pronunciation:(BOOL)pronunciation translation:(BOOL)translation
                   romanised:(BOOL)romanised;
// The furigana's and the cultural note's fonts at their usual sizes, after the lyrics' and the translation's looks.
- (UIFont *)furiganaAt:(CGFloat)points;
- (UIFont *)noteAt:(CGFloat)points;
@end

// Where everything of a line goes, from its text alone: each word's frame and its place along the
// sweep, the translation's frame and the backing's top. The page lays every line of a song out with
// it off the main thread to stack them, and a line view lays itself out by it when it is made, so the
// two can never disagree about a height.
@interface SGRKaraokeLayout : NSObject
@property (nonatomic) BOOL right;
@property (nonatomic) CGFloat height;
@property (nonatomic, copy) NSArray<NSValue *> *lyricFrames, *spokenFrames;
@property (nonatomic, copy) NSArray<NSNumber *> *lyricOffsets, *spokenOffsets;
@property (nonatomic, copy) NSArray<SGKaraokeWord *> *spokenWords;
@property (nonatomic) CGRect translation;   // CGRectNull without one
@property (nonatomic) CGFloat backingTop;   // 0 without a backing row
@property (nonatomic) CGFloat backingRoom;
@property (nonatomic) CGRect note;           // CGRectNull without one
@end

@interface SGRKaraokeLineView : UIView
@property (nonatomic, readonly) SGKaraokeLine *line;
// Laid against the right edge: a line written right to left, or a second voice's written left to
// right. A backing row keeps to the edge of the line it hangs under, whatever script each is in.
@property (nonatomic, readonly) BOOL right;
@property (nonatomic) BOOL active;
@property (nonatomic, copy) BOOL (^activate)(void);
// What holding the line offers, as VoiceOver's own actions: Copy line, Share line, Share as card and Edit line, and
// Meaning where the page found one. Nil until the page hands them over; a backing row, and a preview, get none.
@property (nonatomic, copy) BOOL (^copyText)(void);
@property (nonatomic, copy) BOOL (^shareText)(void);
@property (nonatomic, copy) BOOL (^shareCard)(void);
@property (nonatomic, copy) BOOL (^editText)(void);
// Source identity captured when this row was built, so editing never re-indexes into a newer sheet.
@property (nonatomic, copy) NSString *sourceTrack;
@property (nonatomic, copy) NSString *correctionKey;
@property (nonatomic, copy) NSString *sourceText;
@property (nonatomic) BOOL corrected;
@property (nonatomic) CGFloat blur;
// under: the line a backing row hangs under, nil for a line of its own. sweepsEstimates: the words of a
// line timed only by the line are swept on their estimated times, rather than lit whole.
- (instancetype)initWithLine:(SGKaraokeLine *)line width:(CGFloat)width style:(SGRKaraokeStyle *)style under:(SGRKaraokeLineView *)under
                     blurred:(BOOL)blurred sweepsEstimates:(BOOL)sweepsEstimates;
- (void)showTime:(double)ms;
- (double)nextMotionAt:(double)ms;
- (CGFloat)backingShiftForReveal:(BOOL)revealed room:(CGFloat)room;
- (void)setBackingRevealed:(BOOL)revealed room:(CGFloat)room;
// Every word lit and left so, for lyrics with no timing: nothing is sung, so nothing is dim.
- (void)showPlain;
- (void)markMeaning:(NSArray<SGLyricsMeaning *> *)meanings;
// Where the bubble can be tapped, in the line's own space; CGRectNull without one.
@property (nonatomic, readonly) CGRect bubbleTarget;
@end

// Three dots in place of the lines through an instrumental break, the way Apple Music keeps a long
// pause from reading as lyrics gone missing: they come in as the break begins, breathe while it
// lasts, fill one after another over its length and swell and go as the next line comes up.
//
// All of it is one Core Animation timeline the length of the break, on a layer whose clock is laid
// against the song's: set once as the break opens and again only when the song jumps, stops or
// starts, so the frames in between cost the page nothing. The view itself is moved by the page like
// a line, so the clock is a layer inside it, where a stopped clock cannot stop that move too.
@interface SGRKaraokeBreakView : UIView
@property (nonatomic) BOOL right;         // against the right edge, where the line after it is
@property (nonatomic) BOOL rightToLeft;   // filling from the right, the way the line after it reads
// A word beside the dots naming the break (Intro, Interlude, Outro), nil for none. It comes and goes with them.
@property (nonatomic, copy) NSString *label;
- (instancetype)initWithFont:(UIFont *)font;
- (void)playFrom:(NSInteger)start to:(NSInteger)end;
- (void)showTime:(double)ms running:(BOOL)running at:(CFTimeInterval)shown;
@end

#pragma GCC visibility push(hidden)
BOOL SGRKaraokeReadsRightToLeft(NSString *text);
NSString *SGRKaraokeReadingFragment(NSString *reading, NSString *source, NSRange part);
SGRKaraokeLayout *SGRKaraokeLayoutForLine(SGKaraokeLine *line, CGFloat width, SGRKaraokeStyle *style, NSInteger right);
NSArray<SGKaraokeLine *> *SGRKaraokeLayoutSnapshots(NSArray<SGKaraokeLine *> *lines);
BOOL SGRKaraokeTranslationsDiffer(NSArray<SGKaraokeLine *> *before, NSArray<SGKaraokeLine *> *after);
BOOL SGRKaraokeSamePresentedLines(NSArray<SGKaraokeLine *> *a, NSArray<SGKaraokeLine *> *b);
BOOL SGRKaraokeSameSourceLines(NSArray<SGKaraokeLine *> *a, NSArray<SGKaraokeLine *> *b);
NSArray<NSNumber *> *SGRKaraokeLineTops(NSArray<SGKaraokeLine *> *lines, CGFloat width, SGRKaraokeStyle *style, CGFloat gap,
                                       BOOL progressive, NSArray<NSNumber *> **backingRooms);
void SGRKaraokeSetWordScales(CGFloat glow, CGFloat wave);
#pragma GCC visibility pop

// Laid against the right edge: a line written right to left, or a second voice's written left to right.
static inline BOOL alignsRight(SGKaraokeLine *line) {
    return (line.align == SGKaraokeAlignTrailing) != SGRKaraokeReadsRightToLeft(SGKaraokeLineText(line));
}

// A text as holding a line offers it, nil for one there is nothing to offer for: an empty one, or one holding only a
// break's mark, as an instrumental break's does.
static inline NSString *holdableText(NSString *text) {
    return [text rangeOfCharacterFromSet:NSCharacterSet.alphanumericCharacterSet].location == NSNotFound ? nil : text;
}

static inline NSString *heldLineText(SGKaraokeLine *line) {
    return holdableText(SGKaraokeLineText(line));
}

// The rate the page's display link asks for, asked for here too: an animation that settles for less
// could hold the player's own 120 Hz animations down, as a link asking for 60 once did.
static inline CAFrameRateRange lyricsFrameRate(void) {
    return SGEnabled(SGRKeyLyricsFullRate) ? CAFrameRateRangeMake(80, 120, 120) : CAFrameRateRangeMake(30, 60, 60);
}
