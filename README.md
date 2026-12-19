# Listremotes (iOS)

**A UI for [rclone](https://rclone.org) on iPhone and iPad.** Browse your rclone
remotes, preview files, save or share them, and stream to VLC. Listremotes runs
the rclone library itself, so it uses your existing `rclone.conf` and the
backends rclone supports. It is named after the `rclone listremotes` command.

<p>
  <img src="appstore/media/iphone-6.9/1.jpg" alt="Remotes" width="160">
  <img src="appstore/media/iphone-6.9/2.jpg" alt="Browsing a folder" width="160">
  <img src="appstore/media/iphone-6.9/3.jpg" alt="File preview" width="160">
  <img src="appstore/media/iphone-6.9/4.jpg" alt="File actions" width="160">
  <img src="appstore/media/iphone-6.9/5.jpg" alt="Favorites" width="160">
</p>

> Listremotes is an independent project. It is not made, endorsed or supported by
> the rclone project. Up to version 0.2.0 it was called Rclone Anywhere.

## Install

Listremotes is being prepared for release as a **free App Store app**. In
the meantime, you can install unsigned builds via
[SideStore](https://sidestore.io) (or AltStore), or build and sign it yourself
from source with Xcode.

### SideStore / AltStore

1. In SideStore, go to **Sources** → **+** and add:

   ```
   https://raw.githubusercontent.com/miklos-szel/listremotes/main/apps.json
   ```

   Or tap this deep link on the device (opens SideStore directly to the
   add-source screen):

   ```
   sidestore://source?url=https://raw.githubusercontent.com/miklos-szel/listremotes/main/apps.json
   ```

2. Find **Listremotes** under the source and install.

The AltStore-source `.ipa` is deliberately **unsigned** — SideStore re-signs it
on your device with your own Apple ID at install time. With a free Apple ID,
that signature expires after **7 days** and needs a refresh from SideStore; a
paid Apple Developer account extends this to a year. See `Scripts/release.sh`
and `apps.json` for release automation.

## Status

- **Current (Phase 1):** browse remotes, sort (name / date / size), search,
  folder favorites, QuickLook preview, Save to Files, Share Sheet, Open in VLC
  (RFC 7233 `Range` streaming over loopback HTTP), in-app remote editor (with
  masked secrets, custom fields, rename, and delete confirmation), and Settings
  cache management + debug log viewer.
- **Files-app integration (Phase 2):** rolled back / deferred due to iOS
  extension autorelease/memory constraints with gomobile. The App Group config
  path remains supported for signed builds.

## Repository layout

```
listremotes/
├── rclone-bridge/                      Go module + unit tests; exports C API via gomobile
├── Scripts/
│   ├── build-rclone-framework.sh       gomobile bind → Frameworks/Rclone.xcframework
│   ├── build-and-install.sh            Build & install on simulator (--sim) or device (--device)
│   ├── build-unsigned-ipa.sh           Build unsigned .ipa for AltStore/SideStore
│   ├── release.sh                      Tag, build, upload GitHub release, update apps.json
│   └── archive-ios.sh                  Signed App Store archive, upload to TestFlight
├── Config/
│   ├── Signing.xcconfig                Includes gitignored Local.xcconfig when present
│   └── Local.xcconfig                  (gitignored) Optional DEVELOPMENT_TEAM override
├── Frameworks/                         Output of build-rclone-framework.sh (gitignored)
├── Shared/                             Local Swift package (ListremotesShared)
├── App/
│   ├── Models/                         ConfigStore, FavoritesStore
│   ├── Services/                       LocalHTTPServer, FileCacheManager
│   ├── UI/                             SwiftUI screens + Components/
│   └── Resources/                      Assets.xcassets, PrivacyInfo.xcprivacy
├── apps.json                           AltStore/SideStore source manifest
└── project.yml                         XcodeGen spec; generates Listremotes.xcodeproj
```

## Prerequisites

- **macOS** with full Xcode installed (Command Line Tools alone isn't enough).
- **Go 1.22+** (`brew install go`).
- **xcodegen** (`brew install xcodegen`).
- Optional: an Apple Developer team ID if you want to sign for physical
  devices or App Store distribution.

## First-time build & signing

```bash
# 1. Build the Go framework (~5–10 minutes on first run; fast after).
./Scripts/build-rclone-framework.sh

# 2. (Optional) Configure your Apple Developer Team ID for automatic signing.
cat <<'EOF' > Config/Local.xcconfig
DEVELOPMENT_TEAM = YOUR_TEAM_ID
EOF

# 3. Generate the Xcode project from project.yml.
xcodegen generate

# 4. Open in Xcode.
open Listremotes.xcodeproj
```

`Config/Local.xcconfig` is gitignored so your Team ID stays local while
contributors without a paid team can still generate and build for the simulator.

### Command-line install (simulator or device)

```bash
# Booted iOS simulator (automatically falls back to ad-hoc App Group re-signing if needed):
./Scripts/build-and-install.sh

# Connected physical iPhone (uses Config/Local.xcconfig or DEVELOPMENT_TEAM env var):
./Scripts/build-and-install.sh --device <DEVICE_UDID>
```

### Importing a config

On first launch, you can:
- Pick `rclone.conf` from the Files app,
- Paste the config text directly,
- Build a remote in-app, or
- Use "Open in Listremotes" / "Copy to Listremotes" from another app
  (prompts before replacing an existing config).

## Go bridge & tests

`Scripts/build-rclone-framework.sh`:

1. Installs `gomobile` / `gobind` into `$(go env GOPATH)/bin` if missing.
2. Runs `gomobile init` (idempotent).
3. Runs `go mod tidy` in `rclone-bridge/`.
4. Runs `gomobile bind -target=ios,iossimulator -iosversion=17.0 -tags=http2legacy -trimpath -ldflags="-s -w"` and writes `Frameworks/Rclone.xcframework`.

(`-tags=http2legacy` keeps `google.golang.org/grpc@v1.67.1` building cleanly on
Go 1.27+ with `golang.org/x/net@v0.54.0`.)

Run Go checks and unit tests after editing `rclone-bridge/`:

```bash
gofmt -l rclone-bridge/
cd rclone-bridge && go vet -tags http2legacy ./... && go test -tags http2legacy -v ./...
```

## Architecture

```
SwiftUI Views ──► Stores / FileCacheManager ──► RcloneBridge (actor) ──► Rclone.xcframework (Go)
                                                       │                        │
                                                       │                        ├──► Go disk downloader (zero NSData FFI leak)
                                                       ▼                        └──► Go net/http loopback (127.0.0.1:0, Range)
                                                LocalHTTPServer                         │
                                                       │                                ▼
                                                       └──────────────────────────► QuickLook / VLC / Files / Share
```

- **Single rclone source of truth:** all backend protocol logic and password
  `Obscure`/`Reveal` come from upstream rclone in Go.
- **Zero-leak transfers:** `StartDownload` streams directly to disk in Go, and
  `StartHTTPServer` serves `127.0.0.1:0` directly from Go's `net/http` with
  constant-time 256-bit token validation and RFC 7233 `Range` support — avoiding
  per-chunk `NSData` allocations across gomobile and keeping VLC playback
  concurrent with UI browsing.
- **iOS 26 gomobile safety:** `RcloneBridge` pins to a serial `DispatchQueue`,
  retains returned gomobile Obj-C wrappers, and routes Swift error formatting
  through `safeErrorMessage(_:)` to avoid `Error` → `NSError` autorelease crashes.

## Security & configuration storage

- **Storage location:** when the App Group entitlement is provisioned,
  `rclone.conf` lives in the App Group container; otherwise it falls back to
  `Application Support/rclone.conf` (never `Documents/`). Legacy `Documents/`
  files from older builds are migrated automatically on launch.
- **At-rest & backup protection:** `UIFileSharingEnabled` is `false`. Config,
  favorites, logs, and cached files are marked `isExcludedFromBackup = true` and
  protected with `FileProtectionType.completeUntilFirstUserAuthentication`.
- **Safe config imports:** imports enforce a 2 MB limit, validate against
  rclone before replacing the existing config (rolling back on error), and ask
  for confirmation before overwriting an existing config via `.onOpenURL`.
- **Bounded cache:** preview files are cached under `Caches/previews/` with
  SHA-256 keys, `size` + `modTime` validation, and a 250 MB LRU cap. You can
  clear all cached previews and downloads at any time in **Settings**.

## Known limitations / App Store checklist

- **Bundle ID & App Group ownership:** before submitting to App Store Connect,
  ensure `PRODUCT_BUNDLE_IDENTIFIER` and `appGroupID` (if keeping App Groups)
  belong to your publishing Apple Developer team (`Config/Local.xcconfig`), or
  remove the App Group entitlement until a helper extension is shipped.
- **Trademark:** "rclone" is a trademark of its owner. Use it only to describe
  what the app works with, never in the app's name or icon, and keep the
  "not affiliated" note in the listing.
- **Export compliance:** rclone brings its own encryption (TLS, SSH, crypt), so
  answer App Store Connect's encryption questions for each build. Distribution
  in France needs a French encryption declaration.
- **Review access:** App Review needs a working remote. Put its login only in
  App Store Connect's review notes, never in this repository.
- **Read-only browsing:** no upload/write operations yet.
- **In-process downloads:** downloads stop if iOS suspends the app.
- **Binary size:** `_ "github.com/rclone/rclone/backend/all"` bundles every
  rclone backend (~40–60 MB in the app binary); trim imports if needed.

## License

Copyright (C) 2026 Miklos Szel

Listremotes is free software, licensed under the
[GNU General Public License, version 3](LICENSE), with an additional permission
that allows [distribution through app stores](LICENSE-EXCEPTION.md). It comes
with no warranty. Contributions are accepted under the same terms.

It includes open-source components under their own licenses, among them
**rclone** (MIT, https://github.com/rclone/rclone) and **golang.org/x/mobile**
(BSD-3-Clause). The full list with license texts is at
https://apps.sedge.at/listremotes/licenses.html.
