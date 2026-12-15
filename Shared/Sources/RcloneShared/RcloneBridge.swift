import Foundation
import Rclone

// gomobile generates plain C functions (FOUNDATION_EXPORT), not Obj-C
// selectors, so Swift does NOT auto-bridge their trailing NSError** into the
// `throws` convention. Every call has to pass `&nsError` explicitly and we
// raise an exception ourselves if it's set.
//
// To regenerate the function inventory, read:
//   Frameworks/Rclone.xcframework/ios-*/Rclone.framework/Headers/Bridge.objc.h
//
// If the Go package is renamed, every Bridge* symbol below moves to the new
// prefix. No other Swift file touches these symbols.

/// Single point of entry into the embedded rclone runtime. gomobile is not
/// reentrant for our use cases (config edits, handle map), so we serialize
/// every call through this actor.
///
/// The actor is pinned to a private `DispatchSerialQueue` executor so its
/// methods never run on Swift Concurrency's cooperative pool. iOS 26's
/// cooperative-pool autorelease-pool drain crashes on Obj-C objects
/// returned by the gomobile bridge — backing buffers managed by Go's GC.
/// Running on a normal DispatchQueue isolates us from that drain bug; the
/// queue's per-job autorelease handling is the classic Foundation one and
/// works fine with gomobile.
public actor RcloneBridge {
    public static let shared = RcloneBridge()

    private let bridgeQueue: DispatchSerialQueue = DispatchSerialQueue(label: "com.miklos-szel.rclone-anywhere.bridge")

    public nonisolated var unownedExecutor: UnownedSerialExecutor {
        bridgeQueue.asUnownedSerialExecutor()
    }

    private var loadedPath: String?

    private init() {}

    // ---------------------------------------------------------------------
    // Config
    // ---------------------------------------------------------------------

    public func loadConfig(at fileURL: URL) throws {
        try call { BridgeLoadConfig(fileURL.path, $0) }
        loadedPath = fileURL.path
    }

    public func saveConfig() throws {
        try call { BridgeSaveConfig($0) }
    }

    public func listRemotes() throws -> [RemoteSummary] {
        let json = try callString { BridgeListRemotes($0) }
        return try decode([RemoteSummary].self, from: json)
    }

    public func remoteParams(_ name: String) throws -> [String: String] {
        let json = try callString { BridgeGetRemoteParams(name, $0) }
        return try decode([String: String].self, from: json)
    }

    public func setRemote(_ name: String, params: [String: String]) throws {
        let data = try JSONEncoder().encode(params)
        let json = String(data: data, encoding: .utf8) ?? "{}"
        try call { BridgeSetRemote(name, json, $0) }
    }

    public func deleteRemote(_ name: String) throws {
        try call { BridgeDeleteRemote(name, $0) }
    }

    public func obscure(_ plaintext: String) throws -> String {
        try callString { BridgeObscure(plaintext, $0) }
    }

    public func reveal(_ obscured: String) throws -> String {
        try callString { BridgeReveal(obscured, $0) }
    }

    public var isLoaded: Bool { loadedPath != nil }

    // ---------------------------------------------------------------------
    // Listing
    // ---------------------------------------------------------------------

    public func list(remote: String, path: String) throws -> [FileEntry] {
        let json = try callString { BridgeList(remote, path, $0) }
        return try decode([FileEntry].self, from: json)
    }

    public func stat(remote: String, path: String) throws -> FileEntry {
        let json = try callString { BridgeStat(remote, path, $0) }
        return try decode(FileEntry.self, from: json)
    }

    // ---------------------------------------------------------------------
    // Zero-leak disk downloads
    // ---------------------------------------------------------------------

    public func startDownload(remote: String, path: String, to destURL: URL) throws -> Int64 {
        var jobID: Int64 = 0
        var err: NSError?
        BridgeStartDownload(remote, path, destURL.path, &jobID, &err)
        try retainBridgeOutputAndThrowIfNeeded(err)
        return jobID
    }

    /// Returns bytes written so far (>= 0) while active, or -1 when finished.
    public func downloadProgress(_ id: Int64) throws -> Int64 {
        var written: Int64 = 0
        var err: NSError?
        BridgeDownloadProgress(id, &written, &err)
        try retainBridgeOutputAndThrowIfNeeded(err)
        return written
    }

    public func cancelDownload(_ id: Int64) {
        BridgeCancelDownload(id)
    }

    // ---------------------------------------------------------------------
    // Zero-leak loopback HTTP server
    // ---------------------------------------------------------------------

    public func startHTTPServer(token: String) throws -> UInt16 {
        var rawPort: Int64 = 0
        var err: NSError?
        BridgeStartHTTPServer(token, &rawPort, &err)
        try retainBridgeOutputAndThrowIfNeeded(err)
        guard let port = UInt16(exactly: rawPort), port > 0 else {
            throw RcloneError.underlying("invalid HTTP server port \(rawPort)")
        }
        return port
    }

    public func stopHTTPServer() {
        var err: NSError?
        BridgeStopHTTPServer(&err)
        if let err { _ = Unmanaged.passRetained(err) }
    }

    // ---------------------------------------------------------------------
    // Streaming reads (legacy handle API)
    // ---------------------------------------------------------------------

    /// Opens a range on `remote:path`. Returns an opaque handle; caller must
    /// `close(handle)` once Read returns EOF or on error.
    public func openRange(remote: String, path: String, offset: Int64 = 0, length: Int64 = -1) throws -> Int64 {
        var handle: Int64 = 0
        var err: NSError?
        BridgeOpenRange(remote, path, offset, length, &handle, &err)
        try retainBridgeOutputAndThrowIfNeeded(err)
        return handle
    }

    /// Returns up to `max` bytes from the handle. Empty Data signals EOF.
    public func read(_ handle: Int64, max: Int) throws -> Data {
        var err: NSError?
        let nsData = BridgeRead(handle, max, &err)
        try retainBridgeOutputAndThrowIfNeeded(err)
        guard let nsData = nsData as NSData? else { return Data() }
        // Permanently retain the gomobile NSData so its dealloc never
        // runs (gomobile dealloc + autorelease pool drain == EXC_BAD_ACCESS
        // on iOS 26 regardless of which thread we run on). Then copy the
        // bytes into Swift-owned Data; the leaked NSData stays alive but
        // we never look at it again.
        _ = Unmanaged.passRetained(nsData)
        var copy = Data(count: nsData.length)
        copy.withUnsafeMutableBytes { dest in
            if let base = dest.baseAddress, nsData.length > 0 {
                nsData.getBytes(base, length: nsData.length)
            }
        }
        return copy
    }

    public func close(_ handle: Int64) {
        var err: NSError?
        BridgeClose(handle, &err)
        if let err { _ = Unmanaged.passRetained(err) }
    }

    // ---------------------------------------------------------------------
    // helpers
    // ---------------------------------------------------------------------

    /// gomobile returns Obj-C objects (NSString / NSData / NSError) whose
    /// backing storage is owned by the Go runtime. When ARC eventually
    /// releases them — at autorelease pool drain time — the dealloc paths
    /// touch Go memory that has been moved or freed by Go's GC, and the
    /// process crashes (EXC_BAD_ACCESS in objc_release).
    ///
    /// Workaround: never let those objects deallocate. `passRetained` bumps
    /// the refcount past what ARC will ever release.
    private func retainBridgeOutputAndThrowIfNeeded(_ err: NSError?) throws {
        if let err {
            _ = Unmanaged.passRetained(err)
            throw RcloneError.underlying("rclone bridge error code \(err.code)")
        }
    }

    private func call(_ body: (NSErrorPointer) -> Void) throws {
        var err: NSError?
        withUnsafeMutablePointer(to: &err) { ptr in
            body(AutoreleasingUnsafeMutablePointer(ptr))
        }
        try retainBridgeOutputAndThrowIfNeeded(err)
    }

    private func callString(_ body: (NSErrorPointer) -> String) throws -> String {
        var err: NSError?
        let result = withUnsafeMutablePointer(to: &err) { ptr in
            body(AutoreleasingUnsafeMutablePointer(ptr))
        }
        try retainBridgeOutputAndThrowIfNeeded(err)
        _ = Unmanaged.passRetained(result as NSString)
        return String(result)
    }

    private func decode<T: Decodable>(_ type: T.Type, from json: String) throws -> T {
        guard let data = json.data(using: .utf8) else {
            throw RcloneError.decoding("not utf-8")
        }
        return try JSONDecoder().decode(type, from: data)
    }
}

