import Foundation
import Observation
import ListremotesShared
import Security

/// Loopback-only HTTP server hosted inside the Go rclone bridge (`net/http` on
/// `127.0.0.1:0`). Streams file bytes directly out of rclone with zero NSData
/// allocations across the gomobile boundary and without blocking `RcloneBridge`
/// browsing calls.
@Observable
@MainActor
final class LocalHTTPServer {
    private(set) var port: UInt16 = 0
    private(set) var token: String = ""
    private(set) var isRunning = false

    private static let pathSegmentAllowed: CharacterSet = {
        var set = CharacterSet.urlPathAllowed
        set.remove(charactersIn: "/?#%")
        return set
    }()

    func start() async throws {
        guard !isRunning else { return }
        let newToken = try Self.makeToken()
        let boundPort = try await RcloneBridge.shared.startHTTPServer(token: newToken)
        token = newToken
        port = boundPort
        isRunning = true
    }

    func stop() async {
        await RcloneBridge.shared.stopHTTPServer()
        port = 0
        token = ""
        isRunning = false
    }

    func ensureRunning() async throws {
        if !isRunning || port == 0 || token.isEmpty {
            try await start()
        }
    }

    /// Builds a properly percent-encoded loopback URL for the given remote/path.
    func url(forRemote remote: String, path: String) -> URL? {
        guard isRunning, port > 0, !token.isEmpty else { return nil }
        guard let encRemote = remote.addingPercentEncoding(withAllowedCharacters: Self.pathSegmentAllowed),
              !encRemote.isEmpty else {
            return nil
        }

        let segments = path
            .split(separator: "/", omittingEmptySubsequences: true)
            .compactMap { String($0).addingPercentEncoding(withAllowedCharacters: Self.pathSegmentAllowed) }
        guard !segments.isEmpty else { return nil }

        var components = URLComponents()
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = Int(port)
        components.percentEncodedPath = "/v1/file/\(token)/\(encRemote)/\(segments.joined(separator: "/"))"
        return components.url
    }

    private static func makeToken() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else {
            throw RcloneError.underlying("SecRandomCopyBytes failed (\(status))")
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}
