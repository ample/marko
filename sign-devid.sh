#!/bin/zsh
# FINAL DISTRIBUTION STEP — run this in an interactive Terminal after
# `security unlock-keychain ~/Library/Keychains/login.keychain-db`.
# The unattended Hermes session cannot answer the keychain prompt, so build.sh
# deliberately falls back to an ad-hoc signature.
set -e
cd "$(dirname "$0")"
APP="Marko.app"
if [[ -n "${MARKO_VERSION:-}" ]]; then V="$MARKO_VERSION"; else V="$(cat VERSION)"; fi
V="${V#v}"
export MARKO_VERSION="$V"
DMG="Marko-${V}.dmg"
ID="Developer ID Application: Taylor MacDonald (5QB5JZB2EN)"

./build.sh

echo "Signing the app with Developer ID + hardened runtime…"
codesign --force --deep --sign "$ID" --options runtime \
  --entitlements Marko.entitlements --timestamp "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

./package.sh
echo "Re-signing the DMG with Developer ID…"
codesign --force --sign "$ID" --timestamp "$DMG"
codesign --verify --verbose=2 "$DMG"

echo ""
echo "Developer ID signed: $PWD/$APP and $PWD/$DMG"
echo ""
echo "NOTARIZATION (needed before Gatekeeper will open it on other Macs):"
echo "  xcrun notarytool store-credentials 'AC_PASSWORD' --apple-id YOU@example.com --team-id 5QB5JZB2EN --password <app-specific-password>"
echo "  xcrun notarytool submit '$DMG' --keychain-profile 'AC_PASSWORD' --wait"
echo "  xcrun stapler staple '$DMG'"
