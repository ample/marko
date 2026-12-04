#!/bin/zsh
# Drag-to-Applications DMG. Set SIGN_IDENTITY for a Developer ID signature.
set -e
cd "$(dirname "$0")"
APP="Marko.app"
if [[ -n "${MARKO_VERSION:-}" ]]; then V="$MARKO_VERSION"; else V="$(cat VERSION)"; fi
V="${V#v}"
DMG="Marko-${V}.dmg"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/marko-stage.XXXXXX")"

[ -d "$APP" ] || { echo "Run ./build.sh first"; exit 1; }
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "Marko ${V}" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null

if [[ -n "${SIGN_IDENTITY:-}" ]]; then
  codesign --force --sign "$SIGN_IDENTITY" --timestamp "$DMG"
else
  codesign --force --sign - "$DMG"
fi
codesign --verify --verbose=1 "$DMG"
echo "Packaged: $PWD/$DMG"
