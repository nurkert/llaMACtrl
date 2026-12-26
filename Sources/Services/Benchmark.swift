//
//  Benchmark.swift
//  Measures one preset on a private llama-server.
//
//  The measurement goes through a second router on a free port, started with a
//  temporary preset file. That is the same path the real server takes, so the
//  numbers carry over. The caller must have stopped the real server first:
//  two copies of the model do not fit into memory.
//

import Darwin
import Foundation

nonisolated enum Benchmark {
    static var performanceCores: Int {
        var count: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("hw.perflevel0.physicalcpu", &count, &size, nil, 0) == 0, count > 0 else {
            return ProcessInfo.processInfo.activeProcessorCount
        }
        return Int(count)
    }

    @concurrent
    static func measure(_ document: IniDocument, model: String) async throws -> Measurement {
        guard let binary = Paths.serverBinary else { throw AppError.binaryMissing }
        let folder = FileManager.default.temporaryDirectory.appending(path: "LlamaControl-Bench-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let presets = folder.appending(path: "router.ini")
        try document.text.write(to: presets, atomically: true, encoding: .utf8)

        let port = try freePort()
        let process = Process()
        process.executableURL = binary
        process.arguments = ["--models-preset", presets.path, "--models-max", "1",
                             "--host", "127.0.0.1", "--port", String(port)]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer { stop(process) }

        let base = URL(string: "http://127.0.0.1:\(port)")!
        try await waitUntilHealthy(base)
        // The first request loads the model; it is not part of the measurement.
        _ = try await complete(base, model: model, prompt: "Hallo", maxTokens: 8)

        var tokens = 0.0
        var milliseconds = 0.0
        for prompt in answerPrompts {
            let timings = try await complete(base, model: model, prompt: prompt, maxTokens: 256)
            tokens += timings.predicted_n
            milliseconds += timings.predicted_ms
        }
        let reading = try await complete(base, model: model, prompt: readingPrompt, maxTokens: 1)
        guard milliseconds > 0 else { throw AppError.server("Die Messung hat keine Token geliefert.") }
        return Measurement(generation: tokens / milliseconds * 1000, prefill: reading.prompt_per_second)
    }

    // One piece of code and one piece of prose: MTP guesses code far better than free text.
    private static let answerPrompts = [
        "Schreibe eine Python-Klasse für einen LRU-Cache mit get und put, mit kurzen Docstrings.",
        "Erkläre in einem zusammenhängenden Text, wie ein Viertakt-Ottomotor funktioniert."
    ]

    private static let readingPrompt: String = {
        let lines = (1...260).map { "Zeile \($0): Der Messwert \($0 * 37 % 101) gehört zu Station \($0 % 13) und wurde geprüft." }
        return lines.joined(separator: "\n") + "\n\nAntworte nur mit OK."
    }()

    private struct Timings: Decodable {
        let prompt_per_second: Double
        let predicted_n: Double
        let predicted_ms: Double
    }

    private struct Completion: Decodable {
        struct Failure: Decodable { let message: String }
        let timings: Timings?
        let error: Failure?
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.timeoutIntervalForRequest = 900
        return URLSession(configuration: configuration)
    }()

    private static func complete(_ base: URL, model: String, prompt: String, maxTokens: Int) async throws -> Timings {
        var request = URLRequest(url: base.appending(path: "v1/chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Sampling stays as the preset has it, because it decides how often MTP guesses right.
        // The fixed seed makes every setup answer the same question the same way.
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model, "max_tokens": maxTokens, "seed": 7, "cache_prompt": false,
            "messages": [["role": "user", "content": prompt]]
        ] as [String: Any])
        let (data, _) = try await session.data(for: request)
        let completion = try? JSONDecoder().decode(Completion.self, from: data)
        guard let timings = completion?.timings else {
            throw AppError.server(completion?.error?.message ?? "Das Modell ließ sich so nicht laden.")
        }
        return timings
    }

    private static func waitUntilHealthy(_ base: URL) async throws {
        for _ in 0..<100 {
            try Task.checkCancellation()
            if let (_, response) = try? await session.data(from: base.appending(path: "health")),
               (response as? HTTPURLResponse)?.statusCode == 200 { return }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw AppError.server("Der Mess-Server wurde nicht bereit.")
    }

    // Blocks on purpose, also when the task was cancelled: the next measurement
    // must not start before this model has left memory.
    private static func stop(_ process: Process) {
        let pid = process.processIdentifier
        kill(pid, SIGTERM)
        for _ in 0..<75 where process.isRunning { usleep(200_000) }
        if process.isRunning {
            let pkill = Process()
            pkill.executableURL = URL(filePath: "/usr/bin/pkill")
            pkill.arguments = ["-KILL", "-P", String(pid)]
            try? pkill.run()
            pkill.waitUntilExit()
            kill(pid, SIGKILL)
        }
        process.waitUntilExit()
    }

    private static func freePort() throws -> Int {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw AppError.server("Kein freier Port für die Messung.") }
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let isBound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, length) == 0 && getsockname(descriptor, $0, &length) == 0
            }
        }
        guard isBound else { throw AppError.server("Kein freier Port für die Messung.") }
        return Int(UInt16(bigEndian: address.sin_port))
    }
}
