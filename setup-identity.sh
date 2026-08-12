#!/bin/bash
#
# NotchDeck — one-time stable signing identity
#
#   ./setup-identity.sh          create the identity
#   ./setup-identity.sh --remove delete it again
#   ./setup-identity.sh --debug  same, but show every command it runs
#
# WHY THIS EXISTS
#
# An ad-hoc signature (`codesign -s -`) has no certificate behind it, so the
# app's identity is just a hash of the binary. Change one line of Swift and the
# identity changes. macOS's permission database keys its grants on that
# identity, which is why every rebuild silently invalidates Accessibility,
# Automation and Screen Recording: the row is still visible in System Settings,
# still ticked, and no longer refers to the app you're running. That is exactly
# the "I granted it and it still says no" symptom.
#
# A self-signed certificate fixes this. The signature is then anchored to the
# certificate rather than the binary's contents, so it stays the same across
# rebuilds and the grants stick.
#
# This is a local development certificate. It is not trusted by Gatekeeper and
# doesn't need to be — nothing here is being distributed. The private key lives
# in your login keychain and is used only by codesign.
#
set -uo pipefail

CERT_NAME="NotchDeck Local Signing"

bold() { printf "\033[1m%s\033[0m\n" "$1"; }
ok()   { printf "  \033[32m✓\033[0m %s\n" "$1"; }
warn() { printf "  \033[33m!\033[0m %s\n" "$1"; }
die()  { printf "  \033[31m✗\033[0m %s\n" "$1" >&2; exit 1; }

DEBUG=0
for arg in "$@"; do
  case "$arg" in
    --debug) DEBUG=1 ;;
  esac
done

# ---------------------------------------------------------------- keychain
#
# Not hardcoded to login.keychain-db: the file is named `login.keychain` on
# older installs and on accounts migrated forward, and a hardcoded path that
# doesn't exist fails in a way that looks identical to a permissions problem.
KEYCHAIN="$(security default-keychain -d user 2>/dev/null | tr -d ' "')"
if [ -z "$KEYCHAIN" ] || [ ! -f "$KEYCHAIN" ]; then
  for candidate in "$HOME/Library/Keychains/login.keychain-db" "$HOME/Library/Keychains/login.keychain"; do
    [ -f "$candidate" ] && KEYCHAIN="$candidate" && break
  done
fi
[ -n "$KEYCHAIN" ] || die "Couldn't find your login keychain."

# ---------------------------------------------------------------- remove
if [ "${1:-}" = "--remove" ]; then
  bold "Removing $CERT_NAME"
  security delete-identity -c "$CERT_NAME" "$KEYCHAIN" >/dev/null 2>&1 \
    && ok "removed — build.sh will fall back to ad-hoc signing" \
    || warn "no such identity"
  exit 0
fi

bold "Setting up a stable signing identity"

if security find-identity -v -p codesigning "$KEYCHAIN" 2>/dev/null | grep -q "$CERT_NAME"; then
  ok "already set up — nothing to do"
  echo
  echo "  Run ./build.sh and it will pick this up automatically."
  exit 0
fi

echo "  keychain: $KEYCHAIN"

# A previous half-finished run can leave a certificate with no private key.
# That state still matches by name but can't sign, so clear it out first.
security delete-identity -c "$CERT_NAME" "$KEYCHAIN" >/dev/null 2>&1 || true
security delete-certificate -c "$CERT_NAME" "$KEYCHAIN" >/dev/null 2>&1 || true

# ---------------------------------------------------------------- openssl
#
# Deliberately preferring /usr/bin/openssl (LibreSSL) over whatever is first in
# PATH. Homebrew's OpenSSL 3 defaults to AES-256-CBC for PKCS#12, and Apple's
# Security framework cannot read those files — `security import` fails with a
# generic error that gives no hint the encryption is the problem.
if [ -x /usr/bin/openssl ]; then
  OPENSSL=/usr/bin/openssl
