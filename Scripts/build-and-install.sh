#!/usr/bin/env bash
# End-to-end: build the iOS app, re-codesign with the App Group entitlement
# (so rclone.conf persists in a stable on-disk location across runs),
# install onto the booted simulator, and launch. Import a config via the
# in-app picker after first launch.
#
# Why the manual re-sign step:
#   Without a real Apple Developer team, xcodebuild's automatic signing
#   either fails or produces a binary with EMPTY entitlements (the App
#   Group is dropped). The simulator only honors entitlements that are
#   actually embedded in the code signature, so we ad-hoc re-sign with
#   a minimal entitlements file. On a signed-with-team build this entire
#   step is unnecessary.
#
# Args:
#   --sim <UDID>   Target a specific simulator. Defaults to the first
#                  booted iPhone.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

SIM=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --sim) SIM="$2"; shift 2 ;;
    *) echo "unknown arg: $1" >&2; exit 1 ;;
  esac
done

if [[ -z "$SIM" ]]; then
  # Format is "    iPhone 17 (UDID) (Booted)" — extract the UDID by its UUID
  # shape. The older `awk '{print $NF}' | tr -d '()'` parser would pick up
  # "Booted" (the last column) instead of the UDID.
  SIM=$(xcrun simctl list devices booted 2>/dev/null \
        | grep -E 'iPhone' \
        | grep -oE '[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}' \
        | head -1)
fi
if [[ -z "$SIM" ]]; then
  echo "error: no booted simulator; run 'open -a Simulator' first" >&2
  exit 1
fi
echo "==> target simulator: $SIM"

if [[ ! -d Frameworks/Rclone.xcframework ]]; then
  echo "==> building Rclone.xcframework (one-time)"
  ./Scripts/build-rclone-framework.sh
fi

if [[ ! -d rclone-anywhere.xcodeproj ]]; then
  echo "==> xcodegen generate"
  xcodegen generate
fi

echo "==> xcodebuild"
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

APP=build/DerivedData/Build/Products/Debug-iphonesimulator/rclone-anywhere.app

# Ad-hoc re-sign with the App Group entitlement.
ENT=$(mktemp -t sim-entitlements.XXXXXX.plist)
trap 'rm -f "$ENT"' EXIT
cat > "$ENT" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.security.application-groups</key>
  <array>
    <string>group.com.miklos-szel.rclone-anywhere</string>
  </array>
</dict>
</plist>
EOF

echo "==> re-signing with App Group entitlement"
codesign --force --sign - --entitlements "$ENT" "$APP"

echo "==> install"
xcrun simctl terminate "$SIM" com.miklos-szel.rclone-anywhere 2>/dev/null || true
xcrun simctl install "$SIM" "$APP"

echo "==> launching"
xcrun simctl launch "$SIM" com.miklos-szel.rclone-anywhere

echo
echo "Done. Use the in-app importer to load an rclone.conf."
