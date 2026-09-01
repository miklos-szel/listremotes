#!/usr/bin/env bash
# Build a fully unsigned iOS .ipa suitable for AltStore/SideStore redistribution.
#
# SideStore/AltServer re-sign the app on-device with the installing user's own
# Apple ID. What we ship here must therefore carry NO signature at all — in
# particular no embedded.mobileprovision (which would leak our own Apple team
# ID and the UDIDs of every device registered against it) and no
# _CodeSignature directory. This script builds with signing forced off at
# every level xcodebuild reads it from, strips any signing artifacts that
# sneak in anyway, and hard-fails if it finds one in the finished archive.
#
# Output: build/unsigned-ipa/rclone-anywhere.ipa
#
# This path is deliberately separate from build/DerivedData (used by
# build-and-install.sh for signed simulator builds) so the two never collide.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

OUT_DIR="build/unsigned-ipa"
ARCHIVE="$OUT_DIR/rclone-anywhere.xcarchive"
DERIVED="$OUT_DIR/DerivedData"
IPA="$OUT_DIR/rclone-anywhere.ipa"

if [[ ! -d Frameworks/Rclone.xcframework ]]; then
  echo "==> building Rclone.xcframework (one-time)"
  ./Scripts/build-rclone-framework.sh
fi

if [[ ! -d rclone-anywhere.xcodeproj ]]; then
  echo "==> xcodegen generate"
  xcodegen generate
fi

echo "==> xcodebuild archive (unsigned)"
rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR"

# CODE_SIGN_IDENTITY / CODE_SIGNING_REQUIRED / CODE_SIGNING_ALLOWED are all
# passed explicitly: project.yml sets CODE_SIGN_STYLE=Automatic at the
# settings.base level, and a project-level setting like that wins over just
# one or two of these on the command line — all three are needed together to
# actually force an unsigned build.
#
# -exportArchive is not used: it insists on a signing method (ad-hoc,
# development, app-store, ...) even when the archive itself is unsigned, so
# the .app is pulled out of the .xcarchive and packaged into a .ipa by hand
# below instead.
xcodebuild archive \
  -project rclone-anywhere.xcodeproj \
  -scheme rclone-anywhere \
  -configuration Release \
  -destination "generic/platform=iOS" \
  -archivePath "$ARCHIVE" \
  -derivedDataPath "$DERIVED" \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGNING_ALLOWED=NO \
  DEVELOPMENT_TEAM="" \
  ENABLE_BITCODE=NO \
  1>/dev/null

APP="$ARCHIVE/Products/Applications/rclone-anywhere.app"
if [[ ! -d "$APP" ]]; then
  echo "error: archived .app not found at $APP" >&2
  exit 1
fi

echo "==> stripping any signing artifacts"
find "$APP" -name "_CodeSignature" -type d -exec rm -rf {} + 2>/dev/null || true
find "$APP" -name "embedded.mobileprovision" -type f -delete 2>/dev/null || true

echo "==> packaging .ipa"
PAYLOAD="$OUT_DIR/Payload"
rm -rf "$PAYLOAD"
mkdir -p "$PAYLOAD"
cp -R "$APP" "$PAYLOAD/"
( cd "$OUT_DIR" && zip -qry "$(basename "$IPA")" Payload )
rm -rf "$PAYLOAD"

echo "==> verifying no signing artifacts made it into the .ipa"
if unzip -l "$IPA" | grep -qiE '_CodeSignature|embedded\.mobileprovision'; then
  echo "error: $IPA contains a signing artifact (_CodeSignature or" >&2
  echo "embedded.mobileprovision). This must never ship — it would leak the" >&2
  echo "team ID and registered device UDIDs of whoever built it." >&2
  unzip -l "$IPA" | grep -iE '_CodeSignature|embedded\.mobileprovision' >&2
  exit 1
fi

SIZE=$(stat -f%z "$IPA")
echo
echo "Wrote $IPA ($SIZE bytes)"
echo "Built .app Info.plist (for version verification): $APP/Info.plist"
