import SwiftUI
import RcloneShared

/// Lightweight per-remote editor. Recognizes a handful of common backends and
/// surfaces their canonical fields; for anything else, falls back to a raw
/// key/value editor so the user can still create unusual configurations.
struct RemoteEditorView: View {
    let initial: RemoteSummary

    @Environment(ConfigStore.self) private var config
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var type: String = "sftp"
    @State private var fields: [String: String] = [:]
    @State private var revealedPasswords: Set<String> = []
    @State private var error: String?

    private let supportedTypes = ["sftp", "s3", "webdav", "crypt", "drive", "dropbox", "onedrive", "b2", "local"]

    var body: some View {
        NavigationStack {
            Form {
                Section("Remote") {
                    TextField("Name", text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Picker("Type", selection: $type) {
                        ForEach(supportedTypes, id: \.self) { Text($0) }
                    }
                    .onChange(of: type) { _, new in
                        fields["type"] = new
                        seedDefaults(for: new)
                    }
                }

                Section("Parameters") {
                    ForEach(orderedFieldKeys(), id: \.self) { key in
                        fieldRow(key: key)
                    }
                    Button("Add custom field…") {
                        addCustomField()
                    }
                }

                if let err = error {
                    Section { Text(err).foregroundStyle(.red) }
                }
            }
            .navigationTitle(initial.name.isEmpty ? "New remote" : initial.name)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task { await save() }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .task {
                await loadInitial()
            }
        }
    }

    // ---------------------------------------------------------------------
    // Loading / saving
    // ---------------------------------------------------------------------

    private func loadInitial() async {
        name = initial.name
        type = initial.type.isEmpty ? "sftp" : initial.type
        if !initial.name.isEmpty {
            do {
                let existing = try await RcloneBridge.shared.remoteParams(initial.name)
                fields = existing
            } catch {
                self.error = safeErrorMessage(error)
            }
        } else {
            seedDefaults(for: type)
        }
        fields["type"] = type
    }

    private func save() async {
        var toWrite = fields
        toWrite["type"] = type
        for key in passwordKeys(for: type) where revealedPasswords.contains(key) {
            // Plaintext is in `fields[key]`; obscure it before persisting.
            if let plain = fields[key], !plain.isEmpty {
                do { toWrite[key] = try await RcloneBridge.shared.obscure(plain) }
                catch let e { error = "Obscure: \(e.localizedDescription)"; return }
            }
        }
        do {
            try await RcloneBridge.shared.setRemote(name, params: toWrite)
            await config.reload()
            dismiss()
        } catch {
            self.error = safeErrorMessage(error)
        }
    }

    // ---------------------------------------------------------------------
    // Field rendering
    // ---------------------------------------------------------------------

    @ViewBuilder
    private func fieldRow(key: String) -> some View {
        let isPassword = passwordKeys(for: type).contains(key)
        let revealed = revealedPasswords.contains(key)
        HStack {
            Text(key).font(.caption).foregroundStyle(.secondary).frame(width: 90, alignment: .leading)
            if isPassword && !revealed {
                Button("Reveal & edit") {
                    Task { await reveal(key: key) }
                }
                .font(.caption)
                Spacer()
            } else {
                TextField("", text: binding(for: key))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(.body, design: .monospaced))
            }
        }
    }

    private func binding(for key: String) -> Binding<String> {
        Binding(
            get: { fields[key, default: ""] },
            set: { fields[key] = $0 }
        )
    }

    private func reveal(key: String) async {
        guard let stored = fields[key], !stored.isEmpty else {
            fields[key] = ""
            revealedPasswords.insert(key)
            return
        }
        do {
            let plain = try await RcloneBridge.shared.reveal(stored)
            fields[key] = plain
            revealedPasswords.insert(key)
        } catch {
            // If reveal fails (e.g. the stored value wasn't obscured), still
            // let the user overwrite.
            fields[key] = ""
            revealedPasswords.insert(key)
        }
    }

    private func addCustomField() {
        var i = 1
        var key = "field"
        while fields[key] != nil { i += 1; key = "field\(i)" }
        fields[key] = ""
    }

    /// Stable field ordering: backend-canonical fields first, then anything
    /// extra (alphabetical).
    private func orderedFieldKeys() -> [String] {
        let canonical = canonicalFields(for: type)
        let extras = fields.keys.filter { !canonical.contains($0) && $0 != "type" }.sorted()
        return canonical.filter { fields[$0] != nil || $0 == primaryField(for: type) } + extras
    }

    private func seedDefaults(for type: String) {
        for k in canonicalFields(for: type) where fields[k] == nil {
            fields[k] = ""
        }
    }

    private func canonicalFields(for type: String) -> [String] {
        switch type {
        case "sftp":
            return ["host", "user", "port", "pass", "key_file", "shell_type", "md5sum_command", "sha1sum_command"]
        case "crypt":
            return ["remote", "filename_encryption", "directory_name_encryption", "password", "password2"]
        case "s3":
            return ["provider", "access_key_id", "secret_access_key", "region", "endpoint", "acl"]
        case "webdav":
            return ["url", "vendor", "user", "pass", "bearer_token"]
        case "b2":
            return ["account", "key", "hard_delete"]
        case "drive", "dropbox", "onedrive":
            return ["token", "client_id", "client_secret"]
        case "local":
            return ["nounc"]
        default:
            return []
        }
    }

    private func primaryField(for type: String) -> String {
        canonicalFields(for: type).first ?? ""
    }

    private func passwordKeys(for type: String) -> Set<String> {
        switch type {
        case "sftp": return ["pass"]
        case "crypt": return ["password", "password2"]
        case "webdav": return ["pass", "bearer_token"]
        case "b2": return ["key"]
        default: return []
        }
    }
}

#Preview {
    RemoteEditorView(initial: .init(name: "example-sftp", type: "sftp"))
        .environment(ConfigStore.preview)
}
