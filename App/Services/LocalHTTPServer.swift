import Foundation
import Network
import Observation
import RcloneShared

/// Loopback-only HTTP server backed by Network.framework. Streams file bytes
/// out of the embedded rclone runtime so QuickLook and external apps (VLC)
/// can consume them by URL.
///
/// Security model: bound to 127.0.0.1 on an ephemeral port, and every URL
/// includes a per-launch random token. Apps on the same device that try to
/// guess the URL without the token get 404. We do not attempt to defend
/// against an attacker with arbitrary code execution on the device.
@Observable
@MainActor
final class LocalHTTPServer {
    private(set) var port: UInt16 = 0
    private(set) var token: String = ""
    private(set) var isRunning = false

    private var listener: NWListener?

    nonisolated(unsafe) fileprivate static weak var activeInstance: LocalHTTPServer?

    func start() async throws {
        guard !isRunning else { return }
        token = Self.makeToken()

        let params = NWParameters.tcp
        params.acceptLocalOnly = true
        params.requiredInterfaceType = .loopback

        let listener = try NWListener(using: params)
        self.listener = listener

        listener.newConnectionHandler = { connection in
            Task.detached { await Self.handle(connection: connection) }
        }

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            var resumed = false
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if !resumed { resumed = true; cont.resume() }
                case .failed(let err):
                    if !resumed { resumed = true; cont.resume(throwing: err) }
                case .cancelled:
                    if !resumed { resumed = true; cont.resume(throwing: CancellationError()) }
                default: break
                }
            }
            listener.start(queue: .global(qos: .userInitiated))
        }

        port = listener.port?.rawValue ?? 0
        isRunning = true
        Self.activeInstance = self
    }

    func stop() {
        listener?.cancel()
        listener = nil
        isRunning = false
        Self.activeInstance = nil
    }

    /// Builds a loopback URL for the given remote/path.
    nonisolated func url(forRemote remote: String, path: String) -> URL? {
        // Read isolated state by hopping to the actor.
        // Since this is called from sync UI code we use a sync snapshot.
        return MainActor.assumeIsolated {
            guard isRunning, port > 0 else { return nil }
            var c = URLComponents()
            c.scheme = "http"
            c.host = "127.0.0.1"
            c.port = Int(port)
            let escaped = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
            let escRemote = remote.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? remote
            c.path = "/v1/file/\(token)/\(escRemote)/\(escaped)"
            return c.url
        }
    }

    // ---------------------------------------------------------------------
    // Connection handling. Runs entirely off the main actor — only static /
    // nonisolated methods to keep Sendable hassle minimal.
    // ---------------------------------------------------------------------

    private static func handle(connection: NWConnection) async {
        connection.start(queue: .global(qos: .userInitiated))
        defer { connection.cancel() }

        // Read until we have the request head (terminated by CRLF CRLF).
        var buf = Data()
        let headTerminator = Data("\r\n\r\n".utf8)
        while buf.range(of: headTerminator) == nil {
            do {
                let chunk = try await receive(connection)
                if chunk.isEmpty { return }
                buf.append(chunk)
                if buf.count > 64 * 1024 {
                    await sendStatus(connection, "413 Payload Too Large")
                    return
                }
            } catch {
                return
            }
        }

        guard let split = buf.range(of: headTerminator) else { return }
        let headData = buf.subdata(in: 0..<split.lowerBound)
        guard let head = String(data: headData, encoding: .utf8) else { return }
        await dispatch(head: head, connection: connection)
    }

    private static func receive(_ connection: NWConnection) async throws -> Data {
        try await withCheckedThrowingContinuation { cont in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { data, _, isComplete, error in
                if let error { cont.resume(throwing: error); return }
                if let data, !data.isEmpty { cont.resume(returning: data); return }
                if isComplete { cont.resume(returning: Data()); return }
                cont.resume(returning: Data())
            }
        }
    }

    private static func dispatch(head: String, connection: NWConnection) async {
        let lines = head.split(separator: "\r\n", omittingEmptySubsequences: false)
        guard let requestLine = lines.first else { return }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return }
        let method = String(parts[0])
        let target = String(parts[1])

        var rangeStart: Int64 = 0
        var rangeLength: Int64 = -1
        var hasRange = false
        for raw in lines.dropFirst() {
            let line = String(raw)
            guard line.lowercased().hasPrefix("range:") else { continue }
            let value = line.dropFirst("range:".count).trimmingCharacters(in: .whitespaces)
            guard value.hasPrefix("bytes=") else { continue }
            let spec = value.dropFirst("bytes=".count)
            let r = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
            guard let start = Int64(r[0]) else { continue }
            rangeStart = start
            if r.count == 2, let end = Int64(r[1]), end >= start {
                rangeLength = end - start + 1
            }
            hasRange = true
        }

        guard method == "GET" || method == "HEAD" else {
            await sendStatus(connection, "405 Method Not Allowed"); return
        }

        let pieces = target.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard pieces.count >= 4, pieces[0] == "v1", pieces[1] == "file" else {
            await sendStatus(connection, "404 Not Found"); return
        }

        // Validate token against the live server instance.
        let expectedToken = await MainActor.run { activeInstance?.token ?? "" }
        guard !expectedToken.isEmpty, pieces[2] == expectedToken else {
            await sendStatus(connection, "404 Not Found"); return
        }

        let remote = pieces[3].removingPercentEncoding ?? pieces[3]
        let path = pieces.dropFirst(4).joined(separator: "/").removingPercentEncoding ?? ""

        do {
            let entry = try await RcloneBridge.shared.stat(remote: remote, path: path)
            let length = rangeLength > 0 ? rangeLength : (entry.size - rangeStart)
            var header = "HTTP/1.1 \(hasRange ? "206 Partial Content" : "200 OK")\r\n"
            header += "Content-Type: application/octet-stream\r\n"
            header += "Accept-Ranges: bytes\r\n"
            header += "Content-Length: \(length)\r\n"
            if hasRange {
                header += "Content-Range: bytes \(rangeStart)-\(rangeStart + length - 1)/\(entry.size)\r\n"
            }
            header += "Connection: close\r\n\r\n"
            try await sendRaw(connection, Data(header.utf8))

            if method == "HEAD" { return }

            let stream = await RcloneBridge.shared.stream(
                remote: remote, path: path, offset: rangeStart, length: length
            )
            for try await chunk in stream {
                try await sendRaw(connection, chunk)
            }
        } catch {
            // Do NOT use error.localizedDescription or "\(error)" here. Swift's
            // Error.localizedDescription routes through `(self as NSError)`
            // and on iOS 26 that bridge crashes (EXC_BAD_ACCESS in objc_release
            // during the Task's autorelease pool drain) when applied to
            // gomobile-bridged errors. safeErrorMessage() pattern-matches the
            // concrete type and skips the bridge entirely.
            await sendStatus(connection, "500 Internal Server Error", body: safeErrorMessage(error))
        }
    }

    private static func sendStatus(_ connection: NWConnection, _ status: String, body: String = "") async {
        let bodyData = Data(body.utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n"
        try? await sendRaw(connection, Data(head.utf8))
        if !bodyData.isEmpty { try? await sendRaw(connection, bodyData) }
    }

    private static func sendRaw(_ connection: NWConnection, _ data: Data) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { cont.resume(throwing: error) }
                else { cont.resume() }
            })
        }
    }

    private static func makeToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}
