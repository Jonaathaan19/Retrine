#!/bin/sh
set -eu
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
SRC=${SRC:-$(cd "$HERE/../../tweak/Sources" && pwd)}
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
{
    printf '#import <UIKit/UIKit.h>\n#import <objc/runtime.h>\n#import "Core/SGViewTree.h"\n'
    sed -n '/^#pragma mark - Spotify.s chip row/,/^%end/p' "$SRC/Redesigned/Playlist/PlaylistRows.x"
} > "$OUT/chip.x"
"${THEOS:-$HOME/theos}/bin/logos.pl" -c generator=internal "$OUT/chip.x" > "$OUT/chip.m"
sed '/^%ctor/,$d' "$SRC/Redesigned/Playlist/PlaylistChips.x" > "$OUT/toolbar.inc"
SDK=$(xcrun --sdk macosx --show-sdk-path)
APP="$OUT/PlaylistChip.app"
mkdir -p "$APP/Contents/MacOS"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>playlist-chip</string>
<key>CFBundleIdentifier</key><string>com.retrine.playlist-chip</string>
<key>CFBundleVersion</key><string>1</string>
<key>UIApplicationSceneManifest</key><dict>
<key>UIApplicationSupportsMultipleScenes</key><false/>
<key>UISceneConfigurations</key><dict>
<key>UIWindowSceneSessionRoleApplication</key><array><dict>
<key>UISceneConfigurationName</key><string>Default</string>
<key>UISceneDelegateClassName</key><string>SGRHarnessScene</string>
</dict></array></dict></dict>
</dict></plist>
PLIST
xcrun clang -target $(uname -m)-apple-ios17.0-macabi -fobjc-arc -isysroot "$SDK" \
    -iframework "$SDK/System/iOSSupport/System/Library/Frameworks" -I"$SRC" -I"$SRC/Redesigned/Playlist" -I"$OUT" \
    "$HERE/chip-check.m" "$HERE/../scene.m" "$OUT/chip.m" "$SRC/Core/SGViewTree.m" \
    -framework UIKit -framework Foundation -framework CoreGraphics -framework QuartzCore -o "$APP/Contents/MacOS/playlist-chip"
codesign -f -s - "$APP" >/dev/null 2>&1
"$APP/Contents/MacOS/playlist-chip"
