#import "SGRKaraokeInternal.h"
#import "LyricsText.h"

static const CGFloat kRowTighten = 2;
// The (oh, aye) hanging under a line: smaller, a little dimmer, and just clear of it.
static const CGFloat kBackingScale = 0.62;
// A cultural note waiting its line's turn, dimmer than a translation waiting: it is read once, not sung along to.
static const CGFloat kNoteDim = 0.22;

// Whether a line is written right to left, told by its first letter the way the Unicode bidi algorithm
// tells a paragraph's direction. Each line is asked on its own, since a song can mix scripts, and the
// phone's language has no say in it.
BOOL SGRKaraokeReadsRightToLeft(NSString *text) {
    static NSCharacterSet *rightToLeft, *leftToRight;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableCharacterSet *scripts = [NSMutableCharacterSet new];
        [scripts addCharactersInRange:NSMakeRange(0x0590, 0x370)];    // Hebrew, Arabic, Syriac, Thaana, N'Ko and on
        [scripts addCharactersInRange:NSMakeRange(0xFB1D, 0x2E3)];    // Hebrew and Arabic presentation forms
        [scripts addCharactersInRange:NSMakeRange(0xFE70, 0x90)];     // Arabic presentation forms B
        [scripts addCharactersInRange:NSMakeRange(0x10800, 0x800)];   // the old scripts written right to left
        [scripts addCharactersInRange:NSMakeRange(0x1E800, 0x800)];   // Mende Kikakui and Adlam
        NSMutableCharacterSet *letters = [NSCharacterSet.letterCharacterSet mutableCopy];
        [letters formIntersectionWithCharacterSet:scripts.invertedSet];
        leftToRight = [letters copy];
        [scripts formIntersectionWithCharacterSet:NSCharacterSet.letterCharacterSet];
        rightToLeft = [scripts copy];
    });
    NSUInteger first = [text rangeOfCharacterFromSet:rightToLeft].location;
    return first != NSNotFound && first < [text rangeOfCharacterFromSet:leftToRight].location;
}

#pragma mark - how a line is set

// The second and third place's sizes, as shares of the first: Apple Music's 20 and 16 under its 30.
static const CGFloat kSecondShare = 0.67, kThirdShare = 0.54;

// A size times the Text sizes page's share of it, the usual size left exactly as it was at 100%.
static CGFloat scaledPoints(CGFloat points, NSInteger scale) {
    return scale == 100 ? points : round(points * scale / 100.0);
}

// A brightness times the Text sizes page's share of it, never above white.
static CGFloat brightened(CGFloat alpha, NSInteger brightness) {
    return brightness == 100 ? alpha : MIN(1, alpha * brightness / 100.0);
}

// What hangs off a text (its romanized line, furigana, a cultural note) is set a step lighter than the text.
static UIFontWeight lighterWeight(NSInteger weight) {
    return weight <= 0 ? UIFontWeightRegular : weight == 1 ? UIFontWeightMedium : UIFontWeightSemibold;
}

@implementation SGRKaraokeStyle {
    UIFontWeight _lyricsWeight, _spokenWeight;
}

