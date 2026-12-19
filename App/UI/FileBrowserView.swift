import SwiftUI
import UIKit
import ListremotesShared

private enum BrowserSortOrder: String, CaseIterable, Sendable {
    case name
    case date
    case size

    var title: String {
        switch self {
        case .name: "Name"
        case .date: "Date Modified"
        case .size: "Size"
        }
    }
}

private struct ExportedFile: Identifiable {
    let id = UUID()
    let url: URL
}

private struct DownloadProgressState: Identifiable {
    let id = UUID()
    let fileName: String
    var progress: Double
    let hasKnownSize: Bool
    let task: Task<Void, Never>
}

struct FileBrowserView: View {
    let remote: String
    let path: String

    @Environment(LocalHTTPServer.self) private var server
    @Environment(FavoritesStore.self) private var favorites
    @Environment(\.popToRoot) private var popToRoot

    @State private var entries: [FileEntry] = []
    @State private var loading = false
    @State private var loadError: String?
    @State private var search: String = ""
    @State private var sortOrder: BrowserSortOrder = .name
    @State private var sortAscending = true
    @State private var previewEntry: FileEntry?
    @State private var shareFile: ExportedFile?
    @State private var pendingShareCleanupURL: URL?
    @State private var saveFile: ExportedFile?
    @State private var isFileExporterPresented = false
    @State private var downloadState: DownloadProgressState?
    @State private var alertError: String?
    @State private var showErrorAlert = false
    @State private var canRetryListing = false

