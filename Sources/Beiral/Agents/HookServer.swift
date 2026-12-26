import Foundation
import Darwin

/// HTTP request received from the hook script (`POST /hook/<agente>[/<evento>]` with event JSON in the body).
struct HookRequest: Sendable {
    let agent: String
    var event: String? = nil
    let body: Data
    var terminal: TerminalRef? = nil
}

/// A pending response to a request. Can be sent now or later (approvals wait for the user to click).
final class HookResponder: @unchecked Sendable {
    private let lock = NSLock()
    private var fd: Int32
    private var source: DispatchSourceRead?
    private var onClose: (@Sendable () -> Void)?

    fileprivate init(fd: Int32) { self.fd = fd }

    fileprivate func attach(source: DispatchSourceRead) { lock.lock(); self.source = source; lock.unlock() }

    /// Called when the client gives up (Claude/Codex received a reply in the terminal and killed the hook).
    func whenClosed(_ block: @escaping @Sendable () -> Void) {
        lock.lock()
        let closed = fd < 0
        if !closed { onClose = block }
        lock.unlock()
        if closed { block() }
    }

    fileprivate func peerClosed() {
        lock.lock()
        let cb = onClose
        let wasOpen = fd >= 0
        onClose = nil
        lock.unlock()
        if wasOpen { close(); cb?() }
    }

    /// Sends the body (empty = no decision) and closes. Only the first call takes effect.
    func send(_ body: Data = Data()) {
        lock.lock()
        let fd = self.fd
        self.fd = -1
        let src = source
        source = nil
        onClose = nil
        lock.unlock()
        guard fd >= 0 else { return }
        var head = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".data(using: .utf8)!
        head.append(body)
        head.withUnsafeBytes { raw in
            var off = 0
            while off < raw.count {
                let n = write(fd, raw.baseAddress!.advanced(by: off), raw.count - off)
                if n > 0 { off += n; continue }
                // Buffer full (8 KB): the socket is nonblocking, so wait for the client to read the rest.
                guard n < 0, errno == EAGAIN || errno == EINTR else { break }
                var ready = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                if poll(&ready, 1, 2000) == 0 { break }
            }
        }
        Self.release(fd, src)
    }

    /// Close the fd in the source's cancel handler, never earlier: the handler may be reading while the number is
    /// reused.
    private static func release(_ fd: Int32, _ src: DispatchSourceRead?) {
        if let src { src.cancel() } else { Darwin.close(fd) }
    }

    private func close() {
        lock.lock()
        let fd = self.fd
        self.fd = -1
        let src = source
        source = nil
        lock.unlock()
        if fd >= 0 { Self.release(fd, src) }
    }
}

/// Minimal HTTP server on a Unix socket (accessible only to the user, permissions 0600).
final class HookServer: @unchecked Sendable {
    let path: String
    private let queue = DispatchQueue(label: "beiral.hookserver")
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private let handler: @Sendable (HookRequest, HookResponder) -> Void

    init(path: String, handler: @escaping @Sendable (HookRequest, HookResponder) -> Void) {
        self.path = path
        self.handler = handler
    }

    var isRunning: Bool { queue.sync { listenFD >= 0 } }

    @discardableResult
    func start() -> Bool {
        queue.sync {
            guard listenFD < 0 else { return true }
            let dir = (path as NSString).deletingLastPathComponent
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            // Another instance is already listening on this socket: leave it alone (hooks keep going to that instance).
            if Self.someoneListening(path) { return false }
            unlink(path)
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { return false }
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            let bytes = Array(path.utf8)
            guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { Darwin.close(fd); return false }
            withUnsafeMutableBytes(of: &addr.sun_path) { buf in
                for (i, b) in bytes.enumerated() { buf[i] = b }
                buf[bytes.count] = 0
            }
            let len = socklen_t(MemoryLayout<sockaddr_un>.size)
            let ok = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) }
            }
            guard ok == 0, listen(fd, 16) == 0 else { Darwin.close(fd); return false }
            chmod(path, 0o600)
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
            listenFD = fd
            let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            src.setEventHandler { [weak self] in self?.acceptAll() }
            src.resume()
            acceptSource = src
            return true
        }
    }

    private static func someoneListening(_ path: String) -> Bool {
        guard FileManager.default.fileExists(atPath: path) else { return false }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return false }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, b) in bytes.enumerated() { buf[i] = b }
            buf[bytes.count] = 0
        }
        let len = socklen_t(MemoryLayout<sockaddr_un>.size)
        return withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, len) }
        } == 0
    }

    func stop() {
        queue.sync {
            acceptSource?.cancel()
            acceptSource = nil
            if listenFD >= 0 { Darwin.close(listenFD); listenFD = -1; unlink(path) }
        }
    }

    private func acceptAll() {
        while true {
            let c = accept(listenFD, nil, nil)
            if c < 0 { return }
            var one: Int32 = 1
            setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            _ = fcntl(c, F_SETFL, fcntl(c, F_GETFL) | O_NONBLOCK)
            serve(c)
        }
    }

    /// Read the request; after the full body arrives, keep watching only to detect the client disconnecting.
    private func serve(_ fd: Int32) {
        let responder = HookResponder(fd: fd)
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        src.setCancelHandler { Darwin.close(fd) }
        responder.attach(source: src)
        var buffer = Data()
        var delivered = false
        let handler = self.handler
        // Do not leave connections hanging if they never complete a request (each uses a descriptor).
        queue.asyncAfter(deadline: .now() + 10) { if !delivered { responder.send() } }
        src.setEventHandler {
            var chunk = [UInt8](repeating: 0, count: 65536)
            while true {
                let n = read(fd, &chunk, chunk.count)
                if n > 0 {
                    if !delivered { buffer.append(chunk, count: n) }
                } else if n == 0 {
                    responder.peerClosed()
                    return
                } else if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR {
                    break
                } else {
                    responder.peerClosed()  // ECONNRESET etc.: without this, the source would stay readable and the handler would spin
                    return
                }
            }
            guard !delivered, let req = Self.parse(buffer) else {
                // Request too incomplete (8 MB limit) or invalid data.
                if buffer.count > 8_000_000 { responder.send() }
                return
            }
            delivered = true
            buffer = Data()
            handler(req, responder)
        }
        src.resume()
    }

    /// Returns the request once the headers and body (Content-Length) have arrived in full.
    static func parse(_ data: Data) -> HookRequest? {
        guard let sep = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: data[data.startIndex..<sep.lowerBound], as: UTF8.self)
        let lines = head.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ")
        guard parts.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for l in lines.dropFirst() {
            let kv = l.split(separator: ":", maxSplits: 1)
            if kv.count == 2 { headers[kv[0].lowercased()] = kv[1].trimmingCharacters(in: .whitespaces) }
        }
        let length = headers["content-length"].flatMap { Int($0) } ?? 0
        // A negative Content-Length would produce a reversed range (fatal error); oversized bodies are never delivered.
        guard length >= 0, length <= 8_000_000 else { return nil }
        let bodyStart = sep.upperBound
        guard data.count - (bodyStart - data.startIndex) >= length else { return nil }
        let body = data[bodyStart..<(bodyStart + length)]
        let path = parts[1].split(separator: "/").map(String.init)
        guard path.count >= 2, path[0] == "hook" else { return HookRequest(agent: "", body: Data(body)) }
        return HookRequest(agent: path[1], event: path.count > 2 ? path[2] : nil, body: Data(body), terminal: TerminalRef(headers: headers))
    }
}
