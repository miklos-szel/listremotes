import SwiftUI
import ListremotesShared

struct FileRow: View {
    let entry: FileEntry
    var showStar: Bool = false

    var body: some View {
        HStack {
            Image(systemName: entry.isDir ? "folder.fill" : iconFor(name: entry.name))
                .foregroundStyle(entry.isDir ? .yellow : .secondary)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(entry.name)
                    if showStar {
                        Image(systemName: "star.fill")
                            .font(.caption)
                            .foregroundStyle(.yellow)
                            .accessibilityLabel("Favorited")
                    }
                }
                if !entry.isDir {
                    Text(entry.size.formatted(.byteCount(style: .file)))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let modDate = entry.validModDate {
                Text(modDate, style: .date)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private func iconFor(name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        return switch ext {
        case "jpg", "jpeg", "png", "gif", "heic", "webp", "tiff", "bmp": "photo"
        case "mp4", "mov", "mkv", "avi", "m4v", "webm": "film"
        case "mp3", "m4a", "flac", "wav", "ogg", "aac": "music.note"
        case "pdf": "doc.richtext"
        case "zip", "tar", "gz", "7z", "rar": "archivebox"
        case "txt", "md", "log", "csv", "json", "yaml", "yml": "doc.text"
        default: "doc"
        }
    }
}
