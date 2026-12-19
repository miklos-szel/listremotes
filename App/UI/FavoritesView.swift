import SwiftUI
import ListremotesShared

struct FavoritesView: View {
    @Environment(FavoritesStore.self) private var favorites
    @State private var navPath: [BrowserStep] = []

    var body: some View {
        NavigationStack(path: $navPath) {
            Group {
                if favorites.items.isEmpty {
                    ContentUnavailableView {
                        Label("No favorites yet", systemImage: "star")
                    } description: {
                        Text("Open a remote in the Remotes tab and swipe a folder to add it here.")
                    }
                } else {
                    List {
                        ForEach(favorites.groupedItems) { group in
                            Section(group.remote) {
                                ForEach(group.items) { fav in
                                    NavigationLink(value: BrowserStep(remote: fav.remote, path: fav.path)) {
                                        favoriteRow(fav)
                                    }
                                }
                                .onDelete { indexes in
                                    for i in indexes {
                                        let fav = group.items[i]
                                        favorites.remove(remote: fav.remote, path: fav.path)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Favorites")
            .navigationDestination(for: BrowserStep.self) { step in
                FileBrowserView(remote: step.remote, path: step.path)
            }
        }
        .environment(\.popToRoot, { navPath.removeAll() })
    }

    @ViewBuilder
    private func favoriteRow(_ fav: Favorite) -> some View {
        let name = displayName(for: fav)
        HStack(spacing: 12) {
            Image(systemName: "folder.fill")
                .foregroundStyle(.yellow)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.body)
                if !fav.path.isEmpty {
                    Text(fav.path).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer()
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(name), in \(fav.remote)")
    }

    private func displayName(for fav: Favorite) -> String {
        if fav.path.isEmpty { return fav.remote + " (root)" }
        return (fav.path as NSString).lastPathComponent
    }
}

#Preview {
    FavoritesView()
        .environment(FavoritesStore.preview)
        .environment(ConfigStore.preview)
        .environment(LocalHTTPServer())
}
