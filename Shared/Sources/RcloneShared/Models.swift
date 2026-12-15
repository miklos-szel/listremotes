import Foundation

public struct RemoteSummary: Codable, Identifiable, Hashable, Sendable {
    public let name: String
    public let type: String
    public var id: String { name }

    public init(name: String, type: String) {
        self.name = name
        self.type = type
    }
}

public struct FileEntry: Codable, Identifiable, Hashable, Sendable {
    public let name: String
    public let path: String
    public let isDir: Bool
    public let size: Int64
    public let modTime: Int64
    public let mime: String?

    public var id: String { path + (isDir ? "/" : "") }
    public var modDate: Date { Date(timeIntervalSince1970: TimeInterval(modTime)) }
    public var validModDate: Date? {
        modTime > 0 ? Date(timeIntervalSince1970: TimeInterval(modTime)) : nil
    }

    private enum CodingKeys: String, CodingKey {
        case name, path, isDir, size, modTime, mime
    }

    public init(name: String, path: String, isDir: Bool, size: Int64, modTime: Int64, mime: String? = nil) {
        self.name = name
        self.path = path
        self.isDir = isDir
        self.size = size
        self.modTime = modTime
        self.mime = mime
    }
}

public enum RcloneError: LocalizedError, Sendable {
    case notLoaded
    case decoding(String)
    case underlying(String)

    public var errorDescription: String? {
        switch self {
        case .notLoaded: "rclone config not loaded yet"
        case .decoding(let s): "decode failure: \(s)"
        case .underlying(let s): s
        }
    }
}

/// Extract a printable message from any Error WITHOUT touching the
/// `as NSError` bridge. iOS 26's `Error.localizedDescription` extension
/// crashes inside `_swift_stdlib_bridgeErrorToNSError` when our Swift
/// errors are accessed across actor / Task boundaries — the bridge
/// dereferences a freed userInfo dictionary during the receiving Task's
/// autorelease pool drain. Pattern-matching on the concrete type
/// avoids the bridge entirely.
public func safeErrorMessage(_ error: Error) -> String {
    if let r = error as? RcloneError, let d = r.errorDescription {
        return d
    }
    if let u = error as? URLError {
        return "URL error \(u.code.rawValue)"
    }
    if let c = error as? CocoaError {
        return "Cocoa error \(c.errorCode)"
    }
    // type(of:) returns a metatype with a well-defined name; no Mirror
    // reflection, no NSError bridge.
    return "error of type \(type(of: error))"
}