- (instancetype)initWithSize:(CGFloat)size order:(NSArray<NSNumber *> *)order pronunciation:(BOOL)pronunciation translation:(BOOL)translation
                   romanised:(BOOL)romanised {
    if (!(self = [super init])) return nil;
    SGRLyricsTextLook looks[3] = {SGRLyricsTextLookOf(SGRLyricsTextLyrics), SGRLyricsTextLookOf(SGRLyricsTextPronunciation),
                                  SGRLyricsTextLookOf(SGRLyricsTextTranslation)};
    _lyricsWeight = SGRLyricsTextFontWeight(looks[SGRLyricsTextLyrics].weight);
    _spokenWeight = SGRLyricsTextFontWeight(looks[SGRLyricsTextPronunciation].weight);
    _spokenDim = brightened(kDimAlpha, looks[SGRLyricsTextPronunciation].brightness);
    _spokenLit = brightened(kTranslationLit, looks[SGRLyricsTextPronunciation].brightness);
    _spokenSung = brightened(1, looks[SGRLyricsTextPronunciation].brightness);
    _translationDim = brightened(kDimAlpha, looks[SGRLyricsTextTranslation].brightness);
    _translationLit = brightened(kTranslationLit, looks[SGRLyricsTextTranslation].brightness);
    _noteDim = brightened(kNoteDim, looks[SGRLyricsTextTranslation].brightness);
    _noteLit = _translationLit;
    CGFloat sizes[3] = {size, round(size * kSecondShare), round(size * kThirdShare)};
    _generatesReading = romanised;
    NSMutableArray<NSNumber *> *shown = [NSMutableArray array];
    for (NSUInteger place = 0; place < order.count && place < 3; place++) {
        SGRLyricsText text = order[place].integerValue;
        if (text < SGRLyricsTextLyrics || text > SGRLyricsTextTranslation) continue;
        if ((text == SGRLyricsTextPronunciation && !pronunciation && !romanised) || (text == SGRLyricsTextTranslation && !translation)) continue;
        CGFloat points = scaledPoints(shown.count ? sizes[place] : size, looks[text].scale);
        UIFont *font = [UIFont systemFontOfSize:points weight:SGRLyricsTextFontWeight(looks[text].weight)];
        if (text == SGRLyricsTextLyrics) _lyrics = font;
        else if (text == SGRLyricsTextPronunciation) _pronunciation = font;
        else _translation = font;
        [shown addObject:@(text)];
    }
    if (!_lyrics) {   // an order without the lyrics in it is not one to trust
        _lyrics = [UIFont systemFontOfSize:scaledPoints(size, looks[SGRLyricsTextLyrics].scale) weight:_lyricsWeight];
        [shown insertObject:@(SGRLyricsTextLyrics) atIndex:0];
    }
    _order = shown;
    return self;
}

// Furigana over the lyrics and a cultural note under the translation, sized and weighted after the text they belong to.
- (UIFont *)furiganaAt:(CGFloat)points {
    SGRLyricsTextLook look = SGRLyricsTextLookOf(SGRLyricsTextLyrics);
    return [UIFont systemFontOfSize:round(scaledPoints(points, look.scale)) weight:lighterWeight(look.weight)];
}

- (UIFont *)noteAt:(CGFloat)points {
    SGRLyricsTextLook look = SGRLyricsTextLookOf(SGRLyricsTextTranslation);
    return [UIFont systemFontOfSize:round(scaledPoints(points, look.scale)) weight:lighterWeight(look.weight)];
}

- (SGRKaraokeStyle *)backing {
    SGRKaraokeStyle *backing = [SGRKaraokeStyle new];
    backing.drawingStyle = _drawingStyle;
    backing->_lyricsWeight = _lyricsWeight;
    backing->_spokenWeight = _spokenWeight;
    backing->_spokenDim = _spokenDim;
    backing->_spokenLit = _spokenLit;
    backing->_spokenSung = _spokenSung;
    backing->_translationDim = _translationDim;
    backing->_translationLit = _translationLit;
    backing->_noteDim = _noteDim;
    backing->_noteLit = _noteLit;
    backing.extras = _extras;
    backing->_lyrics = [UIFont systemFontOfSize:round(_lyrics.pointSize * kBackingScale) weight:_lyricsWeight];
    if (_pronunciation) backing->_pronunciation = [UIFont systemFontOfSize:round(_pronunciation.pointSize * kBackingScale) weight:_spokenWeight];
    NSMutableArray<NSNumber *> *order = [_order mutableCopy];
    [order removeObject:@(SGRLyricsTextTranslation)];
    backing->_order = order;
    return backing;
}

@end

#pragma mark - where a line's words go

// Between a row of words and the row spelling them out under it, between one such pair and the next,
// and between two texts of a line set apart.
static const CGFloat kPairTighten = 2, kPairGap = 4, kPartGap = 6;

@implementation SGRKaraokeLayout
@end

// Whether the line has a kanji its furigana would read: only then does its row make room above it.
static BOOL hasKanji(SGKaraokeLine *line) {
    NSString *text = SGKaraokeLineText(line);
    return text.length && [text rangeOfString:@"\\p{Han}" options:NSRegularExpressionSearch].location != NSNotFound;
}

// A run of words set in rows as wide as the page: where each goes along its row, which row, and where
// it sits along the sweep, the rows laid end to end. A joined word follows the one before it flush:
// the scripts that do not space their words would otherwise read with a gap between every syllable.
// A word timed syllable by syllable is a run of one word and the joined ones after it, and a joined
// one that does not fit takes the whole run to the next row with it, so a word is never split; only
// a run that starts its row, or is wider than a row, is broken inside.
typedef struct {
    CGFloat x, width, offset;
    NSUInteger row;
} SGRPlace;

