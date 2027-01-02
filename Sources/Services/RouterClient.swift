//
//  RouterClient.swift
//  The handful of llama-server router endpoints the app needs.
//

import Foundation

nonisolated struct RouterClient: Sendable {
    let baseURL: URL
    let apiKey: String?
    /// Names a server from before a rename still goes by (see ServerNames); every request is sent under those.
    var names: [String: String] = [:]

    private struct ModelList: Decodable {
        struct Entry: Decodable {
            struct Status: Decodable { let value: String }
            let id: String
            let status: Status
        }
        let data: [Entry]
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.timeoutIntervalForRequest = 5
        return URLSession(configuration: configuration)
    }()

    // Any HTTP answer counts: it means something already owns the port.
    func isResponding() async -> Bool {
        (try? await Self.session.data(from: baseURL.appending(path: "health"))) != nil
    }

    func isHealthy() async -> Bool {
        guard let (_, response) = try? await Self.session.data(from: baseURL.appending(path: "health")) else {
            return false
        }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }

    func modelStatuses() async throws -> [String: ModelStatus] {
        let (data, _) = try await send(request(path: "models"))
        let list = try JSONDecoder().decode(ModelList.self, from: data)
        return Dictionary(list.data.map { ($0.id, ModelStatus($0.status.value)) }) { first, _ in first }
    }

    func load(_ model: String) async throws { try await post("models/load", model: model) }
    func unload(_ model: String) async throws { try await post("models/unload", model: model) }

    /// The loaded model's counters; the router passes the request on to it.
    func metrics(model: String) async throws -> ServerMetrics {
        let (data, _) = try await send(request(path: "metrics", model: model))
        return ServerMetrics.parse(String(decoding: data, as: UTF8.self))
    }

    func slots(model: String) async throws -> [SlotState] {
        SlotState.parse(try await send(request(path: "slots", model: model)).0)
    }

    /// Writes a slot's context to a file in the server's save folder. Returns the tokens written.
    @discardableResult
    func saveSlot(_ slot: Int, model: String, file: String) async throws -> Int {
        try await slotAction("save", slot: slot, model: model, file: file, count: "n_saved")
    }

    /// Reads a saved context back into a slot. Returns the tokens the slot now holds.
    func restoreSlot(_ slot: Int, model: String, file: String) async throws -> Int {
        try await slotAction("restore", slot: slot, model: model, file: file, count: "n_restored")
    }

    private func slotAction(_ action: String, slot: Int, model: String, file: String, count: String) async throws -> Int {
        var request = request(path: "slots/\(slot)")
        request.url?.append(queryItems: [URLQueryItem(name: "action", value: action), URLQueryItem(name: "autoload", value: "false")])
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // The router finds the model in the body. A long context is gigabytes, so this may take a moment.
        request.httpBody = try JSONEncoder().encode(["model": names[model] ?? model, "filename": file])
        request.timeoutInterval = 120
        let (data, _) = try await send(request)
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?[count] as? Int ?? 0
    }

    private func request(path: String, model: String) -> URLRequest {
        var request = request(path: path)
        // Watching must never load a model: without this a poll with a stale name, sent just after
        // a client switched models, would make the router swap the old one back in.
        request.url?.append(queryItems: [URLQueryItem(name: "model", value: names[model] ?? model), URLQueryItem(name: "autoload", value: "false")])
        return request
    }

    private func post(_ path: String, model: String) async throws {
        var request = request(path: path)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["model": names[model] ?? model])
        _ = try await send(request)
    }

    private func request(path: String) -> URLRequest {
        var request = URLRequest(url: baseURL.appending(path: path))
        if let apiKey { request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        return request
    }

    private func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let (data, response) = try await Self.session.data(for: request)
        if let code = (response as? HTTPURLResponse)?.statusCode, !(200..<300).contains(code) {
            throw AppError.server(code == 401 ? "Der Server hat den API-Key abgelehnt." : "Server-Antwort \(code).")
        }
        return (data, response)
    }
}
