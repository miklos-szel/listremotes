import Foundation

/// One favorited directory on a remote. `path == ""` means the remote's root.
public struct Favorite: Codable, Identifiable, Hashable, Sendable {
    public let remote: String
    public let path: String
    public let addedAt: Date

    public var id: String { "\(remote)::\(path)" }

    public init(remote: String, path: String, addedAt: Date = Date()) {
        self.remote = remote
        self.path = path
        self.addedAt = addedAt
    }
}

/// File-system location for persisting favorites. Lives next to rclone.conf
/// in the App Group container.
public enum FavoritesLocation {
    public static var url: URL {
        SharedConfigLocation.url.deletingLastPathComponent()
            .appendingPathComponent("favorites.json")
    }

    /// Standalone load. The host app uses FavoritesStore for an @Observable
    /// view; this is here for any other consumer that just needs a one-shot
    /// snapshot.
    public static func load() -> [Favorite] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Favorite].self, from: data)) ?? []
    }
}
