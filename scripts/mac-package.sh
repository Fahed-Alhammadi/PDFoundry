#!/usr/bin/env bash
# Packages the native Mac app (target PDFoundryMac) for a desktop release, into dist-mac/. Two steps, run apart so the
# update key never reaches XcodeGen, xcodebuild or Swift Package Manager:
#   scripts/mac-package.sh [version] [build number]   the app, the zip and the dmg
#   scripts/mac-package.sh appcast <version>          the Sparkle feed for what the first step made
# version defaults to MARKETING_VERSION of the Mac target (project.yml); the build number defaults to 1 (CI passes
# the workflow run number). Run from anywhere; needs Xcode 27 and XcodeGen.
#
# Package step:
#   - a Release archive, exported for Developer ID (signed with SIGN_IDENTITY, default "Developer ID Application",
#     found in the keychain search list; hardened runtime and secure timestamp)
#   - dist-mac/PDFoundry-<version>.zip (ditto; what Sparkle downloads) and dist-mac/PDFoundry-<version>.dmg (hdiutil,
#     signed; what people download)
#   - notarize and staple, only when its inputs are set (CI does this for a desktop-* tag; a local run skips it and
#     says so): NOTARY_KEY_PATH (App Store Connect API key, .p8), NOTARY_KEY_ID, NOTARY_ISSUER_ID. The app is
#     notarized and stapled before the zip and dmg are made, then the dmg is notarized and stapled too.
#   UPDATE_SIGNING_KEY is cleared at the start of this step.
# Appcast step: dist-mac/appcast.xml, the Sparkle feed, from UPDATE_SIGNING_KEY (the project's Ed25519 update key,
#   PEM). It is converted to Sparkle's form and passed on stdin, never written to disk, and refused if it does not
#   match SUPublicEDKey in the exported app. The installed apps read releases/latest/download/appcast.xml and
#   download the zip from the release named in it.
set -euo pipefail
cd "$(dirname "$0")/.."

SIGN_IDENTITY=${SIGN_IDENTITY:-Developer ID Application}
TEAM_ID=JEXQBK3SQ5
REPO=${GITHUB_REPOSITORY:-Fahed-Alhammadi/PDFoundry}
OUT=dist-mac
DERIVED=build
TOOLS=$DERIVED/SourcePackages/artifacts/sparkle/Sparkle/bin
EXPORT=$OUT/export
APP=$EXPORT/PDFoundry.app

