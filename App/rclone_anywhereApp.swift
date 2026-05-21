import SwiftUI
import RcloneShared

@main
struct RcloneAnywhereApp: App {
    @State private var configStore = ConfigStore()
    @State private var favoritesStore = FavoritesStore()
    @State private var httpServer = LocalHTTPServer()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(configStore)
                .environment(favoritesStore)
                .environment(httpServer)
                .task {
                    await configStore.bootstrap()
                    await favoritesStore.bootstrap()
                    do {
                        try await httpServer.start()
                    } catch {
                        // Logging only — don't crash the app if the optional
                        // loopback server can't bind. Use .localizedDescription
                        // (not "\(error)") to avoid Mirror reflection on
                        // gomobile-bridged NSErrors, which double-releases on
                        // the autorelease pool drain at the end of this Task.
                        DebugLog.write("LocalHTTPServer failed to start: \(safeErrorMessage(error))", source: "Host")
                    }
                }
                // "Open in Rclone Anywhere" / "Copy to Rclone Anywhere" from
                // any sharing app hands us a file URL here.
                .onOpenURL { url in
                    Task { await configStore.importConfig(from: url) }
                }
        }
    }
}
