//
//  TunnelAccess.swift
//  Who may reach the server through WireGuard, and what the server firewall says about it.
//

import Foundation

/// The allow list as the forwarding service reads it: a missing or empty file lets nobody in.
nonisolated enum TunnelAllowList {
    static func parse(_ text: String) -> Set<String> {
        Set(text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") })
    }

    static func render(_ devices: [TunnelDevice]) -> String {
        devices.filter(\.isAllowed).map(\.ip).sorted().joined(separator: "\n") + "\n"
    }

    static func read() -> Set<String> {
        parse((try? String(contentsOf: Paths.tunnelAllow, encoding: .utf8)) ?? "")
    }

    static func write(_ devices: [TunnelDevice]) {
        try? Data(render(devices).utf8).write(to: Paths.tunnelAllow, options: .atomic)
    }
}

nonisolated struct TunnelDevice: Codable, Identifiable, Hashable {
    var ip: String
    var name: String
    var isAllowed = false
    // The WireGuard server itself talks to the Mac directly; no forwarding rule is involved.
    var isServer = false
    var id: String { ip }

    var symbol: String {
        let lowered = name.lowercased()
        if isServer || lowered.contains("server") { return "server.rack" }
        if lowered.contains("laptop") || lowered.contains("macbook") { return "laptopcomputer" }
        if lowered.contains("phone") || lowered.contains("iphone") { return "iphone" }
        if lowered.contains("jetson") || lowered.contains("pi") { return "cpu" }
        return "desktopcomputer"
    }
}

/// The ufw forwarding rules that matter for one target address and port.
nonisolated struct FirewallState: Equatable {
    // Single addresses or CIDR ranges ufw forwards to the target; "Anywhere" becomes 0.0.0.0/0.
    let sources: [String]
    // Comments ufw shows next to a rule, by source, as hints for device names.
    let comments: [String: String]

    func allows(_ ip: String) -> Bool {
        sources.contains { IPv4.contains($0, ip) }
    }

    /// Parses `ufw status` output. Only "ALLOW FWD" rules whose destination covers
    /// target (and either names this port or none at all) count.
    static func parse(_ status: String, target: String, port: Int) -> FirewallState {
        var sources: [String] = []
        var comments: [String: String] = [:]
        for line in status.components(separatedBy: .newlines) {
            let columns = line.components(separatedBy: "  ")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard columns.count >= 3, columns[1] == "ALLOW FWD" else { continue }
            let destination = columns[0].split(separator: " ").map(String.init)
            guard let address = destination.first.map(normalize), IPv4.contains(address, target) else { continue }
            if let portToken = destination.dropFirst().first(where: { $0.first?.isNumber == true }) {
                guard portToken.split(separator: "/").first == Substring(String(port)) else { continue }
            }
            guard let source = columns[2].split(separator: " ").first.map({ normalize(String($0)) }) else { continue }
            sources.append(source)
            if let comment = columns.dropFirst(3).first(where: { $0.hasPrefix("#") }) {
                comments[source] = comment.dropFirst().trimmingCharacters(in: .whitespaces)
            }
        }
        return FirewallState(sources: sources, comments: comments)
    }

    private static func normalize(_ token: String) -> String {
        token == "Anywhere" ? "0.0.0.0/0" : token
    }
}

nonisolated enum IPv4 {
    static func isValid(_ text: String) -> Bool { parse(text) != nil }

    /// Whether `range` (an address or CIDR) covers `ip`.
    static func contains(_ range: String, _ ip: String) -> Bool {
        let parts = range.split(separator: "/")
        guard let base = parse(String(parts[0])), let address = parse(ip) else { return false }
        let bits = parts.count == 2 ? Int(parts[1]) ?? -1 : 32
        guard (0...32).contains(bits) else { return false }
        let mask: UInt32 = bits == 0 ? 0 : ~UInt32(0) << (32 - bits)
        return base & mask == address & mask
    }

    private static func parse(_ text: String) -> UInt32? {
        let octets = text.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4 else { return nil }
        var value: UInt32 = 0
        for octet in octets {
            guard !octet.isEmpty, octet.count <= 3, octet.allSatisfy(\.isASCII), octet.allSatisfy(\.isNumber),
                  let number = UInt32(octet), number <= 255 else { return nil }
            value = value << 8 | number
        }
        return value
    }
}

nonisolated enum SSHConfig {
    /// Host aliases whose HostName is an IPv4 address, keyed by that address.
    static func names(in text: String) -> [String: String] {
        var result: [String: String] = [:]
        var aliases: [String] = []
        for line in text.components(separatedBy: .newlines) {
            let words = line.trimmingCharacters(in: .whitespaces).split(whereSeparator: \.isWhitespace).map(String.init)
            guard let keyword = words.first?.lowercased() else { continue }
            if keyword == "host" {
                aliases = words.dropFirst().filter { !$0.contains("*") }
            } else if keyword == "hostname", let address = words.dropFirst().first, IPv4.isValid(address),
                      let alias = aliases.first, result[address] == nil {
                result[address] = alias
            }
        }
        return result
    }

    static func isSafeHost(_ host: String) -> Bool {
        !host.isEmpty && !host.hasPrefix("-") && host.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-@".contains($0)) }
    }
}
