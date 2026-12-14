import Foundation
import LodestarCore
import Synchronization

public final class ControlSocket: Sendable {
    public static var defaultPath: URL {
        Paths.data.appendingPathComponent("control.sock")
    }

    private let path: URL

    private let claimWait: TimeInterval

    public init(path: URL = ControlSocket.defaultPath, claimWait: TimeInterval = 1) {
        self.path = path
        self.claimWait = claimWait
    }

    private static let maxRequest = 64 * 1024
    private static let readTimeout: Int = 2

    private struct Shared {
        var verb: MainQueueOnly<([String]) -> [String: Any]>?
        var later: MainQueueOnly<Later>?
        var listener: Int32 = -1
        var source: DispatchSourceRead?
    }

    private let shared = Mutex(Shared())

    public var handle: (([String]) -> [String: Any])? {
        get { shared.withLock { $0.verb }?.value }
        set { shared.withLock { $0.verb = newValue.map { MainQueueOnly(value: $0) } } }
    }

    public typealias Later = ([String], @escaping ([String: Any]) -> Void) -> Bool
    public var handleLater: Later? {
        get { shared.withLock { $0.later }?.value }
        set { shared.withLock { $0.later = newValue.map { MainQueueOnly(value: $0) } } }
    }

    private var listener: Int32 {
        get { shared.withLock { $0.listener } }
        set { shared.withLock { $0.listener = newValue } }
    }

    private var source: DispatchSourceRead? {
        get { shared.withLock { $0.source } }
        set { shared.withLock { $0.source = newValue } }
    }

    private let queue = DispatchQueue(label: "lodestar.control")

    public var isListening: Bool {
        listener >= 0
    }

