//
//  AgentSession.swift
//  The pi coding agent as a child process behind one chat.
//
//  pi runs in RPC mode: JSON records, one per line, on stdin and stdout. It keeps
//  the conversation itself and saves nothing (--no-session). Closing stdin ends it,
//  which also happens by itself when the app goes away.
//

import Foundation

final class AgentSession {
    static let provider = "llama.cpp"

    /// Receives everything the agent does, on the main actor.
    var onEvent: ((ChatEvent) -> Void)?

    private var process: Process?
    private var input: FileHandle?
    private var reader: Task<Void, Never>?
    private var model: String?
    private var isBusy = false
    private let workspace = FileManager.default.temporaryDirectory
        .appending(path: "LlamaControl-Chat-\(UUID().uuidString)")

    var isRunning: Bool { process?.isRunning == true }

    func prompt(_ text: String, model: String) throws {
        if !isRunning { try start(model: model) }
        if self.model != model {
            send(["type": "set_model", "provider": Self.provider, "modelId": model])
            self.model = model
        }
        isBusy = true
        send(["id": "prompt", "type": "prompt", "message": text])
    }

    func answer(_ question: ChatQuestion, with reply: ChatReply) {
        var record: [String: Any] = ["type": "extension_ui_response", "id": question.id]
        switch reply {
        case .value(let value): record["value"] = value
        case .confirmed(let yes): record["confirmed"] = yes
        case .cancelled: record["cancelled"] = true
        }
        send(record)
    }

    func abort() {
        send(["type": "abort"])
    }

    func shutdown() {
        reader?.cancel()
        reader = nil
        try? input?.close()
        input = nil
        process?.terminationHandler = nil
        if isRunning { process?.terminate() }
        process = nil
        isBusy = false
        try? FileManager.default.removeItem(at: workspace)
    }

    isolated deinit {
        shutdown()
    }

    private func start(model: String) throws {
        guard let binary = Paths.agentBinary else {
            throw AppError.server("Der Agent pi wurde nicht gefunden.")
        }
        shutdown()
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)

        let process = Process()
        let stdin = Pipe()
        let stdout = Pipe()
        process.executableURL = binary
        process.arguments = ["--mode", "rpc", "--no-session", "--provider", Self.provider, "--model", model]
        process.currentDirectoryURL = workspace
        // GUI apps do not inherit the shell PATH, and pi's tools need one.
        var environment = ProcessInfo.processInfo.environment
        let home = URL.homeDirectory.path
        environment["PATH"] = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        process.environment = environment
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] finished in
            Task { @MainActor in self?.exited(finished) }
        }
        try process.run()

        self.process = process
        self.model = model
        input = stdin.fileHandleForWriting
        let output = stdout.fileHandleForReading
        reader = Task { [weak self] in
            var buffer = LineBuffer()
            do {
                for try await byte in output.bytes {
                    guard let line = buffer.push(byte) else { continue }
                    self?.received(line)
                }
            } catch {}
        }
    }

    private func received(_ line: Data) {
        for event in Self.events(fromRecord: line) {
            if event == .finished { isBusy = false }
            onEvent?(event)
        }
    }

    private func exited(_ finished: Process) {
        guard finished === process else { return }
        process = nil
        input = nil
        guard isBusy else { return }
        isBusy = false
        onEvent?(.failed("Der Agent wurde unerwartet beendet."))
        onEvent?(.finished)
    }

    private func send(_ record: [String: Any]) {
        guard let input, var data = try? JSONSerialization.data(withJSONObject: record) else { return }
        data.append(0x0A)
        try? input.write(contentsOf: data)
    }

    /// Maps one stdout record to what the chat shows. Records the chat has no use for map to nothing.
    nonisolated static func events(fromRecord line: Data) -> [ChatEvent] {
        guard let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = record["type"] as? String else { return [] }
        switch type {
        case "message_update":
            guard let update = record["assistantMessageEvent"] as? [String: Any],
                  let delta = update["delta"] as? String, !delta.isEmpty else { return [] }
            switch update["type"] as? String {
            case "text_delta": return [.text(delta)]
            case "thinking_delta": return [.thinking(delta)]
            default: return []
            }
        case "tool_execution_start":
            guard let id = record["toolCallId"] as? String, let name = record["toolName"] as? String else { return [] }
            return [.stepStarted(ChatStep(id: id, title: title(forTool: name),
                                          detail: detail(of: record["args"] as? [String: Any] ?? [:])))]
        case "tool_execution_end":
            guard let id = record["toolCallId"] as? String else { return [] }
            return [.stepFinished(id: id, failed: record["isError"] as? Bool ?? false)]
        case "message_end":
            guard let message = record["message"] as? [String: Any], message["role"] as? String == "assistant",
                  message["stopReason"] as? String == "error" else { return [] }
            return [.failed(message["errorMessage"] as? String ?? "Die Anfrage ist fehlgeschlagen.")]
        case "agent_settled":
            return [.finished]
        case "response":
            guard record["success"] as? Bool == false, record["command"] as? String == "prompt" else { return [] }
            return [.failed(record["error"] as? String ?? "Der Agent hat die Nachricht abgelehnt."), .finished]
        case "extension_ui_request":
            guard let id = record["id"] as? String else { return [] }
            let title = record["title"] as? String ?? "Rückfrage"
            let message = record["message"] as? String ?? ""
            switch record["method"] as? String {
            case "select":
                let options = record["options"] as? [String] ?? []
                return [.question(ChatQuestion(id: id, title: title, message: message, kind: .choice(options)))]
            case "confirm":
                return [.question(ChatQuestion(id: id, title: title, message: message, kind: .confirm))]
            case "input", "editor":
                let placeholder = record["placeholder"] as? String ?? "Antwort"
                return [.question(ChatQuestion(id: id, title: title, message: message, kind: .text(placeholder: placeholder)))]
            default:
                return []
            }
        default:
            return []
        }
    }

    private nonisolated static func title(forTool name: String) -> String {
        switch name {
        case "bash": "Terminal"
        case "read": "Lesen"
        case "edit": "Bearbeiten"
        case "write": "Schreiben"
        default: name
        }
    }

    // The one argument that says what the tool is doing, on a single line.
    private nonisolated static func detail(of arguments: [String: Any]) -> String {
        let preferred = ["command", "path", "file_path", "query", "url", "pattern"]
        let value = preferred.lazy.compactMap { arguments[$0] as? String }.first
            ?? arguments.keys.sorted().lazy.compactMap { arguments[$0] as? String }.first ?? ""
        return value.components(separatedBy: .newlines).joined(separator: " ")
    }
}