    private var displayed: [FileEntry] {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return entries }
        return entries.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        Group {
            if loading && entries.isEmpty {
                ProgressView("Loading…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let err = loadError, entries.isEmpty {
                ContentUnavailableView {
                    Label("Couldn't Load Folder", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(err)
                } actions: {
                    Button("Retry") {
                        Task { await reload() }
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else if !loading && entries.isEmpty {
                ContentUnavailableView {
                    Label("Empty Folder", systemImage: "folder")
                } description: {
                    Text("This folder contains no files.")
                }
            } else if displayed.isEmpty {
                ContentUnavailableView.search
            } else {
                List {
                    ForEach(displayed) { entry in
                        row(entry)
                    }
                }
                .listStyle(.plain)
            }
        }
        .searchable(text: $search)
        .navigationTitle(navTitle)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu("Folder Options", systemImage: "ellipsis.circle") {
                    Section("Sort By") {
                        ForEach(BrowserSortOrder.allCases, id: \.self) { order in
                            Button {
                                toggleSort(order)
                            } label: {
                                if sortOrder == order {
                                    Label(
                                        order.title,
                                        systemImage: sortAscending ? "chevron.up" : "chevron.down"
                                    )
                                } else {
                                    Text(order.title)
                                }
                            }
                        }
                    }
                    Divider()
                    let isCurrentFav = favorites.contains(remote: remote, path: path)
                    Button(
                        isCurrentFav ? "Remove Folder from Favorites" : "Favorite This Folder",
                        systemImage: isCurrentFav ? "star.slash" : "star"
                    ) {
                        favorites.toggle(remote: remote, path: path)
                    }
                }
                Button("Home", systemImage: "house") {
                    popToRoot()
                }
            }
        }
        .refreshable { await reload() }
        .task(id: pathKey) { await reload() }
        .overlay {
            if let state = downloadState {
                downloadOverlay(state)
            }
        }
        .fullScreenCover(item: $previewEntry) { entry in
            QuickLookSheet(entry: entry, remote: remote)
        }
        .sheet(item: $shareFile, onDismiss: {
            if let cleanupURL = pendingShareCleanupURL {
                pendingShareCleanupURL = nil
                Task { await FileCacheManager.shared.cleanupExport(at: cleanupURL) }
            }
        }) { exported in
            ShareSheet(url: exported.url)
        }
        .onChange(of: saveFile?.id) { _, newID in
            isFileExporterPresented = (newID != nil)
        }
        .fileExporter(
            isPresented: $isFileExporterPresented,
            document: SaveableFile(url: saveFile?.url),
            contentType: .data,
            defaultFilename: saveFile?.url.lastPathComponent ?? "file"
        ) { _ in
            if let cleanupURL = saveFile?.url {
                Task { await FileCacheManager.shared.cleanupExport(at: cleanupURL) }
            }
            saveFile = nil
        }
        .onChange(of: alertError) { _, newValue in
            showErrorAlert = (newValue != nil)
        }
        .alert("Error", isPresented: $showErrorAlert) {
            if canRetryListing {
                Button("Retry") {
                    alertError = nil
                    Task { await reload() }
                }
            }
            Button("OK", role: .cancel) {
                alertError = nil
            }
        } message: {
            Text(alertError ?? "")
        }
    }

    @ViewBuilder
    private func row(_ entry: FileEntry) -> some View {
        if entry.isDir {
            let isFav = favorites.contains(remote: remote, path: entry.path)
            NavigationLink(value: BrowserStep(remote: remote, path: entry.path)) {
                FileRow(entry: entry, showStar: isFav)
            }
            .swipeActions(edge: .leading) {
                Button {
                    favorites.toggle(remote: remote, path: entry.path)
                } label: {
                    Label(
                        isFav ? "Unfavorite" : "Favorite",
                        systemImage: isFav ? "star.slash" : "star"
                    )
                }
                .tint(.yellow)
            }
            .contextMenu {
                Button {
                    favorites.toggle(remote: remote, path: entry.path)
                } label: {
                    Label(
                        isFav ? "Remove from Favorites" : "Add to Favorites",
                        systemImage: isFav ? "star.slash" : "star"
                    )
                }
            }
        } else {
            Button {
                preview(entry)
            } label: {
                FileRow(entry: entry)
            }
            .buttonStyle(.plain)
            .contextMenu { actionMenu(for: entry) }
            .swipeActions {
                Button {
                    preview(entry)
                } label: {
                    Label("Preview", systemImage: "eye")
                }
                .tint(.blue)
            }
        }
    }

    @ViewBuilder
    private func actionMenu(for entry: FileEntry) -> some View {
        Button("Preview", systemImage: "eye") {
            preview(entry)
        }
        Button("Open in VLC", systemImage: "play.rectangle") {
            Task { await openInVLC(entry) }
        }
        Button("Save to Files…", systemImage: "tray.and.arrow.down") {
            startExportDownload(entry, destination: .files)
        }
        Button("Share…", systemImage: "square.and.arrow.up") {
            startExportDownload(entry, destination: .share)
        }
    }

    @ViewBuilder
    private func downloadOverlay(_ state: DownloadProgressState) -> some View {
        ZStack {
            Color.black.opacity(0.25)
                .ignoresSafeArea()
            VStack(spacing: 14) {
                Text("Downloading \(state.fileName)")
                    .font(.headline)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                if state.hasKnownSize {
                    ProgressView(value: state.progress)
                        .progressViewStyle(.linear)
                } else {
                    ProgressView()
                }
                Button("Cancel", role: .cancel) {
                    state.task.cancel()
                    downloadState = nil
                }
                .buttonStyle(.bordered)
            }
            .padding(20)
            .frame(maxWidth: 300)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .shadow(radius: 12)
        }
        .accessibilityAddTraits(.isModal)
    }

    // ---------------------------------------------------------------------
    // actions
    // ---------------------------------------------------------------------

    private var pathKey: String { "\(remote)::\(path)" }
    private var navTitle: String { path.isEmpty ? remote : (path as NSString).lastPathComponent }

    private func reload() async {
        loading = true
        loadError = nil
        defer { loading = false }
        do {
            let rawEntries = try await RcloneBridge.shared.list(remote: remote, path: path)
            let order = sortOrder
            let ascending = sortAscending
            entries = await Task.detached(priority: .userInitiated) {
                Self.sortEntries(rawEntries, by: order, ascending: ascending)
            }.value
        } catch is CancellationError {
            // Navigation popped or task cancelled.
        } catch {
            let msg = safeErrorMessage(error)
            loadError = msg
            if !entries.isEmpty {
                canRetryListing = true
                alertError = msg
            }
        }
    }

    private func toggleSort(_ order: BrowserSortOrder) {
        if sortOrder == order {
            sortAscending.toggle()
        } else {
            sortOrder = order
            sortAscending = true
        }
        let current = entries
        let ascending = sortAscending
        Task {
            entries = await Task.detached(priority: .userInitiated) {
                Self.sortEntries(current, by: order, ascending: ascending)
            }.value
        }
    }

    nonisolated private static func sortEntries(
        _ items: [FileEntry],
        by order: BrowserSortOrder,
        ascending: Bool
    ) -> [FileEntry] {
        items.sorted { a, b in
            if a.isDir != b.isDir { return a.isDir }
            let result: ComparisonResult = switch order {
            case .name:
                a.name.localizedCaseInsensitiveCompare(b.name)
            case .date:
                if a.modTime == b.modTime {
                    a.name.localizedCaseInsensitiveCompare(b.name)
                } else {
                    a.modTime < b.modTime ? .orderedAscending : .orderedDescending
                }
            case .size:
                if a.size == b.size {
                    a.name.localizedCaseInsensitiveCompare(b.name)
                } else {
                    a.size < b.size ? .orderedAscending : .orderedDescending
                }
            }
            return ascending ? (result == .orderedAscending) : (result == .orderedDescending)
        }
    }

    private func preview(_ entry: FileEntry) {
        previewEntry = entry
    }

    private func openInVLC(_ entry: FileEntry) async {
        do {
            try await server.ensureRunning()
        } catch {
            canRetryListing = false
            alertError = "Local streaming server failed: \(safeErrorMessage(error))"
            return
        }

        guard let url = server.url(forRemote: remote, path: entry.path),
              var components = URLComponents(string: "vlc-x-callback://x-callback-url/stream") else {
            canRetryListing = false
            alertError = "Could not build VLC streaming URL."
            return
        }
        components.queryItems = [.init(name: "url", value: url.absoluteString)]
        if let vlcURL = components.url, UIApplication.shared.canOpenURL(vlcURL) {
            await UIApplication.shared.open(vlcURL)
        } else {
            startExportDownload(entry, destination: .share)
        }
    }

    private enum ExportDestination {
        case files
        case share
    }

    private func startExportDownload(_ entry: FileEntry, destination: ExportDestination) {
        guard downloadState == nil else { return }

        let task = Task {
            do {
                let destURL = try await FileCacheManager.shared.downloadForExport(
                    remote: remote,
                    entry: entry
                ) { fraction in
                    Task { @MainActor in
                        downloadState?.progress = fraction
                    }
                }
                guard !Task.isCancelled else {
                    await FileCacheManager.shared.cleanupExport(at: destURL)
                    return
                }
                downloadState = nil
                switch destination {
                case .files:
                    saveFile = ExportedFile(url: destURL)
                case .share:
                    pendingShareCleanupURL = destURL
                    shareFile = ExportedFile(url: destURL)
                }
            } catch is CancellationError {
                downloadState = nil
            } catch {
                downloadState = nil
                canRetryListing = false
                alertError = "Download failed: \(safeErrorMessage(error))"
            }
        }

        downloadState = DownloadProgressState(
            fileName: entry.name,
            progress: 0,
            hasKnownSize: entry.size > 0,
            task: task
        )
    }
}
