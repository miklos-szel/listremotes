import Foundation

/// Single source of truth for *where* `rclone.conf` lives on disk.
///
/// Preference order:
/// 1. App Group container (`group.com.miklos-szel.rclone-anywhere`). This is the
///    canonical location when the App Group entitlement is provisioned and is
///    what any future helper extension would read from.
/// 2. Per-process `Documents/`. Fallback for unsigned development builds
///    where the App Group container isn't created.
public enum SharedConfigLocation {
    public static let appGroupID = "group.com.miklos-szel.rclone-anywhere"
    public static let configFileName = "rclone.conf"

    public static var url: URL {
        if let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: appGroupID
        ) {
            return container.appendingPathComponent(configFileName)
        }
        return FileManager.default
            .urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(configFileName)
    }

    /// True if `url` actually resolves into the App Group (signed builds).
    public static var isAppGroupBacked: Bool {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) != nil
    }
}
