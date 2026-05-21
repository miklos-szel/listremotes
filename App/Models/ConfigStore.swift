import Foundation
import Observation
import OSLog
import RcloneShared

private let log = Logger(subsystem: "com.miklos-szel.rclone-anywhere", category: "ConfigStore")

/// Holds the loaded rclone config in memory plus the on-disk location it came
/// from. Single source of truth that the UI observes.
@Observable
@MainActor
final class ConfigStore {
    private(set) var remotes: [RemoteSummary] = []
    private(set) var configURL: URL?
    private(set) var lastError: String?

    /// True once a config has been imported (even if the remote list is empty).
    var hasConfig: Bool { configURL != nil }

    /// The on-disk config location is owned by `SharedConfigLocation` (App
    /// Group container).
    static var sharedConfigURL: URL { SharedConfigLocation.url }

    // ---------------------------------------------------------------------
    // Lifecycle
    // ---------------------------------------------------------------------

    /// Called once on app start; loads whatever config we previously persisted
    /// in the App Group container, if any.
    func bootstrap() async {
        let url = Self.sharedConfigURL
        log.info("bootstrap sharedConfigURL=\(url.path, privacy: .public) exists=\(FileManager.default.fileExists(atPath: url.path))")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        await load(from: url)
        log.info("bootstrap loaded remotes=\(self.remotes.count) error=\(self.lastError ?? "nil", privacy: .public)")
    }

    /// Adopts a user-picked rclone.conf: copies it into the App Group, then
    /// asks the embedded rclone to read it.
    func importConfig(from sourceURL: URL) async {
        let dest = Self.sharedConfigURL
        do {
            // Security-scoped resource for files coming via document picker.
            let needsStop = sourceURL.startAccessingSecurityScopedResource()
            defer { if needsStop { sourceURL.stopAccessingSecurityScopedResource() } }

            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: sourceURL, to: dest)
            await load(from: dest)
        } catch {
            lastError = "Import failed: \(safeErrorMessage(error))"
        }
    }

    /// Writes the given text to the canonical config location and loads it.
    func importConfig(text: String) async {
        let dest = Self.sharedConfigURL
        do {
            try text.data(using: .utf8)?.write(to: dest, options: .atomic)
            await load(from: dest)
        } catch {
            lastError = "Save failed: \(safeErrorMessage(error))"
        }
    }

    /// Re-reads the config file (e.g. after iCloud sync detected a change).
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

    private func load(from url: URL) async {
        do {
            try await RcloneBridge.shared.loadConfig(at: url)
            let list = try await RcloneBridge.shared.listRemotes()
            self.remotes = list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            self.configURL = url
            self.lastError = nil
            let names = self.remotes.map { $0.name }.joined(separator: ", ")
            let count = self.remotes.count
            DebugLog.write("config loaded: \(count) remotes — \(names)", source: "Host")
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
        // Synchronously seed for SwiftUI previews — the real loader is async.
        s.remotes = [
            .init(name: "example-sftp", type: "sftp"),
            .init(name: "example-s3", type: "s3"),
            .init(name: "example-crypt", type: "crypt"),
        ]
        return s
    }
}
