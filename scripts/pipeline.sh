#!/usr/bin/env bash
# Builds the spotifyglass tweak and injects it (plus FLEX) into a decrypted Spotify IPA.
#
#   scripts/pipeline.sh <decrypted.ipa> [-o out.ipa|out.app] [--no-flex] [--require-pixie|--no-pixie] [--install] [--name N] [--icon P.png] [--keep-watch] [--no-plugins] [--clean]
#   Pixie is included by default; omit it with --no-pixie (make: PIXIE=0).
#   Pixie는 기본으로 포함됩니다. 제외하려면 --no-pixie (make: PIXIE=0)를 쓰세요.
#
# --keep-watch keeps Spotify's Apple Watch app, untested. Only its arm64 build is decrypted in an IPA dumped on an
# iPhone (the arm64_32 one older Watches run stays encrypted and is taken out), so it can only run on a Watch from
# Series 9 and Ultra 2 on. Its companion key names com.spotify.client until it is signed: the signer has to rename
# it and the Watch app's ids to the signing App ID, and sign the Watch app with a profile of its own that covers
# the Watch.
#
# Every icons/NAME.png becomes an alternate icon (icons/README.md).
#
# --install signs the folder in place; only an explicit -o *.ipa also builds an archive.
#
# The IPA is yours to supply: drop a decrypted Spotify .ipa in ipa/ and the Makefile finds it.
#
# Needs: Theos in $THEOS (default ~/theos), an iPhoneOS 26+ SDK from the selected Xcode (or in $THEOS/sdks without Pixie),
# gmake, ldid, dpkg-deb (brew) and cyan (uv tool install "cyan @ git+https://github.com/asdfzxcvbn/pyzule-rw").
set -euo pipefail
export WIREGUARD="${WIREGUARD-1}"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
THEOS="${THEOS:-$HOME/theos}"
FLEX_DEB="$ROOT/vendor/com.hopeless.autoflex_0.0.1_iphoneos-arm.deb"
# The bundle id is left alone by default, the way EeveeSpotify and the YouTube mods leave it. Rewriting
# it only works when it ends up equal to the App ID of the profile that signs the IPA, and this build
# has no idea what that profile will be -- it is picked later, in Feather or whatever else the person
# signing uses. A mismatched pair still installs, but MediaRemote launches the now playing app by its
# application-identifier entitlement, so tapping the lock screen card asks for a bundle that does not
# exist and nothing opens. Set BUNDLE_ID only if you know it matches your App ID; scripts/install.sh
# reads that App ID out of the profile and can do it safely.
BUNDLE_ID="${BUNDLE_ID:-}"

IN="" OUT="" WITH_FLEX=1 INSTALL=0 NAME="" ICON="" KEEP_WATCH="" PIXIE="${PIXIE:-1}" NO_PLUGINS=0 CLEAN=0
while [ $# -gt 0 ]; do
  case "$1" in
    -o) OUT="$2"; shift 2 ;;
    --name) NAME="$2"; shift 2 ;;
    --icon) ICON="$2"; shift 2 ;;
    --no-flex) WITH_FLEX=0; shift ;;
    --pixie|--require-pixie) PIXIE=1; shift ;;
    --no-pixie) PIXIE=0; shift ;;
    --install) INSTALL=1; shift ;;
    --keep-watch) KEEP_WATCH=1; shift ;;
    --no-plugins) NO_PLUGINS=1; shift ;;
    --clean) CLEAN=1; shift ;;
    -h|--help) sed -n '1d; /^#/!q; p' "$0"; exit 0 ;;
    *) IN="$1"; shift ;;
  esac
done
[ -n "$IN" ] || { echo "no IPA: put a decrypted Spotify .ipa in ipa/, or pass one (make build IPA=path.ipa)" >&2; exit 1; }
[ -f "$IN" ] || { echo "no such file: $IN" >&2; exit 1; }

# Fail closed before flag generation, tweak compilation or any output mutation.
# This accepts the original decrypted IPA; the overlay later requires Retrine too.
MOD_VERSION="$(cat "$ROOT/version.txt" 2>/dev/null || true)"
: "${MOD_VERSION:=0.0.0}"
if [ "$PIXIE" = 1 ]; then
  PIXIE_NAME="$(python3 -B "$ROOT/NativeDownloads/tools/build_retrine_9190.py" "$IN" --check-input --artifact-name "$MOD_VERSION" ${OUT:+--output "$OUT"})"
else
  python3 -B "$ROOT/NativeDownloads/tools/build_retrine_9190.py" "$IN" --check-clean ${OUT:+--output "$OUT"}
