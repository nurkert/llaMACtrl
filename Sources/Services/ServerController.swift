//
//  ServerController.swift
//  Runs the llama-server router, in one of two ways.
//
//  Without the daemon the router is a plain child of the app: it runs while the
//  app does and nothing restarts it behind the user's back. router.pid lets a
//  relaunched app pick up a server it did not start, for example after a crash.
//
//  With the daemon installed, launchd owns the router: it starts at boot without
//  a login, survives the app and comes back after a crash. The app then only
//  switches it on and off (see ServerLaunch.swift) and watches it.
//

import Darwin
import Foundation
import Observation

enum ServerState: Equatable {
    case stopped, starting, running, stopping
    case failed(String)

    var isActive: Bool { self == .starting || self == .running || self == .stopping }
}

@Observable
final class ServerController {
    private(set) var state = ServerState.stopped
    /// Every model's state, by the name it has now.
    var statuses: [String: ModelStatus] { ServerNames.current(reported, older: names) }
    /// Names the running server still uses for models renamed since it started.
    var names: [String: String] { ServerNames.older(for: library, reported: reported.keys) }
    /// The models as the presets list them; the app keeps this current.
    var library: [LocalModel] = []
    /// What the server answered, under its own names.
    private var reported: [String: ModelStatus] = [:]
    /// True while launchd owns the server.
    private(set) var usesService = false

    private var pid: pid_t?
    private var process: Process?
    private var polling: Task<Void, Never>?
    private var runningSince: Date?
    private var startingSince: Date?

    /// Called when a server that had been up for a while ends without the app asking it to.
    /// One that dies right after starting is left failed, so a broken setup cannot loop.
    /// Only for the app's own process: launchd restarts the daemon by itself.
    var onUnexpectedExit: (() -> Void)?

    // MARK: Mode

    /// Hands the server to launchd or takes it back. The caller stops a running server first.
    func useService(_ enabled: Bool, client: RouterClient) {
        polling?.cancel()
        polling = nil
        usesService = enabled
        if enabled {
            watchService(client: client)
        } else {
            clear()
            state = .stopped
        }
    }

    func adoptExistingServer(client: RouterClient) {
        guard !usesService else { return }
        guard let pid = Self.routerPID() else {
            try? FileManager.default.removeItem(at: Paths.pid)
            return
        }
        self.pid = pid
        state = .running
        startPolling(client: client)
    }

    // MARK: Start and stop

    func start(host: String, port: Int, client: RouterClient) async {
        guard !state.isActive else { return }
        if usesService {
            await startService(host: host, port: port, client: client)
        } else {
            await startProcess(host: host, port: port, client: client)
        }
    }

    func stop() async {
        if usesService {
            await stopService()
        } else {
            await stopProcess()
        }
    }

    // MARK: The app's own process