static NSUInteger flow(NSArray<SGKaraokeWord *> *words, UIFont *font, CGFloat width, SGRPlace *places) {
    NSDictionary *attributes = @{NSFontAttributeName: font};
    CGFloat space = ceil([@" " sizeWithAttributes:attributes].width), x = 0, offset = 0;
    NSUInteger row = 0;
    for (NSUInteger i = 0; i < words.count; i++) {
        CGFloat wide = ceil([words[i].text sizeWithAttributes:attributes].width);
        CGFloat lead = x > 0 && !words[i].joined ? space : 0;
        if (x > 0 && x + lead + wide > width) {
            NSUInteger first = i;
            while (first > 0 && words[first].joined) first--;
            CGFloat runWide = 0;
            for (NSUInteger k = first; k < words.count && (k == first || words[k].joined); k++) {
                runWide += ceil([words[k].text sizeWithAttributes:attributes].width);
            }
            if (words[i].joined && places[first].row == row && places[first].x > 0 && runWide <= width) {
                // The run restarts at the row's start, where a word takes no space before it.
                CGFloat from = places[first].x;
                for (NSUInteger k = first; k < i; k++) {
                    places[k].x -= from;
                    places[k].offset -= space;
                    places[k].row = row + 1;
                }
                x -= from;
                offset -= space;
                lead = 0;
            } else {
                x = lead = 0;
            }
            row++;
        }
        x += lead;
        offset += lead;
        places[i] = (SGRPlace){x, wide, offset, row};
        x += wide;
        offset += wide;
    }
    return words.count ? row + 1 : 0;
}

// A contextual reading has no character-by-character dictionary alignment. Divide it by the
// source's grapheme count, using cumulative boundaries so no reading grapheme is lost or repeated.
NSString *SGRKaraokeReadingFragment(NSString *reading, NSString *source, NSRange part) {
    __block NSUInteger count = 0, before = 0, through = 0;
    [source enumerateSubstringsInRange:NSMakeRange(0, source.length) options:NSStringEnumerationByComposedCharacterSequences
        usingBlock:^(NSString *substring, NSRange range, NSRange enclosing, BOOL *stop) {
            count++;
            if (NSMaxRange(range) <= part.location) before++;
            if (NSMaxRange(range) <= NSMaxRange(part)) through++;
        }];
    NSMutableArray<NSNumber *> *boundaries = [NSMutableArray arrayWithObject:@0];
    [reading enumerateSubstringsInRange:NSMakeRange(0, reading.length) options:NSStringEnumerationByComposedCharacterSequences
        usingBlock:^(NSString *substring, NSRange range, NSRange enclosing, BOOL *stop) {
            [boundaries addObject:@(NSMaxRange(range))];
        }];
    NSUInteger graphemes = boundaries.count - 1;
    NSUInteger from = count ? (NSUInteger)round((double)graphemes * before / count) : 0;
    NSUInteger until = count ? (NSUInteger)round((double)graphemes * through / count) : graphemes;
    return [reading substringWithRange:NSMakeRange(boundaries[from].unsignedIntegerValue,
        boundaries[until].unsignedIntegerValue - boundaries[from].unsignedIntegerValue)];
}

