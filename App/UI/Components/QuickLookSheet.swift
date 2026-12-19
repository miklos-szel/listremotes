import SwiftUI
import ListremotesShared

/// Single-item preview backed by QuickLook. Downloads the file to a protected,
/// bounded cache first because QuickLook doesn't reliably render images from
/// HTTP URLs.
struct QuickLookSheet: View {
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
                    ContentUnavailableView {
                        Label("Preview Failed", systemImage: "exclamationmark.triangle.fill")
                    } description: {
                        Text("\(entry.name)\n\(err)")
                    }
                } else {
                    VStack(spacing: 12) {
                        if entry.size > 0 {
                            ProgressView(value: progress)
                                .progressViewStyle(.linear)
                                .frame(maxWidth: 240)
                        } else {
                            ProgressView()
                        }
                        Text(entry.name)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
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
                    Button("Share", systemImage: "square.and.arrow.up") {
                        showShare = true
                    }
                    .disabled(localURL == nil)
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
                localURL = try await FileCacheManager.shared.fetchPreview(
                    remote: remote,
                    entry: entry
                ) { fraction in
                    Task { @MainActor in
                        progress = fraction
                    }
                }
            } catch is CancellationError {
                // Dismissed before preview completed.
            } catch {
                self.error = safeErrorMessage(error)
            }
        }
    }
}
