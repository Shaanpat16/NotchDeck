#!/bin/bash
#
# NotchDeck — install
#
#   ./install.sh          set up signing, build, install and launch
#   ./install.sh --debug  same, but a debug build (compiles faster, runs slower)
#
# This is the one command to run. It chains the two steps that were previously
# separate and easy to do in the wrong order:
#
#   1. setup-identity.sh — a stable signing certificate, so macOS treats each
#      rebuild as the same app and your permissions survive. Skipping this is
#      why permissions appeared to reset themselves.
#   2. build.sh — compile, bundle, sign, install, launch.
#
# Safe to run again any time. Nothing here needs sudo.
#
set -euo pipefail

cd "$(dirname "$0")"
ROOT="$(pwd)"

bold() { printf "\n\033[1m%s\033[0m\n" "$1"; }
ok()   { printf "  \033[32m✓\033[0m %s\n" "$1"; }
info() { printf "  %s\n" "$1"; }
die()  { printf "  \033[31m✗\033[0m %s\n" "$1" >&2; exit 1; }

PASSTHRU=()
for arg in "$@"; do
  case "$arg" in
    --debug) PASSTHRU+=("--debug") ;;
    -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
    *) die "unknown option: $arg" ;;
  esac
done

printf "\033[1m"
cat <<'BANNER'
   _  _     _      _    ___          _
  | \| |___| |_ __| |_ |   \ ___ __ | |__
  | .` / _ \  _/ _| ' \| |) / -_) _|| / /
  |_|\_\___/\__\__|_||_|___/\___\__||_\_\

BANNER
printf "\033[0m"

# ---------------------------------------------------------------- preflight
bold "Checking your Mac"

[ "$(uname -s)" = "Darwin" ] || die "NotchDeck is macOS only."

MACOS_VER="$(sw_vers -productVersion)"
if [ "${MACOS_VER%%.*}" -lt 14 ]; then
  die "Needs macOS 14 or later (you have $MACOS_VER)."
fi
ok "macOS $MACOS_VER"

if ! command -v swift >/dev/null 2>&1; then
  die "No Swift compiler. Install Xcode from the App Store, open it once to accept the licence, then run this again."
fi
ok "Swift toolchain present"

# A notch isn't required — the app works on any Mac, it just sits under the
# menu bar instead of around a notch — but it's worth saying so up front rather
# than leaving someone wondering why it looks different.
if system_profiler SPDisplaysDataType 2>/dev/null | grep -qi "notch"; then
  ok "Notch detected"
else
  info "No notch detected — the panel will sit under the menu bar instead. Everything still works."
fi

# ---------------------------------------------------------------- identity
bold "Step 1 of 2 — signing identity"

if security find-identity -v -p codesigning 2>/dev/null | grep -q "NotchDeck Local Signing"; then
  ok "already set up"
else
  info "Creating a local certificate so macOS permissions survive rebuilds."
  chmod +x "$ROOT/setup-identity.sh"

  # Deliberately not fatal. A working app signed ad-hoc is far better than no
  # app: the only cost is having to re-grant permissions after each rebuild,
  # and stopping here would leave you with neither.
  if ! "$ROOT/setup-identity.sh"; then
    printf "\n  \033[33m!\033[0m Signing setup didn't complete — carrying on with ad-hoc signing.\n"
    printf "    Everything works, but macOS will forget your permissions on each\n"
    printf "    rebuild. Run \033[1m./setup-identity.sh --debug\033[0m later to see why it failed.\n"
  fi
fi

# ---------------------------------------------------------------- build
bold "Step 2 of 2 — build and install"
chmod +x "$ROOT/build.sh"
"$ROOT/build.sh" ${PASSTHRU[@]+"${PASSTHRU[@]}"}

# ---------------------------------------------------------------- done
bold "Installed"
cat <<'NEXT'
  NotchDeck is running. It has no Dock icon by design — look for the
  notch-shaped icon in your menu bar, top right.

  A setup window should have opened. If it didn't, open it from that menu
  bar icon → Setup & Permissions.

  To remove it later:  ./uninstall.sh
NEXT