// flow remains the owner of wrapping, including joined groups. Only a generated reading whose
// source crosses those rows is split; provider readings retain their timestamp-based alignment.
static NSArray<SGKaraokeWord *> *readingsForRows(SGKaraokeLine *line, UIFont *font, CGFloat width,
    NSArray<SGKaraokeWord *> *spoken, NSArray<NSValue *> *wordRanges, NSArray<NSValue *> **readingRanges) {
    SGRPlace *places = calloc(line.words.count + 1, sizeof(SGRPlace));
    flow(line.words, font, width, places);
    NSString *text = SGKaraokeLineText(line);
    NSMutableArray<SGKaraokeWord *> *words = [NSMutableArray array];
    NSMutableArray<NSValue *> *ranges = [NSMutableArray array];
    BOOL split = NO;
    for (NSUInteger j = 0; j < spoken.count; j++) {
        NSRange source = (*readingRanges)[j].rangeValue;
        NSMutableArray<NSValue *> *fragments = [NSMutableArray array];
        NSUInteger row = NSNotFound;
        for (NSUInteger i = 0; i < line.words.count; i++) {
            NSRange overlap = NSIntersectionRange(source, wordRanges[i].rangeValue);
            if (!overlap.length) continue;
            if (row == places[i].row) {
                fragments[fragments.count - 1] = [NSValue valueWithRange:NSUnionRange(fragments.lastObject.rangeValue, overlap)];
            } else {
                [fragments addObject:[NSValue valueWithRange:overlap]];
                row = places[i].row;
            }
        }
        if (fragments.count <= 1) {
            [words addObject:spoken[j]];
            [ranges addObject:(*readingRanges)[j]];
            continue;
        }
        split = YES;
        BOOL first = YES;
        for (NSUInteger k = 0; k < fragments.count; k++) {
            // Include separators between source words in exactly one fragment.
            NSUInteger from = k ? fragments[k].rangeValue.location : source.location;
            NSUInteger until = k + 1 < fragments.count ? fragments[k + 1].rangeValue.location : NSMaxRange(source);
            NSString *piece = SGRKaraokeReadingFragment(spoken[j].text, [text substringWithRange:source],
                NSMakeRange(from - source.location, until - from));
            if (!piece.length) continue;
            SGKaraokeWord *word = [SGKaraokeWord new];
            word.text = piece;
            // These are existing source-word clocks, not invented subdivisions of a word.
            word.start = NSIntegerMax;
            word.end = 0;
            for (NSUInteger i = 0; i < line.words.count; i++) {
                if (!NSIntersectionRange(NSMakeRange(from, until - from), wordRanges[i].rangeValue).length) continue;
                word.start = MIN(word.start, line.words[i].start);
                word.end = MAX(word.end, line.words[i].end);
            }
            word.joined = first ? spoken[j].joined : YES;
            first = NO;
            [words addObject:word];
            [ranges addObject:[NSValue valueWithRange:NSMakeRange(from, until - from)]];
        }
    }
    free(places);
    if (!split) return spoken;
    *readingRanges = ranges;
    return words;
}

// Written right to left, rows are laid out left to right and turned around, so the first word is at
// the right edge and each row runs leftwards from it. Then each group of rows goes against the line's
// edge, a second voice's against the far one, as Apple Music sets the two sides of a duet apart; a
// group too wide to fit stays where its first word put it.
static void settle(CGRect *frames, NSUInteger *groups, NSUInteger count, NSUInteger groupCount, CGFloat width, BOOL rightToLeft, BOOL right) {
    if (rightToLeft) {
        for (NSUInteger i = 0; i < count; i++) frames[i].origin.x = width - CGRectGetMaxX(frames[i]);
    }
    for (NSUInteger g = 0; g < groupCount; g++) {
        CGRect extent = CGRectNull;
        for (NSUInteger i = 0; i < count; i++) {
            if (groups[i] == g) extent = CGRectUnion(extent, frames[i]);
        }
        if (CGRectIsNull(extent)) continue;
        CGFloat shift = right ? width - CGRectGetMaxX(extent) : -CGRectGetMinX(extent);
        if (right ? shift <= 0 : shift >= 0) continue;
        for (NSUInteger i = 0; i < count; i++) {
            if (groups[i] == g) frames[i].origin.x += shift;
        }
    }
}

static NSArray<NSValue *> *boxedFrames(CGRect *frames, NSUInteger count) {
    NSMutableArray<NSValue *> *boxed = [NSMutableArray arrayWithCapacity:count];
    for (NSUInteger i = 0; i < count; i++) [boxed addObject:[NSValue valueWithCGRect:frames[i]]];
    return boxed;
}

static NSArray<NSNumber *> *offsetsOf(SGRPlace *places, NSUInteger count) {
    NSMutableArray<NSNumber *> *offsets = [NSMutableArray arrayWithCapacity:count];
    for (NSUInteger i = 0; i < count; i++) [offsets addObject:@(places[i].offset)];
    return offsets;
}

