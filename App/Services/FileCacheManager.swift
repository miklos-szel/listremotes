import CryptoKit
import Foundation
import ListremotesShared

/// Manages on-disk preview and export caches off the main actor with SHA-256
/// keys, size+modTime validation, data protection, and a bounded LRU budget.
actor FileCacheManager {
    static let shared = FileCacheManager()

    private let maxPreviewCacheBytes: Int64 = 250 * 1024 * 1024

    private var cachesRoot: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    }

    private var previewsDir: URL {
        cachesRoot.appendingPathComponent("previews", isDirectory: true)
    }

    private var downloadsDir: URL {
        cachesRoot.appendingPathComponent("downloads", isDirectory: true)
    }

    /// Streams or returns a cached preview file for `entry`. Cache hits require
    /// matching key, `size`, and `modTime`.
    func fetchPreview(
        remote: String,
        entry: FileEntry,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: previewsDir, withIntermediateDirectories: true)

        let dest = previewURL(remote: remote, entry: entry)
        if let attrs = try? fm.attributesOfItem(atPath: dest.path),
           let cachedSize = (attrs[.size] as? NSNumber)?.int64Value,
           entry.size < 0 || cachedSize == entry.size {
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: dest.path)
            onProgress(1.0)
            return dest
        }

        let tmp = previewsDir.appendingPathComponent(UUID().uuidString + ".tmp")
        do {
            try await RcloneBridge.shared.downloadFile(
                remote: remote,
                path: entry.path,
                to: tmp,
                totalSize: entry.size,
                onProgress: onProgress
            )
            SharedConfigLocation.applyDataProtection(to: tmp)
            try? fm.removeItem(at: dest)
            try fm.moveItem(at: tmp, to: dest)
            evictPreviewsIfNeeded()
            return dest
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
    }

    /// Downloads `entry` into an isolated temporary folder preserving its
    /// filename for Share Sheet / Save to Files.
    func downloadForExport(
        remote: String,
        entry: FileEntry,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        let fm = FileManager.default
        let jobDir = downloadsDir.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: jobDir, withIntermediateDirectories: true)

        let safeName = Self.sanitizedFilename(entry.name)
        let dest = jobDir.appendingPathComponent(safeName)

        do {
            try await RcloneBridge.shared.downloadFile(
                remote: remote,
                path: entry.path,
                to: dest,
                totalSize: entry.size,
                onProgress: onProgress
            )
            SharedConfigLocation.applyDataProtection(to: dest)
            return dest
        } catch {
            try? fm.removeItem(at: jobDir)
            throw error
        }
    }

    func cleanupExport(at url: URL) {
        let parent = url.deletingLastPathComponent()
        guard parent.deletingLastPathComponent().standardizedFileURL == downloadsDir.standardizedFileURL else {
            return
        }
        try? FileManager.default.removeItem(at: parent)
    }

    func cacheSizeBytes() -> Int64 {
        directorySize(previewsDir) + directorySize(downloadsDir)
    }

    func clearAll() {
        let fm = FileManager.default
        try? fm.removeItem(at: previewsDir)
        try? fm.removeItem(at: downloadsDir)
    }

    // ---------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------

    private func previewURL(remote: String, entry: FileEntry) -> URL {
        let digest = SHA256.hash(data: Data("\(remote)::\(entry.path)".utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        let ext = Self.sanitizedExtension(from: entry.name)
        let base = "\(hex)_\(entry.size)_\(entry.modTime)"
        let filename = ext.isEmpty ? base : "\(base).\(ext)"
        return previewsDir.appendingPathComponent(filename)
    }

    private func evictPreviewsIfNeeded() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: previewsDir,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        var items: [(url: URL, size: Int64, date: Date)] = []
        var total: Int64 = 0
        for url in urls where url.pathExtension != "tmp" {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = Int64(values?.fileSize ?? 0)
            let date = values?.contentModificationDate ?? .distantPast
            total += size
            items.append((url, size, date))
        }

        guard total > maxPreviewCacheBytes else { return }
        items.sort { $0.date < $1.date }
        for item in items {
            guard total > maxPreviewCacheBytes else { break }
            try? fm.removeItem(at: item.url)
            total -= item.size
        }
    }

    private func directorySize(_ dir: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  vals.isRegularFile == true else { continue }
            total += Int64(vals.fileSize ?? 0)
        }
        return total
    }

    private static func sanitizedExtension(from name: String) -> String {
        let raw = (name as NSString).pathExtension.lowercased()
        let allowed = raw.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        return String(String.UnicodeScalarView(allowed).prefix(16))
    }

    private static func sanitizedFilename(_ name: String) -> String {
        let last = (name as NSString).lastPathComponent
        let replaced = last.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if replaced.isEmpty || replaced == "." || replaced == ".." {
            return "file"
        }
        return replaced
    }
}
