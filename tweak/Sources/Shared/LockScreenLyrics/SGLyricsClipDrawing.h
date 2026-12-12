#import "SGLyricsClip.h"

// IMG_1800 shows the whole 3:4 frame across the screen, not a centre crop. Its text centre places
// the frame's top about 10% down a 1179x2556 screen. Map screen-safe heights into that frame once;
// all six layouts use its full width. The clock is at 11%, the media controls start at 68%.
static const CGFloat kFrameScreenTop = 0.10, kFrameScreenHeight = (4.0 / 3) * 1179 / 2556;
static const CGFloat kTextScreenCentre = 0.4;
#define kCentreY ((kTextScreenCentre - kFrameScreenTop) / kFrameScreenHeight)
static const CGFloat kFont = 0.070;
static const CGFloat kNextAlpha = 0.5;

__attribute__((visibility("hidden")))
CGContextRef SGLyricsClipNewContext(CGSize size, void *data, size_t bytesPerRow) CF_RETURNS_RETAINED;

// YES with no image is an intentional rest; NO means rendering failed. The caller owns any image.
__attribute__((visibility("hidden")))
BOOL SGLyricsClipNewWords(NSString *previous, NSString *line, NSString *translation, NSString *next, CGSize size,
                          SGLyricsClipLayout layout, SGLyricsClipFont face, CGFloat fontScale, BOOL scrim, CGRect *drawn, CGImageRef *result);
__attribute__((visibility("hidden")))
BOOL SGLyricsClipNewPicture(CGImageRef backdrop, CGImageRef cover, NSString *previous, NSString *line, NSString *translation,
                            NSString *next, CGSize size, SGLyricsClipLayout layout, SGLyricsClipFont face, CGFloat fontScale, CGImageRef *picture);