    public func start() {
        let path = path.path
        if !Self.claim(path, waiting: claimWait) {
            Log.error("control", ["socket": "another instance is listening on \(path) — left alone, no control socket here"])
            return
        }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard path.utf8.count < capacity else {
            Log.error("control", ["socket": "path too long for a unix socket"])
            return
        }
        _ = withUnsafeMutablePointer(to: &address.sun_path) { field in
            field.withMemoryRebound(to: CChar.self, capacity: capacity) { buffer in
                strncpy(buffer, path, capacity - 1)
            }
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            Log.error("control", ["socket": "could not open (\(errno))"])
            return
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) }
        }
        guard bound == 0 else {
            Log.error("control", ["socket": "could not bind (\(errno))"])
            close(fd)
            return
        }
        chmod(path, 0o600)
        guard listen(fd, 8) == 0 else {
            Log.error("control", ["socket": "could not listen (\(errno))"])
            close(fd)
            unlink(path)
            return
        }
        listener = fd
        let reader = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        reader.setEventHandler { [weak self] in self?.serveOne() }
        reader.setCancelHandler { close(fd) }
        reader.resume()
        source = reader
        Log.info("control", ["socket": path])
    }

    public func stop() {
        source?.cancel()
        source = nil
        if listener >= 0 {
            unlink(path.path)
        }
        listener = -1
    }

    static func claim(_ path: String, waiting: TimeInterval) -> Bool {
        let deadline = ContinuousClock.now + .seconds(waiting)
        while isListening(at: path) {
            guard ContinuousClock.now < deadline else { return false }
            Thread.sleep(forTimeInterval: 0.05)
        }
        unlink(path)
        return true
    }

    /// A probe that connects and hangs up can raise SIGPIPE in the listener, so it sends a verbless request and waits.
    private static func isListening(at path: String) -> Bool {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard path.utf8.count < capacity else { return false }
        _ = withUnsafeMutablePointer(to: &address.sun_path) { field in
            field.withMemoryRebound(to: CChar.self, capacity: capacity) { buffer in
                strncpy(buffer, path, capacity - 1)
            }
        }
        var node = stat()
        guard lstat(path, &node) == 0, node.st_mode & S_IFMT == S_IFSOCK else { return false }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var noSignal: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, size) }
        }
        guard result == 0 else {
            return errno != ECONNREFUSED && errno != ENOENT
        }
        let request = Array("{\"args\":[]}\n".utf8)
        guard send(fd, request, request.count, 0) == request.count else { return true }
        var ready = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        _ = poll(&ready, 1, probeWait)
        var buffer = [UInt8](repeating: 0, count: 256)
        _ = read(fd, &buffer, buffer.count)
        return true
    }

    static var probeWait: Int32 {
        get { probeWaitMilliseconds.withLock { $0 } }
        set { probeWaitMilliseconds.withLock { $0 = newValue } }
    }

    private static let probeWaitMilliseconds = Mutex<Int32>(1000)

    private func serveOne() {
        let client = accept(listener, nil, nil)
        guard client >= 0 else { return }
        var timeout = timeval(tv_sec: Self.readTimeout, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout,
                   socklen_t(MemoryLayout<timeval>.size))
        // A write to a closed socket raises SIGPIPE, which ends the process; a peer that refuses SO_NOSIGPIPE is dropped.
        var noSignal: Int32 = 1
        guard setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSignal,
                         socklen_t(MemoryLayout<Int32>.size)) == 0
        else {
            close(client)
            return
        }

        var request = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while request.count < Self.maxRequest {
            let read = Darwin.read(client, &buffer, buffer.count)
            guard read > 0 else { break }
            request.append(contentsOf: buffer[0 ..< read])
            if request.last == 0x0A {
                break
            }
        }

        guard let arguments = Self.arguments(from: request) else {
            reply(Self.encode(["ok": false, "error": "could not read the request"]), to: client)
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else {
                close(client)
                return
            }
            let once = Mutex(false)
            let taken = handleLater?(arguments) { [weak self] answer in
                guard once.withLock({ done in defer { done = true }; return !done }) else { return }
                guard let self else {
                    close(client)
                    return
                }
                let bytes = Self.encode(answer)
                queue.async { self.reply(bytes, to: client) }
            } ?? false
            if taken {
                return
            }
            let answer = handle?(arguments)
                ?? ["ok": false, "error": "lodestar is still starting up"]
            let bytes = Self.encode(answer)
            queue.async { self.reply(bytes, to: client) }
        }
    }

    public static func arguments(from request: Data) -> [String]? {
        guard !request.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: request),
              let envelope = object as? [String: Any],
              let arguments = envelope["args"] as? [String] else { return nil }
        return arguments
    }

    private static func encode(_ answer: [String: Any]) -> Data? {
        guard var data = try? JSONSerialization.data(withJSONObject: answer,
                                                     options: [.sortedKeys])
        else {
            return nil
        }
        data.append(0x0A)
        return data
    }

    private func reply(_ data: Data?, to client: Int32) {
        defer { close(client) }
        guard let data else { return }
        data.withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                let wrote = send(client, raw.baseAddress!.advanced(by: sent),
                                 raw.count - sent, 0)
                guard wrote > 0 else { return }
                sent += wrote
            }
        }
    }

    public static func ask(_ arguments: [String], at path: URL = defaultPath,
                           timeout: Int = 15) -> [String: Any]?
    {
        let path = path.path
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard path.utf8.count < capacity else { return nil }
        _ = withUnsafeMutablePointer(to: &address.sun_path) { field in
            field.withMemoryRebound(to: CChar.self, capacity: capacity) { buffer in
                strncpy(buffer, path, capacity - 1)
            }
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let joined = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, size) }
        }
        guard joined == 0 else { return nil }
        var window = timeval(tv_sec: timeout, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &window,
                   socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &window,
                   socklen_t(MemoryLayout<timeval>.size))
        var noSignal: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal,
                   socklen_t(MemoryLayout<Int32>.size))

        guard var request = try? JSONSerialization.data(
            withJSONObject: ["args": arguments],
        ) else { return nil }
        request.append(0x0A)
        let written = request.withUnsafeBytes { raw -> Int in
            var sent = 0
            while sent < raw.count {
                let wrote = send(fd, raw.baseAddress!.advanced(by: sent),
                                 raw.count - sent, 0)
                guard wrote > 0 else { return sent }
                sent += wrote
            }
            return sent
        }
        guard written == request.count else { return nil }

        var response = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let read = Darwin.read(fd, &buffer, buffer.count)
            guard read > 0 else { break }
            response.append(contentsOf: buffer[0 ..< read])
            if response.last == 0x0A {
                break
            }
        }
        guard let object = try? JSONSerialization.jsonObject(with: response) else { return nil }
        return object as? [String: Any]
    }
}
