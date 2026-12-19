# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project at a glance

This repository is **Listremotes** (called Rclone Anywhere up to 0.2.0), a UI
for rclone on iOS: browse remotes, preview, save, share, open in VLC. Don't put
"rclone" in the app's name: it is a trademark of its owner. The defining constraint of the
project is that all remote-protocol logic lives in upstream rclone (Go) —
never reimplemented in Swift. rclone is compiled to a binary xcframework and
called from Swift via gomobile.

A FileProvider-extension build previously existed (Phase 2) but was rolled
back because of iOS-26 simulator/extension regressions and gomobile
autorelease crashes in the extension's address space. The plan file still
documents that path — treat it as historical context, not current scope.

The full implementation plan lives at
`/Users/p/.claude/plans/develop-an-ios-app-giggly-scone.md`. Read it before
making non-trivial changes.

## Build & development commands

All commands run from the repo root.

```bash
# Build (or rebuild) the Go framework. Slow on first run, fast after.
./Scripts/build-rclone-framework.sh
./Scripts/build-rclone-framework.sh --clean   # nuke first

# Regenerate the Xcode project from project.yml.
xcodegen generate

# Open in Xcode and run on a simulator from there.
open Listremotes.xcodeproj
```

There is no test target yet. `gofmt -l rclone-bridge/` is the only standalone
sanity check that runs without Xcode.

Prereqs: full Xcode (Command Line Tools alone is not enough), Go 1.22+,
`xcodegen` (Homebrew). The build script auto-installs `gomobile`/`gobind`
on first run.

## Architecture

### The gomobile FFI boundary is the load-bearing piece

`rclone-bridge/bridge.go` is the **only** Go file that the iOS app sees. It is
deliberately tiny because gomobile's type system is restrictive: parameters
and return types must be primitives, `string`, `[]byte`, `error`, or simple
structs. As a result:

- Complex values (listings, remote configs) cross the boundary as **JSON
  strings**, decoded with `Codable` on the Swift side.
- Streaming reads use **opaque `int64` handles**. The Go side keeps an
  `id → io.ReadCloser` map guarded by a mutex.
- Every exported Go function is **serialized through `RcloneBridge` (Swift
  actor)** because gomobile callbacks aren't reentrancy-safe for our stateful
  operations (the loaded config + the handle map).

When adding a new operation, the pattern is always: add a Go function that
takes/returns simple types, then add an `async` method to `RcloneBridge.swift`
that wraps it. Do not add Go functions that return Go-native collections.

### gomobile output shape: C functions, not a class

`gomobile bind -lang=objc` compiles the Go package `bridge` into **C global
functions** named `BridgeFoo(...)`, exported via `FOUNDATION_EXPORT`. Swift
imports them as free functions, not class methods. The Swift module name is
`Rclone` (from `-o Rclone.xcframework`).

`RcloneBridge.swift` calls these prefixed C functions directly (e.g.
`try BridgeLoadConfig(...)`). If you rename the Go package, every call site in
that file moves to the new prefix — but no other Swift file references the
generated symbols, so it's a one-file change.

To verify the exact generated signatures after a rebuild, read
`Frameworks/Rclone.xcframework/ios-arm64_x86_64-simulator/Rclone.framework/Headers/Bridge.objc.h`.

### "No such module 'Rclone' / 'ListremotesShared'" is normal pre-build

SourceKit (and tools like this CLI) report these errors any time you read
Swift files before `build-rclone-framework.sh` has produced
`Frameworks/Rclone.xcframework`. They resolve once the framework exists and
the project is opened in Xcode. Do not "fix" them by adding fallback imports.

### Config flow

`rclone.conf` lives in the App Group container so it can outlive Documents-
sandbox quirks and be shared with any future helper extension. Read/written
exclusively via `ConfigStore.sharedConfigURL`. The App Group ID **must
match** in two places:

- `project.yml` → `targets.Listremotes.entitlements.properties`
- `Shared/Sources/ListremotesShared/SharedConfigLocation.swift` → `appGroupID`

When the App Group isn't provisioned (unsigned simulator build),
`sharedConfigURL` falls back to `Documents/rclone.conf` — keep that fallback
working so devs without paid Apple accounts can still run the app.

### Loopback HTTP server is a streaming surface, not a data plane

`LocalHTTPServer` exists so external apps (QuickLook on huge files, VLC) can
consume bytes by URL. Keep it minimal: loopback-only, per-launch random
token in every URL, no keep-alive, just enough HTTP to satisfy QuickLook /
VLC / `Range:` headers.

