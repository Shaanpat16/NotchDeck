#!/bin/bash
#
# NotchDeck — build a release
#
#   ./release.sh                 build, sign, notarize, package
#   ./release.sh --skip-notarize sign and package without notarizing (for testing)
#   ./release.sh --version 1.1.0 set the version first
#
# Produces, in ./release:
#
#   NotchDeck-<version>.dmg      what you upload to GitHub Releases
#   NotchDeck-<version>.zip      same app, for Homebrew or direct download
#   SHA256SUMS                   checksums for both
#
# CREDENTIALS
#
# Signing and notarization need three things. Put them in a `.env` file next to
# this script (it's gitignored) or export them yourself:
#
#   SIGNING_IDENTITY="Developer ID Application: Your Name (TEAMID)"
#   NOTARY_PROFILE="notchdeck"      # see below
#   TEAM_ID="TEAMID"
#
# Create the notary profile once, and it lives in your Keychain from then on:
#
#   xcrun notarytool store-credentials "notchdeck" \
#     --apple-id "you@example.com" --team-id "TEAMID" \
#     --password "app-specific-password"
#
# The app-specific password comes from appleid.apple.com → Sign-In and Security
# → App-Specific Passwords. Your real Apple ID password will not work.
#
set -euo pipefail

cd "$(dirname "$0")"
ROOT="$(pwd)"
APP_NAME="NotchDeck"
BUNDLE_ID="com.shaan.notchdeck"
NOTARIZE=1

bold() { printf "\n\033[1m%s\033[0m\n" "$1"; }
ok()   { printf "  \033[32m✓\033[0m %s\n" "$1"; }
info() { printf "  %s\n" "$1"; }
warn() { printf "  \033[33m!\033[0m %s\n" "$1"; }
die()  { printf "  \033[31m✗\033[0m %s\n" "$1" >&2; exit 1; }

# ---------------------------------------------------------------- arguments
NEW_VERSION=""
while [ $# -gt 0 ]; do
  case "$1" in
    --skip-notarize) NOTARIZE=0 ;;
    --version) shift; NEW_VERSION="${1:-}" ;;
    -h|--help) sed -n '2,32p' "$0"; exit 0 ;;
    *) die "unknown option: $1" ;;
  esac
  shift
done

[ -f "$ROOT/.env" ] && set -a && . "$ROOT/.env" && set +a

if [ -n "$NEW_VERSION" ]; then
  echo "$NEW_VERSION" > "$ROOT/VERSION"
fi
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
[ -n "$VERSION" ] || die "VERSION file is empty"

# A monotonically increasing build number, which macOS uses to decide what
# counts as "newer". Commit count is stable, ordered, and needs no bookkeeping.
BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 1)"

bold "NotchDeck $VERSION (build $BUILD)"

# ---------------------------------------------------------------- preflight
[ "$(uname -s)" = "Darwin" ] || die "macOS only."
command -v swift >/dev/null 2>&1 || die "No Swift toolchain. Install Xcode."
command -v xcrun >/dev/null 2>&1 || die "xcrun not found."

if [ -z "${SIGNING_IDENTITY:-}" ]; then
  info "Available Developer ID identities:"
  security find-identity -v -p codesigning | grep "Developer ID Application" || true
  die "Set SIGNING_IDENTITY (see the header of this script)."
fi

security find-identity -v -p codesigning | grep -qF "$SIGNING_IDENTITY" \
  || die "Signing identity not found in your keychain: $SIGNING_IDENTITY"
ok "signing identity found"

if [ "$NOTARIZE" -eq 1 ]; then
  [ -n "${NOTARY_PROFILE:-}" ] || die "Set NOTARY_PROFILE, or pass --skip-notarize."
  ok "notary profile: $NOTARY_PROFILE"
fi

# A release built from a dirty tree is a release you can't reproduce.
if git rev-parse --git-dir >/dev/null 2>&1 && [ -n "$(git status --porcelain)" ]; then
  warn "working tree has uncommitted changes"
fi

# ---------------------------------------------------------------- build
bold "Building"
rm -rf "$ROOT/release"
mkdir -p "$ROOT/release"

swift build -c release --arch arm64 --arch x86_64 2>&1 | sed 's/^/  /' \
  || die "build failed"
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/$APP_NAME"
[ -f "$BIN" ] || die "no binary at $BIN"

# Universal so it runs on Intel Macs too — a friend on an older MacBook getting
# "app is damaged" because it's arm64-only is a bad first impression.
ARCHS="$(lipo -archs "$BIN" 2>/dev/null || echo "unknown")"
ok "binary built ($ARCHS)"

# ---------------------------------------------------------------- bundle
bold "Assembling bundle"
APP="$ROOT/release/$APP_NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN" "$APP/Contents/MacOS/$APP_NAME"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/README.md" "$APP/Contents/Resources/README.md"
printf 'APPL????' > "$APP/Contents/PkgInfo"

/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD" "$APP/Contents/Info.plist"

