//
//  ChatClient.swift
//  Streams one answer from the router's OpenAI-compatible chat endpoint.
//

import Foundation

nonisolated struct ChatClient: Sendable {
    struct Turn: Encodable, Equatable, Sendable {
        let role: String
        let content: String
    }

    let baseURL: URL
    let apiKey: String?
    var names: [String: String] = [:]

    private struct Body: Encodable {
        let model: String
        let messages: [Turn]
        let stream: Bool
    }

    private struct Chunk: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable {
                let content: String?
                let reasoning: String?

                enum CodingKeys: String, CodingKey {
                    case content
                    case reasoning = "reasoning_content"
                }
            }
            let delta: Delta?
        }
        struct Failure: Decodable { let message: String }

        let choices: [Choice]?
        let error: Failure?
    }

    // The first request may have to wait for the router to load the model.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.timeoutIntervalForRequest = 900
        configuration.timeoutIntervalForResource = 24 * 3600
        return URLSession(configuration: configuration)
    }()

    func stream(model: String, turns: [Turn]) -> AsyncThrowingStream<ChatEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var request = URLRequest(url: baseURL.appending(path: "v1/chat/completions"))
                    request.httpMethod = "POST"
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    if let apiKey { request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
                    request.httpBody = try JSONEncoder().encode(Body(model: names[model] ?? model, messages: turns, stream: true))

                    let (bytes, response) = try await Self.session.bytes(for: request)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 200
                    guard (200..<300).contains(status) else {
                        var body = Data()
                        for try await byte in bytes { body.append(byte) }
                        throw AppError.server(Self.failureMessage(status: status, body: body))
                    }
                    var buffer = LineBuffer()
                    for try await byte in bytes {
                        guard let line = buffer.push(byte) else { continue }
                        for event in Self.events(fromLine: line) { continuation.yield(event) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// One server-sent line, "data: {…}". Anything else, including "[DONE]", carries nothing.
    static func events(fromLine line: Data) -> [ChatEvent] {
        let prefix = Data("data:".utf8)
        guard line.starts(with: prefix),
              let chunk = try? JSONDecoder().decode(Chunk.self, from: line.dropFirst(prefix.count)) else { return [] }
        if let error = chunk.error { return [.failed(error.message)] }
        guard let delta = chunk.choices?.first?.delta else { return [] }
        var events: [ChatEvent] = []
        if let reasoning = delta.reasoning, !reasoning.isEmpty { events.append(.thinking(reasoning)) }
        if let content = delta.content, !content.isEmpty { events.append(.text(content)) }
        return events
    }

    static func failureMessage(status: Int, body: Data) -> String {
        if status == 401 { return "Der Server hat den API-Key abgelehnt." }
        if let chunk = try? JSONDecoder().decode(Chunk.self, from: body), let error = chunk.error {
            return error.message
        }
        return "Server-Antwort \(status)."
    }
}
