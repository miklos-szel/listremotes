#!/usr/bin/env bash
# Cut a full release: bump the version, build the unsigned IPA, verify it,
# push a tag, create the GitHub release with the IPA attached, and rewrite
# apps.json with the asset's exact size/sha256 — all in one command.
#
# Usage: Scripts/release.sh <version> [notes-file]
#   <version>    Semantic version, e.g. 0.2.0. Becomes tag "v<version>" and
#                MARKETING_VERSION. CURRENT_PROJECT_VERSION (the build number)
#                is bumped automatically to one more than its current value.
#   [notes-file] Optional path to a text file with release notes. Its
#                contents become both the GitHub release notes and
#                apps.json's localizedDescription for this version. Defaults
#                to a generic one-liner if omitted.
#
# apps.json and the release asset must never drift apart — this script is
# the only supported way to touch either (see CLAUDE.md).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

APPS_JSON="apps.json"
PROJECT_YML="project.yml"
BUNDLE_ID="at.sedge.listremotes"

usage() { echo "usage: $0 <version> [notes-file]" >&2; exit 1; }

VERSION="${1:-}"
NOTES_FILE="${2:-}"
[[ -n "$VERSION" ]] || usage
if ! [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "error: version must be X.Y.Z (got '$VERSION')" >&2
  exit 1
fi
TAG="v$VERSION"

# ---------------------------------------------------------------------------
# Preconditions
# ---------------------------------------------------------------------------

command -v gh >/dev/null || { echo "error: gh CLI not found" >&2; exit 1; }
command -v jq >/dev/null || { echo "error: jq not found" >&2; exit 1; }

gh auth status >/dev/null 2>&1 || {
  echo "error: gh is not authenticated (run 'gh auth login')" >&2
  exit 1
}

DEFAULT_BRANCH="$(gh repo view --json defaultBranchRef -q .defaultBranchRef.name 2>/dev/null || true)"
[[ -n "$DEFAULT_BRANCH" ]] || DEFAULT_BRANCH="main"

CURRENT_BRANCH="$(git branch --show-current)"
if [[ "$CURRENT_BRANCH" != "$DEFAULT_BRANCH" ]]; then
  echo "error: on branch '$CURRENT_BRANCH', expected default branch '$DEFAULT_BRANCH'" >&2
  exit 1
fi

if [[ -n "$(git status --porcelain)" ]]; then
  echo "error: working tree is not clean:" >&2
  git status --short >&2
  exit 1
fi

# Resume support: if a previous run got as far as bumping + committing +
# tagging locally but died before pushing/creating the release, the tag will
# already exist at HEAD with this exact version baked in. In that case skip
# straight to build/push/release instead of re-bumping. Any other pre-
# existing tag with this name is a real conflict and stops the script.
RESUMING=0
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
  TAG_SHA="$(git rev-parse "$TAG")"
  HEAD_SHA="$(git rev-parse HEAD)"
  if [[ "$TAG_SHA" != "$HEAD_SHA" ]]; then
    echo "error: tag $TAG already exists at $TAG_SHA, which is not HEAD ($HEAD_SHA)." >&2
    echo "Refusing to move an existing tag." >&2
    exit 1
  fi
  HEAD_MKV="$(grep -E '^[[:space:]]*MARKETING_VERSION:' "$PROJECT_YML" | head -1 | sed -E 's/.*"([^"]*)".*/\1/')"
  if [[ "$HEAD_MKV" != "$VERSION" ]]; then
    echo "error: tag $TAG exists at HEAD, but $PROJECT_YML there is version '$HEAD_MKV', not '$VERSION'." >&2
    exit 1
  fi
  echo "==> tag $TAG already exists at HEAD with version $VERSION baked in; resuming"
  RESUMING=1
fi

if gh release view "$TAG" >/dev/null 2>&1; then
  echo "error: a GitHub release already exists for $TAG" >&2
  exit 1
fi

if [[ -n "$NOTES_FILE" && ! -f "$NOTES_FILE" ]]; then
  echo "error: notes file '$NOTES_FILE' not found" >&2
  exit 1
fi

# ---------------------------------------------------------------------------
# Cleanup on failure: only ever undoes uncommitted local changes this run
# made. Once a commit/tag lands locally, a failed re-run resumes above
# instead of unwinding — nothing here touches git history, and nothing here
# ever force-pushes or deletes a remote ref.
# ---------------------------------------------------------------------------
BUMPED_UNCOMMITTED=0
cleanup() {
  local ec=$?
  if [[ $ec -ne 0 && $BUMPED_UNCOMMITTED -eq 1 ]]; then
    echo "==> release failed; restoring $PROJECT_YML" >&2
    git checkout -- "$PROJECT_YML" 2>/dev/null || true
  fi
}
trap cleanup EXIT

# ---------------------------------------------------------------------------
# Bump version (skipped when resuming — HEAD already carries it)
# ---------------------------------------------------------------------------

if [[ $RESUMING -eq 0 ]]; then
  CUR_BUILD="$(grep -E '^[[:space:]]*CURRENT_PROJECT_VERSION:' "$PROJECT_YML" | head -1 | sed -E 's/.*"([^"]*)".*/\1/')"
  if ! [[ "$CUR_BUILD" =~ ^[0-9]+$ ]]; then
    echo "error: could not read a numeric CURRENT_PROJECT_VERSION from $PROJECT_YML (got '$CUR_BUILD')" >&2
    exit 1
  fi
  NEW_BUILD=$((CUR_BUILD + 1))

  echo "==> bumping MARKETING_VERSION -> $VERSION, CURRENT_PROJECT_VERSION -> $NEW_BUILD"
  # project.yml is XcodeGen's source of truth for the version: Info.plist
  # references $(MARKETING_VERSION)/$(CURRENT_PROJECT_VERSION), and
  # `xcodegen generate` regenerates Info.plist from project.yml on every
  # build — bumping the plist directly would just get silently discarded.
  BUMPED_UNCOMMITTED=1
  sed -i '' -E "s/(MARKETING_VERSION: )\"[^\"]*\"/\1\"$VERSION\"/" "$PROJECT_YML"
  sed -i '' -E "s/(CURRENT_PROJECT_VERSION: )\"[^\"]*\"/\1\"$NEW_BUILD\"/" "$PROJECT_YML"
else
  NEW_BUILD="$(grep -E '^[[:space:]]*CURRENT_PROJECT_VERSION:' "$PROJECT_YML" | head -1 | sed -E 's/.*"([^"]*)".*/\1/')"
fi

echo "==> xcodegen generate"
xcodegen generate >/dev/null

echo "==> building unsigned IPA"
./Scripts/build-unsigned-ipa.sh

IPA="build/unsigned-ipa/listremotes.ipa"
APP_PLIST="build/unsigned-ipa/Listremotes.xcarchive/Products/Applications/Listremotes.app/Info.plist"
[[ -f "$IPA" ]] || { echo "error: $IPA missing after build" >&2; exit 1; }
[[ -f "$APP_PLIST" ]] || { echo "error: $APP_PLIST missing after build" >&2; exit 1; }

# ---------------------------------------------------------------------------
# Assert the built bundle actually reports the version we're about to
# publish. SideStore compares CFBundleShortVersionString/CFBundleVersion
# against the manifest to decide installed/up-to-date; a mismatch here would
# mean the app never reads as up to date after users update.
# ---------------------------------------------------------------------------
BUILT_SHORT="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_PLIST")"
BUILT_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP_PLIST")"
BUILT_BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP_PLIST")"

echo "==> verifying built bundle: version=$BUILT_SHORT build=$BUILT_BUILD bundleId=$BUILT_BUNDLE_ID"
if [[ "$BUILT_SHORT" != "$VERSION" ]]; then
  echo "error: built CFBundleShortVersionString '$BUILT_SHORT' != requested version '$VERSION'" >&2
  exit 1
fi
if [[ "$BUILT_BUILD" != "$NEW_BUILD" ]]; then
  echo "error: built CFBundleVersion '$BUILT_BUILD' != expected buildVersion '$NEW_BUILD'" >&2
  exit 1
fi
if [[ "$BUILT_BUNDLE_ID" != "$BUNDLE_ID" ]]; then
  echo "error: built CFBundleIdentifier '$BUILT_BUNDLE_ID' != expected '$BUNDLE_ID'" >&2
  exit 1
fi

SIZE="$(stat -f%z "$IPA")"
SHA256="$(shasum -a 256 "$IPA" | awk '{print $1}')"
DATE="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
DOWNLOAD_URL="https://github.com/miklos-szel/listremotes/releases/download/$TAG/listremotes.ipa"

if [[ -n "$NOTES_FILE" ]]; then
  NOTES="$(cat "$NOTES_FILE")"
else
  NOTES="Release $VERSION."
fi

# ---------------------------------------------------------------------------
# Upsert this version into apps.json (replace same-version entry if present,
# else prepend) so re-running after a failed release corrects instead of
# duplicating.
# ---------------------------------------------------------------------------
echo "==> upserting apps.json"
TMP_JSON="$(mktemp)"
jq --arg version "$VERSION" \
   --arg buildVersion "$NEW_BUILD" \
   --arg date "$DATE" \
   --arg notes "$NOTES" \
   --arg url "$DOWNLOAD_URL" \
   --argjson size "$SIZE" \
   --arg sha256 "$SHA256" \
   --arg minOS "17.0" \
   --arg bundleId "$BUNDLE_ID" \
   '
   # The app was called Rclone Anywhere (com.miklos-szel.rclone-anywhere) up to
   # 0.2.0. Those builds carry the old bundle ID, so drop them when the first
   # Listremotes release takes over the entry.
   if any(.apps[]; .bundleIdentifier == $bundleId) then .
   else .apps[0].bundleIdentifier = $bundleId | .apps[0].versions = [] end
   | (.apps[] | select(.bundleIdentifier == $bundleId) | .versions) |=
     ([{
        version: $version,
        buildVersion: $buildVersion,
        date: $date,
        localizedDescription: $notes,
        downloadURL: $url,
        size: $size,
        sha256: $sha256,
        minOSVersion: $minOS
      }] + [ .[] | select(.version != $version) ])
   ' "$APPS_JSON" > "$TMP_JSON"
mv "$TMP_JSON" "$APPS_JSON"

# ---------------------------------------------------------------------------
# Commit + tag locally (skipped when resuming). Nothing is pushed yet.
# ---------------------------------------------------------------------------
if [[ $RESUMING -eq 0 ]]; then
  git add "$PROJECT_YML" "$APPS_JSON"
  git commit -m "Release $VERSION" >/dev/null
  BUMPED_UNCOMMITTED=0
  git tag "$TAG"
else
  # apps.json may need amending in if this is a resume after a run that
  # committed but died before the asset/release existed.
  if [[ -n "$(git status --porcelain -- "$APPS_JSON")" ]]; then
    git add "$APPS_JSON"
    git commit --amend --no-edit >/dev/null
  fi
fi

# ---------------------------------------------------------------------------
# Push the tag and create the release (uploads the asset) BEFORE pushing the
# manifest commit to the default branch, so apps.json on the branch never
# advertises a downloadURL that doesn't exist yet.
# ---------------------------------------------------------------------------
echo "==> pushing tag $TAG"
git push origin "$TAG"

echo "==> creating GitHub release $TAG"
gh release create "$TAG" "$IPA" --title "$TAG" --notes "$NOTES"

echo "==> pushing $DEFAULT_BRANCH"
git push origin "$DEFAULT_BRANCH"

RELEASE_URL="$(gh release view "$TAG" --json url -q .url)"

echo
echo "Done."
echo "  tag:         $TAG"
echo "  release:     $RELEASE_URL"
echo "  ipa:         $IPA ($SIZE bytes)"
echo "  sha256:      $SHA256"
echo "  downloadURL: $DOWNLOAD_URL"
