//
//  TunnelAccessTests.swift
//

import Testing

// Copied from `ufw status` on the real server, plus rules this app writes.
private let status = """
Status: active

To                         Action      From
--                         ------      ----
10.0.0.2 22/tcp on wg0     ALLOW FWD   10.0.0.3 on wg0
10.0.0.0/24 on wg0         ALLOW FWD   10.0.0.6 on wg0            # laptop admin -> wg peers
10.0.0.3 8080/tcp on wg0   ALLOW FWD   10.0.0.2 on wg0            # llama-control: rapive
10.0.0.3 9000/tcp on wg0   ALLOW FWD   10.0.0.5 on wg0
22/tcp                     ALLOW       Anywhere
"""

@Suite struct FirewallStateTests {
    let state = FirewallState.parse(status, target: "10.0.0.3", port: 8080)

    @Test func `a rule for this port lets its source through`() {
        #expect(state.allows("10.0.0.2"))
    }

    @Test func `a rule without a port covers every port`() {
        #expect(state.allows("10.0.0.6"))
    }

    @Test func `rules for other ports, other targets or plain input do not count`() {
        #expect(!state.allows("10.0.0.5"))
        #expect(!state.allows("10.0.0.3"))
        #expect(!state.allows("10.0.0.8"))
    }

    @Test func `comments become name hints`() {
        #expect(state.comments["10.0.0.2"] == "llama-control: rapive")
        #expect(state.comments["10.0.0.6"] == "laptop admin -> wg peers")
    }
}

@Suite struct IPv4Tests {
    @Test(arguments: ["10.0.0.2", "0.0.0.0", "255.255.255.255"])
    func `valid addresses`(address: String) {
        #expect(IPv4.isValid(address))
    }

    // These end up inside a remote shell command, so anything odd must be refused.
    @Test(arguments: ["10.0.0.256", "10.0.0", "10.0.0.2; rm -rf /", "10.0.0.2 ", "1e1.0.0.1", "", "10..0.1", "١٠.0.0.1"])
    func `invalid addresses`(address: String) {
        #expect(!IPv4.isValid(address))
    }

    @Test func `ranges contain what they should`() {
        #expect(IPv4.contains("10.0.0.0/24", "10.0.0.200"))
        #expect(!IPv4.contains("10.0.0.0/24", "10.0.1.1"))
        #expect(IPv4.contains("0.0.0.0/0", "8.8.8.8"))
        #expect(IPv4.contains("10.0.0.3", "10.0.0.3"))
        #expect(!IPv4.contains("10.0.0.0/40", "10.0.0.3"))
    }
}

@Suite struct SSHConfigTests {
    @Test func `host aliases are found by their address`() {
        let config = """
        Host webservices
            HostName 198.51.100.102
        Host rapive pi4
            HostName 10.0.0.2
            ProxyCommand ~/.local/bin/ssh-via-wg.sh %h %p
        Host *
            HostName 10.0.0.9
        """
        let names = SSHConfig.names(in: config)
        #expect(names["10.0.0.2"] == "rapive")
        #expect(names["198.51.100.102"] == "webservices")
        #expect(names["10.0.0.9"] == nil)
    }

    @Test(arguments: ["webservices", "user@host.example", "jet-son_1"])
    func `safe hosts`(host: String) {
        #expect(SSHConfig.isSafeHost(host))
    }

    @Test(arguments: ["-oProxyCommand=evil", "a b", "host;id", "", "h$(id)"])
    func `unsafe hosts`(host: String) {
        #expect(!SSHConfig.isSafeHost(host))
    }
}