public extension RcloneBridge {
    /// Downloads `remote:path` directly to `destURL` inside Go (zero NSData
    /// allocations across gomobile) while reporting throttled progress.
    func downloadFile(
        remote: String,
        path: String,
        to destURL: URL,
        totalSize: Int64,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let jobID = try startDownload(remote: remote, path: path, to: destURL)
        if Task.isCancelled {
            cancelDownload(jobID)
            throw CancellationError()
        }
        try await withTaskCancellationHandler {
            var lastReported = -1.0
            while true {
                try Task.checkCancellation()
                let written = try downloadProgress(jobID)
                if written < 0 {
                    onProgress(1.0)
                    return
                }
                if totalSize > 0 {
                    let fraction = min(1.0, max(0.0, Double(written) / Double(totalSize)))
                    if fraction - lastReported >= 0.01 || lastReported < 0 {
                        lastReported = fraction
                        onProgress(fraction)
                    }
                }
                try await Task.sleep(for: .milliseconds(100))
            }
        } onCancel: {
            Task { await self.cancelDownload(jobID) }
        }
    }

    /// AsyncSequence of Data chunks. Caller is responsible for early
    /// cancellation; the underlying handle is closed automatically when the
    /// iterator is deinitialized or completes.
    func stream(
        remote: String,
        path: String,
        offset: Int64 = 0,
        length: Int64 = -1,
        chunkSize: Int = 256 * 1024
    ) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let handle: Int64
                do {
                    handle = try await self.openRange(
                        remote: remote, path: path, offset: offset, length: length
                    )
                } catch {
                    continuation.finish(throwing: error)
                    return
                }
                defer { Task { await self.close(handle) } }
                do {
                    while !Task.isCancelled {
                        let chunk = try await self.read(handle, max: chunkSize)
                        if chunk.isEmpty {
                            continuation.finish()
                            return
                        }
                        continuation.yield(chunk)
                    }
                    continuation.finish(throwing: CancellationError())
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
