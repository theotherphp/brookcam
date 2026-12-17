#!/bin/bash
# Build Brookcam.app, building the bundled ffmpeg first if needed.
#
#   ./build.sh            Debug build
#   ./build.sh Release    Release build
#
# The project signs with team CJP9QJF7K5 once that account is added in
# Xcode › Settings › Accounts. Until this Mac has a signing certificate, the
# app is signed ad hoc instead: fine for trying it here, but macOS forgets
# permissions such as Local Network access on every rebuild.

set -euo pipefail
cd "$(dirname "$0")"

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
config="${1:-Debug}"

if security find-identity -v -p codesigning | grep -q 'Apple Development'; then
  signing=(-allowProvisioningUpdates)
else
  echo "No Apple Development certificate on this Mac; signing ad hoc."
  signing=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=)
fi

./build-ffmpeg.sh

mkdir -p build
log=build/xcodebuild.log
if ! xcodebuild -project Brookcam.xcodeproj -scheme Brookcam -configuration "$config" \
    -derivedDataPath build/DerivedData "${signing[@]}" build > "$log" 2>&1; then
  grep -E 'error:' "$log" | sort -u || tail -30 "$log"
  echo "Build failed. Full log: app/$log"
  exit 1
fi

grep -E 'warning:' "$log" | sort -u || true
app="build/DerivedData/Build/Products/$config/Brookcam.app"
echo "Built $(pwd)/$app"
