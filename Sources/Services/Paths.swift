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

    // The workshop: original weights in, an edited GGUF out. Everything in between stays in its folder.
    static var originals: URL { root.appending(path: "originals") }
    static var workshop: URL { root.appending(path: "abliteration") }
    static var workshopPrompts: URL { workshop.appending(path: "prompts") }
    static var workshopRuns: URL { workshop.appending(path: "runs") }
    static var workshopWeights: URL { workshop.appending(path: "weights") }
    /// The unchanged models as GGUF, made for measuring when the model list has none.
    static var workshopBases: URL { workshop.appending(path: "base") }
    static var workshopLog: URL { workshop.appending(path: "worker.log") }

    static var workshopPython: URL? {
        let python = root.appending(path: "tools/venv/bin/python")
        return FileManager.default.isExecutableFile(atPath: python.path) ? python : nil
    }

    /// llama.cpp's converter, from the newest checkout under tools: new architectures need a new converter.
    static var converter: URL? {
        let tools = root.appending(path: "tools").resolvingSymlinksInPath()
        let checkouts = (try? FileManager.default.contentsOfDirectory(at: tools, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return checkouts.map { $0.appending(path: "convert_hf_to_gguf.py") }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
            .max { modified($0) < modified($1) }
    }

    private static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    static var quantizeBinary: URL? {
        ["/opt/homebrew/bin/llama-quantize", "/usr/local/bin/llama-quantize"]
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
