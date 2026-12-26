//
//  NetworkInterfaces.swift
//  The IPv4 addresses of VPN tunnels (utun*), for example WireGuard.
//

import Darwin

nonisolated enum NetworkInterfaces {
    struct Address: Hashable, Identifiable {
        let interface: String
        let ip: String
        var id: String { ip }
    }

    static func tunnelAddresses() -> [Address] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }

        return sequence(first: first) { $0.pointee.ifa_next }.compactMap { pointer in
            let entry = pointer.pointee
            let name = String(cString: entry.ifa_name)
            guard name.hasPrefix("utun"), let address = entry.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET) else { return nil }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { return nil }
            let ip = host.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            return Address(interface: name, ip: ip)
        }
    }
}