// A text of words on its own, from `top`; returns where it ends.
static CGFloat layRun(NSArray<SGKaraokeWord *> *words, UIFont *font, CGFloat width, BOOL right, CGFloat top,
                      NSArray<NSValue *> **frames, NSArray<NSNumber *> **offsets, CGFloat ruby) {
    NSUInteger count = words.count;
    SGRPlace *places = calloc(count + 1, sizeof(SGRPlace));
    CGRect *rects = calloc(count + 1, sizeof(CGRect));
    NSUInteger *groups = calloc(count + 1, sizeof(NSUInteger));
    NSUInteger rows = flow(words, font, width, places);
    // Furigana sit in room above each row of words: the row is that much taller, the words that much lower in it.
    CGFloat row = ceil(font.lineHeight) - kRowTighten + ruby, high = ceil(font.lineHeight);
    for (NSUInteger i = 0; i < count; i++) {
        rects[i] = CGRectMake(places[i].x, top + ruby + places[i].row * row, places[i].width, high);
        groups[i] = places[i].row;
    }
    NSMutableString *text = [NSMutableString string];
    for (SGKaraokeWord *word in words) [text appendString:word.text];
    settle(rects, groups, count, rows, width, SGRKaraokeReadsRightToLeft(text), right);
    *frames = boxedFrames(rects, count);
    *offsets = offsetsOf(places, count);
    free(places);
    free(rects);
    free(groups);
    return top + ruby + (rows ? rows - 1 : 0) * row + high;
}

// Two texts of words where the second spells out the first, or the first the second: each row of the
// leading one with the other's words under it, each under the word it starts with, as Apple Music sets
// its pronunciation, so a syllable reads under the syllable it sounds. Returns where the pair ends.
// leadRuby and underRuby: room for furigana above each row of the lead, or above each row set under it.
static CGFloat layPair(NSArray<SGKaraokeWord *> *lead, UIFont *leadFont, NSArray<SGKaraokeWord *> *under, UIFont *underFont,
                       CGFloat width, BOOL right, CGFloat top, NSArray<NSValue *> **leadFrames, NSArray<NSNumber *> **leadOffsets,
                       NSArray<NSValue *> **underFrames, NSArray<NSNumber *> **underOffsets, CGFloat leadRuby, CGFloat underRuby,
                       NSArray<NSValue *> *leadRanges, NSArray<NSValue *> *underRanges, BOOL underFirst) {
    NSUInteger leads = lead.count, unders = under.count, count = leads + unders;
    SGRPlace *places = calloc(count + 1, sizeof(SGRPlace));
    CGRect *rects = calloc(count + 1, sizeof(CGRect));
    NSUInteger *groups = calloc(count + 1, sizeof(NSUInteger));
    NSUInteger rows = flow(lead, leadFont, width, places);
    flow(under, underFont, width, places + leads);   // for their places along their own sweep
    // Generated readings retain source spans even when every clock is zero. Provider readings,
    // which have no source ranges, retain their timestamp-based alignment.
    NSUInteger *matched = calloc(unders + 1, sizeof(NSUInteger));
    for (NSUInteger j = 0, i = 0; j < unders; j++) {
        if (leadRanges && underRanges) {
            while (i + 1 < leads && NSMaxRange(leadRanges[i].rangeValue) <= underRanges[j].rangeValue.location) i++;
        } else {
            while (i + 1 < leads && lead[i + 1].start <= under[j].start) i++;
        }
        matched[j] = i;
    }
    CGFloat leadRow = ceil(leadFont.lineHeight) - kRowTighten, leadHigh = ceil(leadFont.lineHeight);
    CGFloat underRow = ceil(underFont.lineHeight) - kRowTighten + underRuby, underHigh = ceil(underFont.lineHeight);
    CGFloat space = ceil([@" " sizeWithAttributes:@{NSFontAttributeName: underFont}].width);
    CGFloat y = top, bottom = top;
    NSUInteger j = 0;
    for (NSUInteger r = 0; r < rows; r++) {
        CGFloat rowTop = y;
        y += leadRuby;
        for (NSUInteger i = 0; i < leads; i++) {
            if (places[i].row != r) continue;
            rects[i] = CGRectMake(places[i].x, y, places[i].width, leadHigh);
            groups[i] = r;
        }
        bottom = y + leadHigh;
        // Under the row, each word at the start of its own, pushed along past the one before it, and the
        // pieces of one word flush together, the way the row above has them. A row spelled out wider than
        // it is written, as Korean is, cannot keep to its words and still fit: it is set as plain words
        // from the edge instead, in as many rows as it takes.
        NSUInteger from = j, until = j;
        while (until < unders && places[matched[until]].row == r) until++;
        CGFloat underTop = y + leadHigh - kPairTighten + underRuby, reached = 0;
        BOOL fits = YES;
        for (NSUInteger k = from; k < until && fits; k++) {
            BOOL flush = k > from && under[k].joined;
            CGFloat x = flush ? reached : MAX(places[matched[k]].x, reached + (reached > 0 ? space : 0));
            rects[leads + k] = CGRectMake(x, underTop, places[leads + k].width, underHigh);
            reached = x + places[leads + k].width;
            fits = reached <= width;
        }
        NSUInteger subRow = 0;
        if (!fits) {
            reached = 0;
            for (NSUInteger k = from; k < until; k++) {
                CGFloat wide = places[leads + k].width, lead = reached > 0 && !under[k].joined ? space : 0;
                if (reached > 0 && reached + lead + wide > width) {
                    subRow++;
                    reached = lead = 0;
                }
                rects[leads + k] = CGRectMake(reached + lead, underTop + subRow * underRow, wide, underHigh);
                reached += lead + wide;
            }
        }
        for (NSUInteger k = from; k < until; k++) groups[leads + k] = r;
        j = until;
        BOOL any = until > from;
        if (any) bottom = underTop + subRow * underRow + underHigh;
        // A fragmented generated reading can be the first visible role, but its source rows
        // still own the fragments. Exchange the two blocks inside each row, not their wrapping.
        if (underFirst && any) {
            CGFloat underHeight = bottom - underTop;
            for (NSUInteger k = from; k < until; k++) rects[leads + k].origin.y -= underTop - rowTop;
            for (NSUInteger i = 0; i < leads; i++) {
                if (places[i].row == r) rects[i].origin.y = rowTop + underHeight - kPairTighten + leadRuby;
            }
            bottom = rowTop + underHeight - kPairTighten + leadRuby + leadHigh;
        }
        y = any ? bottom + kPairGap : y + leadRow;
    }
    NSMutableString *text = [NSMutableString string];
    for (SGKaraokeWord *word in lead) [text appendString:word.text];
    settle(rects, groups, count, rows, width, SGRKaraokeReadsRightToLeft(text), right);
    *leadFrames = boxedFrames(rects, leads);
    *underFrames = boxedFrames(rects + leads, unders);
    *leadOffsets = offsetsOf(places, leads);
    *underOffsets = offsetsOf(places + leads, unders);
    free(places);
    free(rects);
    free(groups);
    free(matched);
    return bottom;
}