fi
if [ "$WIREGUARD" = 1 ]; then
  command -v go >/dev/null 2>&1 || { echo "WIREGUARD=1 requires Go; install the toolchain from WireGuard/go.mod" >&2; exit 1; }
  python3 -B "$ROOT/scripts/spotify-transport-scan.py" "$IN" --wireguard-compatible
fi
mkdir -p "$ROOT/out"

need() { command -v "$1" >/dev/null 2>&1 || { echo "missing $1 -> $2" >&2; exit 1; }; }
need gmake "brew install make"
need ldid "brew install ldid"
need dpkg-deb "brew install dpkg"
need cyan "uv tool install 'cyan @ git+https://github.com/asdfzxcvbn/pyzule-rw'"
{ ls -d "$THEOS"/sdks/iPhoneOS*.sdk "$(xcode-select -p 2>/dev/null)"/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS*.sdk 2>/dev/null || true; } \
  | grep -qE 'iPhoneOS(2[6-9]|[3-9][0-9])\.' \
  || { echo "no iPhoneOS 26+ SDK: xcode-select an Xcode 26 or newer, or put the SDK in $THEOS/sdks" >&2; exit 1; }
# cyan skips -k with only a warning when its environment has no Pillow.
if [ -n "$ICON" ]; then
  [ -f "$ICON" ] || { echo "no such icon: $ICON" >&2; exit 1; }
  "$(dirname "$(readlink -f "$(command -v cyan)")")/python" -c 'import PIL' 2>/dev/null \
    || { echo "cyan has no Pillow for --icon -> uv tool install --force --with pillow 'cyan @ git+https://github.com/asdfzxcvbn/pyzule-rw'" >&2; exit 1; }
fi

# The name carries the mod's version, not Spotify's: it is the one the About page shows and the one
# worth telling builds apart by. version.txt is read the way tweak/Makefile reads it, so a build from
# a fork left behind by a release is named for the version it really is.
if [ -z "$OUT" ] && [ "$INSTALL" = 0 ]; then
  OUT="$ROOT/out/${PIXIE_NAME:-retrine-$MOD_VERSION.ipa}"
  python3 -B - "$ROOT/NativeDownloads/tools" "$IN" "$OUT" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
from build_retrine_9190 import require_separate_output
require_separate_output(Path(sys.argv[2]).resolve(), Path(sys.argv[3]).resolve())
PY
fi
if [[ "$OUT" == *.app && ( -e "$OUT" || -L "$OUT" ) ]]; then
  echo "app output already exists: $OUT" >&2
  exit 1
fi
PARENT="$(dirname "${OUT:-$ROOT/out/Spotify.app}")"
mkdir -p "$PARENT"
WORK="$(mktemp -d "$PARENT/.retrine-build.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
APP="$WORK/Spotify.app"
APP_DIR="Payload/Spotify.app/"
HOST_INFO_PLIST="$WORK/Info.plist"
unzip -p "$IN" "${APP_DIR}Info.plist" > "$HOST_INFO_PLIST"
SPOTIFY_VERSION="$(plutil -extract CFBundleShortVersionString raw -o - "$HOST_INFO_PLIST")"
echo "==> Retrine $MOD_VERSION on Spotify $SPOTIFY_VERSION -> ${OUT:-local install}"

# The flag table is generated rather than committed, so it always matches the IPA being built: again whenever
# the Spotify it was read from (its first line) is not this one.
FLAG_LIST="$ROOT/tweak/Sources/Shared/Flags/SGFlagList.m"
if ! head -1 "$FLAG_LIST" 2>/dev/null | grep -qF "from Spotify $SPOTIFY_VERSION."; then
  echo "==> extracting the flag table for Spotify $SPOTIFY_VERSION (about 40 s)"
  "$ROOT/scripts/extract-flags.py" "$IN"
fi

echo "==> building tweak"
export THEOS
# Theos resolves its toolchain through `xcrun -sdk iphoneos`, which needs full Xcode. With only the
# Command Line Tools installed, name the tools directly instead.
if ! xcrun -sdk iphoneos --find clang >/dev/null 2>&1; then
  export TARGET_CC=clang TARGET_CXX=clang++ TARGET_LD=clang++ \
         TARGET_STRIP=strip TARGET_LIPO=lipo TARGET_CODESIGN_ALLOCATE=codesign_allocate TARGET_LIBTOOL=libtool
