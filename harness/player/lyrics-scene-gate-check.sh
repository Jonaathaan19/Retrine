#!/bin/sh
# Blocking Gates 2 & 3 (F4 scene-aware layout, karaoke, thumbnail, glass and reconciliation):
# real SGViewTree.m + SGRKaraokeView.m + Redesigned/Lyrics/LyricsPage.x + PlayerLyricLine.x + PlayerLyrics.x slice.
set -eu
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
SRC=${SRC:-$(cd "$HERE/../../tweak/Sources" && pwd)}
LOGOS=${THEOS:-$HOME/theos}/bin/logos.pl
OUT=$(mktemp -d "${TMPDIR:-/tmp}/player-lyrics-scene-gate.XXXXXX")
trap 'rm -rf "$OUT"' EXIT
APP=$OUT/SceneGate.app
mkdir -p "$APP/Contents/MacOS"

"$LOGOS" -c generator=internal "$SRC/Redesigned/Lyrics/LyricsPage.x" > "$OUT/LyricsPage.m"
"$LOGOS" -c generator=internal "$SRC/Redesigned/Player/PlayerLyricLine.x" > "$OUT/PlayerLyricLine.m"

cat > "$OUT/KaraokeGate.m" <<'OBJC'
#import <dispatch/dispatch.h>
extern void sg_gate_karaokeAsync(dispatch_queue_t queue, dispatch_block_t block);
#define dispatch_async sg_gate_karaokeAsync
#import "Redesigned/Lyrics/SGRKaraokeView.m"
#undef dispatch_async
OBJC

# Slice the scene-gated PlayerLyrics.x host/overlay/thumb/artwork/watcher paths so we exercise
# production logic without pulling in the entire Spotify NowPlayingVC stack.
{
cat <<'OBJC'
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "Core/SGCore.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Lyrics/Lyrics.h"
#import "Shared/LocalFiles/LocalFiles.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Redesigned/Player/Player.h"
#import "Redesigned/Player/PlayerCoverSlot.h"

extern dispatch_time_t sg_gate_clockTime(dispatch_time_t base, int64_t ns);
extern void sg_gate_clockAfter(dispatch_time_t when, dispatch_queue_t queue, dispatch_block_t block);
#define dispatch_time sg_gate_clockTime
#define dispatch_after sg_gate_clockAfter

extern void sg_gate_recordReplace(void);
extern void sg_gate_recordAnswerPreview(void);
extern void sg_gate_recordSetOpen(BOOL open, BOOL animated);
extern void sg_gate_recordSetAlone(BOOL alone, BOOL animated);
extern void sg_gate_recordRefreshSide(BOOL animated);
extern BOOL sg_gate_isWideIn(UIView *host);
extern BOOL sg_gate_lyricsAvailable(void);

static char kOverlayKey;
static BOOL sg_open;
static BOOL sg_wide;
static BOOL sg_queuePage;
static BOOL sg_alone;
static BOOL sg_pendingPreview;
static NSTimer *sg_rest;
static __weak UIView *sg_host;
static __weak UIViewController *sg_player;
static __weak UIGestureRecognizer *sg_wake;
static const CGFloat kLivingHeight = 200;
static const NSTimeInterval kLyricsGrace = 3;
static const NSTimeInterval kRest = 4, kRestSinging = 5;

@interface SGRPlayerTouchWatcher : UIGestureRecognizer @end
@implementation SGRPlayerTouchWatcher @end
@interface SGRPlayerWake : UIGestureRecognizer @end
@implementation SGRPlayerWake @end

static void forgetPreview(void) { sg_pendingPreview = NO; }
static void leaveWide(UIView *host) {}
static void setOpen(BOOL open, BOOL animated) {
    if (open == sg_open) return;
    sg_open = open;
    sg_gate_recordSetOpen(open, animated);
}
static void setAlone(BOOL alone, BOOL animated) {
    if (alone == sg_alone) return;
    sg_alone = alone;
    sg_gate_recordSetAlone(alone, animated);
}
static void refreshSide(BOOL animated) {
    if (!SGViewForegroundActive(sg_host)) return;
    sg_gate_recordRefreshSide(animated);
}
static BOOL singing(void) { return NO; }
static void restartRestAfter(NSTimeInterval wait) {}
static void restartRest(void) {}
static void answerPreview(void) {
    if (!SGViewForegroundActive(sg_host)) return;
    sg_gate_recordAnswerPreview();
}
static BOOL wideIn(UIView *host) { return sg_gate_isWideIn(host); }
void SGRProgressVisibilityChanged(void) {}
BOOL SGRPlayerLyricsAvailable(void) { return sg_gate_lyricsAvailable(); }
void SGRPlayerLandscapeLinesChanged(void) {}
static void replace(void) { sg_gate_recordReplace(); }
OBJC
python3 -B - "$SRC/Redesigned/Player/PlayerLyrics.x" pending <<'PY'
from pathlib import Path
import sys
src = Path(sys.argv[1]).read_text()
i = src.index("static char kLyricsHostRefreshKey")
j = src.index("static void reconcileLyricsWatcher(void);", i) + len("static void reconcileLyricsWatcher(void);")
print(src[i:j])
PY
cat <<'OBJC'
@interface SGRPlayerLyricsOverlay : UIView
@property (nonatomic, readonly) UIImageView *cover;
@end
@implementation SGRPlayerLyricsOverlay {
    UIImageView *_cover;
}
- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _cover = [[UIImageView alloc] initWithFrame:frame];
    [self addSubview:_cover];
    return self;
}
- (UIImageView *)cover { return _cover; }
- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.superview) SGViewFlushPendingRefresh(self.superview, &kLyricsHostRefreshKey);
}
@end
OBJC
python3 -B - "$SRC/Redesigned/Player/PlayerLyrics.x" body <<'PY'
from pathlib import Path
import sys
src = Path(sys.argv[1]).read_text()
def slice_between(start_marker, end_marker):
    i = src.index(start_marker)
    j = src.index(end_marker, i + len(start_marker))
    return src[i:j]
