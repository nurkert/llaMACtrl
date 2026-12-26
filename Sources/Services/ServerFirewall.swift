//
//  ServerFirewall.swift
//  Reads and changes the ufw forwarding rules on the WireGuard server over SSH.
//
//  Every rule this app writes is limited to one source, the Mac's tunnel address
//  and the server port, and carries the comment "llama-control" so it can be
//  found again. Rules written by hand are never touched.
//

import Foundation

nonisolated enum ServerFirewall {
    static let interface = "wg0"
    static let marker = "llama-control"

    struct Snapshot: Sendable {
        let status: String
        let peers: [String]
    }

    @concurrent
    static func fetch(host: String) async throws -> Snapshot {
        let output = try await ssh(host, "sudo -n ufw status; echo ---PEERS---; sudo -n wg show \(interface) allowed-ips")
        let parts = output.components(separatedBy: "---PEERS---")
        let peers = (parts.count > 1 ? parts[1] : "")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { $0.hasSuffix("/32") }
            .map { String($0.dropLast(3)) }
            .filter(IPv4.isValid)
        return Snapshot(status: parts[0], peers: peers)
    }

    @concurrent
    static func allow(_ device: TunnelDevice, target: String, port: Int, host: String) async throws {
        _ = try await ssh(host, try allowCommand(device, target: target, port: port))
    }

    @concurrent
    static func revoke(_ device: TunnelDevice, target: String, port: Int, host: String) async throws {
        _ = try await ssh(host, try revokeCommand(device, target: target, port: port))
    }

    /// Shown to the user as a fallback when SSH is not possible.
    static func allowCommand(_ device: TunnelDevice, target: String, port: Int) throws -> String {
        try validate(device.ip, target, port)
        let label = device.name.filter { $0.isASCII && ($0.isLetter || $0.isNumber || " -_.".contains($0)) }.prefix(40)
        return "sudo -n ufw route allow in on \(interface) out on \(interface) from \(device.ip) to \(target) port \(port) proto tcp comment '\(marker): \(label)'"
    }

    // Deletes only numbered rules carrying our marker for exactly this source, highest number first.
    static func revokeCommand(_ device: TunnelDevice, target: String, port: Int) throws -> String {
        try validate(device.ip, target, port)
        return """
        for n in $(sudo -n ufw status numbered | grep -F '# \(marker)' | grep -F ' \(device.ip) on \(interface)' \
        | grep -F '\(target) \(port)/tcp' | sed -E 's/^\\[ *([0-9]+)\\].*/\\1/' | sort -rn); do sudo -n ufw --force delete $n; done
        """
    }

    private static func validate(_ source: String, _ target: String, _ port: Int) throws {
        guard IPv4.isValid(source), IPv4.isValid(target), (1...65_535).contains(port) else {
            throw AppError.server("Ungültige Adresse oder Port.")
        }
    }

    private static func ssh(_ host: String, _ command: String) async throws -> String {
        guard SSHConfig.isSafeHost(host) else { throw AppError.server("Ungültiger SSH-Host „\(host)“.") }
        let process = Process()
        let output = Pipe(), errors = Pipe()
        process.executableURL = URL(filePath: "/usr/bin/ssh")
        process.arguments = ["-n", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "--", host, command]
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle(forReadingAtPath: "/dev/null")
        try process.run()

        // Drain while ssh runs: left unread, its output stalls in the pipe and ssh spins forever.
        let pid = process.processIdentifier
        let watchdog = Task.detached {
            try? await Task.sleep(for: .seconds(30))
            if !Task.isCancelled { kill(pid, SIGTERM) }
        }
        async let stdout = drain(output.fileHandleForReading)
        async let stderr = drain(errors.fileHandleForReading)
        let (outData, errData) = await (stdout, stderr)
        watchdog.cancel()
        process.waitUntilExit()
        let status = process.terminationStatus

        let text = String(decoding: outData, as: UTF8.self)
        guard status == 0 else {
            let message = String(decoding: errData, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if message.contains("sudo") { throw AppError.server("Auf \(host) fehlt sudo ohne Passwort für ufw.") }
            throw AppError.server(message.isEmpty ? "SSH zu \(host) ist fehlgeschlagen (Status \(status))." : message)
        }
        return text
    }

    @concurrent
    private static func drain(_ handle: FileHandle) async -> Data {
        handle.readDataToEndOfFile()
    }
}