    private func startProcess(host: String, port: Int, client: RouterClient) async {
        state = .starting
        do {
            guard let binary = Paths.serverBinary else { throw AppError.binaryMissing }
            if await client.isResponding() { throw AppError.portBusy("\(host):\(port)") }

            let log = try Self.openLog()
            defer { try? log.close() }
            let process = Process()
            process.executableURL = binary
            process.arguments = ServerCommand.arguments(host: host, port: port)
            process.standardOutput = log
            process.standardError = log
            process.terminationHandler = { [weak self] finished in
                let status = finished.terminationStatus
                Task { @MainActor in self?.processExited(finished, status: status) }
            }
            try process.run()
            self.process = process
            pid = process.processIdentifier
            try String(process.processIdentifier).write(to: Paths.pid, atomically: true, encoding: .utf8)
        } catch {
            state = .failed(error.localizedDescription)
            return
        }

        for _ in 0..<100 {
            guard state == .starting else { return }
            if await client.isHealthy() {
                state = .running
                runningSince = .now
                startPolling(client: client)
                return
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
        await stopProcess()
        state = .failed("Der Server wurde nicht bereit. Details stehen im Log.")
    }

    private func stopProcess() async {
        polling?.cancel()
        polling = nil
        guard let pid else {
            state = .stopped
            return
        }
        state = .stopping
        await Self.terminate(pid)
        clear()
        state = .stopped
    }

    private func processExited(_ finished: Process, status: Int32) {
        // A restart may already own a newer process.
        guard finished === process, state != .stopping else { return }
        polling?.cancel()
        polling = nil
        let wasStopping = state == .stopped
        let uptime = runningSince.map { Date.now.timeIntervalSince($0) } ?? 0
        clear()
        if !wasStopping {
            state = .failed("Der Server wurde beendet (Status \(status)). Details stehen im Log.")
            if uptime >= 60 { onUnexpectedExit?() }
        }
    }

    private func startPolling(client: RouterClient) {
        polling?.cancel()
        polling = Task { [weak self] in
            while !Task.isCancelled {
                if let statuses = try? await client.modelStatuses() { self?.reported = statuses }
                self?.checkAdoptedProcess()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    // An adopted server has no termination handler.
    private func checkAdoptedProcess() {
        guard process == nil, state == .running, let pid, kill(pid, 0) != 0 else { return }
        polling?.cancel()
        polling = nil
        clear()
        state = .stopped
    }

    // MARK: The launchd daemon

    private func startService(host: String, port: Int, client: RouterClient) async {
        state = .starting
        startingSince = .now
        do {
            guard let binary = Paths.serverBinary else { throw AppError.binaryMissing }
            if Self.routerPID() == nil, await client.isResponding() { throw AppError.portBusy("\(host):\(port)") }
            let script = ServerCommand.script(binary: binary, arguments: ServerCommand.arguments(host: host, port: port))
            try script.write(to: Paths.serviceScript, atomically: true, encoding: .utf8)
            // launchd starts the job as soon as the flag exists.
            guard FileManager.default.createFile(atPath: Paths.serviceFlag.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
        } catch {
            state = .failed(error.localizedDescription)
            return
        }
        // The watcher reports the outcome; waiting here keeps start() meaning "started".
        for _ in 0..<150 where state == .starting {
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    private func stopService() async {
        state = .stopping
        // Without the flag launchd leaves the job down once it exits.
        try? FileManager.default.removeItem(at: Paths.serviceFlag)
        if let pid = Self.routerPID() { await Self.terminate(pid) }
        pid = nil
        reported = [:]
        state = .stopped
    }

    private func watchService(client: RouterClient) {
        polling = Task { [weak self] in
            while !Task.isCancelled {
                await self?.checkService(client: client)
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func checkService(client: RouterClient) async {
        guard state != .stopping else { return }
        let enabled = FileManager.default.fileExists(atPath: Paths.serviceFlag.path)
        pid = Self.routerPID()
        if pid != nil, await client.isHealthy() {
            if state != .running { runningSince = .now }
            state = .running
            startingSince = nil
            if let statuses = try? await client.modelStatuses() { self.reported = statuses }
            return
        }
        reported = [:]
        guard enabled else {
            if state != .starting { state = .stopped }
            return
        }
        // Switched on but not answering: launchd is (re)starting it, or it keeps failing.
        let since = startingSince ?? .now
        startingSince = since
        if Date.now.timeIntervalSince(since) > 90 {
            state = .failed("Der Dienst startet nicht. Details stehen im Log.")
        } else if state != .starting {
            state = .starting
        }
    }

    // MARK: Helpers

    private func clear() {
        runningSince = nil
        startingSince = nil
        pid = nil
        process = nil
        reported = [:]
        try? FileManager.default.removeItem(at: Paths.pid)
    }

    /// The router recorded in router.pid, if that process is still a router.
    nonisolated static func routerPID() -> pid_t? {
        guard let text = try? String(contentsOf: Paths.pid, encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              isRouter(pid) else { return nil }
        return pid
    }

    /// True when a router is running that started before the presets last changed.
    /// The pid file is written when the server starts.
    nonisolated static func runsOlderPresets() -> Bool {
        func changed(_ url: URL) -> Date? { (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate }
        guard routerPID() != nil, let started = changed(Paths.pid), let presets = changed(Paths.presets) else { return false }
        return presets > started
    }

    /// SIGTERM first: the router shuts its model instance down itself, and a loaded model takes a moment.
    private static func terminate(_ pid: pid_t) async {
        kill(pid, SIGTERM)
        for _ in 0..<75 where kill(pid, 0) == 0 {
            try? await Task.sleep(for: .milliseconds(200))
        }
        if kill(pid, 0) == 0 {
            killChildren(of: pid)
            kill(pid, SIGKILL)
        }
    }

    private static func openLog() throws -> FileHandle {
        guard ServerCommand.keepsLog else { return FileHandle.nullDevice }
        if !FileManager.default.fileExists(atPath: Paths.log.path) {
            FileManager.default.createFile(atPath: Paths.log.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: Paths.log)
        try handle.seekToEnd()
        return handle
    }

    nonisolated private static func isRouter(_ pid: pid_t) -> Bool {
        guard kill(pid, 0) == 0 else { return false }
        let command = run("/bin/ps", ["-p", String(pid), "-o", "command="])
        return command.contains("llama-server") && command.contains("--models-preset")
    }

    private static func killChildren(of pid: pid_t) {
        _ = run("/usr/bin/pkill", ["-KILL", "-P", String(pid)])
    }

    nonisolated private static func run(_ path: String, _ arguments: [String]) -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(filePath: path)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle(forWritingAtPath: "/dev/null")
        guard (try? process.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}
