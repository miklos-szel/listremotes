import Foundation

/// Append-only diagnostic log written to the App Group container so we can
/// pull it off a real device with:
///
///   xcrun devicectl device copy from \
///       --device <UDID> \
///       --domain-type appGroupDataContainer \
///       --domain-identifier group.com.miklos-szel.rclone-anywhere \
///       --source debug.log \
///       --destination /tmp/
///
/// All writes are best-effort. We swallow errors because logging must
/// never break the calling code path. The file grows unbounded; trim it
/// by deleting from the App Group container when it gets in the way.
public enum DebugLog {
    public static var url: URL {
        SharedConfigLocation.url
            .deletingLastPathComponent()
            .appendingPathComponent("debug.log")
    }

    private static let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let queue = DispatchQueue(label: "com.miklos-szel.rclone-anywhere.debuglog", qos: .utility)

    public static func write(_ message: @autoclosure @escaping () -> String, source: String = "?") {
        let ts = formatter.string(from: Date())
        let payload = message()
        queue.async {
            let line = "[\(ts)] [\(source)] \(payload)\n"
            guard let data = line.data(using: .utf8) else { return }
            do {
                if let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue,
                   size > maxBytes {
                    rotate()
                }
                if FileManager.default.fileExists(atPath: url.path) {
                    let handle = try FileHandle(forWritingTo: url)
                    defer { try? handle.close() }
                    try handle.seekToEnd()
                    try handle.write(contentsOf: data)
                } else {
                    try data.write(to: url, options: .atomic)
                }
            } catch {
                // best-effort; do not propagate
            }
        }
    }

    /// Rotates debug.log → debug.log.1 when the live file exceeds maxBytes.
    /// Only one backup is kept; older one is overwritten.
    private static let maxBytes = 512 * 1024

    private static func rotate() {
        let backup = url.deletingLastPathComponent().appendingPathComponent("debug.log.1")
        try? FileManager.default.removeItem(at: backup)
        try? FileManager.default.moveItem(at: url, to: backup)
    }
}
