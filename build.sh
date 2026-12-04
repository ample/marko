#!/bin/zsh
# Build Marko.app as a UNIVERSAL binary (arm64 + x86_64) so one DMG installs
# on both Apple Silicon and Intel Macs.
# Set SIGN_IDENTITY for a Developer ID build; otherwise leave an ad-hoc signature.
set -e
cd "$(dirname "$0")"
APP="Marko.app"
DEPLOY="12.0"
ENT="Marko.entitlements"
TMP="${TMPDIR:-/tmp}"
# Version comes from the release tag (MARKO_VERSION) or the checked-in VERSION file.
if [[ -n "${MARKO_VERSION:-}" ]]; then V="$MARKO_VERSION"; else V="$(cat VERSION)"; fi
V="${V#v}"
export MARKO_VERSION="$V"

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/Info.plist"
plutil -replace CFBundleShortVersionString -string "$V" "$APP/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$V" "$APP/Contents/Info.plist"
cp index.html Marko.icns "$APP/Contents/Resources/"

COMMON=(-swift-version 5 -O Marko.swift -framework Cocoa -framework WebKit)
swiftc "${COMMON[@]}" -target "arm64-apple-macosx${DEPLOY}"  -o "$TMP/marko-arm64"
swiftc "${COMMON[@]}" -target "x86_64-apple-macosx${DEPLOY}" -o "$TMP/marko-x86_64"
lipo -create "$TMP/marko-arm64" "$TMP/marko-x86_64" -output "$APP/Contents/MacOS/Marko"
plutil -lint "$APP/Contents/Info.plist" >/dev/null

if [[ -n "${SIGN_IDENTITY:-}" ]]; then
  codesign --force --deep --sign "$SIGN_IDENTITY" --options runtime \
      --entitlements "$ENT" --timestamp "$APP"
  echo "Signed with: $SIGN_IDENTITY"
else
  # No identity available (e.g. a locked keychain) — still leave a VALID signature.
  codesign --force --sign - "$APP"
  echo "Signed ad-hoc (local use only; set SIGN_IDENTITY for distribution)"
fi
codesign --verify --deep --strict --verbose=1 "$APP"
echo "Built: $PWD/$APP  [$(lipo -archs "$APP/Contents/MacOS/Marko")]  v$V"
