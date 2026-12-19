#!/usr/bin/env bash
# Archive the signed app for the App Store and upload it to App Store Connect (TestFlight).
#
#   Scripts/archive-ios.sh               archive + upload
#   Scripts/archive-ios.sh --no-upload   archive + export an .ipa into build/appstore/export/ only
#
# The version is MARKETING_VERSION in project.yml. The build number is raised to one above the
# highest build App Store Connect has. Needs .asc.env (gitignored): ASC_KEY_ID, ASC_ISSUER_ID,
# ASC_KEY_PATH. Signing is automatic. The unsigned SideStore build is a separate thing: release.sh.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
TEAM=247R6BS6C4
OUT="$ROOT/build/appstore"
ARCHIVE="$OUT/Listremotes.xcarchive"
APP="$ARCHIVE/Products/Applications/Listremotes.app"
EXPORT="$OUT/export"
UPLOAD=1
case "${1:-}" in
  "") ;;
  --no-upload) UPLOAD=0 ;;
  *) echo "usage: $0 [--no-upload]" >&2; exit 1 ;;
esac

[[ -f .asc.env ]] || { echo "error: .asc.env is missing" >&2; exit 1; }
[[ -d Frameworks/Rclone.xcframework ]] || { echo "error: run Scripts/build-rclone-framework.sh first" >&2; exit 1; }
set -a; . ./.asc.env; set +a
KEY_PATH="${ASC_KEY_PATH/#\~/$HOME}"
AUTH=(-allowProvisioningUpdates -authenticationKeyPath "$KEY_PATH"
      -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")

VERSION="$(sed -nE 's/^ *MARKETING_VERSION: "([^"]*)".*/\1/p' project.yml)"
BUILD="$(sed -nE 's/^ *CURRENT_PROJECT_VERSION: "([0-9]+)".*/\1/p' project.yml)"
if [[ $UPLOAD == 1 ]]; then
  REMOTE="$(python3 appstore/tools/builds.py)"
  if (( BUILD <= REMOTE )); then
    BUILD=$((REMOTE + 1))
    sed -i '' -E "s/(CURRENT_PROJECT_VERSION: )\"[^\"]*\"/\1\"$BUILD\"/" project.yml
  fi
fi
echo "==> Version $VERSION, build $BUILD"
xcodegen generate --quiet

# xcodebuild packages the .ipa with rsync; Homebrew's rsync breaks that, so use the system tools
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
mkdir -p "$OUT"
rm -rf "$ARCHIVE" "$EXPORT"

echo "==> Archiving (Release)"
if ! nice -n 10 xcodebuild -project Listremotes.xcodeproj -scheme Listremotes -configuration Release \
    -destination 'generic/platform=iOS' -archivePath "$ARCHIVE" DEVELOPMENT_TEAM="$TEAM" \
    "${AUTH[@]}" archive > "$OUT/archive.log" 2>&1; then
  grep -E "error:|ARCHIVE FAILED" "$OUT/archive.log" | sort -u | head -20 >&2
  echo "Archive failed. Full log: $OUT/archive.log" >&2
  exit 1
fi

plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Info.plist"; }
[[ "$(plist CFBundleIdentifier)" == at.sedge.listremotes && "$(plist CFBundleShortVersionString)" == "$VERSION" \
   && "$(plist CFBundleVersion)" == "$BUILD" ]] \
  || { echo "error: the archived app's ID or version doesn't match at.sedge.listremotes $VERSION ($BUILD)" >&2; exit 1; }
# Without the group the app would silently keep its config somewhere else
codesign -d --entitlements - --xml "$APP" 2>/dev/null | grep -q group.at.sedge.listremotes \
  || { echo "error: the archived app is not signed with the App Group" >&2; exit 1; }

DEST=export; [[ $UPLOAD == 1 ]] && DEST=upload
cat > "$OUT/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>$DEST</string>
  <key>teamID</key><string>$TEAM</string>
  <key>signingStyle</key><string>automatic</string>
  <key>uploadSymbols</key><true/>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict>
</plist>
PLIST

echo "==> Exporting (destination: $DEST)"
if ! xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist "$OUT/ExportOptions.plist" \
    -exportPath "$EXPORT" "${AUTH[@]}" > "$OUT/export.log" 2>&1; then
  grep -iE "error|failed" "$OUT/export.log" | head -20 >&2
  echo "Export failed. Full log: $OUT/export.log" >&2
  exit 1
fi
if [[ $UPLOAD == 1 ]]; then
  echo "Done: uploaded $VERSION ($BUILD). Answer the encryption questions in App Store Connect once it is processed."
else
  echo "Done: $EXPORT has the .ipa for $VERSION ($BUILD)."
fi
