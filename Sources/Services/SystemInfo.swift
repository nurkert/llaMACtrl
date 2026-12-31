//
//  SystemInfo.swift
//  What the Mac offers a model, and the admin password prompt for changing it.
//

import Darwin
import Foundation
import Metal

nonisolated struct SystemInfo: Equatable, Sendable {
    var totalMemory: Int64
    /// The sysctl override in MB; 0 means the macOS default.
    var gpuLimitSetting: Int
    /// What the GPU may keep resident right now, in bytes.
    var gpuBudget: Int64
    /// nil when pmset could not be read.
    var sleepMinutes: Int?
    var restartsAfterPowerLoss: Bool?
    var gpuLimitAtBoot: Bool
    var serviceInstalled: Bool
    /// The server runs from a LaunchAgent; the app watches it exactly like the system service.
    var loginServiceInstalled = false
    var serverVersion: String?
    /// The login services around the server, in the order they are shown.
    var agents: [LoginAgent] = []

    var recommendedGPULimit: Int { ServerSetup.recommendedGPULimit(totalMemory: totalMemory) }

    /// Everything a server needs is in place: limit raised and kept at boot, no sleep, restart after power loss.
    var isPrepared: Bool {
        gpuLimitSetting > 0 && gpuLimitAtBoot && sleepMinutes == 0 && restartsAfterPowerLoss == true
    }

    @concurrent
    static func read() async -> SystemInfo {
        let total = Int64(integer("hw.memsize") ?? 0)
        let setting = integer("iogpu.wired_limit_mb") ?? 0
        let power = powerSettings()
        return SystemInfo(
            totalMemory: total,
            gpuLimitSetting: setting,
            gpuBudget: setting > 0 ? Int64(setting) * 1_048_576 : defaultBudget(total: total),
            sleepMinutes: power["sleep"],
            restartsAfterPowerLoss: power["autorestart"].map { $0 != 0 },
            gpuLimitAtBoot: LaunchDaemon.gpuLimit(megabytes: 0).isInstalled,
            serviceInstalled: LaunchDaemon.server().isInstalled,
            loginServiceInstalled: FileManager.default.fileExists(atPath: Paths.loginService.path),
            serverVersion: serverVersion(),
            agents: LoginAgent.read()
        )
    }

    // Metal's own figure: about three quarters of the memory, unless the sysctl changed it.
    private static func defaultBudget(total: Int64) -> Int64 {
        MTLCreateSystemDefaultDevice().map { Int64($0.recommendedMaxWorkingSetSize) } ?? total * 3 / 4
    }

    private static func integer(_ name: String) -> Int? {
        var value: Int64 = 0
        var size = MemoryLayout<Int64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        // Some values are 32 bits wide; the upper half is then untouched.
        return size == 4 ? Int(Int32(truncatingIfNeeded: value)) : Int(value)
    }

    /// The current settings from `pmset -g`, for example "sleep 0" → ["sleep": 0].
    static func parsePower(_ output: String) -> [String: Int] {
        var result: [String: Int] = [:]
        for line in output.components(separatedBy: .newlines) {
            let words = line.split(whereSeparator: \.isWhitespace)
            guard words.count >= 2, let value = Int(words[1]) else { continue }
            result[String(words[0])] = value
        }
        return result
    }

    private static func powerSettings() -> [String: Int] {
        parsePower(Process.output(of: "/usr/bin/pmset", ["-g"]) ?? "")
    }

    // "version: 1.2.0 (build 13368, commit 7b923e60a)" → "Build 13368"
    private static func serverVersion() -> String? {
        guard let binary = Paths.serverBinary,
              let output = Process.output(of: binary.path, ["--version"]),
              let match = output.firstMatch(of: /build (\d+)/) else { return nil }
        return "Build \(match.1)"
    }
}

/// One of the LaunchAgents that make up the server setup, as launchd reports it.
nonisolated struct LoginAgent: Equatable, Sendable, Identifiable {
    enum State: Equatable, Sendable {
        case running, waiting, failed(Int)
    }

    var id: String
    var title: String
    var detail: String
    var symbol: String
    var state: State

    static let prefix = "com.github.nurkert.llama-control."
    private static let known: [(id: String, title: String, detail: String, symbol: String)] = [
        ("server-agent", "Server", "API auf 127.0.0.1:8080", "server.rack"),
        ("forward", "WireGuard-Weiterleitung", "Reicht die API an die Tunnel-Adresse weiter", "arrow.left.arrow.right"),
        ("open-webui", "Open WebUI", "Chat im Heimnetz auf Port 3000", "bubble.left.and.bubble.right"),
        ("keep-warm", "Warmhalten", "Lädt das zuletzt genutzte Modell, sobald keines geladen ist", "flame"),
        ("pi-sync", "Pi-Abgleich", "Trägt geänderte Modelle in Pi ein", "arrow.triangle.2.circlepath"),
        ("wg-watchdog", "WireGuard-Wächter", "Startet den Tunnel neu, wenn er hängt", "eye"),
    ]

    /// Agents whose plist exists, with the state from `launchctl list`.
    static func read() -> [LoginAgent] {
        let states = parse(Process.output(of: "/bin/launchctl", ["list"]) ?? "")
        return known.compactMap { agent in
            let label = prefix + agent.id
            guard FileManager.default.fileExists(atPath: Paths.loginAgents.appending(path: "\(label).plist").path) else { return nil }
            return LoginAgent(id: agent.id, title: agent.title, detail: agent.detail, symbol: agent.symbol,
                              state: states[label] ?? .failed(0))
        }
    }

    /// Lines are "PID<tab>last exit<tab>label"; a job that is not running has "-" as its PID.
    static func parse(_ output: String) -> [String: State] {
        var result: [String: State] = [:]
        for line in output.components(separatedBy: .newlines) {
            let fields = line.split(separator: "\t")
            guard fields.count == 3, fields[2].hasPrefix(prefix) else { continue }
            let exit = Int(fields[1]) ?? 0
            // A job stopped by a signal (negative exit) that is not running again counts as waiting, not as failed.
            result[String(fields[2])] = fields[0] != "-" ? .running : exit > 0 ? .failed(exit) : .waiting
        }
        return result
    }
}

nonisolated extension Process {
    /// Runs a tool to the end and returns what it wrote, stdout and stderr together.
    static func output(of path: String, _ arguments: [String]) -> String? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(filePath: path)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}

/// Runs a shell command as root after the system password prompt.
nonisolated enum Admin {
    @concurrent
    static func run(_ command: String, prompt: String) async throws {
        let script = "do shell script \(appleScriptString(command)) with prompt \(appleScriptString(prompt)) with administrator privileges"
        let process = Process()
        let errors = Pipe()
        process.executableURL = URL(filePath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        try process.run()
        let data = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus != 0 else { return }
        let message = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if message.contains("-128") { throw CancellationError() }
        throw AppError.server(message.isEmpty ? "Der Befehl ist fehlgeschlagen." : message)
    }

    static func appleScriptString(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Writes a daemon's plist where the admin command can pick it up.
    static func stage(_ daemon: LaunchDaemon) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(daemon.label)-\(UUID().uuidString).plist")
        try daemon.plist().write(to: url)
        return url
    }
}
