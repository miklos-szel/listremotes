import Foundation

/// Append-only diagnostic log written to the App Group container (or Application
/// Support when unsigned) so we can pull it off a real device or inspect it in
/// Settings.
///
/// All writes are best-effort on a serial utility queue.
public enum DebugLog {
    public static var url: URL {
        SharedConfigLocation.containerDirectory
            .appendingPathComponent("debug.log")
    }

    private static var backupURL: URL {
        SharedConfigLocation.containerDirectory
            .appendingPathComponent("debug.log.1")
    }

    private static let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let queue = DispatchQueue(label: "com.miklos-szel.rclone-anywhere.debuglog", qos: .utility)

    public static func write(_ message: @autoclosure @escaping () -> String, source: String = "?") {
        let now = Date()
        let payload = message()
        queue.async {
            let ts = formatter.string(from: now)
            let line = "[\(ts)] [\(source)] \(payload)\n"
            guard let data = line.data(using: .utf8) else { return }
            do {
                let target = url
                if let size = (try? FileManager.default.attributesOfItem(atPath: target.path)[.size] as? NSNumber)?.intValue,
                   size > maxBytes {
                    rotate(target: target)
                }
                if FileManager.default.fileExists(atPath: target.path) {
                    let handle = try FileHandle(forWritingTo: target)
                    defer { try? handle.close() }
                    try handle.seekToEnd()
                    try handle.write(contentsOf: data)
                } else {
                    try data.write(to: target, options: .atomic)
                    SharedConfigLocation.applyDataProtection(to: target)
                }
            } catch {
                // best-effort; do not propagate
            }
        }
    }

    public static func readTail(maxBytes: Int = 16 * 1024) async -> String {
        await withCheckedContinuation { cont in
            queue.async {
                guard let data = try? Data(contentsOf: url) else {
                    cont.resume(returning: "")
                    return
                }
                if data.count <= maxBytes {
                    cont.resume(returning: String(data: data, encoding: .utf8) ?? "")
                    return
                }
                let tail = data.suffix(maxBytes)
                if let nlIdx = tail.firstIndex(of: 0x0a) {
                    let trimmed = tail[tail.index(after: nlIdx)...]
                    let text = "… (truncated) …\n" + (String(data: trimmed, encoding: .utf8) ?? "")
                    cont.resume(returning: text)
                } else {
                    cont.resume(returning: String(data: tail, encoding: .utf8) ?? "")
                }
            }
        }
    }

    public static func readFull() async -> String {
        await withCheckedContinuation { cont in
            queue.async {
                guard let data = try? Data(contentsOf: url),
                      let text = String(data: data, encoding: .utf8) else {
                    cont.resume(returning: "")
                    return
                }
                cont.resume(returning: text)
            }
        }
    }

    public static func clear() async {
        await withCheckedContinuation { cont in
            queue.async {
                try? FileManager.default.removeItem(at: url)
                try? FileManager.default.removeItem(at: backupURL)
                cont.resume()
            }
        }
    }

    /// Rotates debug.log → debug.log.1 when the live file exceeds maxBytes.
    /// Only one backup is kept; older one is overwritten.
    private static let maxBytes = 512 * 1024

    private static func rotate(target: URL) {
        let backup = backupURL
        try? FileManager.default.removeItem(at: backup)
        try? FileManager.default.moveItem(at: target, to: backup)
        SharedConfigLocation.applyDataProtection(to: backup)
    }
}
