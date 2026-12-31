//
//  TCPForwarder.swift
//  Accepts connections on exactly one address and pipes them to a local port.
//
//  This is how the server becomes reachable inside the WireGuard tunnel while
//  llama-server itself stays on 127.0.0.1: nothing listens on the Wi-Fi
//  address, no firewall rule or admin password is needed, and the API key is
//  still checked by the server.
//
//  Plain BSD sockets on purpose: NWListener ignored the host in
//  requiredLocalEndpoint and bound every interface, which would have exposed
//  the server on Wi-Fi.
//

import Darwin
import Foundation

nonisolated final class TCPForwarder: @unchecked Sendable {
    enum Event: Sendable {
        case ready
        case failed(String)
    }

    private let lock = NSLock()
    private var listenSource: DispatchSourceRead?
    private var pairs: [ObjectIdentifier: SocketPair] = [:]
    // nil lets everyone in; the app always passes a set, only tests leave it open.
    private var allowedSources: Set<String>?

    /// Also ends the connections of every source that is no longer on the list: a device that was
    /// switched off must not keep sending requests over a connection it opened before.
    func setAllowedSources(_ sources: Set<String>?) {
        let revoked = lock.withLock {
            allowedSources = sources
            return pairs.values.filter { pair in sources.map { !$0.contains(pair.source) } ?? false }
        }
        revoked.forEach { $0.abort() }
    }

    private func admits(_ source: String) -> Bool {
        lock.withLock { allowedSources?.contains(source) ?? true }
    }

    func start(address: String, port: Int, targetPort: Int, onEvent: @escaping @Sendable (Event) -> Void) {
        stop()
        guard var local = Self.socketAddress(address, port: port) else {
            onEvent(.failed("Ungültige Adresse oder Port."))
            return
        }
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        guard listener >= 0 else {
            onEvent(.failed(Self.lastError()))
            return
        }
        var yes: Int32 = 1
        setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        let bound = withUnsafePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(listener, 16) == 0 else {
            let message = Self.lastError()
            close(listener)
            onEvent(.failed(message))
            return
        }
        _ = fcntl(listener, F_SETFL, fcntl(listener, F_GETFL) | O_NONBLOCK)

        let source = DispatchSource.makeReadSource(fileDescriptor: listener, queue: .global(qos: .userInitiated))
        source.setEventHandler { [weak self] in
            var peer = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            while case let client = withUnsafeMutablePointer(to: &peer, {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(listener, $0, &length) }
            }), client >= 0 {
                defer { length = socklen_t(MemoryLayout<sockaddr_in>.size) }
                let origin = Self.address(of: peer)
                guard let self, self.admits(origin) else {
                    close(client)
                    continue
                }
                self.forward(client, from: origin, to: targetPort)
            }
        }
        source.setCancelHandler { close(listener) }
        lock.withLock { listenSource = source }
        source.resume()
        onEvent(.ready)
    }

    func stop() {
        let (source, active) = lock.withLock {
            defer { listenSource = nil }
            return (listenSource, Array(pairs.values))
        }
        source?.cancel()
        active.forEach { $0.abort() }
    }

    private func forward(_ client: Int32, from origin: String, to port: Int) {
        let upstream = socket(AF_INET, SOCK_STREAM, 0)
        guard upstream >= 0, var target = Self.socketAddress("127.0.0.1", port: port),
              withUnsafePointer(to: &target, {
                  $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(upstream, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
              }) == 0 else {
            close(client)
            if upstream >= 0 { close(upstream) }
            return
        }
        // Accepted sockets inherit O_NONBLOCK on macOS; the pumps want blocking reads.
        _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK)
        var yes: Int32 = 1
        for fd in [client, upstream] {
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        }

        let pair = SocketPair(client: client, upstream: upstream, source: origin)
        let key = ObjectIdentifier(pair)
        pair.onClose = { [weak self] in _ = self?.lock.withLock { self?.pairs.removeValue(forKey: key) } }
        lock.withLock { pairs[key] = pair }
        pair.run()
    }

    private static func socketAddress(_ address: String, port: Int) -> sockaddr_in? {
        guard (1...65_535).contains(port) else { return nil }
        var result = sockaddr_in()
        result.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        result.sin_family = sa_family_t(AF_INET)
        result.sin_port = in_port_t(UInt16(port).bigEndian)
        return inet_pton(AF_INET, address, &result.sin_addr) == 1 ? result : nil
    }

    private static func lastError() -> String { String(cString: strerror(errno)) }

    private static func address(of peer: sockaddr_in) -> String {
        var address = peer.sin_addr
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &address, &buffer, socklen_t(buffer.count)) != nil else { return "" }
        return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }
}

// One forwarded connection: two blocking pumps, one per direction.
// Byte for byte, so server-sent events arrive as they are produced.
nonisolated private final class SocketPair: @unchecked Sendable {
    private let client: Int32
    private let upstream: Int32
    /// The address the connection came from.
    let source: String
    private let lock = NSLock()
    private var finishedPumps = 0
    var onClose: (() -> Void)?

    init(client: Int32, upstream: Int32, source: String) {
        self.client = client
        self.upstream = upstream
        self.source = source
    }

    func run() {
        Thread { self.pump(from: self.client, to: self.upstream) }.start()
        Thread { self.pump(from: self.upstream, to: self.client) }.start()
    }

    // Wakes both pumps; the descriptors close once both have returned, never under a running read.
    func abort() {
        shutdown(client, SHUT_RDWR)
        shutdown(upstream, SHUT_RDWR)
    }

    private func pump(from source: Int32, to destination: Int32) {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        transfer: while true {
            let count = read(source, &buffer, buffer.count)
            guard count > 0 else { break }
            var offset = 0
            while offset < count {
                let written = buffer.withUnsafeBytes { write(destination, $0.baseAddress! + offset, count - offset) }
                guard written > 0 else {
                    abort()
                    break transfer
                }
                offset += written
            }
        }
        shutdown(destination, SHUT_WR)
        let isLast = lock.withLock {
            finishedPumps += 1
            return finishedPumps == 2
        }
        if isLast {
            close(client)
            close(upstream)
            onClose?()
        }
    }
}
