import SwiftUI
import ListremotesShared

struct RemoteRow: View {
    let remote: RemoteSummary

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon(for: remote.type))
                .frame(width: 28, height: 28)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading) {
                Text(remote.name).font(.body)
                Text(remote.type).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func icon(for type: String) -> String {
        switch type {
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