// A text set as a block, wrapping as a label does, from `top`.
static CGRect blockFrame(NSString *text, UIFont *font, CGFloat width, CGFloat top) {
    CGRect bounds = [text boundingRectWithSize:CGSizeMake(width, CGFLOAT_MAX) options:NSStringDrawingUsesLineFragmentOrigin
                                    attributes:@{NSFontAttributeName: font} context:nil];
    return CGRectMake(0, top, width, ceil(bounds.size.height));
}

// The texts a line has, in the style's order, the lyrics and their pronunciation set as a pair where
// the order has them side by side, and the backing row after that. `right` is the side a backing
// row keeps to, its line's; -1 for a line of its own, which takes its side from its voice and script.
SGRKaraokeLayout *SGRKaraokeLayoutForLine(SGKaraokeLine *line, CGFloat width, SGRKaraokeStyle *style, NSInteger right) {
    SGRKaraokeLayout *layout = [SGRKaraokeLayout new];
    layout.right = right >= 0 ? right : alignsRight(line);
    layout.translation = layout.note = CGRectNull;
    SGLyricsPreparedExtras *extras = line.words.count ? style.extras[line.words] : nil;
    SGKaraokeLine *pronunciation = line.pronunciation ?: extras.pronunciation;
    NSArray *wordRanges = line.pronunciation ? nil : extras.wordRanges;
    NSArray *readingRanges = line.pronunciation ? nil : extras.sourceRanges;
    NSArray<SGKaraokeWord *> *spoken = style.pronunciation ? pronunciation.words : nil;
    NSString *translation = style.translation ? line.translation : nil;
    // A translator hands back a line already in the language as it was; the line says it once. It stays
    // translated, so it is not asked again.
    NSString *lineText = translation.length ? SGKaraokeLineText(line) : nil;
    if (translation.length && [SGLyricsBareText(translation) isEqualToString:SGLyricsBareText(lineText)]) translation = nil;
    NSMutableArray<NSNumber *> *parts = [NSMutableArray array];
    for (NSNumber *text in style.order) {
        if (text.integerValue == SGRLyricsTextPronunciation && !spoken.count) continue;
        if (text.integerValue == SGRLyricsTextTranslation && !translation.length) continue;
        [parts addObject:text];
    }
    NSArray<NSValue *> *frames;
    NSArray<NSNumber *> *offsets;
    CGFloat y = 0;
    for (NSUInteger p = 0; p < parts.count; p++) {
        SGRLyricsText text = parts[p].integerValue;
        if (p > 0) y += kPartGap;
        if (text == SGRLyricsTextTranslation) {
            layout.translation = blockFrame(translation, style.translation, width, y);
            y = CGRectGetMaxY(layout.translation);
            continue;
        }
        BOOL lyrics = text == SGRLyricsTextLyrics;
        BOOL paired = p + 1 < parts.count && parts[p + 1].integerValue != SGRLyricsTextTranslation;
        if (paired) {
            NSArray<NSValue *> *pairedFrames;
            NSArray<NSNumber *> *pairedOffsets;
            NSArray<SGKaraokeWord *> *unfragmented = spoken;
            if (wordRanges && readingRanges)
                spoken = readingsForRows(line, style.lyrics, width, spoken, wordRanges, &readingRanges);
            BOOL lyricFlow = lyrics || spoken != unfragmented;
            // The lyrics' rows make room for furigana above them, whichever of the two leads.
            CGFloat ruby = style.furigana && hasKanji(line) ? ceil(style.furigana.lineHeight) : 0;
            y = layPair(lyricFlow ? line.words : spoken, lyricFlow ? style.lyrics : style.pronunciation,
                        lyricFlow ? spoken : line.words, lyricFlow ? style.pronunciation : style.lyrics,
                        width, layout.right, y, &frames, &offsets, &pairedFrames, &pairedOffsets, lyricFlow ? ruby : 0, lyricFlow ? 0 : ruby,
                        lyricFlow ? wordRanges : readingRanges, lyricFlow ? readingRanges : wordRanges, !lyrics && lyricFlow);
            layout.lyricFrames = lyricFlow ? frames : pairedFrames;
            layout.lyricOffsets = lyricFlow ? offsets : pairedOffsets;
            layout.spokenFrames = lyricFlow ? pairedFrames : frames;
            layout.spokenOffsets = lyricFlow ? pairedOffsets : offsets;
            p++;
            lyrics = YES;
        } else {
            y = layRun(lyrics ? line.words : spoken, lyrics ? style.lyrics : style.pronunciation, width, layout.right, y, &frames, &offsets,
                       lyrics && style.furigana && hasKanji(line) ? ceil(style.furigana.lineHeight) : 0);
            if (lyrics) {
                layout.lyricFrames = frames;
                layout.lyricOffsets = offsets;
            } else {
                layout.spokenFrames = frames;
                layout.spokenOffsets = offsets;
            }
        }
        if (lyrics && right < 0 && line.backing.words.count) {
            layout.backingTop = y + kBackingGap;
            layout.backingRoom = kBackingGap + SGRKaraokeLayoutForLine(line.backing, width, style.backing, layout.right).height;
            y += layout.backingRoom;
        }
    }
    layout.spokenWords = spoken;
    // A cultural note goes last, under everything the line shows, and only for a line of its own.
    if (right < 0 && style.note && line.note.length) {
        layout.note = blockFrame(line.note, style.note, width, y + kPartGap);
        y = CGRectGetMaxY(layout.note);
    }
    layout.height = y;
    return layout;
}

