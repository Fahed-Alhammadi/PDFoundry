#!/usr/bin/env bash
# Packages the Mac app (the Tauri app in desktop/, built for Apple silicon and Intel in one app) for a desktop
# release, into dist-mac/:
#   scripts/mac-package.sh [version] [build number]
# version defaults to tauri.conf.json's; the build number (CFBundleVersion) defaults to 1, CI passes the workflow run
# number. Sparkle in the 2.0.x Mac apps installs this app only when its build number is higher than theirs (2.0.1 is
# 97), so a release always passes the run number. Run from anywhere; needs Rust with the aarch64-apple-darwin and
# x86_64-apple-darwin targets, Node and npm (desktop/node_modules installed).
#
#   - the app, signed with SIGN_IDENTITY (default "Developer ID Application", found in the keychain search list) with
#     the hardened runtime and a secure timestamp (Tauri signs it while it bundles)
#   - notarized and stapled, only when its inputs are set (CI does this for a desktop-* tag; a local run skips it and
#     says so): NOTARY_KEY_PATH (App Store Connect API key, .p8), NOTARY_KEY_ID, NOTARY_ISSUER_ID
#   - dist-mac/PDFoundry-<version>.dmg (hdiutil, signed and notarized; what people download)
#   - dist-mac/PDFoundry-<version>.zip (ditto; what Sparkle in a 2.0.x app downloads, see desktop/scripts/sparkle-feed.mjs)
#   - dist-mac/PDFoundry-<version>-macos.app.tar.gz (what Tauri's updater downloads; signed in the release job by
#     desktop/scripts/tauri-update.mjs)
# The update key is never needed here: the release job signs the update files.
set -euo pipefail
cd "$(dirname "$0")/.."
unset UPDATE_SIGNING_KEY

SIGN_IDENTITY=${SIGN_IDENTITY:-Developer ID Application}
OUT=dist-mac
TARGET=universal-apple-darwin
APP=desktop/src-tauri/target/$TARGET/release/bundle/macos/PDFoundry.app

VERSION=${1:-$(node -p 'require("./desktop/src-tauri/tauri.conf.json").version')}
BUILD=${2:-1}
[[ $VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Version must be X.Y.Z, got '$VERSION'" >&2; exit 2; }
[[ $BUILD =~ ^[0-9]+$ ]] || { echo "Build number must be a whole number, got '$BUILD'" >&2; exit 2; }
CONFIGURED=$(node -p 'require("./desktop/src-tauri/tauri.conf.json").version')
[ "$VERSION" = "$CONFIGURED" ] || { echo "tauri.conf.json says $CONFIGURED, not $VERSION" >&2; exit 2; }
echo "Packaging PDFoundry for Mac $VERSION ($BUILD)"

rm -rf "$OUT"
mkdir -p "$OUT"
ZIP=$OUT/PDFoundry-$VERSION.zip
TARBALL=$OUT/PDFoundry-$VERSION-macos.app.tar.gz
DMG=$OUT/PDFoundry-$VERSION.dmg

# 1. Build and sign (`tauri build` runs `npm run build` first). The build number and signing identity come in as a
#    config overlay, so tauri.conf.json stays as it is.
CONFIG=$(node -e 'console.log(JSON.stringify({ bundle: { macOS: { bundleVersion: process.argv[1], signingIdentity: process.argv[2] } } }))' \
  "$BUILD" "$SIGN_IDENTITY")
(cd desktop && npx tauri build --ci --bundles app --target "$TARGET" --config "$CONFIG")
codesign --verify --deep --strict --verbose=2 "$APP"
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist")" = "$BUILD" ] ||
  { echo "The app's CFBundleVersion is not $BUILD" >&2; exit 1; }
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")" = "$VERSION" ] ||
  { echo "The app's version is not $VERSION" >&2; exit 1; }
archs="$(lipo -archs "$APP/Contents/MacOS/pdfoundry")"
case " $archs " in *" arm64 "*) ;; *) echo "The app has no arm64 part ($archs)" >&2; exit 1 ;; esac
case " $archs " in *" x86_64 "*) ;; *) echo "The app has no x86_64 part ($archs)" >&2; exit 1 ;; esac

# 2. Notarize and staple the app (when the notary key is given).
NOTARIZE=false
if [ -n "${NOTARY_KEY_PATH:-}" ] && [ -n "${NOTARY_KEY_ID:-}" ] && [ -n "${NOTARY_ISSUER_ID:-}" ]; then
  NOTARIZE=true
else
  echo "No notary key given (NOTARY_KEY_PATH, NOTARY_KEY_ID, NOTARY_ISSUER_ID): not notarizing. Gatekeeper will refuse this build on other Macs."
fi

NOTARY_RESULT=
trap 'rm -f "$NOTARY_RESULT"' EXIT

notarize() { # <file to submit> <file to staple>
  NOTARY_RESULT=$(mktemp)
  echo "Submitting $(basename "$1") to Apple's notary service (usually a few minutes)..."
  # A failed or timed-out submission exits non-zero; the log is still fetched below when Apple gave it an id.
  local code=0
  xcrun notarytool submit "$1" --key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID" \
    --wait --timeout 30m --output-format json > "$NOTARY_RESULT" || code=$?
  local status id
  status=$(plutil -extract status raw "$NOTARY_RESULT" 2>/dev/null || echo unknown)
  id=$(plutil -extract id raw "$NOTARY_RESULT" 2>/dev/null || true)
  rm -f "$NOTARY_RESULT"
  if [ "$code" != 0 ] || [ "$status" != Accepted ]; then
    echo "Notarization of $(basename "$1") failed (notarytool exit $code, status: $status)" >&2
    if [ -n "$id" ]; then
      xcrun notarytool log "$id" --key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID" >&2 || true
    else
      echo "No submission id came back, so there is no notary log to show." >&2
    fi
    exit 1
  fi
  # Apple publishes a new ticket with a delay, so stapling gets a few tries.
  local attempt
  for attempt in 1 2 3 4 5 6; do
    xcrun stapler staple "$2" && return 0
    [ "$attempt" = 6 ] && exit 1
    echo "Stapling failed (attempt $attempt), retrying in 30 s..." >&2
    sleep 30
  done
}

if [ "$NOTARIZE" = true ]; then
  ditto -c -k --keepParent "$APP" "$OUT/notarize.zip"
  notarize "$OUT/notarize.zip" "$APP"
  rm "$OUT/notarize.zip"
  spctl --assess --type execute -vv "$APP"
fi

# 3. The update files, both from the (stapled) app: the zip for Sparkle, the tar.gz for Tauri (PDFoundry.app at its
#    top, as Tauri's updater expects).
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
COPYFILE_DISABLE=1 tar -czf "$TARBALL" -C "$(dirname "$APP")" PDFoundry.app

# 4. The dmg for people.
STAGE=$OUT/dmg
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/PDFoundry.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname PDFoundry -srcfolder "$STAGE" -ov -format UDZO "$DMG"
rm -rf "$STAGE"
if [ "$SIGN_IDENTITY" != - ]; then
  codesign --sign "$SIGN_IDENTITY" --timestamp "$DMG"
  codesign --verify --strict "$DMG"
fi

if [ "$NOTARIZE" = true ]; then
  notarize "$DMG" "$DMG"
  spctl --assess --type open --context context:primary-signature -vv "$DMG"
fi

echo "Done."
ls -l "$OUT"
