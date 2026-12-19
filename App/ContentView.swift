import SwiftUI
import ListremotesShared

struct ContentView: View {
    @Environment(ConfigStore.self) private var config
    @State private var showImportAlert = false

    var body: some View {
        Group {
            if config.isBootstrapping {
                ProgressView("Loading…")
            } else if config.remotes.isEmpty && !config.hasConfig {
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
        .onChange(of: config.pendingImport) { _, newValue in
            showImportAlert = (newValue != nil)
        }
        .alert("Import Configuration?", isPresented: $showImportAlert, presenting: config.pendingImport) { _ in
            Button("Replace Config", role: .destructive) {
                Task { await config.confirmPendingImport() }
            }
            Button("Cancel", role: .cancel) {
                config.cancelPendingImport()
            }
        } message: { pending in
            Text("Import \"\(pending.displayName)\"? This will replace your current rclone configuration.")
        }
    }
}

#Preview {
    ContentView()
        .environment(ConfigStore.preview)
        .environment(FavoritesStore.preview)
        .environment(LocalHTTPServer())
}
