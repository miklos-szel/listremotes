import Foundation
import Observation
import OSLog
import RcloneShared

private let log = Logger(subsystem: "com.miklos-szel.rclone-anywhere", category: "FavoritesStore")

struct FavoriteGroup: Identifiable, Sendable {
    let remote: String
    let items: [Favorite]
    var id: String { remote }
}

@Observable
@MainActor
final class FavoritesStore {
    private(set) var items: [Favorite] = [] {
        didSet { rebuildGroups() }
    }
    private(set) var groupedItems: [FavoriteGroup] = []

    private var saveGeneration = 0

    func bootstrap() async {
        let loaded = await Task.detached(priority: .utility) {
            FavoritesLocation.load()
                .sorted { $0.addedAt > $1.addedAt }
        }.value
        items = loaded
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

    func removeAll(for remote: String) {
        let before = items.count
        items.removeAll { $0.remote == remote }
        if items.count != before {
            persist()
        }
    }

    func renameRemote(from oldName: String, to newName: String) {
        guard oldName != newName else { return }
        var changed = false
        items = items.map { fav in
            guard fav.remote == oldName else { return fav }
            changed = true
            return Favorite(remote: newName, path: fav.path, addedAt: fav.addedAt)
        }
        if changed {
            persist()
        }
    }

    func favorites(for remote: String) -> [Favorite] {
        items.filter { $0.remote == remote }
    }

    // ---------------------------------------------------------------------

    private func rebuildGroups() {
        let byRemote = Dictionary(grouping: items, by: { $0.remote })
        groupedItems = byRemote
            .map { FavoriteGroup(remote: $0.key, items: $0.value.sorted { $0.addedAt > $1.addedAt }) }
            .sorted { $0.remote.localizedCaseInsensitiveCompare($1.remote) == .orderedAscending }
    }

    private func persist() {
        let snapshot = items
        saveGeneration += 1
        let targetURL = FavoritesLocation.url
        Task.detached(priority: .utility) {
            do {
                let data = try JSONEncoder().encode(snapshot)
                try data.write(to: targetURL, options: .atomic)
                SharedConfigLocation.applyDataProtection(to: targetURL)
            } catch {
                log.error("persist failed: \(safeErrorMessage(error), privacy: .public)")
            }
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
