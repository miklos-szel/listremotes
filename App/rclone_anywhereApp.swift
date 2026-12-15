import SwiftUI
import RcloneShared

@main
struct RcloneAnywhereApp: App {
    @Environment(\.scenePhase) private var scenePhase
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
                        DebugLog.write("LocalHTTPServer failed to start: \(safeErrorMessage(error))", source: "Host")
                    }
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        Task {
                            try? await httpServer.ensureRunning()
                        }
                    }
                }
                // "Open in Rclone Anywhere" / "Copy to Rclone Anywhere" from
                // any sharing app hands us a file URL here.
                .onOpenURL { url in
                    Task { await configStore.stageExternalImport(from: url) }
                }
        }
    }
}
