import SwiftUI
import ListremotesShared

/// Lightweight per-remote editor. Recognizes common backends and surfaces their
/// canonical fields; supports adding custom keys and deleting optional fields.
struct RemoteEditorView: View {
    let initial: RemoteSummary

    @Environment(ConfigStore.self) private var config
    @Environment(FavoritesStore.self) private var favorites
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var type: String = "sftp"
    @State private var fields: [String: String] = [:]
    @State private var revealedObscured: Set<String> = []
    @State private var visiblePlaintext: Set<String> = []
    @State private var error: String?
    @State private var isSaving = false
    @State private var showAddFieldAlert = false
    @State private var newFieldKey = ""
    @State private var newFieldValue = ""

    private let baseSupportedTypes = ["sftp", "s3", "webdav", "crypt", "drive", "dropbox", "onedrive", "b2", "local"]

    private var availableTypes: [String] {
        if !initial.type.isEmpty && !baseSupportedTypes.contains(initial.type) {
            return [initial.type] + baseSupportedTypes
        }
        return baseSupportedTypes
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Remote") {
                    TextField("Name", text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Picker("Type", selection: $type) {
                        ForEach(availableTypes, id: \.self) { Text($0) }
                    }
                    .onChange(of: type) { _, new in
                        fields["type"] = new
                        seedDefaults(for: new)
                    }
                }

                Section("Parameters") {
                    ForEach(orderedFieldKeys(), id: \.self) { key in
                        fieldRow(key: key)
                            .swipeActions(edge: .trailing) {
                                if canDeleteField(key) {
                                    Button("Remove", systemImage: "trash", role: .destructive) {
                                        fields.removeValue(forKey: key)
                                        revealedObscured.remove(key)
                                        visiblePlaintext.remove(key)
                                    }
                                }
                            }
                    }
                    Button("Add custom field…", systemImage: "plus") {
                        newFieldKey = ""
                        newFieldValue = ""
                        showAddFieldAlert = true
                    }
                }

                if let err = error {
                    Section {
                        Text(err)
                            .foregroundStyle(.red)
                            .font(.footnote)
                    }
                }
            }
            .navigationTitle(initial.name.isEmpty ? "New remote" : initial.name)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task { await save() }
                    }
                    .disabled(isSaving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .alert("Add Custom Field", isPresented: $showAddFieldAlert) {
                TextField("Key (e.g. chunk_size)", text: $newFieldKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Value", text: $newFieldValue)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Add") {
                    let trimmedKey = newFieldKey.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmedKey.isEmpty, trimmedKey != "type" else { return }
                    fields[trimmedKey] = newFieldValue
                }
                Button("Cancel", role: .cancel) {}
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
                for key in obscuredKeys(for: type) where (existing[key] ?? "").isEmpty {
                    revealedObscured.insert(key)
                }
            } catch {
                self.error = safeErrorMessage(error)
            }
        } else {
            seedDefaults(for: type)
            revealedObscured = obscuredKeys(for: type)
        }
        fields["type"] = type
    }

    private func save() async {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, !isSaving else { return }
        isSaving = true
        error = nil
        defer { isSaving = false }

        do {
            try await config.ensureConfigLoadedForEditing()
        } catch {
            self.error = safeErrorMessage(error)
            return
        }

        var toWrite = fields
        toWrite["type"] = type

        for key in obscuredKeys(for: type) where revealedObscured.contains(key) {
            if let plain = fields[key], !plain.isEmpty {
                do {
                    toWrite[key] = try await RcloneBridge.shared.obscure(plain)
                } catch {
                    self.error = "Obscure: \(safeErrorMessage(error))"
                    return
                }
            }
        }

        do {
            try await RcloneBridge.shared.setRemote(trimmedName, params: toWrite)
            if !initial.name.isEmpty && trimmedName != initial.name {
                try await RcloneBridge.shared.deleteRemote(initial.name)
                favorites.renameRemote(from: initial.name, to: trimmedName)
            }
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
        let isObscured = obscuredKeys(for: type).contains(key)
        let isSensitive = sensitiveKeys(for: type).contains(key)
        let needsRevealFromRclone = isObscured && !revealedObscured.contains(key) && !(fields[key] ?? "").isEmpty

        VStack(alignment: .leading, spacing: 4) {
            Text(key)
                .font(.caption)
                .foregroundStyle(.secondary)

            if needsRevealFromRclone {
                HStack {
                    Text("••••••••")
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Reveal & edit") {
                        Task { await reveal(key: key) }
                    }
                    .font(.caption)
                }
            } else if isSensitive {
                let isVisible = visiblePlaintext.contains(key)
                HStack {
                    if isVisible {
                        TextField(key, text: binding(for: key))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.system(.body, design: .monospaced))
                    } else {
                        SecureField(key, text: binding(for: key))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.system(.body, design: .monospaced))
                    }
                    Button(isVisible ? "Hide \(key)" : "Show \(key)", systemImage: isVisible ? "eye.slash" : "eye") {
                        if isVisible {
                            visiblePlaintext.remove(key)
                        } else {
                            visiblePlaintext.insert(key)
                        }
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                }
            } else {
                TextField(key, text: binding(for: key))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(.body, design: .monospaced))
            }
        }
        .padding(.vertical, 2)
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
            revealedObscured.insert(key)
            return
        }
        do {
            let plain = try await RcloneBridge.shared.reveal(stored)
            fields[key] = plain
            revealedObscured.insert(key)
        } catch {
            // If reveal fails (e.g. stored value wasn't obscured), let the user overwrite.
            fields[key] = ""
            revealedObscured.insert(key)
        }
    }

    private func canDeleteField(_ key: String) -> Bool {
        key != "type" && key != primaryField(for: type)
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
        for k in obscuredKeys(for: type) where (fields[k] ?? "").isEmpty {
            revealedObscured.insert(k)
        }
    }

    private func canonicalFields(for type: String) -> [String] {
        switch type {
        case "sftp":
            return ["host", "user", "port", "pass", "key_file", "key_file_pass", "shell_type", "md5sum_command", "sha1sum_command"]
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

    /// Fields rclone stores obscured with `obscure.Obscure()` in `rclone.conf`.
    private func obscuredKeys(for type: String) -> Set<String> {
        switch type {
        case "sftp": return ["pass", "key_file_pass"]
        case "crypt": return ["password", "password2"]
        case "webdav": return ["pass"]
        default: return []
        }
    }

    /// All secret/credential fields masked in the UI (includes `obscuredKeys`
    /// plus plaintext secrets like S3 `secret_access_key` and OAuth `token`).
    private func sensitiveKeys(for type: String) -> Set<String> {
        var keys = obscuredKeys(for: type)
        switch type {
        case "s3": keys.formUnion(["secret_access_key"])
        case "b2": keys.formUnion(["key"])
        case "webdav": keys.formUnion(["bearer_token"])
        case "drive", "dropbox", "onedrive": keys.formUnion(["token", "client_secret"])
        default: break
        }
        return keys
    }
}

#Preview {
    RemoteEditorView(initial: .init(name: "example-sftp", type: "sftp"))
        .environment(ConfigStore.preview)
        .environment(FavoritesStore.preview)
}
