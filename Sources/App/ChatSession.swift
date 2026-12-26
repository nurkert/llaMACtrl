//
//  ChatSession.swift
//  One temporary conversation. It lives until it is reset or the app quits and is never saved.
//

import Foundation
import Observation

@Observable
final class ChatSession {
    private(set) var messages: [ChatMessage] = []
    private(set) var isResponding = false
    /// A question the agent is waiting on. The run continues once it is answered.
    private(set) var question: ChatQuestion?
    var draft = ""
    /// Answers come from the pi agent, which can use tools, and not straight from the model.
    var usesAgent = false
    var modelID: String?

    private var streaming: Task<Void, Never>?
    private var agent: AgentSession?

    var canSend: Bool {
        !isResponding && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func send(client: ChatClient, model: String) {
        guard canSend else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = ""
        let turns = (messages + [ChatMessage(role: .user, text: text)])
            .map { ChatClient.Turn(role: $0.role.rawValue, content: $0.text) }
            .filter { !$0.content.isEmpty }
        messages.append(ChatMessage(role: .user, text: text))
        messages.append(ChatMessage(role: .assistant))
        isResponding = true

        if usesAgent {
            askAgent(text, model: model)
        } else {
            streaming = Task {
                do {
                    for try await event in client.stream(model: model, turns: turns) {
                        guard !Task.isCancelled else { return }
                        apply(event)
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    apply(.failed(error.localizedDescription))
                }
                guard !Task.isCancelled else { return }
                apply(.finished)
            }
        }
    }

    func stop() {
        guard isResponding else { return }
        if usesAgent {
            if question != nil { answer(.cancelled) }
            agent?.abort()
        } else {
            streaming?.cancel()
            streaming = nil
            isResponding = false
        }
    }

    func answer(_ reply: ChatReply) {
        guard let question else { return }
        agent?.answer(question, with: reply)
        // The exchange stays visible in the answer it belongs to.
        if !messages.isEmpty {
            messages[messages.count - 1].parts.append(.step(ChatStep(
                id: question.id, title: question.title, detail: reply.summary, state: .done)))
        }
        self.question = nil
    }

    /// Forgets everything, including the agent's own memory of the conversation.
    func reset() {
        streaming?.cancel()
        streaming = nil
        agent?.shutdown()
        agent = nil
        messages = []
        question = nil
        isResponding = false
    }

    private func askAgent(_ text: String, model: String) {
        let agent = self.agent ?? AgentSession()
        if self.agent == nil {
            agent.onEvent = { [weak self] in self?.apply($0) }
            self.agent = agent
        }
        do {
            try agent.prompt(text, model: model)
        } catch {
            apply(.failed(error.localizedDescription))
            apply(.finished)
        }
    }

    private func apply(_ event: ChatEvent) {
        guard !messages.isEmpty else { return }
        switch event {
        case .question(let question):
            self.question = question
        case .finished:
            isResponding = false
            question = nil
        default:
            messages[messages.count - 1].apply(event)
        }
    }
}