// Taken on main before dispatch: translators and AI results can replace these fields while text is
// measured. Words are immutable once built; the line objects, including their attached runs, are not.
static SGKaraokeLine *layoutSnapshot(SGKaraokeLine *line) {
    if (!line) return nil;
    SGKaraokeLine *copy = [line copy];
    copy.backing = layoutSnapshot(line.backing);
    copy.pronunciation = layoutSnapshot(line.pronunciation);
    return copy;
}

NSArray<SGKaraokeLine *> *SGRKaraokeLayoutSnapshots(NSArray<SGKaraokeLine *> *lines) {
    NSMutableArray<SGKaraokeLine *> *copies = [NSMutableArray arrayWithCapacity:lines.count];
    for (SGKaraokeLine *line in lines) [copies addObject:layoutSnapshot(line)];
    return copies;
}

// Keeper revisions can remove or replace provider text as well as add it. Compare the
// displayed translation strings, not array identity or whether either song has a translation.
BOOL SGRKaraokeTranslationsDiffer(NSArray<SGKaraokeLine *> *before, NSArray<SGKaraokeLine *> *after) {
    for (NSUInteger i = 0; i < before.count; i++) {
        if (![(before[i].translation ?: @"") isEqualToString:(after[i].translation ?: @"")]) return YES;
    }
    return NO;
}

