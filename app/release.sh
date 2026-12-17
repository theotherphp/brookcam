#!/bin/bash
# Build, sign, notarize and package Brookcam for another Mac (the Mac mini).
#
#   ./release.sh
#
# Needs, once per Mac that builds releases:
#   - A "Developer ID Application" certificate for team CJP9QJF7K5
#     (Xcode › Settings › Accounts › Manage Certificates › + ).
#   - Notarization credentials saved in the Keychain under the profile name
#     below:  xcrun notarytool store-credentials brookcam-notary
#             --apple-id <your Apple ID> --team-id CJP9QJF7K5
#     (it asks for an app-specific password from account.apple.com).
#   - client_secret_*.json at the top of the repo, for YouTube sign-in.
#
# Output: build/release/Brookcam-<version>.zip, notarized and stapled, so it
# opens on another Mac without Gatekeeper warnings.

set -euo pipefail
cd "$(dirname "$0")"

TEAM=CJP9QJF7K5
PROFILE=brookcam-notary
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

identity=$(security find-identity -v -p codesigning | grep "Developer ID Application" | grep "($TEAM)" | head -1 | sed -E 's/.*"(.*)"/\1/' || true)
if [[ -z "$identity" ]]; then
  echo "No Developer ID Application certificate for team $TEAM on this Mac." >&2
  echo "Create one in Xcode › Settings › Accounts › Manage Certificates." >&2
  exit 1
fi
if ! xcrun notarytool history --keychain-profile "$PROFILE" > /dev/null 2>&1; then
  echo "No notarization credentials saved as \"$PROFILE\". Run:" >&2
  echo "  xcrun notarytool store-credentials $PROFILE --apple-id <your Apple ID> --team-id $TEAM" >&2
  exit 1
fi
if ! compgen -G "../client_secret_*.json" > /dev/null; then
  echo "No client_secret_*.json at the top of the repo; the release couldn't sign in to YouTube." >&2
  exit 1
fi

./build-ffmpeg.sh

out=build/release
rm -rf "$out"
mkdir -p "$out"
log="$out/xcodebuild.log"
echo "Building Release, signed with: $identity"
if ! xcodebuild -project Brookcam.xcodeproj -scheme Brookcam -configuration Release \
    -derivedDataPath build/DerivedData-Release \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Developer ID Application" DEVELOPMENT_TEAM="$TEAM" \
    OTHER_CODE_SIGN_FLAGS=--timestamp CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
    build > "$log" 2>&1; then
  grep -E 'error:' "$log" | sort -u || tail -30 "$log"
  echo "Build failed. Full log: app/$log" >&2
  exit 1
fi

app="$out/Brookcam.app"
ditto build/DerivedData-Release/Build/Products/Release/Brookcam.app "$app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
build=$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")

echo "Checking signatures..."
codesign --verify --deep --strict --verbose=1 "$app"
for f in "$app" "$app/Contents/Helpers/ffmpeg"; do
  info=$(codesign -dv --verbose=4 "$f" 2>&1)
  grep -q "Authority=Developer ID Application" <<< "$info" || { echo "$f is not signed with Developer ID" >&2; exit 1; }
  grep -q "flags=.*runtime" <<< "$info" || { echo "$f lacks the hardened runtime" >&2; exit 1; }
  grep -q "Timestamp=" <<< "$info" || { echo "$f has no secure timestamp" >&2; exit 1; }
  # Notarization rejects the debugging entitlement that Xcode adds to plain builds.
  if codesign -d --entitlements - "$f" 2>/dev/null | grep -q get-task-allow; then
    echo "$f has the get-task-allow (debugging) entitlement" >&2; exit 1
  fi
done
[[ -f "$app/Contents/Resources/GoogleClient.plist" ]] || { echo "GoogleClient.plist is missing" >&2; exit 1; }

echo "Sending to Apple for notarization (usually a few minutes)..."
zip="$out/Brookcam-$version.zip"
ditto -c -k --keepParent "$app" "$out/upload.zip"
if ! xcrun notarytool submit "$out/upload.zip" --keychain-profile "$PROFILE" --wait \
    --output-format plist > "$out/notary.plist"; then
  cat "$out/notary.plist" >&2 || true
  echo "Notarization submission failed." >&2
  exit 1
fi
status=$(plutil -extract status raw "$out/notary.plist")
id=$(plutil -extract id raw "$out/notary.plist")
if [[ "$status" != "Accepted" ]]; then
  echo "Notarization status: $status. Apple's log:" >&2
  xcrun notarytool log "$id" --keychain-profile "$PROFILE" >&2 || true
  exit 1
fi
rm "$out/upload.zip"

xcrun stapler staple "$app"
spctl --assess --type execute --verbose=2 "$app"
ditto -c -k --keepParent "$app" "$zip"
echo
echo "Released Brookcam $version ($build): $(pwd)/$zip"
