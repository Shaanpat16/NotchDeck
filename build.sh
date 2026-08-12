#!/bin/bash
#
# NotchDeck — build & install
#
#   ./build.sh            build, bundle, install to /Applications, launch
#   ./build.sh --no-install   build & bundle only (leaves NotchDeck.app in ./dist)
#   ./build.sh --debug        debug build (faster compile, slower app)
#
set -euo pipefail

cd "$(dirname "$0")"
ROOT="$(pwd)"
APP_NAME="NotchDeck"
BUNDLE_ID="com.shaan.notchdeck"
CONFIG="release"
INSTALL=1

for arg in "$@"; do
  case "$arg" in
    --no-install) INSTALL=0 ;;
    --debug) CONFIG="debug" ;;
    -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
    *) echo "unknown option: $arg"; exit 1 ;;
  esac
done

bold() { printf "\033[1m%s\033[0m\n" "$1"; }
ok()   { printf "  \033[32m✓\033[0m %s\n" "$1"; }
die()  { printf "  \033[31m✗\033[0m %s\n" "$1" >&2; exit 1; }

# ---------------------------------------------------------------- preflight
bold "Checking toolchain"

command -v swift >/dev/null 2>&1 || die "No Swift toolchain found. Install Xcode from the App Store, then run: xcode-select --install"

if ! xcrun --find swiftc >/dev/null 2>&1; then
  die "Command line tools not configured. Run: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
fi

SWIFT_VER="$(swift --version 2>/dev/null | head -1)"
ok "$SWIFT_VER"

MACOS_VER="$(sw_vers -productVersion)"
MACOS_MAJOR="${MACOS_VER%%.*}"
if [ "$MACOS_MAJOR" -lt 14 ]; then
  die "NotchDeck needs macOS 14 or later (found $MACOS_VER)."
fi
ok "macOS $MACOS_VER"

# ---------------------------------------------------------------- build
bold "Resolving dependencies"
echo "  (first run fetches SwiftTerm from GitHub — needs a network connection)"
swift package resolve 2>&1 | sed 's/^/  /'
ok "dependencies ready"

bold "Compiling ($CONFIG)"
swift build -c "$CONFIG" 2>&1 | sed 's/^/  /'
BIN="$(swift build -c "$CONFIG" --show-bin-path)/$APP_NAME"
[ -f "$BIN" ] || die "build produced no binary at $BIN"
ok "binary built"

# ---------------------------------------------------------------- bundle
bold "Assembling app bundle"
DIST="$ROOT/dist"
APP="$DIST/$APP_NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN" "$APP/Contents/MacOS/$APP_NAME"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Ship the docs inside the bundle so menu bar → Help always opens the manual
# for the version that's actually running, not whatever is in a source folder
# that may have moved.
[ -f "$ROOT/README.md" ] && cp "$ROOT/README.md" "$APP/Contents/Resources/README.md"

# Stamp the version from the VERSION file so a source build reports the same
# number a release would, and the update check doesn't think you're behind.
if [ -f "$ROOT/VERSION" ]; then
  VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
  BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist" >/dev/null 2>&1 || true
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD" "$APP/Contents/Info.plist" >/dev/null 2>&1 || true
fi

# Generate a simple icon so the app has an identity in the menu bar / Finder.
if [ -f "$ROOT/Resources/icon.png" ] && command -v iconutil >/dev/null 2>&1; then
  ICONSET="$DIST/AppIcon.iconset"
  rm -rf "$ICONSET"; mkdir -p "$ICONSET"
  for sz in 16 32 64 128 256 512; do
    sips -z $sz $sz "$ROOT/Resources/icon.png" --out "$ICONSET/icon_${sz}x${sz}.png" >/dev/null 2>&1 || true
    dbl=$((sz * 2))
    sips -z $dbl $dbl "$ROOT/Resources/icon.png" --out "$ICONSET/icon_${sz}x${sz}@2x.png" >/dev/null 2>&1 || true
  done
  iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns" >/dev/null 2>&1 || true
  rm -rf "$ICONSET"
fi
ok "bundle assembled"

# ---------------------------------------------------------------- sign
#
# Two things matter here and both were wrong before:
#
#   1. NO --options runtime. The hardened runtime forbids sending Apple events
#      unless the binary carries com.apple.security.automation.apple-events —
#      and when it blocks them, macOS shows no prompt and puts no entry under
#      Privacy & Security → Automation. The app just silently can't talk to
#      Music. Leaving the hardened runtime off is correct for a local build.
#   2. Sign WITH the entitlements file anyway, so the intent is explicit and
#      the app keeps working if you later add the hardened runtime back.
#
# --deep is dropped too: it's deprecated, and there is no nested code to sign.
#
# Identity: prefer the stable self-signed certificate if ./setup-identity.sh has
# been run. An ad-hoc signature is a hash of the binary, so it changes on every
# build and macOS treats each build as a different app — which quietly voids
# yesterday's Accessibility and Automation grants. A certificate keeps the
# identity fixed, so the grants survive rebuilds.
CERT_NAME="NotchDeck Local Signing"
if security find-identity -v -p codesigning 2>/dev/null | grep -q "$CERT_NAME"; then
  SIGN_ID="$CERT_NAME"
  STABLE_IDENTITY=1
  bold "Code signing (stable identity)"
else
  SIGN_ID="-"
  STABLE_IDENTITY=0
  bold "Code signing (ad-hoc)"
fi

codesign --force --sign "$SIGN_ID" --entitlements "$ROOT/Resources/NotchDeck.entitlements" "$APP"

if codesign -d --entitlements - "$APP" 2>&1 | grep -q "apple-events"; then
  ok "signed, Apple events entitlement embedded"
else
  printf "  \033[33m!\033[0m signed, but the Apple events entitlement did not stick\n"
fi

# ---------------------------------------------------------------- install
if [ "$INSTALL" -eq 1 ]; then
  bold "Installing"
  pkill -x "$APP_NAME" 2>/dev/null || true
  sleep 0.4
  rm -rf "/Applications/$APP_NAME.app"
  cp -R "$APP" "/Applications/$APP_NAME.app"
  ok "installed to /Applications/$APP_NAME.app"

  # An ad-hoc signature is derived from the binary's hash, so it changes on
  # every build. TCC keys its records on that signature, which means yesterday's
  # Automation grant now belongs to an identity that no longer exists — and a
  # stale record makes macOS refuse silently instead of asking again. Clearing
  # it is what makes the prompt reliably come back.
  #
  # With a stable identity there is nothing stale to clear, and wiping the
  # records would throw away grants that are still perfectly good.
  if [ "$STABLE_IDENTITY" -eq 0 ]; then
    tccutil reset AppleEvents "$BUNDLE_ID" >/dev/null 2>&1 && ok "cleared stale Automation records"
    tccutil reset Accessibility "$BUNDLE_ID" >/dev/null 2>&1 && ok "cleared stale Accessibility records"
    printf "  \033[33m!\033[0m ad-hoc signing voids permissions on every rebuild.\n"
    printf "    Run \033[1m./setup-identity.sh\033[0m once to stop that happening.\n"
  else
    ok "permissions preserved (stable identity)"
  fi

  bold "Launching"
  open "/Applications/$APP_NAME.app"
  ok "running — look for the notch icon in your menu bar"
  echo
  echo "  Play something in Music, open the notch, and hit Request access on the"
  echo "  Media tab. NotchDeck only appears under Privacy & Security → Automation"
  echo "  once it has actually asked."
  echo "  To quit: menu bar icon → Quit NotchDeck"
else
  echo
  echo "  App is at: $APP"
fi
