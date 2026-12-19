import Foundation
import Observation
import OSLog
import ListremotesShared

private let log = Logger(subsystem: "at.sedge.listremotes", category: "ConfigStore")

struct PendingConfigImport: Identifiable, Equatable {
    let id = UUID()
    let stagedURL: URL
    let displayName: String
}

/// Holds the loaded rclone config in memory plus the on-disk location it came
/// from. Single source of truth that the UI observes.
@Observable
@MainActor
final class ConfigStore {
    private static let maxConfigBytes = 2 * 1024 * 1024

    private(set) var remotes: [RemoteSummary] = []
    private(set) var configURL: URL?
    private(set) var lastError: String?
    private(set) var isBootstrapping = true
    var pendingImport: PendingConfigImport?

    /// True once a config has been imported (even if the remote list is empty).
    var hasConfig: Bool { configURL != nil }

    /// The on-disk config location is owned by `SharedConfigLocation` (App
    /// Group container or Application Support when unsigned).
    static var sharedConfigURL: URL { SharedConfigLocation.url }

    // ---------------------------------------------------------------------
    // Lifecycle
    // ---------------------------------------------------------------------

    /// Called once on app start; migrates legacy Documents files if needed and
    /// loads whatever config was previously persisted.
    func bootstrap() async {
        defer { isBootstrapping = false }
        SharedConfigLocation.migrateLegacyDocumentsFilesIfNeeded()
        let url = Self.sharedConfigURL
        let exists = FileManager.default.fileExists(atPath: url.path)
        log.info("bootstrap config exists=\(exists)")
        guard exists else { return }
        SharedConfigLocation.applyDataProtection(to: url)
        await load(from: url)
        log.info("bootstrap loaded remotes=\(self.remotes.count)")
    }

    /// Stages an externally opened config URL (`.onOpenURL`) for confirmation
    /// if a config is already loaded, or imports immediately on first run.
    func stageExternalImport(from url: URL) async {
        guard url.isFileURL else {
            log.info("ignoring non-file URL open")
            return
        }

        defer { removeInboxCopy(url) }
        do {
            let data = try readValidatedConfigData(from: url)
            let stagingDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("config-imports", isDirectory: true)
            try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            let stagedURL = stagingDir.appendingPathComponent(UUID().uuidString + ".conf")
            try data.write(to: stagedURL, options: .atomic)
            SharedConfigLocation.applyDataProtection(to: stagedURL)

            if hasConfig {
                if let old = pendingImport {
                    try? FileManager.default.removeItem(at: old.stagedURL)
                }
                pendingImport = PendingConfigImport(
                    stagedURL: stagedURL,
                    displayName: url.lastPathComponent
                )
            } else {
                defer { try? FileManager.default.removeItem(at: stagedURL) }
                await importData(data)
            }
        } catch {
            lastError = "Import failed: \(safeErrorMessage(error))"
        }
    }

    func confirmPendingImport() async {
        guard let pending = pendingImport else { return }
        pendingImport = nil
        defer { try? FileManager.default.removeItem(at: pending.stagedURL) }
        await importConfig(from: pending.stagedURL)
    }

    func cancelPendingImport() {
        guard let pending = pendingImport else { return }
        pendingImport = nil
        try? FileManager.default.removeItem(at: pending.stagedURL)
    }

    /// Adopts a user-picked rclone.conf: copies it into the protected container
    /// atomically (rolling back on load error), then reloads remotes.
    func importConfig(from sourceURL: URL) async {
        do {
            let data = try readValidatedConfigData(from: sourceURL)
            await importData(data)
        } catch {
            lastError = "Import failed: \(safeErrorMessage(error))"
        }
    }

    /// Writes the given text to the canonical config location and loads it.
    func importConfig(text: String) async {
        guard let data = text.data(using: .utf8) else {
            lastError = "Save failed: invalid UTF-8 text"
            return
        }
        guard data.count <= Self.maxConfigBytes else {
            lastError = "Save failed: config exceeds 2 MB limit"
            return
        }
        await importData(data)
    }