# The Sparkle feed for the app, zip and dmg the package step left in dist-mac/.
write_appcast() { # <version>
  local version=$1
  [[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Version must be X.Y.Z, got '$version'" >&2; exit 2; }
  [ -n "${UPDATE_SIGNING_KEY:-}" ] || { echo "UPDATE_SIGNING_KEY is not set" >&2; exit 2; }
  local zip=$OUT/PDFoundry-$version.zip
  [ -f "$zip" ] && [ -d "$APP" ] || { echo "Run the package step for $version first ($zip or $APP is missing)" >&2; exit 1; }
  [ -x "$TOOLS/generate_appcast" ] || { echo "Sparkle's tools are missing ($TOOLS)" >&2; exit 1; }
  # The tools of Sparkle 2.11.0 (project.yml pins its commit), checked before they see the key. Update these with
  # the package: shasum -a 256 build/SourcePackages/artifacts/sparkle/Sparkle/bin/{generate_appcast,sign_update}
  local tool sum expected_sum
  for tool in generate_appcast:3338899b79b5f6794614e97ef776e7321ab550ffaf2e53fd483057bc8090ecd4 \
              sign_update:43c249771bafc3aa581228abae00731a012d324691b8292860896635050be76b; do
    expected_sum=${tool#*:}
    tool=${tool%%:*}
    sum=$(shasum -a 256 "$TOOLS/$tool" | awk '{ print $1 }')
    [ "$sum" = "$expected_sum" ] || { echo "Sparkle's $tool does not match the expected SHA-256 (got $sum)" >&2; exit 1; }
  done
  sparkle_key() { # private (seed) or public half of the key, in Sparkle's form (base64 of the raw 32 bytes)
    node -e '
      const { createPrivateKey, createPublicKey } = require("node:crypto");
      const key = createPrivateKey(process.env.UPDATE_SIGNING_KEY);
      const der = process.argv[1] === "public"
        ? createPublicKey(key).export({ type: "spki", format: "der" })
        : key.export({ type: "pkcs8", format: "der" });
      console.log(der.subarray(-32).toString("base64"));' "$1"
  }
  local expected
  expected=$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$APP/Contents/Info.plist")
  [ "$(sparkle_key public)" = "$expected" ] || { echo "The update key does not match SUPublicEDKey in the app" >&2; exit 1; }

  local tag=desktop-$version feed=$OUT/feed
  mkdir -p "$feed"
  cp "$zip" "$feed/"
  sparkle_key private | "$TOOLS/generate_appcast" --ed-key-file - \
    --download-url-prefix "https://github.com/$REPO/releases/download/$tag/" \
    --link "https://fahed-alhammadi.github.io/PDFoundry/" \
    --full-release-notes-url "https://github.com/$REPO/releases/tag/$tag" \
    -o "$OUT/appcast.xml" "$feed"
  rm -rf "$feed"

  # The zip must carry a signature the public key in the app accepts.
  local signature
  signature=$(sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p' "$OUT/appcast.xml" | head -1)
  [ -n "$signature" ] || { echo "appcast.xml has no signature" >&2; exit 1; }
  sparkle_key private | "$TOOLS/sign_update" --ed-key-file - --verify "$zip" "$signature"
  echo "Wrote $OUT/appcast.xml for $tag"
}

if [ "${1:-}" = appcast ]; then
  write_appcast "${2:-}"
  exit 0
fi

# Package step: the update key stays out of everything below.
unset UPDATE_SIGNING_KEY

xcodegen generate --quiet

VERSION=${1:-}
if [ -z "$VERSION" ]; then
  VERSION=$(xcodebuild -project PDFoundry.xcodeproj -target PDFoundryMac -configuration Release -showBuildSettings 2>/dev/null |
    awk '$1 == "MARKETING_VERSION" { print $3; exit }')
fi
BUILD=${2:-1}
[[ $VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Version must be X.Y.Z, got '$VERSION'" >&2; exit 2; }
[[ $BUILD =~ ^[0-9]+$ ]] || { echo "Build number must be a whole number, got '$BUILD'" >&2; exit 2; }
echo "Packaging PDFoundry for Mac $VERSION ($BUILD)"

rm -rf "$OUT"
mkdir -p "$OUT"
ARCHIVE=$OUT/PDFoundry.xcarchive
ZIP=$OUT/PDFoundry-$VERSION.zip
DMG=$OUT/PDFoundry-$VERSION.dmg

# 1. Archive (Release) and export for Developer ID.
xcodebuild archive -quiet \
  -project PDFoundry.xcodeproj -scheme PDFoundryMac -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$DERIVED" -archivePath "$ARCHIVE" \
  MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD" \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$SIGN_IDENTITY" DEVELOPMENT_TEAM="$TEAM_ID" \
  OTHER_CODE_SIGN_FLAGS=--timestamp

cat > "$OUT/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>developer-id</string>
  <key>signingStyle</key><string>manual</string>
  <key>signingCertificate</key><string>$SIGN_IDENTITY</string>
  <key>teamID</key><string>$TEAM_ID</string>
</dict>
</plist>
PLIST
xcodebuild -exportArchive -quiet -archivePath "$ARCHIVE" -exportPath "$EXPORT" -exportOptionsPlist "$OUT/ExportOptions.plist"
codesign --verify --deep --strict --verbose=2 "$APP"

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

# 3. The zip for Sparkle and the dmg for people, both from the (stapled) app.
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

STAGE=$OUT/dmg
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/PDFoundry.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname PDFoundry -srcfolder "$STAGE" -ov -format UDZO "$DMG"
rm -rf "$STAGE"
codesign --sign "$SIGN_IDENTITY" --timestamp "$DMG"
codesign --verify --strict "$DMG"

if [ "$NOTARIZE" = true ]; then
  notarize "$DMG" "$DMG"
  spctl --assess --type open --context context:primary-signature -vv "$DMG"
fi

rm -rf "$ARCHIVE" "$OUT/ExportOptions.plist"
echo "Done. For a release, write the update feed next: scripts/mac-package.sh appcast $VERSION"
ls -l "$OUT"
