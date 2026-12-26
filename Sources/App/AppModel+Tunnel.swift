//
//  AppModel+Tunnel.swift
//  Device access over WireGuard: the app's own allow list plus the matching server rule.
//

import Foundation

enum FirewallCheck: Equatable {
    case unknown
    case checking
    case ready(FirewallState)
    case failed(String)

    var state: FirewallState? {
        if case .ready(let state) = self { state } else { nil }
    }
}

enum DeviceAccess: Equatable {
    case direct          // the WireGuard server itself
    case open            // allowed here and on the server
    case blockedByServer // allowed here, but the server firewall still drops it
    case closed          // not allowed here
    case unknown         // allowed here, server state not known yet
}

extension AppModel {
    func access(for device: TunnelDevice) -> DeviceAccess {
        guard device.isAllowed else { return .closed }
        if device.isServer { return .direct }
        guard let state = firewall.state else { return .unknown }
        return state.allows(device.ip) ? .open : .blockedByServer
    }

    /// Reads the server rules and the list of tunnel peers, and adds peers not seen before.
    func refreshFirewall() async {
        firewall = .checking
        do {
            let snapshot = try await ServerFirewall.fetch(host: firewallHost)
            let state = FirewallState.parse(snapshot.status, target: tunnelAddress, port: port)
            firewall = .ready(state)
            mergePeers(snapshot.peers, comments: state.comments)
        } catch {
            firewall = .failed(error.localizedDescription)
        }
    }

    /// Switches a device on or off. The local allow list always follows the switch;
    /// the server rule is changed as well when the server can be reached, and the
    /// device row shows whether the server still blocks it.
    func setAccess(_ device: TunnelDevice, allowed: Bool) async {
        pendingDevices.insert(device.ip)
        defer { pendingDevices.remove(device.ip) }
        update(device.ip) { $0.isAllowed = allowed }
        guard !device.isServer, !(allowed && firewall.state?.allows(device.ip) == true) else { return }
        do {
            if allowed {
                try await ServerFirewall.allow(device, target: tunnelAddress, port: port, host: firewallHost)
            } else {
                try await ServerFirewall.revoke(device, target: tunnelAddress, port: port, host: firewallHost)
            }
            await refreshFirewall()
        } catch {
            // Devices with an existing server rule work without it, so this is a note, not a failure.
            if allowed {
                errorMessage = "„\(device.name)“ ist in der App freigegeben, aber die Server-Firewall war nicht erreichbar: \(error.localizedDescription)"
            }
        }
    }

    func addDevice(ip: String, name: String) {
        let ip = ip.trimmingCharacters(in: .whitespaces)
        guard IPv4.isValid(ip) else {
            errorMessage = "„\(ip)“ ist keine gültige IPv4-Adresse."
            return
        }
        guard !tunnelDevices.contains(where: { $0.ip == ip }), ip != tunnelAddress else { return }
        tunnelDevices.append(TunnelDevice(ip: ip, name: name.isEmpty ? ip : name))
        tunnelDevices.sort { $0.ip.localizedStandardCompare($1.ip) == .orderedAscending }
    }

    func rename(_ device: TunnelDevice, to name: String) {
        update(device.ip) { $0.name = name.isEmpty ? device.ip : name }
    }

    func remove(_ device: TunnelDevice) async {
        if device.isAllowed { await setAccess(device, allowed: false) }
        tunnelDevices.removeAll { $0.ip == device.ip }
    }

    func copyFirewallCommand(for device: TunnelDevice) {
        if let command = try? ServerFirewall.allowCommand(device, target: tunnelAddress, port: port) {
            copy(command)
        }
    }

    private func update(_ ip: String, _ change: (inout TunnelDevice) -> Void) {
        guard let index = tunnelDevices.firstIndex(where: { $0.ip == ip }) else { return }
        change(&tunnelDevices[index])
    }

    private func mergePeers(_ peers: [String], comments: [String: String]) {
        let configNames = (try? String(contentsOf: Paths.home.appending(path: ".ssh/config"), encoding: .utf8))
            .map(SSHConfig.names(in:)) ?? [:]
        var devices = tunnelDevices
        // The server is the tunnel's .1 by convention; it reaches the Mac without forwarding.
        let parts = tunnelAddress.split(separator: ".")
        if parts.count == 4 {
            let serverIP = parts.prefix(3).joined(separator: ".") + ".1"
            if !devices.contains(where: { $0.ip == serverIP }) {
                devices.append(TunnelDevice(ip: serverIP, name: "\(firewallHost) (Server)", isServer: true))
            }
        }
        for peer in peers where peer != tunnelAddress && !devices.contains(where: { $0.ip == peer }) {
            // "laptop admin -> wg peers" names the device before the arrow.
            let comment = comments[peer].map {
                $0.replacingOccurrences(of: "\(ServerFirewall.marker): ", with: "")
                    .components(separatedBy: "->")[0].trimmingCharacters(in: .whitespaces)
            }
            devices.append(TunnelDevice(ip: peer, name: configNames[peer] ?? comment ?? peer))
        }
        devices.sort { $0.ip.localizedStandardCompare($1.ip) == .orderedAscending }
        if devices != tunnelDevices { tunnelDevices = devices }
    }
}