    /// Ensures an on-disk config exists and is loaded before creating a remote
    /// via the in-app editor on first launch.
    func ensureConfigLoadedForEditing() async throws {
        if hasConfig {
            let loaded = await RcloneBridge.shared.isLoaded
            if loaded { return }
        }
        let dest = Self.sharedConfigURL
        if !FileManager.default.fileExists(atPath: dest.path) {
            try Data().write(to: dest, options: .atomic)
            SharedConfigLocation.applyDataProtection(to: dest)
        }
        try await RcloneBridge.shared.loadConfig(at: dest)
        let list = try await RcloneBridge.shared.listRemotes()
        self.remotes = list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        self.configURL = dest
        self.lastError = nil
    }

    /// Re-reads the config file.
    func reload() async {
        guard let url = configURL else { return }
        await load(from: url)
    }

    func deleteRemote(_ name: String) async {
        do {
            try await RcloneBridge.shared.deleteRemote(name)
            await reload()
        } catch {
            lastError = "Delete failed: \(safeErrorMessage(error))"
        }
    }

    // ---------------------------------------------------------------------
    // private
    // ---------------------------------------------------------------------

    /// Some apps hand over a copy, which iOS leaves in our `Documents/Inbox`.
    /// It holds the config's passwords, so don't keep it. Files opened in
    /// place live elsewhere and are never touched.
    private func removeInboxCopy(_ url: URL) {
        let inbox = URL.documentsDirectory.appending(path: "Inbox").resolvingSymlinksInPath()
        guard url.resolvingSymlinksInPath().deletingLastPathComponent().path == inbox.path else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            log.error("could not remove inbox copy: \(safeErrorMessage(error), privacy: .public)")
        }
    }

    private func readValidatedConfigData(from sourceURL: URL) throws -> Data {
        let needsStop = sourceURL.startAccessingSecurityScopedResource()
        defer { if needsStop { sourceURL.stopAccessingSecurityScopedResource() } }

        let attrs = try FileManager.default.attributesOfItem(atPath: sourceURL.path)
        if let size = (attrs[.size] as? NSNumber)?.intValue, size > Self.maxConfigBytes {
            throw RcloneError.underlying("Config file exceeds 2 MB limit")
        }
        let data = try Data(contentsOf: sourceURL)
        guard data.count <= Self.maxConfigBytes else {
            throw RcloneError.underlying("Config file exceeds 2 MB limit")
        }
        return data
    }

    private func importData(_ data: Data) async {
        let dest = Self.sharedConfigURL
        let fm = FileManager.default
        let hadExisting = fm.fileExists(atPath: dest.path)
        let previousData = hadExisting ? (try? Data(contentsOf: dest)) : nil

        do {
            try data.write(to: dest, options: .atomic)
            SharedConfigLocation.applyDataProtection(to: dest)
            try await RcloneBridge.shared.loadConfig(at: dest)
            let list = try await RcloneBridge.shared.listRemotes()
            self.remotes = list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            self.configURL = dest
            self.lastError = nil
            DebugLog.write("config imported: \(self.remotes.count) remotes", source: "Host")
        } catch {
            if let previousData {
                try? previousData.write(to: dest, options: .atomic)
                SharedConfigLocation.applyDataProtection(to: dest)
                try? await RcloneBridge.shared.loadConfig(at: dest)
            } else if !hadExisting {
                try? fm.removeItem(at: dest)
            }
            self.lastError = "Import failed: \(safeErrorMessage(error))"
            DebugLog.write("config import FAILED err=\(safeErrorMessage(error))", source: "Host")
        }
    }

    private func load(from url: URL) async {
        do {
            try await RcloneBridge.shared.loadConfig(at: url)
            let list = try await RcloneBridge.shared.listRemotes()
            self.remotes = list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            self.configURL = url
            self.lastError = nil
            DebugLog.write("config loaded: \(self.remotes.count) remotes", source: "Host")
        } catch {
            self.lastError = "Load failed: \(safeErrorMessage(error))"
            DebugLog.write("config load FAILED err=\(safeErrorMessage(error))", source: "Host")
        }
    }
}

// MARK: - Preview helpers
extension ConfigStore {
    static var preview: ConfigStore {
        let s = ConfigStore()
        s.isBootstrapping = false
        s.remotes = [
            .init(name: "example-sftp", type: "sftp"),
            .init(name: "example-s3", type: "s3"),
            .init(name: "example-crypt", type: "crypt"),
        ]
        return s
    }
}
