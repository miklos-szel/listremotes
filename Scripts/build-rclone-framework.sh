#!/usr/bin/env bash
# Builds rclone.xcframework from rclone-bridge/ via gomobile.
#
# Outputs:
#   rclone-anywhere/Frameworks/Rclone.xcframework
#
# Idempotent: re-running just rebuilds. Pass --clean to nuke the framework
# first.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BRIDGE_DIR="$ROOT/rclone-bridge"
OUT_DIR="$ROOT/Frameworks"
OUT="$OUT_DIR/Rclone.xcframework"

if [[ "${1:-}" == "--clean" ]]; then
  rm -rf "$OUT"
fi

if ! command -v go >/dev/null; then
  echo "error: go is not installed. Install via 'brew install go'." >&2
  exit 1
fi

# gomobile + gobind into GOPATH/bin
export GOBIN="${GOBIN:-$(go env GOPATH)/bin}"
export PATH="$GOBIN:$PATH"

if ! command -v gomobile >/dev/null; then
  echo "==> installing gomobile"
  go install golang.org/x/mobile/cmd/gomobile@latest
  go install golang.org/x/mobile/cmd/gobind@latest
fi

# gomobile init is a one-time setup; safe to re-run.
echo "==> gomobile init"
gomobile init

mkdir -p "$OUT_DIR"

echo "==> resolving Go module deps"
(cd "$BRIDGE_DIR" && go mod tidy)

echo "==> building Rclone.xcframework (this can take 5-10 minutes the first time)"
cd "$BRIDGE_DIR"

# -trimpath          : reproducible paths
# -ldflags="-s -w"   : strip debug + symbol table → smaller binary
# -target=ios,iossimulator : both device and simulator slices
gomobile bind \
  -target=ios,iossimulator \
  -iosversion=17.0 \
  -tags=http2legacy \
  -trimpath \
  -ldflags="-s -w" \
  -o "$OUT" \
  ./

echo
echo "Built $OUT"
echo "Size: $(du -sh "$OUT" | awk '{print $1}')"