elif command -v openssl >/dev/null 2>&1; then
  OPENSSL="$(command -v openssl)"
  warn "using $OPENSSL — /usr/bin/openssl not found"
else
  die "openssl not found"
fi
echo "  openssl:  $($OPENSSL version 2>/dev/null || echo "$OPENSSL")"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
[ "$DEBUG" -eq 1 ] && set -x

# No extendedKeyUsage extension is set deliberately. A certificate with no EKU
# is valid for every purpose including code signing, and skipping it avoids
# depending on -addext, which LibreSSL has not always supported.
if ! "$OPENSSL" req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes \
      -keyout "$TMP/key.pem" -out "$TMP/cert.pem" \
      -subj "/CN=$CERT_NAME/O=NotchDeck/C=US" 2>"$TMP/req.log"; then
  [ "$DEBUG" -eq 1 ] && set +x
  cat "$TMP/req.log" >&2
  die "could not generate a certificate"
fi
[ "$DEBUG" -eq 1 ] && set +x
ok "certificate generated"

# ---------------------------------------------------------------- package
#
# The passphrase is a formality — the file exists for a few milliseconds inside
# a mktemp directory removed on exit. openssl refuses an empty one on some
# versions, so give it something.
PASS="notchdeck-import"

# Tried in order, most compatible first. The explicit 3DES/SHA1 algorithms are
# what Apple's Security framework can actually decrypt; -legacy is OpenSSL 3's
# way of saying the same thing; the bare form is the LibreSSL fallback.
package() {
  "$OPENSSL" pkcs12 -export -out "$TMP/bundle.p12" \
    -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
    -name "$CERT_NAME" -passout "pass:$PASS" "$@" 2>>"$TMP/p12.log"
}

PACKAGED=0
for attempt in "legacy-algs" "legacy-flag" "plain"; do
  rm -f "$TMP/bundle.p12"
  case "$attempt" in
    legacy-algs) package -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg SHA1 ;;
    legacy-flag) package -legacy ;;
    plain)       package ;;
  esac
  if [ -s "$TMP/bundle.p12" ]; then
    PACKAGED=1
    [ "$attempt" != "legacy-algs" ] && warn "packaged using fallback mode: $attempt"
    break
  fi
done

if [ "$PACKAGED" -eq 0 ]; then
  cat "$TMP/p12.log" >&2
  die "could not package the certificate"
fi
ok "packaged for import"

# ---------------------------------------------------------------- import
#
# Unlocking first because an import into a locked keychain fails with an error
# that says nothing about locking. This prompts for your login password if the
# keychain happens to be locked, and is silent otherwise.
if ! security show-keychain-info "$KEYCHAIN" >/dev/null 2>&1; then
  warn "your login keychain is locked — enter your Mac password to unlock it"
  security unlock-keychain "$KEYCHAIN" || die "could not unlock the keychain"
fi

# -A lets codesign use the key without a keychain prompt on every build.
if ! security import "$TMP/bundle.p12" -k "$KEYCHAIN" -P "$PASS" \
     -T /usr/bin/codesign -A >"$TMP/import.log" 2>&1; then
  echo
  warn "security import said:"
  sed 's/^/      /' "$TMP/import.log" >&2
  echo
  die "could not import into your login keychain"
fi
ok "imported into your login keychain"

# ---------------------------------------------------------------- verify
if ! security find-identity -v -p codesigning "$KEYCHAIN" 2>/dev/null | grep -q "$CERT_NAME"; then
  warn "imported, but codesign doesn't list it as a signing identity yet"
  warn "try: security unlock-keychain \"$KEYCHAIN\" && ./setup-identity.sh"
  exit 1
fi
ok "codesign can see it"

echo
bold "Done"
echo "  ./build.sh will now use this identity instead of ad-hoc signing."
echo
echo "  One last cleanup, because the old ad-hoc grants are still stale:"
echo "  after the next build, remove NotchDeck from System Settings →"
echo "  Privacy & Security → Accessibility with the minus button, then add"
echo "  it back. From then on the grants survive rebuilds."