static BOOL sameLineContent(SGKaraokeLine *a, SGKaraokeLine *b, BOOL includeExtras) {
    if (a == b) return YES;
    if (!a || !b || a.start != b.start || a.end != b.end || a.timing != b.timing ||
        a.align != b.align || a.words.count != b.words.count) return NO;
    if (includeExtras && (a.translationMade != b.translationMade || a.pronunciationMade != b.pronunciationMade ||
        ![(a.translation ?: @"") isEqualToString:b.translation ?: @""] ||
        ![(a.translationLanguage ?: @"") isEqualToString:b.translationLanguage ?: @""] ||
        ![(a.note ?: @"") isEqualToString:b.note ?: @""])) return NO;
    for (NSUInteger i = 0; i < a.words.count; i++) {
        SGKaraokeWord *left = a.words[i], *right = b.words[i];
        if (left.start != right.start || left.end != right.end || left.joined != right.joined ||
            ![(left.text ?: @"") isEqualToString:right.text ?: @""]) return NO;
    }
    return sameLineContent(a.backing, b.backing, includeExtras)
        && (!includeExtras || sameLineContent(a.pronunciation, b.pronunciation, YES));
}

BOOL SGRKaraokeSamePresentedLines(NSArray<SGKaraokeLine *> *a, NSArray<SGKaraokeLine *> *b) {
    if (a.count != b.count) return NO;
    for (NSUInteger i = 0; i < a.count; i++) if (!sameLineContent(a[i], b[i], YES)) return NO;
    return YES;
}

BOOL SGRKaraokeSameSourceLines(NSArray<SGKaraokeLine *> *a, NSArray<SGKaraokeLine *> *b) {
    if (a.count != b.count) return NO;
    for (NSUInteger i = 0; i < a.count; i++) if (!sameLineContent(a[i], b[i], NO)) return NO;
    return YES;
}

// Where each line starts in the stack, from the heights alone. Measuring text is safe off the main
// thread, and a song's worth of it is kept off it: the first card of a track lays out while the
// player is opening, and a frame that measured every line then was a frame the animation lost.
// Where each line starts in the stack, and one more: where the stack ends, which the credit follows.
NSArray<NSNumber *> *SGRKaraokeLineTops(NSArray<SGKaraokeLine *> *lines, CGFloat width, SGRKaraokeStyle *style, CGFloat gap,
                                       BOOL progressive, NSArray<NSNumber *> **backingRooms) {
    NSMutableDictionary *extras = [NSMutableDictionary dictionary];
    for (SGKaraokeLine *line in lines) {
        for (SGKaraokeLine *run in line.backing ? @[line, line.backing] : @[line]) {
            if (!run.words.count) continue;
            extras[run.words] = SGLyricsPrepareExtras(run, style.japanese, style.hangul, style.hiragana,
                style.generatesReading && !run.pronunciation, style.furigana != nil);
        }
    }
    style.extras = extras;
    NSMutableArray<NSNumber *> *tops = [NSMutableArray arrayWithCapacity:lines.count + 1];
    NSMutableArray<NSNumber *> *rooms = progressive ? [NSMutableArray arrayWithCapacity:lines.count] : nil;
    CGFloat top = 0;
    for (SGKaraokeLine *line in lines) {
        [tops addObject:@(top)];
        SGRKaraokeLayout *layout = SGRKaraokeLayoutForLine(line, width, style, -1);
        SGKaraokeLine *child = line.backing;
        CGFloat room = progressive && (child.end > child.start || child.start > 0) ? layout.backingRoom : 0;
        if (rooms) [rooms addObject:@(room)];
        top += layout.height - room + gap;
    }
    [tops addObject:@(top)];
    *backingRooms = rooms;
    return tops;
}
