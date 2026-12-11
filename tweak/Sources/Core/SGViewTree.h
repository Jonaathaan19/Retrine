// Walking and reading Spotify's view trees.
#import <UIKit/UIKit.h>

void SGForEachView(UIView *view, void (^fn)(UIView *));
// First depth-first match, including the root. No later sibling is visited.
UIView *SGFirstView(UIView *root, BOOL (^match)(UIView *view));
// First table in depth-first order, testing the view before the cutoff. A limit of 5
// descends from depths 0...5 and can therefore match a table at depth 6.
UITableView *SGTableIn(UIView *view, NSInteger remainingDepth);
CGRect SGFrameIn(UIView *view, UIView *target);
// Whether `view` sits under `root`, stopping at a visual effect view on the way up.
BOOL SGIsInside(UIView *view, UIView *root);
// Whether no view from `view` up to (not including) `root` is hidden.
BOOL SGShownUnder(UIView *view, UIView *root);
// A wide stack view with at least two arranged children: a player row, or the row of items in the tab bar.
BOOL SGIsRow(UIView *view);
// The first row (SGIsRow) under `host`.
UIStackView *SGRowIn(UIView *host);
// Whether `cls`'s name contains `marker`, cached per class and marker on any thread.
// `marker` must be a string literal: answers are kept by its address.
BOOL SGClassNamed(Class cls, NSString *marker);
// Same literal-marker and threading contract as SGClassNamed.
BOOL SGClassEndsWith(Class cls, NSString *suffix);
BOOL SGClassIs(Class cls, NSString *name);
BOOL SGClassStartsWith(Class cls, NSString *prefix);
// Resolve once at the hook site. Only a unique replacement for the file discriminator qualifies.
Class SGFileprivateViewClass(const char *exactName, Class base);
// Whether any view under `root` has `marker` in its class name.
BOOL SGHasClass(UIView *root, NSString *marker);
// The first view under `root` (itself included) that `match` accepts, remembered weakly on `root` under
// `key` and looked for again once it no longer matches or has left `root`. Nothing found is not remembered.
UIView *SGFindRemembered(UIView *root, const void *key, BOOL (^match)(UIView *view));
// SGFindRemembered for the first view whose accessibility identifier starts with `prefix`.
UIView *SGFindIdentifier(UIView *root, NSString *prefix, const void *key);

// Artwork, glyphs, text and thin lines (progress bar) keep their color, everything else goes clear.
BOOL SGKeepsColor(UIView *view);
void SGStripBackgrounds(UIView *view);
BOOL SGIsVisibleColor(CGColorRef color);
BOOL SGIsLightColor(CGColorRef color);
// Spotify's base surface: the neutral #121212 it paints its pages with, or the black AMOLED turns
// that into.
BOOL SGIsBaseSurface(CGColorRef color);
// A painted, card-sized view: the now playing bar's card, for one.
BOOL SGLooksLikeCard(UIView *view, CGColorRef color);

// Posted on the main thread when app activity or a window scene's activation state changes.
// object is the affected UIScene when scene-specific, or nil when app-wide.
extern NSNotificationName const SGSceneActivityDidChangeNotification;
// Whether the app is foreground-active (main thread).
BOOL SGAppForegroundActive(void);
// Whether `view` is attached to a window whose scene (when present) and app are foreground-active.
BOOL SGViewForegroundActive(UIView *view);
// Coalesce one pending refresh per (host, key) while `host` is inactive or detached. `host` is held
// weakly so a discarded host is never retained or refreshed. Runs once when the host's scene and app
// become foreground-active, or immediately on reattachment via SGViewFlushPendingRefresh.
void SGViewDeferRefresh(UIView *host, const void *key, void (^refresh)(UIView *host));
void SGViewClearPendingRefresh(UIView *host, const void *key);
void SGViewFlushPendingRefresh(UIView *host, const void *key);
// Marks `view` (and its subtree) so diagnostic screen dumps redact its text and accessibility labels
// without altering live UIKit or VoiceOver values.
void SGViewSetRedactsDiagnosticText(UIView *view, BOOL redact);
BOOL SGViewRedactsDiagnosticText(UIView *view);