fi
# Theos builds its Swift support tools only at MAKELEVEL 0, and `make release` hands this script MAKELEVEL 1.
# A build with FLEX carries the phone driver too (tweak/Makefile, SG_DRIVER); --no-flex leaves it out.
# Incremental by default (tweak/Makefile's .link-mode handles relinking and stage wipes the staging dir);
# pass --clean to force a full rebuild.
TWEAK_TARGETS=(stage)
[ "$CLEAN" = 1 ] && TWEAK_TARGETS=(clean stage)
env -u MAKELEVEL gmake -C "$ROOT/tweak" "${TWEAK_TARGETS[@]}" SG_DRIVER="$WITH_FLEX"
# cyan injects every dylib in a deb as a host load command. Give it the
# staged tweak and resources, not the on-demand Go sibling.
STAGE="$(find "$ROOT/tweak/.theos/_" -type d -path '*/Library/Application Support/Retrine.bundle')"
FILES=("$ROOT/tweak/.theos/obj/spotifyglass.dylib" "$STAGE")
[ "$WITH_FLEX" = 1 ] && FILES+=("$FLEX_DEB")

# Source-built Live Activity, share-sheet action and Safari extensions.
if [ "$NO_PLUGINS" = 1 ]; then
  echo "==> --no-plugins: not building Live Activity or Open in Retrine extensions"
elif xcrun --sdk iphoneos --find swiftc >/dev/null 2>&1; then
  EXT_DIR="$ROOT/out/extension"
  # Built again only when what it is made from changed: its sources, the host's Info.plist or Xcode.
  EXT_STAMP="$( { cat "$ROOT/scripts/build-extension.sh" "$ROOT"/extension/LiveActivity/* \
    "$ROOT"/extension/OpenInRetrine/*.{m,plist} "$ROOT"/extension/OpenInRetrine/*.lproj/*.strings \
    "$ROOT"/tweak/Sources/Shared/Navigation/LinkURL.{h,m} \
    "$ROOT"/tweak/Sources/Shared/LiveActivity/*.swift "$HOST_INFO_PLIST" "$ROOT/icons/Retrine.png"
    (cd "$ROOT" && find extension/OpenInRetrineSafari -type f | LC_ALL=C sort | while IFS= read -r file; do shasum "$file"; done)
    xcodebuild -version; } | shasum | cut -d' ' -f1)"
  if [ "$(cat "$EXT_DIR/.stamp" 2>/dev/null)" = "$EXT_STAMP" ] && [ -d "$EXT_DIR/SpotifyGlassLiveActivity.appex" ] \
     && [ -d "$EXT_DIR/OpenInRetrine.appex" ] \
     && [ -d "$EXT_DIR/OpenInRetrineSafari.appex" ] \
     && [ -e "$EXT_DIR/app/Metadata.appintents" ]; then
    echo "==> SpotifyGlassLiveActivity.appex is up to date"
  else
    rm -f "$EXT_DIR/.stamp"
    "$ROOT/scripts/build-extension.sh" "$HOST_INFO_PLIST" "$EXT_DIR"
    echo "$EXT_STAMP" > "$EXT_DIR/.stamp"
  fi
  FILES+=("$EXT_DIR/SpotifyGlassLiveActivity.appex" "$EXT_DIR/OpenInRetrine.appex" "$EXT_DIR/OpenInRetrineSafari.appex")
else
  echo "==> no Xcode selected: building without the Live Activity and Open in Retrine extensions"
fi

# Spotify's widget reads what the app writes through App Group suites the re-signed IPA is not entitled
# to, and Siri reads the login from a keychain group it is not entitled to either; this dylib, loaded by
# the app and its extensions, puts them all on groups the signature does have.
echo "==> building the App Group shim"
GROUPS_DYLIB="$ROOT/out/SpotifyGlassAppGroups.dylib"
xcrun --sdk iphoneos clang -target arm64-apple-ios16.0 -dynamiclib -fobjc-arc -Os -framework Foundation -framework Security \
  -install_name @rpath/SpotifyGlassAppGroups.dylib -o "$GROUPS_DYLIB" "$ROOT/extension/AppGroups/AppGroups.m"
FILES+=("$GROUPS_DYLIB")

# A key in plist/ replaces Spotify's own of that name, so the Bonjour services Connect discovery
# (Shared/Connect) browses go in after the ones Spotify lists, Spotify's own local network wording
# is kept where it has one, and an ATS exception is merged under Spotify's own ATS policy rather
# than replacing it (scripts/merge-overlay.py).
OVERLAY="$WORK/overlay.plist"
python3 -B "$ROOT/scripts/merge-overlay.py" "$ROOT/plist/liquid-glass.plist" "$HOST_INFO_PLIST" "$OVERLAY"
python3 -B - "$HOST_INFO_PLIST" "$OVERLAY" <<'PY'
import plistlib, sys
with open(sys.argv[1], 'rb') as f:
    host = plistlib.load(f)
