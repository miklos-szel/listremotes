import SwiftUI
import ListremotesShared

struct RemoteListView: View {
    @Environment(ConfigStore.self) private var config
    @Environment(FavoritesStore.self) private var favorites
    @State private var navPath: [BrowserStep] = []
    @State private var showImport = false
    @State private var showSettings = false
    @State private var editingRemote: RemoteSummary?
    @State private var pendingDeleteRemote: RemoteSummary?
    @State private var showDeleteConfirmation = false

    var body: some View {
        NavigationStack(path: $navPath) {
            Group {
                if config.remotes.isEmpty {
                    ContentUnavailableView {
                        Label("No Remotes", systemImage: "externaldrive.badge.plus")
                    } description: {
                        Text("Add a remote manually or import an existing rclone.conf file.")
                    } actions: {
                        Button("Add Remote") {
                            editingRemote = .init(name: "", type: "sftp")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else {
                    List {
                        Section("Remotes") {
                            ForEach(config.remotes) { remote in
                                NavigationLink(value: BrowserStep(remote: remote.name, path: "")) {
                                    RemoteRow(remote: remote)
                                }
                                .swipeActions(edge: .trailing) {
                                    Button(role: .destructive) {
                                        pendingDeleteRemote = remote
                                        showDeleteConfirmation = true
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
                            Section {
                                Text(err)
                                    .foregroundStyle(.red)
                                    .font(.footnote)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Listremotes")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Settings", systemImage: "gearshape") {
                        showSettings = true
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu("Add", systemImage: "plus.circle") {
                        Button("Import rclone.conf…", systemImage: "square.and.arrow.down") {
                            showImport = true
                        }
                        Button("Add remote…", systemImage: "plus") {
                            editingRemote = .init(name: "", type: "sftp")
                        }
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
            .confirmationDialog(
                "Delete Remote?",
                isPresented: $showDeleteConfirmation,
                titleVisibility: .visible,
                presenting: pendingDeleteRemote
            ) { remote in
                Button("Delete \"\(remote.name)\"", role: .destructive) {
                    Task {
                        await config.deleteRemote(remote.name)
                        favorites.removeAll(for: remote.name)
                    }
                    pendingDeleteRemote = nil
                }
                Button("Cancel", role: .cancel) {
                    pendingDeleteRemote = nil
                }
            } message: { remote in
                Text("This removes \"\(remote.name)\" from your rclone configuration and clears its favorites.")
            }
        }
        .environment(\.popToRoot, { navPath.removeAll() })
    }
}

#Preview {
    RemoteListView()
        .environment(ConfigStore.preview)
        .environment(FavoritesStore.preview)
        .environment(LocalHTTPServer())
}
