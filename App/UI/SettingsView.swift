import SwiftUI
import UIKit
import RcloneShared

/// Lightweight diagnostic / admin sheet. Grows as we add more host-side
/// operations.
struct SettingsView: View {
    @Environment(ConfigStore.self) private var config
    @Environment(\.dismiss) private var dismiss

    @State private var debugLog: String = ""
    @State private var debugLogCopied = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Rclone Anywhere")
                    LabeledContent("App Group backed", value: SharedConfigLocation.isAppGroupBacked ? "Yes" : "No (running unsigned?)")
                    LabeledContent("Config path", value: SharedConfigLocation.url.path)
                        .font(.caption).foregroundStyle(.secondary)
                } header: {
                    Text("Diagnostics")
                }

                Section {
                    HStack {
                        Button {
                            reloadDebugLog()
                        } label: {
                            Label("Reload", systemImage: "arrow.clockwise")
                        }
                        Spacer()
                        Button {
                            // Copy the full file (not the truncated viewer tail).
                            let full: String
                            if let data = try? Data(contentsOf: DebugLog.url),
                               let s = String(data: data, encoding: .utf8) {
                                full = s
                            } else {
                                full = debugLog
                            }
                            UIPasteboard.general.string = full
                            debugLogCopied = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { debugLogCopied = false }
                        } label: {
                            Label(debugLogCopied ? "Copied" : "Copy",
                                  systemImage: debugLogCopied ? "checkmark" : "doc.on.doc")
                        }
                        .disabled(debugLog.isEmpty)
                        Spacer()
                        Button(role: .destructive) {
                            clearDebugLog()
                        } label: {
                            Label("Clear", systemImage: "trash")
                        }
                        .disabled(debugLog.isEmpty)
                    }
                    .buttonStyle(.bordered)

                    if debugLog.isEmpty {
                        Text("(no log yet — tap Reload after reproducing)")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        // SwiftUI Text on a very large string (and especially
                        // with .textSelection) can crash UIKit's text engine
                        // on iOS. We tail to the last ~16 KB for display; the
                        // Copy button uses the full file from disk.
                        ScrollView {
                            Text(debugLog)
                                .font(.system(.caption2, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 320)
                    }
                } header: {
                    Text("Debug log")
                } footer: {
                    Text("Written by the host app into the App Group container. Reload after triggering an action you want to inspect; Copy puts the whole log on the clipboard for sharing.")
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task { reloadDebugLog() }
        }
    }

    /// Loads only the tail of the debug log into the in-app viewer. The
    /// full file is read on Copy; the viewer is bounded so SwiftUI Text
    /// doesn't choke on huge strings.
    private static let viewerTailBytes = 16 * 1024

    private func reloadDebugLog() {
        guard let data = try? Data(contentsOf: DebugLog.url) else { debugLog = ""; return }
        if data.count <= Self.viewerTailBytes {
            debugLog = String(data: data, encoding: .utf8) ?? ""
            return
        }
        let tail = data.suffix(Self.viewerTailBytes)
        // Drop the first (likely truncated) line so we don't display garbage.
        if let nlIdx = tail.firstIndex(of: 0x0a) {
            let trimmed = tail[tail.index(after: nlIdx)...]
            debugLog = "… (truncated) …\n" + (String(data: trimmed, encoding: .utf8) ?? "")
        } else {
            debugLog = String(data: tail, encoding: .utf8) ?? ""
        }
    }

    private func clearDebugLog() {
        try? FileManager.default.removeItem(at: DebugLog.url)
        debugLog = ""
    }
}

#Preview {
    SettingsView()
        .environment(ConfigStore.preview)
}