print(slice_between("static UIImage *thumbPicture(", "// Issue #33:"))
print(slice_between("static void syncThumb(void) {", "#pragma mark - the measurements"))
print(slice_between("BOOL SGRPlayerLyricsOpen(void) {", "BOOL SGRPlayerPageOpen(void) {"))
print(slice_between("static void deferLyricsHostRefresh(UIView *host, SGRLyricsPending flags) {", "// A layout pass, a new track"))
print(slice_between("%hook _TtC19NowPlaying_ViewImpl24NowPlayingViewController", "// The bar morphs back") + "\n%end\n")
print(slice_between("#pragma mark - the track changing under them", "%ctor {"))
PY
cat <<'OBJC'
void sg_gate_setLyricsState(BOOL open, BOOL wide, UIView *host, UIImageView **outCover) {
    sg_open = open;
    sg_wide = wide;
    sg_host = host;
    if (host) {
        SGRPlayerLyricsOverlay *overlay = objc_getAssociatedObject(host, &kOverlayKey);
        if (!overlay) {
            overlay = [[SGRPlayerLyricsOverlay alloc] initWithFrame:host.bounds];
            objc_setAssociatedObject(host, &kOverlayKey, overlay, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [host addSubview:overlay];
        }
        if (outCover) *outCover = overlay.cover;
    }
}

BOOL sg_gate_isLyricsOpen(void) { return sg_open; }

void sg_gate_clearLyricsHost(void) {
    sg_host = nil;
    sg_open = NO;
    sg_wide = NO;
    sg_alone = NO;
}

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
    sg_watcher = [SGRPlayerLyricsWatcher new];
    SGAddPlayerStateObserver(sg_watcher);
OBJC
python3 -B - "$SRC/Redesigned/Player/PlayerLyrics.x" ctor <<'PY'
from pathlib import Path
import sys
src = Path(sys.argv[1]).read_text()
ctor_body = src[src.index("%ctor {"):]
i = ctor_body.index("[NSNotificationCenter.defaultCenter addObserverForName:SGSceneActivityDidChangeNotification")
j = ctor_body.index("SGRequireClasses", i)
print(ctor_body[i:j])
PY
printf '}\n'
} > "$OUT/PlayerLyricsGate.x"
"$LOGOS" -c generator=internal "$OUT/PlayerLyricsGate.x" > "$OUT/PlayerLyricsGate.m"

