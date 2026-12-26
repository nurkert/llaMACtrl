//
//  ServerController.swift
//  Owns the llama-server router process.
//
//  The router is a plain child of the app, not a launchd job: it runs while the
//  app does and nothing restarts it behind the user's back. router.pid lets a
//  relaunched app pick up a server it did not start, for example after a crash.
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
    private(set) var statuses: [String: ModelStatus] = [:]

    private var pid: pid_t?
    private var process: Process?
    private var polling: Task<Void, Never>?
    private var runningSince: Date?

    /// Called when a server that had been up for a while ends without the app asking it to.
    /// One that dies right after starting is left failed, so a broken setup cannot loop.
    var onUnexpectedExit: (() -> Void)?

    func adoptExistingServer(client: RouterClient) {
        guard let text = try? String(contentsOf: Paths.pid, encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              Self.isRouter(pid) else {
            try? FileManager.default.removeItem(at: Paths.pid)
            return
        }
        self.pid = pid
        state = .running
        startPolling(client: client)
    }

    func start(host: String, port: Int, client: RouterClient) async {
        guard !state.isActive else { return }
        state = .starting
        do {
            guard let binary = Paths.serverBinary else { throw AppError.binaryMissing }
            if await client.isResponding() { throw AppError.portBusy("\(host):\(port)") }

            let log = try Self.openLog()
            defer { try? log.close() }
            let process = Process()
            process.executableURL = binary
            process.arguments = ["--models-preset", Paths.presets.path, "--models-max", "1",
                                 "--host", host, "--port", String(port),
                                 "--api-key-file", Paths.keys.path]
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
        await stop()
        state = .failed("Der Server wurde nicht bereit. Details stehen im Log.")
    }

    func stop() async {
        polling?.cancel()
        polling = nil
        guard let pid else {
            state = .stopped
            return
        }
        state = .stopping
        kill(pid, SIGTERM)
        // The router shuts its model instance down itself; a loaded model takes a moment.
        for _ in 0..<75 where kill(pid, 0) == 0 {
            try? await Task.sleep(for: .milliseconds(200))
        }
        if kill(pid, 0) == 0 {
            Self.killChildren(of: pid)
            kill(pid, SIGKILL)
        }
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

    private func clear() {
        runningSince = nil
        pid = nil
        process = nil
        statuses = [:]
        try? FileManager.default.removeItem(at: Paths.pid)
    }

    private func startPolling(client: RouterClient) {
        polling?.cancel()
        polling = Task { [weak self] in
            while !Task.isCancelled {
                if let statuses = try? await client.modelStatuses() { self?.statuses = statuses }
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

    private static func openLog() throws -> FileHandle {
        if !FileManager.default.fileExists(atPath: Paths.log.path) {
            FileManager.default.createFile(atPath: Paths.log.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: Paths.log)
        try handle.seekToEnd()
        return handle
    }

    private static func isRouter(_ pid: pid_t) -> Bool {
        guard kill(pid, 0) == 0 else { return false }
        let command = run("/bin/ps", ["-p", String(pid), "-o", "command="])
        return command.contains("llama-server") && command.contains("--models-preset")
    }

    private static func killChildren(of pid: pid_t) {
        _ = run("/usr/bin/pkill", ["-KILL", "-P", String(pid)])
    }

    private static func run(_ path: String, _ arguments: [String]) -> String {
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
