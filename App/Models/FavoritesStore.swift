import Foundation
import Observation
import OSLog
import RcloneShared

private let log = Logger(subsystem: "com.miklos-szel.rclone-anywhere", category: "FavoritesStore")

@Observable
@MainActor
final class FavoritesStore {
    private(set) var items: [Favorite] = []

    func bootstrap() async {
        items = FavoritesLocation.load()
            .sorted { $0.addedAt > $1.addedAt }
        log.info("bootstrap loaded \(self.items.count) favorites")
    }

    func contains(remote: String, path: String) -> Bool {
        items.contains { $0.remote == remote && $0.path == path }
    }

    func toggle(remote: String, path: String) {
        if contains(remote: remote, path: path) {
            remove(remote: remote, path: path)
        } else {
            add(remote: remote, path: path)
        }
    }

    func add(remote: String, path: String) {
        guard !contains(remote: remote, path: path) else { return }
        items.insert(Favorite(remote: remote, path: path), at: 0)
        persist()
    }

    func remove(remote: String, path: String) {
        items.removeAll { $0.remote == remote && $0.path == path }
        persist()
    }

    func favorites(for remote: String) -> [Favorite] {
        items.filter { $0.remote == remote }
    }

    // ---------------------------------------------------------------------

    private func persist() {
        do {
            let data = try JSONEncoder().encode(items)
            try data.write(to: FavoritesLocation.url, options: .atomic)
        } catch {
            log.error("persist failed: \(safeErrorMessage(error), privacy: .public)")
        }
    }
}

extension FavoritesStore {
    static var preview: FavoritesStore {
        let s = FavoritesStore()
        s.items = [
            .init(remote: "example-sftp", path: "Photos/2024"),
            .init(remote: "example-crypt", path: "docs"),
        ]
        return s
    }
}