SDK=$(xcrun --sdk macosx --show-sdk-path)
xcrun clang -target $(uname -m)-apple-ios17.0-macabi -fobjc-arc -g -O0 -isysroot "$SDK" \
    -iframework "$SDK/System/iOSSupport/System/Library/Frameworks" \
    -I"$SRC" -I"$SRC/Redesigned/Player" -I"$SRC/Redesigned/Lyrics" -I"$HERE" -I"$HERE/.." \
    -Wall -Wno-unused-parameter -Wno-unused-function -Wno-deprecated-declarations \
    "$OUT/LyricsPage.m" "$OUT/PlayerLyricLine.m" "$OUT/PlayerLyricsGate.m" "$OUT/KaraokeGate.m" \
    "$HERE/lyrics-scene-gate-check.m" \
    $( [ -f "$SRC/Redesigned/Lyrics/SGRKaraokeLayout.m" ] && echo "$SRC/Redesigned/Lyrics/SGRKaraokeLayout.m" ) \
    $( [ -f "$SRC/Redesigned/Lyrics/SGRKaraokeRows.m" ] && echo "$SRC/Redesigned/Lyrics/SGRKaraokeRows.m" ) \
    "$SRC/Redesigned/Lyrics/LyricsText.m" "$SRC/Redesigned/Lyrics/LyricsLook.m" \
    "$SRC/Redesigned/Lyrics/LyricsStyle.m" "$SRC/Redesigned/Lyrics/SGRSingButton.m" \
    "$SRC/Redesigned/Lyrics/MeaningSheet.m" "$SRC/Redesigned/Lyrics/AutoTranslatorName.m" \
    "$SRC/Redesigned/Lyrics/AutoTranslation.m" "$SRC/Redesigned/Lyrics/TranslationStatusView.m" \
    "$SRC/Redesigned/Lyrics/SongLanguage.m" \
    "$SRC/Redesigned/Player/PlayerLyricFit.m" \
    "$SRC/Shared/Lyrics/KaraokeTiming.m" "$SRC/Shared/Lyrics/Romanise.m" "$SRC/Shared/Lyrics/LyricsLanguage.m" \
    "$SRC/Shared/LyricsMeanings/Meanings.m" "$SRC/Shared/LyricsSources/SongMatch.m" \
    "$SRC/Shared/LyricsSources/SGTTML.m" "$SRC/Shared/AdBlock/Protobuf.m" \
    "$SRC/Settings/SGPageStyle.m" "$SRC/Redesigned/Kit/SGRTokens.m" \
    "$SRC/Core/SGViewTree.m" "$SRC/Core/SGLocalize.m" "$HERE/../no-restart.m" \
    -framework UIKit -framework QuartzCore -framework CoreGraphics -framework CoreText \
    -framework Foundation -framework NaturalLanguage -framework Symbols \
    -o "$APP/Contents/MacOS/SceneGate"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>SceneGate</string>
<key>CFBundleIdentifier</key><string>com.retrine.player.lyricsscenegate</string>
<key>CFBundleVersion</key><string>1</string>
</dict></plist>
PLIST
codesign -f -s - "$APP" >/dev/null 2>&1
"$APP/Contents/MacOS/SceneGate"
SG_GATE_LINE_OFF=1 "$APP/Contents/MacOS/SceneGate"