if [ -f "$ROOT/Resources/icon.png" ] && command -v iconutil >/dev/null 2>&1; then
  ICONSET="$ROOT/release/AppIcon.iconset"
  rm -rf "$ICONSET"; mkdir -p "$ICONSET"
  for sz in 16 32 64 128 256 512; do
    sips -z $sz $sz "$ROOT/Resources/icon.png" --out "$ICONSET/icon_${sz}x${sz}.png" >/dev/null 2>&1 || true
    sips -z $((sz*2)) $((sz*2)) "$ROOT/Resources/icon.png" --out "$ICONSET/icon_${sz}x${sz}@2x.png" >/dev/null 2>&1 || true
  done
  iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns" >/dev/null 2>&1 || true
  rm -rf "$ICONSET"
fi
ok "bundle assembled"

# ---------------------------------------------------------------- sign
bold "Signing"
#
# Note the difference from build.sh, which deliberately omits --options runtime.
# Notarization *requires* the hardened runtime, and the hardened runtime blocks
# Apple events unless the binary carries the automation entitlement — which is
# exactly why Resources/NotchDeck.entitlements exists. Local ad-hoc builds skip
# the runtime because they can't be notarized anyway; release builds need both
# halves together or Music control silently stops working in the shipped app.
codesign --force --options runtime --timestamp \
  --entitlements "$ROOT/Resources/NotchDeck.entitlements" \
  --sign "$SIGNING_IDENTITY" \
  "$APP" 2>&1 | sed 's/^/  /'

codesign --verify --deep --strict --verbose=2 "$APP" 2>&1 | sed 's/^/  /'
ok "signed and verified"

if ! codesign -d --entitlements - "$APP" 2>&1 | grep -q "apple-events"; then
  die "the Apple events entitlement did not stick — Music control would be broken in this build"
fi
ok "automation entitlement present"

# ---------------------------------------------------------------- notarize
if [ "$NOTARIZE" -eq 1 ]; then
  bold "Notarizing"
  info "This uploads to Apple and usually takes 1–5 minutes."

  ZIP_FOR_NOTARY="$ROOT/release/notarize.zip"
  ditto -c -k --keepParent "$APP" "$ZIP_FOR_NOTARY"

  if ! xcrun notarytool submit "$ZIP_FOR_NOTARY" \
        --keychain-profile "$NOTARY_PROFILE" --wait 2>&1 | sed 's/^/  /'; then
    rm -f "$ZIP_FOR_NOTARY"
    die "notarization failed — run: xcrun notarytool log <submission-id> --keychain-profile \"$NOTARY_PROFILE\""
  fi
  rm -f "$ZIP_FOR_NOTARY"

  # Stapling attaches the ticket to the app itself, so it opens cleanly even on
  # a Mac that's offline the first time it runs.
  xcrun stapler staple "$APP" 2>&1 | sed 's/^/  /' || die "stapling failed"
  ok "notarized and stapled"

  spctl --assess --type execute --verbose=2 "$APP" 2>&1 | sed 's/^/  /' \
    && ok "Gatekeeper accepts it" \
    || warn "Gatekeeper assessment was not clean — check the output above"
else
  warn "skipping notarization — this build will warn on other Macs"
fi

# ---------------------------------------------------------------- package
bold "Packaging"

# ZIP first: ditto preserves the bundle's symlinks and extended attributes,
# which a plain `zip` does not, and losing them breaks the signature.
ZIP="$ROOT/release/$APP_NAME-$VERSION.zip"
ditto -c -k --keepParent "$APP" "$ZIP"
ok "$(basename "$ZIP")"

# DMG with an Applications symlink, so installing is one drag.
STAGING="$ROOT/release/dmg"
rm -rf "$STAGING"; mkdir -p "$STAGING"
cp -R "$APP" "$STAGING/"
ln -s /Applications "$STAGING/Applications"

DMG="$ROOT/release/$APP_NAME-$VERSION.dmg"
rm -f "$DMG"
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGING" \
  -ov -format UDZO -quiet "$DMG" || die "could not create the disk image"
rm -rf "$STAGING"

# The DMG itself is signed too. Unsigned containers get their own Gatekeeper
# complaint even when the app inside is perfectly fine.
codesign --force --sign "$SIGNING_IDENTITY" "$DMG"
if [ "$NOTARIZE" -eq 1 ]; then
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait 2>&1 | sed 's/^/  /' \
    && xcrun stapler staple "$DMG" >/dev/null 2>&1 \
    && ok "disk image notarized"
fi
ok "$(basename "$DMG")"

# ---------------------------------------------------------------- checksums
bold "Checksums"
( cd "$ROOT/release" && shasum -a 256 "$APP_NAME-$VERSION.dmg" "$APP_NAME-$VERSION.zip" > SHA256SUMS )
sed 's/^/  /' "$ROOT/release/SHA256SUMS"

# ---------------------------------------------------------------- done
bold "Ready to publish"
cat <<NEXT
  Artefacts are in ./release

  1. git tag v$VERSION && git push origin v$VERSION
  2. Create a GitHub Release for that tag
  3. Upload the .dmg, the .zip and SHA256SUMS

  Or, with the gh CLI:

    gh release create v$VERSION \\
      release/$APP_NAME-$VERSION.dmg \\
      release/$APP_NAME-$VERSION.zip \\
      release/SHA256SUMS \\
      --title "$APP_NAME $VERSION" --notes-file CHANGELOG.md
NEXT