When testing changes to it, the entry point is `LocalHTTPServer.handle(...)`;
state outside that static path lives on `activeInstance`.

### Phase split

- **Phase 1 (current):** browser + downloader. Read-only. Preview via
  QuickLook, Save-to-Files, share sheet, open-in-VLC.
- **Phase 2 (rolled back):** FileProvider extension that exposed each
  remote as an `NSFileProviderDomain`. Removed after iOS-26 surfaced
  autorelease crashes in gomobile-bridged Obj-C objects on the cooperative
  pool inside the extension address space. The bridge-side safety fixes
  (`Unmanaged.passRetained` to leak gomobile return values, executor
  pinning) live on in `RcloneBridge.swift` because they help the host too.

### Simulator signing

`xcodebuild` with default settings produces a binary with empty
entitlements when no Apple Developer team is configured — Xcode silently
drops `com.apple.security.application-groups` along with the
iCloud/ubiquity ones. The fix is to ad-hoc re-codesign after build with
*just* the App Group entitlement:

```bash
codesign --force --sign - --entitlements <minimal-plist> \
  Listremotes.app
```

`Scripts/build-and-install.sh` automates this. On a real-team signed build
this whole dance is unnecessary.

### AltStore/SideStore distribution

`apps.json` (repo root) is the AltStore v2 source manifest that SideStore
reads to offer installs; each version entry's `downloadURL`/`size`/`sha256`
must match a real asset on a real GitHub release exactly, or SideStore's
install/update check fails. **`Scripts/release.sh` is the only supported way
to touch `apps.json` or cut a release** — it builds the unsigned IPA
(`Scripts/build-unsigned-ipa.sh`), verifies the built bundle's version
against what's being published, uploads the GitHub release asset, and
rewrites `apps.json` in the same commit, in an order that never lets the
manifest point at a download that doesn't exist yet. Don't hand-edit
`apps.json`'s version entries or upload a release asset out of band — do it
by running `Scripts/release.sh <version> [notes-file]` instead.

The shipped `.ipa` must stay **unsigned** (no `embedded.mobileprovision`, no
`_CodeSignature`) — SideStore re-signs with the installing user's own Apple
ID. Never publish the output of `Scripts/build-and-install.sh`; that's a
dev-signed simulator build.

### App Store release

`Scripts/archive-ios.sh` builds the signed App Store archive and uploads it to
TestFlight (`--no-upload` only exports the .ipa). `appstore/tools/` pushes the
rest to App Store Connect: `metadata.py` (text from `appstore/listing.md`, age
rating), `media.py` (screenshots), `pricing.py` (free, no France or China mainland) and
`submit.py`. They need `.asc.env` (gitignored). This is separate from
`release.sh`, which makes the unsigned SideStore build. App Review's test login
goes only into App Store Connect, never into this public repo.

## Code conventions specific to this repo

- **Single rclone source of truth.** Never reimplement an rclone behaviour in
  Swift. Password obscure/reveal goes through the bridge (`Obscure` / `Reveal`),
  not CryptoKit. Same for any future operation rclone already implements.
- **Don't add Swift-side backend code.** SFTP, S3, crypt, etc. all come from
  rclone. If you find yourself reaching for `NMSSH`, `libssh2`, or a hand-rolled
  EME implementation, stop — that's the wrong layer.
- **No `print(...)` left in shipping paths.** The HTTP server has a couple of
  `print` calls in error branches; new code should use `os.Logger` or wire
  through whatever logger we land on later.
- **iOS 17+ APIs are fair game.** `@Observable`, `NavigationSplitView`,
  modern SwiftUI value bindings. No need for `@StateObject`/`ObservableObject`
  in new code.

## Things you'll have to look up upstream

When changing the Go bridge, the relevant rclone packages are:

- `github.com/rclone/rclone/fs` — `Fs`, `Object`, `Directory`, `RangeOption`.
- `github.com/rclone/rclone/fs/cache` — `cache.Get(ctx, "remote:path")` is how
  you obtain an `Fs` without a per-call config parse.
- `github.com/rclone/rclone/fs/config` and `.../configfile` — config read/write
  and section-level mutation.
- `github.com/rclone/rclone/fs/config/obscure` — `Obscure` / `Reveal`.
- `_ "github.com/rclone/rclone/backend/all"` — must remain imported so every
  backend registers itself. Removing it silently breaks backends without
  compile errors.
