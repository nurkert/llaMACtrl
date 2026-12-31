//
//  Paths.swift
//  The existing ~/llm-local layout, shared with the pi agent.
//

import Foundation

nonisolated enum Paths {
    // LLAMA_CONTROL_HOME points tests and trial runs at a scratch home,
    // so they never touch the real keys or presets.
    static var home: URL {
        ProcessInfo.processInfo.environment["LLAMA_CONTROL_HOME"].map { URL(filePath: $0) } ?? URL.homeDirectory
    }

    static var root: URL { home.appending(path: "llm-local") }

    /// Creates the folder on a fresh Mac and closes it to the other accounts on this one:
    /// presets, scripts and whatever a front end stores there are nobody else's business.
    static func prepareRoot() {
        try? FileManager.default.createDirectory(at: models, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
    }
    static var models: URL { root.appending(path: "models") }
    static var presets: URL { root.appending(path: "router.ini") }
    static var keys: URL { root.appending(path: ".router-key") }
    static var log: URL { root.appending(path: "router.log") }
    static var pid: URL { root.appending(path: "router.pid") }
    // The launchd daemon runs this script while the flag file exists.
    static var serviceScript: URL { root.appending(path: "server.sh") }
    static var serviceFlag: URL { root.appending(path: "server.enabled") }
    // The same server as a login service: set up without admin rights, runs while the user is logged in.
    static var loginService: URL {
        home.appending(path: "Library/LaunchAgents/com.github.nurkert.llama-control.server-agent.plist")
    }
    static var piModels: URL { home.appending(path: ".pi/agent/models.json") }
    /// The tunnel addresses that may use the API, one per line. The app writes it, and the forwarding
    /// service reads it, so both let the same devices in.
    static var tunnelAllow: URL { root.appending(path: "tunnel-allow") }
    /// While this file exists the keep-warm service does nothing.
    static var warmOff: URL { root.appending(path: ".warm-off") }
    static var loginAgents: URL { home.appending(path: "Library/LaunchAgents") }
    static var piAuth: URL { home.appending(path: ".pi/agent/auth.json") }

    // GUI apps do not inherit the shell PATH.
    static var serverBinary: URL? {
        ["/opt/homebrew/bin/llama-server", "/usr/local/bin/llama-server"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(filePath: $0) }
    }

    // The pi coding agent, which the chat can put behind a conversation.
    static var agentBinary: URL? {
        [URL.homeDirectory.appending(path: ".local/bin/pi").path, "/opt/homebrew/bin/pi", "/usr/local/bin/pi"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(filePath: $0) }
    }
}
