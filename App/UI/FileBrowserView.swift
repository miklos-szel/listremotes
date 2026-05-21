import SwiftUI
import QuickLook
import UIKit
import RcloneShared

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
    @State private var previewEntry: FileEntry?
    @State private var shareURL: URL?
    @State private var saveURL: URL?

    private var displayed: [FileEntry] {
        let s = search.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return entries }
        return entries.filter { $0.name.localizedCaseInsensitiveContains(s) }
    }

    var body: some View {
        List {
            if loading {
                HStack { ProgressView(); Text("Loading…") }
            }
            ForEach(displayed) { entry in
                row(entry)
            }
            if let err = loadError {
                Text(err).foregroundStyle(.red).font(.footnote)
            }
        }
        .listStyle(.plain)
        .searchable(text: $search)
        .navigationTitle(navTitle)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    popToRoot()
                } label: {
                    Image(systemName: "house")
                }
                .accessibilityLabel("Home")
            }
        }
        .refreshable { await reload() }
        .task(id: pathKey) { await reload() }
        .fullScreenCover(item: $previewEntry) { entry in
            QuickLookSheet(entry: entry, remote: remote)
        }
        .sheet(item: PresentedURLBinding($shareURL)) { wrapped in
            ShareSheet(url: wrapped.url)
        }
        .fileExporter(
            isPresented: Binding(get: { saveURL != nil }, set: { if !$0 { saveURL = nil } }),
            document: SaveableFile(url: saveURL),
            contentType: .data,
            defaultFilename: saveURL?.lastPathComponent ?? "file"
        ) { _ in
            saveURL = nil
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
                    Label(isFav ? "Unfavorite" : "Favorite",
                          systemImage: isFav ? "star.slash" : "star")
                }
                .tint(.yellow)
            }
            .contextMenu {
                Button {
                    favorites.toggle(remote: remote, path: entry.path)
                } label: {
                    Label(isFav ? "Remove from Favorites" : "Add to Favorites",
                          systemImage: isFav ? "star.slash" : "star")
                }
            }
        } else {
            FileRow(entry: entry)
                .contextMenu { actionMenu(for: entry) }
                .swipeActions {
                    Button { preview(entry) } label: {
                        Label("Preview", systemImage: "eye")
                    }
                    .tint(.blue)
                }
                .onTapGesture { preview(entry) }
        }
    }

    @ViewBuilder
    private func actionMenu(for entry: FileEntry) -> some View {
        Button("Preview", systemImage: "eye") {
            preview(entry)
        }
        Button("Open in VLC", systemImage: "play.rectangle") {
            openInVLC(entry)
        }
        Button("Save to Files…", systemImage: "tray.and.arrow.down") {
            Task { await saveToFiles(entry) }
        }
        Button("Share…", systemImage: "square.and.arrow.up") {
            Task { await share(entry) }
        }
    }

    // ---------------------------------------------------------------------
    // actions
    // ---------------------------------------------------------------------

    private var pathKey: String { "\(remote)::\(path)" }
    private var navTitle: String { path.isEmpty ? remote : (path as NSString).lastPathComponent }

    private func reload() async {
        loading = true; loadError = nil
        defer { loading = false }
        do {
            entries = try await RcloneBridge.shared.list(remote: remote, path: path)
            entries.sort { (a, b) in
                if a.isDir != b.isDir { return a.isDir }
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
        } catch {
            loadError = safeErrorMessage(error)
            entries = []
        }
    }

    /// Opens a single-item preview. Use the Share toolbar button inside the
    /// preview, or tap Done to dismiss.
    private func preview(_ entry: FileEntry) {
        previewEntry = entry
    }

    private func openInVLC(_ entry: FileEntry) {
        guard let url = server.url(forRemote: remote, path: entry.path) else { return }
        var c = URLComponents(string: "vlc-x-callback://x-callback-url/stream")!
        c.queryItems = [.init(name: "url", value: url.absoluteString)]
        if let vlcURL = c.url, UIApplication.shared.canOpenURL(vlcURL) {
            UIApplication.shared.open(vlcURL)
        } else {
            // Fallback to share sheet so the user can pick any handler.
            Task { await share(entry) }
        }
    }

    private func saveToFiles(_ entry: FileEntry) async {
        do {
            saveURL = try await downloadToTemp(entry)
        } catch {
            loadError = safeErrorMessage(error)
        }
    }

    private func share(_ entry: FileEntry) async {
        do {
            shareURL = try await downloadToTemp(entry)
        } catch {
            loadError = safeErrorMessage(error)
        }
    }

    /// Streams the entry to a temp file in the caches directory and returns
    /// its URL. The caller is responsible for any subsequent cleanup; iOS
    /// will eventually purge caches on its own.
    private func downloadToTemp(_ entry: FileEntry) async throws -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(entry.name)
        try? FileManager.default.removeItem(at: dest)
        FileManager.default.createFile(atPath: dest.path, contents: nil)
        let handle = try FileHandle(forWritingTo: dest)
        defer { try? handle.close() }
        let stream = await RcloneBridge.shared.stream(remote: remote, path: entry.path)
        for try await chunk in stream {
            try handle.write(contentsOf: chunk)
        }
        return dest
    }
}