with open(sys.argv[2], 'rb') as f:
    overlay = plistlib.load(f)
types = list(host.get('CFBundleURLTypes', []))
for scheme in ('vitrine', 'retrine'):
    if not any(scheme in item.get('CFBundleURLSchemes', []) for item in types):
        types.append({'CFBundleURLName': scheme, 'CFBundleURLSchemes': [scheme]})
overlay['CFBundleURLTypes'] = types
with open(sys.argv[2], 'wb') as f:
    plistlib.dump(overlay, f)
PY

echo "==> injecting"
# -w drops the Watch app: its companion-app key would still name com.spotify.client and block the install.
WATCH=(-w)
[ -n "$KEEP_WATCH" ] && WATCH=()
cyan -i "$IN" -o "$APP" -f "${FILES[@]}" -l "$OVERLAY" ${BUNDLE_ID:+-b "$BUNDLE_ID"} ${NAME:+-n "$NAME"} ${ICON:+-k "$ICON"} ${WATCH[@]+"${WATCH[@]}"} -s -u --overwrite

if [ "$WIREGUARD" = 1 ]; then
  cp "$ROOT/WireGuard/build/libsgwg.dylib" "$APP/Frameworks/"
fi

if [ -n "$KEEP_WATCH" ]; then
  echo "==> keeping the Watch app, its arm64 build only (untested)"
  # The arm64_32 build is still encrypted with the App Store's DRM and could never run; the DRM records go too.
  find "$APP/Watch" -type f -perm -u+x -print0 | while IFS= read -r -d '' bin; do
    if lipo -archs "$bin" 2>/dev/null | grep -qw arm64_32; then lipo -remove arm64_32 "$bin" -output "$bin"; fi
  done
  find "$APP/Watch" -type d -name SC_Info -prune -exec rm -rf {} +
fi
# The widget reads the App Group suites; Siri (IntentsExtension) and the notification service sign in
# with the credentials the app keeps in the keychain (extension/AppGroups/AppGroups.m, issue #60).
if [ "$NO_PLUGINS" = 1 ]; then
  bash "$ROOT/scripts/remove-plugins.sh" "$APP"
else
  for EXT in WidgetExtension IntentsExtension NotificationServiceExtension; do
    EXT_BIN="$APP/PlugIns/$EXT.appex/$EXT"
    if [ -f "$EXT_BIN" ]; then
      echo "==> loading the App Group shim in $EXT"
      ldid -e "$EXT_BIN" > "$WORK/ents.plist"
      "$ROOT/scripts/insert-dylib.py" "$EXT_BIN" @rpath/SpotifyGlassAppGroups.dylib
      ldid -S"$WORK/ents.plist" "$EXT_BIN"
    else
      echo "    no $EXT.appex in this IPA"
    fi
  done
fi
# Localized InfoPlist.strings wins over the overlay's English permission text.
echo "==> Korean permission prompts (ko InfoPlist.strings)"
python3 -B "$ROOT/scripts/patch-infoplist-ko.py" "$APP" "$APP_DIR" "$IN"

if compgen -G "$ROOT/icons/*.png" >/dev/null; then
  "$ROOT/scripts/add-icons.sh" "$APP"
fi

if [ -n "${EXT_DIR:-}" ]; then
  echo "==> adding the Live Activity intents to Spotify's App Intents metadata"
  "$ROOT/scripts/merge-appintents.py" "$APP" "$APP_DIR" "$EXT_DIR/app/Metadata.appintents"
fi

if [ "$PIXIE" = 1 ]; then
  echo "==> adding the guarded Pixie companion"
  python3 -B "$ROOT/NativeDownloads/tools/build_retrine_9190.py" "$APP" --in-place
fi

if [[ -n "$OUT" && "$OUT" != *.app ]]; then
  PACKAGE=(--package-only --output "$OUT")
  [ "$WIREGUARD" = 1 ] && PACKAGE+=(--check-packaged-host)
  python3 -B "$ROOT/NativeDownloads/tools/build_retrine_9190.py" "$APP" "${PACKAGE[@]}"
else
  if [ "$WIREGUARD" = 1 ]; then
    python3 -B "$ROOT/scripts/spotify-transport-scan.py" "$APP" --check-packaged-host
  fi
  if [ -n "$OUT" ]; then
    mv "$APP" "$OUT"
    APP="$OUT"
  fi
fi

echo "==> done: ${OUT:-$APP}"
if [ "$INSTALL" = 1 ]; then
  find "$APP" -type d -name SC_Info -prune -exec rm -rf {} +
  "$ROOT/scripts/install.sh" "$APP"
fi
