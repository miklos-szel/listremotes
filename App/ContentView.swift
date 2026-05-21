import SwiftUI
import RcloneShared

struct ContentView: View {
    @Environment(ConfigStore.self) private var config

    var body: some View {
        if config.remotes.isEmpty && !config.hasConfig {
            ConfigImportView()
        } else {
            TabView {
                RemoteListView()
                    .tabItem {
                        Label("Remotes", systemImage: "externaldrive.connected.to.line.below")
                    }
                FavoritesView()
                    .tabItem {
                        Label("Favorites", systemImage: "star.fill")
                    }
            }
        }
    }
}

#Preview {
    ContentView()
        .environment(ConfigStore.preview)
        .environment(FavoritesStore.preview)
        .environment(LocalHTTPServer())
}
