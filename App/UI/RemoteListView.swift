import SwiftUI
import RcloneShared

struct RemoteListView: View {
    @Environment(ConfigStore.self) private var config
    @State private var navPath: [BrowserStep] = []
    @State private var showImport = false
    @State private var showSettings = false
    @State private var editingRemote: RemoteSummary?

    var body: some View {
        NavigationStack(path: $navPath) {
            List {
                Section("Remotes") {
                    ForEach(config.remotes) { remote in
                        NavigationLink(value: BrowserStep(remote: remote.name, path: "")) {
                            RemoteRow(remote: remote)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                Task { await config.deleteRemote(remote.name) }
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            Button {
                                editingRemote = remote
                            } label: {
                                Label("Edit", systemImage: "pencil")
                            }
                            .tint(.orange)
                        }
                    }
                }
                if let err = config.lastError {
                    Section { Text(err).foregroundStyle(.red).font(.footnote) }
                }
            }
            .navigationTitle("Rclone Anywhere")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("Import rclone.conf…", systemImage: "square.and.arrow.down") {
                            showImport = true
                        }
                        Button("Add remote…", systemImage: "plus") {
                            editingRemote = .init(name: "", type: "sftp")
                        }
                    } label: {
                        Image(systemName: "plus.circle")
                    }
                }
            }
            .navigationDestination(for: BrowserStep.self) { step in
                FileBrowserView(remote: step.remote, path: step.path)
            }
            .sheet(isPresented: $showImport) {
                ConfigImportView()
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
            }
            .sheet(item: $editingRemote) { remote in
                RemoteEditorView(initial: remote)
            }
        }
        .environment(\.popToRoot, { navPath.removeAll() })
    }
}

private struct RemoteRow: View {
    let remote: RemoteSummary

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon(for: remote.type))
                .frame(width: 28, height: 28)
                .foregroundStyle(.tint)
            VStack(alignment: .leading) {
                Text(remote.name).font(.body)
                Text(remote.type).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func icon(for type: String) -> String {
        return switch type {
        case "sftp", "ssh": "externaldrive.connected.to.line.below"
        case "s3": "cube.box"
        case "crypt": "lock.shield"
        case "webdav": "globe"
        case "drive", "googlephotos", "googlecloudstorage": "cloud"
        case "dropbox": "shippingbox"
        case "onedrive", "azureblob": "cloud.bolt"
        case "b2": "cylinder.split.1x2"
        case "local": "internaldrive"
        default: "externaldrive"
        }
    }
}

#Preview {
    RemoteListView()
        .environment(ConfigStore.preview)
        .environment(LocalHTTPServer())
}
