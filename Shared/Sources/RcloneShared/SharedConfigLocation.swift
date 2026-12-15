import Foundation

/// Single source of truth for *where* `rclone.conf` lives on disk.
///
/// Preference order:
/// 1. App Group container (`group.com.sedge.rclone-anywhere`). This is the
///    canonical location when the App Group entitlement is provisioned and is
///    what any future helper extension would read from.
/// 2. Per-process `Application Support/`. Fallback for unsigned development
///    builds where the App Group container isn't created. Keeps credentials out
///    of `Documents/`.
public enum SharedConfigLocation {
    public static let appGroupID = "group.com.sedge.rclone-anywhere"
    public static let configFileName = "rclone.conf"

    public static var containerDirectory: URL {
        if let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: appGroupID
        ) {
            return container
        }
        let appSupport = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        return appSupport
    }

    public static var url: URL {
        containerDirectory.appendingPathComponent(configFileName)
    }

    /// True if `url` actually resolves into the App Group (signed builds).
    public static var isAppGroupBacked: Bool {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) != nil
    }

    /// Marks `url` as excluded from iCloud/Finder backups and protected at rest
    /// until first user unlock (so background audio/VLC playback still works).
    public static func applyDataProtection(to url: URL) {
        var mutableURL = url
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(resourceValues)
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
    }

    /// One-time migration for older unsigned builds that stored `rclone.conf`
    /// and `favorites.json` in `Documents/`.
    public static func migrateLegacyDocumentsFilesIfNeeded() {
        guard !isAppGroupBacked else { return }
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let destDir = containerDirectory

        for name in [configFileName, "favorites.json"] {
            let legacyURL = docs.appendingPathComponent(name)
            let destURL = destDir.appendingPathComponent(name)
            guard fm.fileExists(atPath: legacyURL.path),
                  !fm.fileExists(atPath: destURL.path) else {
                continue
            }
            do {
                try fm.moveItem(at: legacyURL, to: destURL)
                applyDataProtection(to: destURL)
            } catch {
                // Best-effort migration; do not block app startup.
            }
        }
    }
}
