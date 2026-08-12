#!/bin/bash
#
# NotchDeck — uninstall
#
#   ./uninstall.sh          remove the app, its settings and its permissions
#   ./uninstall.sh --keep-settings   remove the app but leave preferences alone
#
# Being able to remove something cleanly is part of it being a real product.
# This takes back everything the installer put anywhere:
#
#   * /Applications/NotchDeck.app
#   * the login item, so it stops launching at startup
#   * preferences in ~/Library/Preferences
#   * the saved shelf and clipboard history
#   * the Anthropic API key from your login Keychain
#   * the permission grants, so it doesn't linger in System Settings
#   * the local signing certificate
#
# It does NOT touch this source folder, or any file you parked on the shelf —
# those are your own files and were only ever referenced, never copied.
#
set -euo pipefail

APP_NAME="NotchDeck"
BUNDLE_ID="com.shaan.notchdeck"
KEEP_SETTINGS=0

for arg in "$@"; do
  case "$arg" in
    --keep-settings) KEEP_SETTINGS=1 ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "unknown option: $arg"; exit 1 ;;
  esac
done

bold() { printf "\n\033[1m%s\033[0m\n" "$1"; }
ok()   { printf "  \033[32m✓\033[0m %s\n" "$1"; }
skip() { printf "  \033[90m·\033[0m %s\n" "$1"; }

bold "Uninstalling NotchDeck"

printf "  This removes the app"
[ "$KEEP_SETTINGS" -eq 0 ] && printf ", its settings and its saved history"
printf ".\n"
read -r -p "  Continue? [y/N] " reply
case "$reply" in
  [yY]|[yY][eE][sS]) ;;
  *) echo "  Cancelled."; exit 0 ;;
esac

# ---------------------------------------------------------------- quit
bold "Stopping"
if pgrep -x "$APP_NAME" >/dev/null 2>&1; then
  # Ask politely first so it can tear down its own login item registration.
  osascript -e "tell application \"$APP_NAME\" to quit" >/dev/null 2>&1 || true
  sleep 1
  pkill -x "$APP_NAME" >/dev/null 2>&1 || true
  ok "quit"
else
  skip "wasn't running"
fi

# ---------------------------------------------------------------- login item
bold "Login item"
# SMAppService registrations survive deleting the bundle and leave a ghost entry
# in System Settings → General → Login Items, so clear it explicitly.
if launchctl print "gui/$(id -u)/$BUNDLE_ID" >/dev/null 2>&1; then
  launchctl bootout "gui/$(id -u)/$BUNDLE_ID" >/dev/null 2>&1 || true
  ok "unregistered"
else
  skip "none registered"
fi

# ---------------------------------------------------------------- app
bold "Application"
if [ -d "/Applications/$APP_NAME.app" ]; then
  rm -rf "/Applications/$APP_NAME.app"
  ok "removed /Applications/$APP_NAME.app"
else
  skip "not in /Applications"
fi

# ---------------------------------------------------------------- permissions
bold "Permissions"
for service in Accessibility ScreenCapture AppleEvents Calendar ListenEvent; do
  tccutil reset "$service" "$BUNDLE_ID" >/dev/null 2>&1 || true
done
ok "cleared — it will no longer appear in System Settings"

# ---------------------------------------------------------------- data
if [ "$KEEP_SETTINGS" -eq 0 ]; then
  bold "Settings and data"

  defaults delete "$BUNDLE_ID" >/dev/null 2>&1 && ok "preferences removed" || skip "no preferences found"
  rm -f "$HOME/Library/Preferences/$BUNDLE_ID.plist" 2>/dev/null || true

  SUPPORT="$HOME/Library/Application Support/$APP_NAME"
  if [ -d "$SUPPORT" ]; then
    rm -rf "$SUPPORT"
    ok "shelf and clipboard history removed"
  else
    skip "no saved data"
  fi

  CACHE="$HOME/Library/Caches/$BUNDLE_ID"
  [ -d "$CACHE" ] && rm -rf "$CACHE" && ok "cache removed" || skip "no cache"

  if security delete-generic-password -s "$BUNDLE_ID" >/dev/null 2>&1; then
    ok "API key removed from Keychain"
  else
    skip "no Keychain entry"
  fi
else
  bold "Settings and data"
  skip "kept, as asked"
fi

# ---------------------------------------------------------------- certificate
bold "Signing certificate"
if security find-identity -v -p codesigning 2>/dev/null | grep -q "NotchDeck Local Signing"; then
  security delete-identity -c "NotchDeck Local Signing" >/dev/null 2>&1 \
    && ok "removed" \
    || skip "left in place (you can remove it in Keychain Access)"
else
  skip "none found"
fi

bold "Done"
echo "  NotchDeck is gone. This source folder is untouched — run ./install.sh"
echo "  any time to put it back."
echo