private struct FileRow: View {
    let entry: FileEntry
    var showStar: Bool = false
    var body: some View {
        HStack {
            Image(systemName: entry.isDir ? "folder.fill" : iconFor(name: entry.name))
                .foregroundStyle(entry.isDir ? .yellow : .secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(entry.name)
                    if showStar {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(.yellow)
                    }
                }
                if !entry.isDir {
                    Text(entry.size.formatted(.byteCount(style: .file)))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Text(entry.modDate, style: .date).font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
    private func iconFor(name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        return switch ext {
        case "jpg","jpeg","png","gif","heic","webp","tiff","bmp": "photo"
        case "mp4","mov","mkv","avi","m4v","webm": "film"
        case "mp3","m4a","flac","wav","ogg","aac": "music.note"
        case "pdf": "doc.richtext"
        case "zip","tar","gz","7z","rar": "archivebox"
        case "txt","md","log","csv","json","yaml","yml": "doc.text"
        default: "doc"
        }
    }
}

// ---------------------------------------------------------------------------
// Sheet helpers
// ---------------------------------------------------------------------------

private struct PresentedURL: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

private struct PresentedURLBinding {
    let binding: Binding<URL?>
    init(_ binding: Binding<URL?>) { self.binding = binding }
}

extension PresentedURLBinding {
    var wrappedValue: Binding<PresentedURL?> {
        Binding(
            get: { binding.wrappedValue.map { PresentedURL(url: $0) } },
            set: { binding.wrappedValue = $0?.url }
        )
    }
}

extension View {
    fileprivate func sheet<Content: View>(
        item: PresentedURLBinding,
        @ViewBuilder content: @escaping (PresentedURL) -> Content
    ) -> some View {
        sheet(item: item.wrappedValue, content: content)
    }
}

/// Single-item preview backed by QuickLook. Downloads the file to local
/// cache first because QL doesn't reliably render images from HTTP URLs.
/// Toolbar: Done (left) + Share (right, iOS standard up-arrow icon → routes
/// the local file URL to UIActivityViewController so the user can hand it to
/// any app on the device).
private struct QuickLookSheet: View {
    let entry: FileEntry
    let remote: String

    @Environment(\.dismiss) private var dismiss
    @State private var localURL: URL?
    @State private var error: String?
    @State private var progress: Double = 0
    @State private var showShare = false

    var body: some View {
        NavigationStack {
            ZStack {
                Color(.systemBackground).ignoresSafeArea()
                if let url = localURL {
                    QLSingle(url: url)
                } else if let err = error {
                    VStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.largeTitle).foregroundStyle(.orange)
                        Text(entry.name).font(.headline)
                        Text(err).font(.footnote).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center).padding(.horizontal)
                    }
                } else {
                    VStack(spacing: 12) {
                        ProgressView(value: progress).progressViewStyle(.linear)
                            .frame(width: 200)
                        Text(entry.name).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(entry.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showShare = true
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .disabled(localURL == nil)
                    .accessibilityLabel("Share")
                }
            }
            .sheet(isPresented: $showShare) {
                if let url = localURL {
                    ShareSheet(url: url)
                }
            }
        }
        .task(id: entry.path) {
            do {
                localURL = try await fetchPreview(remote: remote, entry: entry) { p in
                    progress = p
                }
            } catch {
                self.error = safeErrorMessage(error)
            }
        }
    }
}

private struct QLSingle: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> QLPreviewController {
        let c = QLPreviewController()
        c.dataSource = context.coordinator
        return c
    }
    func updateUIViewController(_ vc: QLPreviewController, context: Context) {}
    func makeCoordinator() -> SingleCoord { SingleCoord(url: url) }

    final class SingleCoord: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }
}

/// Streams the file to a per-name slot under Caches/previews/. Cached file is
/// reused if the size already matches the listing — so swiping back to a
/// previously viewed image is instant.
private func fetchPreview(
    remote: String,
    entry: FileEntry,
    onProgress: @escaping (Double) -> Void
) async throws -> URL {
    let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("previews", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    // Disambiguate per-remote so the same name in different remotes doesn't collide.
    let dest = dir.appendingPathComponent("\(remote)::\(entry.path)".replacingOccurrences(of: "/", with: "_"))
        .appendingPathExtension((entry.name as NSString).pathExtension)
    if let attrs = try? FileManager.default.attributesOfItem(atPath: dest.path),
       let cachedSize = (attrs[.size] as? NSNumber)?.int64Value,
       cachedSize == entry.size {
        return dest
    }
    try? FileManager.default.removeItem(at: dest)
    FileManager.default.createFile(atPath: dest.path, contents: nil)
    let handle = try FileHandle(forWritingTo: dest)
    defer { try? handle.close() }
    let stream = await RcloneBridge.shared.stream(remote: remote, path: entry.path)
    var written: Int64 = 0
    for try await chunk in stream {
        try handle.write(contentsOf: chunk)
        written += Int64(chunk.count)
        if entry.size > 0 {
            await MainActor.run { onProgress(Double(written) / Double(entry.size)) }
        }
    }
    return dest
}

private struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

import UniformTypeIdentifiers
private struct SaveableFile: FileDocument {
    static var readableContentTypes: [UTType] = [.data]
    static var writableContentTypes: [UTType] = [.data]
    let url: URL?
    init(url: URL?) { self.url = url }
    init(configuration: ReadConfiguration) throws { self.url = nil }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        guard let url else { return FileWrapper(regularFileWithContents: Data()) }
        return try FileWrapper(url: url, options: [])
    }
}
