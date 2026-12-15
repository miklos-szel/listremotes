import SwiftUI
import UIKit
import RcloneShared

/// Lightweight diagnostic and storage management sheet.
struct SettingsView: View {
    @Environment(ConfigStore.self) private var config
    @Environment(\.dismiss) private var dismiss

    @State private var debugLog: String = ""
    @State private var debugLogCopied = false
    @State private var cacheBytes: Int64 = 0
    @State private var showClearCacheConfirmation = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Storage & Cache") {
                    LabeledContent(
                        "Cached previews & downloads",
                        value: cacheBytes.formatted(.byteCount(style: .file))
                    )
                    Button("Clear Cache", role: .destructive) {
                        showClearCacheConfirmation = true
                    }
                    .disabled(cacheBytes == 0)
                }

                Section("Diagnostics") {
                    LabeledContent("App Group backed", value: SharedConfigLocation.isAppGroupBacked ? "Yes" : "No (unsigned)")
                    LabeledContent("Config location", value: SharedConfigLocation.isAppGroupBacked ? "App Group container" : "Application Support")
                }

                Section {
                    HStack {
                        Button("Reload", systemImage: "arrow.clockwise") {
                            Task { await reloadDebugLog() }
                        }
                        Spacer()
                        Button(
                            debugLogCopied ? "Copied" : "Copy",
                            systemImage: debugLogCopied ? "checkmark" : "doc.on.doc"
                        ) {
                            Task { await copyFullDebugLog() }
                        }
                        .disabled(debugLog.isEmpty)
                        Spacer()
                        Button("Clear", systemImage: "trash", role: .destructive) {
                            Task { await clearDebugLog() }
                        }
                        .disabled(debugLog.isEmpty)
                    }
                    .buttonStyle(.bordered)

                    if debugLog.isEmpty {
                        Text("(no log yet — tap Reload after reproducing)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ScrollView {
                            Text(debugLog)
                                .font(.system(.caption, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 320)
                    }
                } header: {
                    Text("Debug log")
                } footer: {
                    Text("Written by the app into its container. Reload after triggering an action you want to inspect; Copy puts the whole log on the clipboard for sharing.")
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog(
                "Clear Cache?",
                isPresented: $showClearCacheConfirmation,
                titleVisibility: .visible
            ) {
                Button("Clear Cache", role: .destructive) {
                    Task {
                        await FileCacheManager.shared.clearAll()
                        cacheBytes = await FileCacheManager.shared.cacheSizeBytes()
                    }
                }
            } message: {
                Text("Deletes all locally cached preview and downloaded files. Remote files are untouched.")
            }
            .task {
                await reloadDebugLog()
                cacheBytes = await FileCacheManager.shared.cacheSizeBytes()
            }
        }
    }

    private func reloadDebugLog() async {
        debugLog = await DebugLog.readTail()
    }

    private func copyFullDebugLog() async {
        let full = await DebugLog.readFull()
        let toCopy = full.isEmpty ? debugLog : full
        UIPasteboard.general.string = toCopy
        debugLogCopied = true
        try? await Task.sleep(for: .seconds(1.5))
        debugLogCopied = false
    }

    private func clearDebugLog() async {
        await DebugLog.clear()
        debugLog = ""
    }
}

#Preview {
    SettingsView()
        .environment(ConfigStore.preview)
}
