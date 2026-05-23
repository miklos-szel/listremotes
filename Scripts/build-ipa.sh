#!/usr/bin/env bash
# Build an unsigned iOS .ipa suitable for AltStore (World) redistribution.
#
# AltStore re-signs on install via AltServer using the end-user's Apple ID,
# so we deliberately ship without a code signature. No paid Developer team
# is required to produce this artifact.
#
# Output: build/rclone-anywhere.ipa  (+ prints byte size for source.json)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if [[ ! -d Frameworks/Rclone.xcframework ]]; then
  echo "==> building Rclone.xcframework (one-time)"
  ./Scripts/build-rclone-framework.sh
fi

if [[ ! -d rclone-anywhere.xcodeproj ]]; then
  echo "==> xcodegen generate"
  xcodegen generate
fi

echo "==> xcodebuild (device, Release, unsigned)"
rm -rf build/DerivedData build/Payload build/rclone-anywhere.ipa
xcodebuild \
  -project rclone-anywhere.xcodeproj \
  -scheme rclone-anywhere \
  -configuration Release \
  -destination "generic/platform=iOS" \
  -derivedDataPath build/DerivedData \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGNING_ALLOWED=NO \
  DEVELOPMENT_TEAM="" \
  ENABLE_BITCODE=NO \
  build 1>/dev/null

APP=build/DerivedData/Build/Products/Release-iphoneos/rclone-anywhere.app
if [[ ! -d "$APP" ]]; then
  echo "error: built .app not found at $APP" >&2
  exit 1
fi

echo "==> packaging .ipa"
mkdir -p build/Payload
cp -R "$APP" build/Payload/
( cd build && zip -qr rclone-anywhere.ipa Payload )
rm -rf build/Payload

IPA=build/rclone-anywhere.ipa
SIZE=$(stat -f%z "$IPA")
echo
echo "Wrote $IPA ($SIZE bytes)"
echo
echo "Next: upload $IPA to your host, then update AltStore/source.json:"
echo "  apps[0].versions[0].downloadURL  →  https URL of the .ipa"
echo "  apps[0].versions[0].size         →  $SIZE"
