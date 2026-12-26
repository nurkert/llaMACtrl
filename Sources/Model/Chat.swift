//
//  Chat.swift
//  What a temporary chat consists of. Nothing here is ever written to disk.
//

import Foundation

/// One visible action of the background agent, such as a shell command.
nonisolated struct ChatStep: Identifiable, Equatable, Sendable {
    enum State: Equatable, Sendable { case running, done, failed }

    let id: String
    var title: String
    var detail: String
    var state = State.running
}

/// An answer arrives as an ordered mix of thinking, text and agent steps.
nonisolated enum ChatPart: Equatable, Sendable {
    case thinking(String)
    case text(String)
    case step(ChatStep)
}

nonisolated struct ChatMessage: Identifiable, Equatable, Sendable {
    enum Role: String, Sendable { case user, assistant }

    let id = UUID()
    let role: Role
    var parts: [ChatPart] = []
    var error: String?

    init(role: Role, text: String = "") {
        self.role = role
        if !text.isEmpty { parts = [.text(text)] }
    }

    /// The spoken part only: this is what goes back to the model and onto the pasteboard.
    var text: String {
        parts.compactMap { part in
            if case .text(let text) = part { text.trimmingCharacters(in: .whitespacesAndNewlines) } else { nil }
        }
        .filter { !$0.isEmpty }
        .joined(separator: "\n\n")
    }

    mutating func apply(_ event: ChatEvent) {
        switch event {
        case .thinking(let delta):
            if case .thinking(let existing) = parts.last {
                parts[parts.count - 1] = .thinking(existing + delta)
            } else {
                parts.append(.thinking(delta))
            }
        case .text(let delta):
            if case .text(let existing) = parts.last {
                parts[parts.count - 1] = .text(existing + delta)
            } else {
                parts.append(.text(delta))
            }
        case .stepStarted(let step):
            parts.append(.step(step))
        case .stepFinished(let id, let failed):
            for index in parts.indices.reversed() {
                guard case .step(var step) = parts[index], step.id == id else { continue }
                step.state = failed ? .failed : .done
                parts[index] = .step(step)
                break
            }
        case .failed(let message):
            error = message
        case .question, .finished:
            break
        }
    }
}

/// Something the agent wants to know before it continues.
nonisolated struct ChatQuestion: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case choice([String])
        case confirm
        case text(placeholder: String)
    }

    let id: String
    let title: String
    var message = ""
    let kind: Kind
}

nonisolated enum ChatReply: Equatable, Sendable {
    case value(String)
    case confirmed(Bool)
    case cancelled

    var summary: String {
        switch self {
        case .value(let value): value
        case .confirmed(let yes): yes ? "Ja" : "Nein"
        case .cancelled: "Übersprungen"
        }
    }
}

nonisolated enum ChatEvent: Equatable, Sendable {
    case thinking(String)
    case text(String)
    case stepStarted(ChatStep)
    case stepFinished(id: String, failed: Bool)
    case question(ChatQuestion)
    case failed(String)
    case finished
}

/// Splits a byte stream on LF only. Line readers that also split on U+2028 would
/// cut a JSON record in half whenever the model writes that character.
nonisolated struct LineBuffer {
    private var bytes: [UInt8] = []

    mutating func push(_ byte: UInt8) -> Data? {
        guard byte == 0x0A else {
            bytes.append(byte)
            return nil
        }
        defer { bytes.removeAll(keepingCapacity: true) }
        if bytes.last == 0x0D { bytes.removeLast() }
        return Data(bytes)
    }
}
