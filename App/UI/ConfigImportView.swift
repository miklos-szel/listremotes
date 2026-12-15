import SwiftUI
import UniformTypeIdentifiers
import RcloneShared

/// First-run / re-import screen. Three paths: pick a file, paste INI text, or
/// open the in-app editor (which calls back into ConfigStore via SetRemote).
struct ConfigImportView: View {
    @Environment(ConfigStore.self) private var config
    @Environment(\.dismiss) private var dismiss

    @ScaledMetric(relativeTo: .largeTitle) private var iconSize: CGFloat = 64

    @State private var pickerShown = false
    @State private var pastedText = ""
    @State private var pasteMode = false
    @State private var showEditor = false
    @State private var pickerError: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                if pasteMode {
                    pasteView
                } else {
                    chooserView
                }
            }
            .padding()
            .navigationTitle("Add a config")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if config.hasConfig {
                        Button("Cancel") { dismiss() }
                    }
                }
            }
            .fileImporter(
                isPresented: $pickerShown,
                allowedContentTypes: [.data, .text, .plainText, .content],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    pickerError = nil
                    Task {
                        await config.importConfig(from: url)
                        if config.hasConfig && config.lastError == nil {
                            dismiss()
                        }
                    }
                case .failure(let error):
                    pickerError = "Could not open file: \(safeErrorMessage(error))"
                }
            }
            .sheet(isPresented: $showEditor) {
                RemoteEditorView(initial: .init(name: "", type: "sftp"))
            }
        }
    }

    private var displayedError: String? {
        pickerError ?? config.lastError
    }

    private var chooserView: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "doc.text.below.ecg")
                .font(.system(size: iconSize))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("Add an rclone.conf to get started")
                .font(.title3)
                .multilineTextAlignment(.center)
            Text("Rclone Anywhere talks to remotes using the embedded rclone library — the same config file you'd use on a desktop.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .font(.callout)
            if let err = displayedError {
                Text(err)
                    .font(.footnote.monospaced())
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }

            VStack(spacing: 12) {
                Button {
                    pickerError = nil
                    pickerShown = true
                } label: {
                    Label("Pick rclone.conf from Files", systemImage: "folder")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button {
                    pasteMode = true
                } label: {
                    Label("Paste config text", systemImage: "doc.on.clipboard")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)

                Button {
                    showEditor = true
                } label: {
                    Label("Build a remote in-app", systemImage: "slider.horizontal.3")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
            .padding(.horizontal)
            Spacer()
        }
    }

    private var pasteView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Paste the contents of your rclone.conf here.")
                .font(.headline)
            TextEditor(text: $pastedText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.system(.footnote, design: .monospaced))
                .border(Color.secondary.opacity(0.3))
                .frame(minHeight: 240)
            if let err = displayedError {
                Text(err)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            HStack {
                Button("Back") { pasteMode = false }
                Spacer()
                Button("Import") {
                    Task {
                        await config.importConfig(text: pastedText)
                        if config.hasConfig && config.lastError == nil {
                            dismiss()
                        }
                    }
                }
                .disabled(pastedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .buttonStyle(.borderedProminent)
            }
        }
    }
}

#Preview {
    ConfigImportView()
        .environment(ConfigStore.preview)
        .environment(FavoritesStore.preview)
}
