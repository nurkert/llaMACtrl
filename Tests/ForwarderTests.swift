//
//  ForwarderTests.swift
//  Real HTTP through TCPForwarder, with a throwaway python server behind it.
//

import Foundation
import Testing

@Suite(.serialized) struct ForwarderTests {
    private static func freePort() -> Int { Int.random(in: 20_000...40_000) }

    private static func ready(_ port: Int, attempts: Int = 50) async -> Bool {
        for _ in 0..<attempts {
            if (try? await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/")!)) != nil { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    @Test func `requests and large responses pass through unchanged`() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "forwarder-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let payload = Data((0..<2_000_000).map { UInt8($0 % 251) })
        try payload.write(to: directory.appending(path: "big.bin"))

        let backendPort = Self.freePort(), frontPort = backendPort + 1
        let server = Process()
        server.executableURL = URL(filePath: "/usr/bin/python3")
        server.arguments = ["-m", "http.server", String(backendPort), "--bind", "127.0.0.1"]
        server.currentDirectoryURL = directory
        server.standardOutput = FileHandle(forWritingAtPath: "/dev/null")
        server.standardError = FileHandle(forWritingAtPath: "/dev/null")
        try server.run()
        defer { server.terminate() }
        try #require(await Self.ready(backendPort))

        let forwarder = TCPForwarder()
        forwarder.start(address: "127.0.0.1", port: frontPort, targetPort: backendPort) { _ in }
        defer { forwarder.stop() }
        try #require(await Self.ready(frontPort))

        for _ in 0..<3 {
            let (data, response) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(frontPort)/big.bin")!)
            #expect((response as? HTTPURLResponse)?.statusCode == 200)
            #expect(data == payload)
        }
    }

    // Regression: NWListener bound every interface despite a fixed host.
    @Test func `the forwarder answers only on its own address`() async throws {
        let otherAddress = try #require(Self.nonLoopbackAddress(), "Kein zweites Interface zum Prüfen")
        let backendPort = Self.freePort(), frontPort = backendPort + 1
        let forwarder = TCPForwarder()
        forwarder.start(address: "127.0.0.1", port: frontPort, targetPort: backendPort) { _ in }
        defer { forwarder.stop() }

        #expect(Self.canConnect("127.0.0.1", port: frontPort))
        #expect(!Self.canConnect(otherAddress, port: frontPort))
    }

    @Test func `sources outside the allow list are cut off before reaching the server`() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "forwarder-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let backendPort = Self.freePort(), frontPort = backendPort + 1
        let server = Process()
        server.executableURL = URL(filePath: "/usr/bin/python3")
        server.arguments = ["-m", "http.server", String(backendPort), "--bind", "127.0.0.1"]
        server.currentDirectoryURL = directory
        server.standardOutput = FileHandle(forWritingAtPath: "/dev/null")
        server.standardError = FileHandle(forWritingAtPath: "/dev/null")
        try server.run()
        defer { server.terminate() }
        try #require(await Self.ready(backendPort))

        let forwarder = TCPForwarder()
        forwarder.setAllowedSources(["10.0.0.2"])
        forwarder.start(address: "127.0.0.1", port: frontPort, targetPort: backendPort) { _ in }
        defer { forwarder.stop() }
        try await Task.sleep(for: .milliseconds(200))
        #expect(!(await Self.ready(frontPort, attempts: 3)))

        forwarder.setAllowedSources(["127.0.0.1"])
        #expect(await Self.ready(frontPort))
    }

    @Test func `stopping releases the port`() {
        let port = Self.freePort()
        let forwarder = TCPForwarder()
        forwarder.start(address: "127.0.0.1", port: port, targetPort: 1) { _ in }
        forwarder.stop()
        Thread.sleep(forTimeInterval: 0.2)
        #expect(!Self.canConnect("127.0.0.1", port: port))
    }

    private static func canConnect(_ address: String, port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var target = sockaddr_in()
        target.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        target.sin_family = sa_family_t(AF_INET)
        target.sin_port = in_port_t(UInt16(port).bigEndian)
        inet_pton(AF_INET, address, &target.sin_addr)
        return withUnsafePointer(to: &target) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        } == 0
    }

    private static func nonLoopbackAddress() -> String? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let address = pointer.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            let ip = host.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            if !ip.hasPrefix("127.") { return ip }
        }
        return nil
    }

    @Test func `an address this Mac does not have is reported, not ignored`() async throws {
        let failed = await withCheckedContinuation { continuation in
            let forwarder = TCPForwarder()
            let once = OnceFlag()
            forwarder.start(address: "203.0.113.7", port: Self.freePort(), targetPort: 1) { event in
                if case .failed = event, once.claim() { continuation.resume(returning: true) }
                if case .ready = event, once.claim() { continuation.resume(returning: false) }
            }
        }
        #expect(failed)
    }
}

nonisolated private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.withLock {
            defer { claimed = true }
            return !claimed
        }
    }
}
