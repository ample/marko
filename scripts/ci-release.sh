#!/bin/zsh
# Full signed + notarized release. Called by .github/workflows/release.yml.
# Every input is an environment variable backed by a GitHub Actions secret.
# Nothing sensitive is ever written into the repository.
set -euo pipefail
cd "$(dirname "$0")/.."

: "${SIGN_IDENTITY:?missing SIGN_IDENTITY}"
: "${MAC_CERT_P12:?missing MAC_CERT_P12}"
: "${MAC_CERT_PASSWORD:?missing MAC_CERT_PASSWORD}"
: "${KEYCHAIN_PASSWORD:?missing KEYCHAIN_PASSWORD}"
: "${ASC_API_KEY_P8:?missing ASC_API_KEY_P8}"
: "${ASC_KEY_ID:?missing ASC_KEY_ID}"
: "${ASC_ISSUER_ID:?missing ASC_ISSUER_ID}"

if [[ -n "${MARKO_VERSION:-}" ]]; then V="$MARKO_VERSION"; else V="$(cat VERSION)"; fi
V="${V#v}"
export MARKO_VERSION="$V"
DMG="Marko-${V}.dmg"

WORK="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/marko-ci"
mkdir -p "$WORK"
KC="$WORK/build.keychain-db"
P12="$WORK/cert.p12"
P8="$WORK/AuthKey_${ASC_KEY_ID}.p8"

cleanup() {
  security delete-keychain "$KC" 2>/dev/null || true
}
trap cleanup EXIT

echo "==> Importing Developer ID certificate into a temporary keychain"
print -r -- "$MAC_CERT_P12" | base64 --decode > "$P12"
security create-keychain -p "$KEYCHAIN_PASSWORD" "$KC"
security set-keychain-settings -lut 21600 "$KC"
security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KC"
EXISTING=$(security list-keychains -d user | tr -d '"')
security list-keychains -d user -s "$KC" $EXISTING >/dev/null
security import "$P12" -k "$KC" -P "$MAC_CERT_PASSWORD" \
    -T /usr/bin/codesign -T /usr/bin/security -f pkcs12 >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: -s \
    -k "$KEYCHAIN_PASSWORD" "$KC" >/dev/null
security find-identity -v -p codesigning "$KC"

echo "==> Writing App Store Connect API key"
print -r -- "$ASC_API_KEY_P8" | base64 --decode > "$P8"
chmod 600 "$P8"

echo "==> Building + signing Marko.app and $DMG"
export SIGN_IDENTITY
./build.sh
./package.sh

echo "==> Notarizing + stapling the DMG"
xcrun notarytool submit "$DMG" \
    --key "$P8" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID" \
    --wait --timeout "30m"
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"

echo "==> Independent verification (this is what 'installs with ease' means)"
spctl -a -vv -t install "$DMG"
codesign --verify --deep --strict --verbose=2 "Marko.app"
spctl -a -vv -t exec "Marko.app"

rm -f "$P12" "$P8"
echo "RELEASE_OK"
