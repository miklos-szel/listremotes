#!/usr/bin/env bash
# End-to-end: build the iOS app, sign appropriately (re-codesigning with the
# App Group entitlement on unsigned simulator builds), install onto a booted
# simulator or connected physical device, and launch.
#
# Args:
#   --sim <UDID>      Target a specific simulator. Defaults to the first
#                     booted iPhone when neither --sim nor --device is given.
#   --device <UDID>   Build, sign with Apple Developer team, install, and
#                     launch onto a connected iOS device via devicectl.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

SIM=""
DEVICE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --sim) SIM="$2"; shift 2 ;;
    --device) DEVICE="$2"; shift 2 ;;
    *) echo "unknown arg: $1" >&2; exit 1 ;;
  esac
done

if [[ -n "$SIM" && -n "$DEVICE" ]]; then
  echo "error: pass either --sim or --device, not both" >&2
  exit 1
fi

# Resolve DEVELOPMENT_TEAM from env or Config/Local.xcconfig if available.
TEAM="${DEVELOPMENT_TEAM:-}"
if [[ -z "$TEAM" && -f Config/Local.xcconfig ]]; then
  TEAM=$(awk -F= '/^[[:space:]]*DEVELOPMENT_TEAM[[:space:]]*=/{gsub(/[[:space:]]/, "", $2); print $2; exit}' Config/Local.xcconfig || true)
fi

if [[ ! -d Frameworks/Rclone.xcframework ]]; then
  echo "==> building Rclone.xcframework (one-time)"
  ./Scripts/build-rclone-framework.sh
fi

echo "==> xcodegen generate"
xcodegen generate >/dev/null

BUNDLE_ID="com.miklos-szel.rclone-anywhere"

if [[ -n "$DEVICE" ]]; then
  if [[ -z "$TEAM" ]]; then
    echo "error: --device requires DEVELOPMENT_TEAM (set env var or Config/Local.xcconfig)" >&2
    exit 1
  fi
  echo "==> target device: $DEVICE (team: $TEAM)"
  xcodebuild \
    -project rclone-anywhere.xcodeproj \
    -scheme rclone-anywhere \
    -destination "platform=iOS,id=$DEVICE" \
    -configuration Debug \
    CODE_SIGN_STYLE=Automatic \
    "DEVELOPMENT_TEAM=$TEAM" \
    -allowProvisioningUpdates \
    -derivedDataPath build/DerivedData \
    build

  APP=build/DerivedData/Build/Products/Debug-iphoneos/rclone-anywhere.app
  if [[ ! -d "$APP" ]]; then
    echo "error: built .app not found at $APP" >&2
    exit 1
  fi

  echo "==> verifying signature"
  codesign --verify --deep --strict --verbose=2 "$APP"

  echo "==> installing on device"
  xcrun devicectl device install app --device "$DEVICE" "$APP"

  echo "==> launching on device"
  xcrun devicectl device process launch --device "$DEVICE" "$BUNDLE_ID"
  echo
  echo "Done."
  exit 0
fi

if [[ -z "$SIM" ]]; then
  SIM=$(xcrun simctl list devices booted 2>/dev/null \
        | grep -E 'iPhone' \
        | grep -oE '[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}' \
        | head -1 || true)
fi
if [[ -z "$SIM" ]]; then
  echo "error: no booted simulator; run 'open -a Simulator' first" >&2
  exit 1
fi
echo "==> target simulator: $SIM"

echo "==> xcodebuild (simulator)"
if [[ -n "$TEAM" ]]; then
  xcodebuild \
    -project rclone-anywhere.xcodeproj \
    -scheme rclone-anywhere \
    -destination "platform=iOS Simulator,id=$SIM" \
    -configuration Debug \
    CODE_SIGN_STYLE=Automatic \
    "DEVELOPMENT_TEAM=$TEAM" \
    -derivedDataPath build/DerivedData \
    build 1>/dev/null
else
  xcodebuild \
    -project rclone-anywhere.xcodeproj \
    -scheme rclone-anywhere \
    -destination "platform=iOS Simulator,id=$SIM" \
    -configuration Debug \
    CODE_SIGN_STYLE=Manual \
    CODE_SIGN_IDENTITY=- \
    AD_HOC_CODE_SIGNING_ALLOWED=YES \
    CODE_SIGNING_REQUIRED=NO \
    DEVELOPMENT_TEAM= \
    -derivedDataPath build/DerivedData \
    build 1>/dev/null
fi

APP=build/DerivedData/Build/Products/Debug-iphonesimulator/rclone-anywhere.app

# Simulator builds without a provisioned App Group need ad-hoc re-signing with
# just the App Group entitlement so SharedConfigLocation resolves to the App Group.
if ! codesign -d --entitlements :- "$APP" 2>/dev/null | grep -q "com.apple.security.application-groups"; then
  ENT=$(mktemp -t sim-entitlements.XXXXXX.plist)
  trap 'rm -f "$ENT"' EXIT
  cat > "$ENT" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.security.application-groups</key>
  <array>
    <string>group.com.sedge.rclone-anywhere</string>
  </array>
</dict>
</plist>
EOF

  echo "==> re-signing with App Group entitlement"
  codesign --force --sign - --entitlements "$ENT" "$APP"
fi

echo "==> install"
xcrun simctl terminate "$SIM" "$BUNDLE_ID" 2>/dev/null || true
xcrun simctl install "$SIM" "$APP"

echo "==> launching"
xcrun simctl launch "$SIM" "$BUNDLE_ID"

echo
echo "Done. Use the in-app importer to load an rclone.conf."
