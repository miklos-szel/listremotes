# Rclone Anywhere (iOS)

Unofficial iOS app that browses and (eventually) mounts rclone remotes. Wraps
the upstream rclone Go library — every backend rclone supports works here
unchanged.

> **Naming note.** "rclone" is a registered trademark of Nick Craig-Wood. This
> repository is a personal project; before any App Store submission, secure
> permission from the rclone project or include a clear "unofficial" disclaimer
> in the App Store listing.

## Install

Rclone Anywhere isn't on the App Store. Install it via
[SideStore](https://sidestore.io) (or AltStore) as an AltStore-source app:

1. In SideStore, go to **Sources** → **+** and add:

   ```
   https://raw.githubusercontent.com/miklos-szel/rclone-anywhere/main/apps.json
   ```

   Or tap this deep link on the device (opens SideStore directly to the
   add-source screen):

   ```
   sidestore://source?url=https://raw.githubusercontent.com/miklos-szel/rclone-anywhere/main/apps.json
   ```

2. Find **Rclone Anywhere** under the source and install.

The shipped `.ipa` is deliberately **unsigned** — SideStore re-signs it on
your device with your own Apple ID at install time, the same as any other
sideloaded app. With a free Apple ID, that signature (and the app) expires
after **7 days** and needs a refresh from SideStore; a paid Apple Developer
account extends this to a year. See `Scripts/release.sh` and `apps.json` if
you want to build and host your own copy instead.

## Status

- **Phase 1:** browse remotes, preview (QuickLook with Done + Share in the
  toolbar), Save to Files, Share Sheet, Open in VLC.
- **Phase 2 (first cut):** Files-app mount via
  `NSFileProviderReplicatedExtension`. Each rclone remote is its own
  `NSFileProviderDomain` — they appear as separate locations under Browse in
  Files. Read-only for now (write path coming in a follow-up). rclone runs
  inside the extension directly; XPC offload to the main app is deferred
  until memory shows it's needed.

## Repository layout

```
rclone-anywhere/
├── rclone-bridge/                  Go module; exports a minimal API to Swift
├── Scripts/build-rclone-framework.sh   gomobile bind → Rclone.xcframework
├── Frameworks/                     Output of the build script (gitignored)
├── Shared/                         Swift SPM package; binary-targets the framework
├── App/                            SwiftUI app target sources
├── FileProvider/                   Phase 2 extension (empty for now)
└── project.yml                     xcodegen spec; generates rclone-anywhere.xcodeproj
```

## Prerequisites

- **macOS** with Xcode 15.4+ installed (full Xcode — Command Line Tools alone
  isn't enough; gomobile and the iOS build both need it).
- **Go 1.22+** (`brew install go`).
- **xcodegen** (`brew install xcodegen`).
- Optional: an Apple Developer account if you want to run on a physical device
  (a free Apple ID works; provisioning is just slower).

## First-time build

```bash
# 1. Build the Go framework — slow on first run (~5–10 minutes); fast after.
./Scripts/build-rclone-framework.sh

# 2. Generate the Xcode project from project.yml.
xcodegen generate

# 3. Open in Xcode.
open rclone-anywhere.xcodeproj
```

In Xcode: select the `rclone-anywhere` scheme, pick an iOS 17+ simulator, set
your signing team if you have one, ⌘R.

### Or, command-line on the booted simulator

```bash
# Boots a simulator first if you don't have one running:
#   open -a Simulator
./Scripts/build-and-install.sh
```

This builds, ad-hoc re-codesigns with just the App Group entitlement (so the
FileProvider extension can read the same `rclone.conf` as the main app —
Xcode drops App Group entitlements silently when no team is configured),
seeds the sample config from `../rclone.conf` into the App Group container,
installs, and launches. Then open Files → Browse to see the rclone remotes
as locations.

### Importing your own config

If you don't seed via the script, use the in-app import screen:
- Pick `rclone.conf` from the Files app (drag onto the simulator first), or
- Paste the file contents, or
- Build a remote in-app.

## What the build script does

`Scripts/build-rclone-framework.sh`:

1. Installs `gomobile` / `gobind` into `$(go env GOPATH)/bin` if missing.
2. Runs `gomobile init` (idempotent).
3. `go mod tidy` in `rclone-bridge/` to pin rclone and transitive deps.
4. `gomobile bind -target=ios,iossimulator -iosversion=17.0 -trimpath
   -ldflags="-s -w"` and writes `Frameworks/Rclone.xcframework`.

Re-run any time you change `rclone-bridge/*.go` or want to pull a newer rclone
release (bump in `go.mod`).

## Architecture (Phase 1)

```
SwiftUI ──► RcloneBridge (actor) ──► Rclone.xcframework (gomobile)
                  │                          │
                  ▼                          ▼
            LocalHTTPServer ◄────── rclone fs.Object.Open
            (127.0.0.1 only)
                  │
                  ▼
       QuickLook / VLC / Files / Share
```

- All protocol code is in rclone's Go.
- `RcloneBridge` is the Swift façade — single actor, serializes calls.
- `LocalHTTPServer` streams file bytes for QuickLook on large files and for
  VLC's `vlc-x-callback://x-callback-url/stream` URL handler.
- Passwords in `rclone.conf` are obscured/unobscured via rclone's own helpers
  exposed through the bridge — no reimplementation, no chance of drift.

## Configuration storage

`ConfigStore` writes the working config to the App Group container
(`group.com.miklos-szel.rclone-anywhere`). When the FileProvider extension lands in
Phase 2, both processes read from the same file. If the App Group entitlement
isn't provisioned (e.g. running unsigned on a simulator without a team), the
store falls back to `Documents/rclone.conf`.

## Known limitations / TODOs

- The `LocalHTTPServer` request parser is intentionally minimal — only `GET` /
  `HEAD` on `/v1/file/...`, single `Range:` header. No keep-alive.
- iCloud Drive auto-sync of `rclone.conf` is wired in the plan but not yet
  implemented (TODO: `Services/ICloudConfigWatcher.swift`).
- No upload/write path in Phase 1 — read-only browsing.
- No background download manager; downloads happen in-process and stop if the
  app suspends. Switch to `URLSession` background config when this hurts.
- Binary size: untrimmed, expect ~40–60 MB added by the rclone framework. If
  this becomes a problem, swap `_ "github.com/rclone/rclone/backend/all"` for
  individual imports of just the backends you need.

## License notes

This codebase glues open-source pieces together:

- **rclone** — MIT — https://github.com/rclone/rclone
- **golang.org/x/mobile** — BSD-3-Clause

Add an LICENSE file (likely MIT) before publishing.
