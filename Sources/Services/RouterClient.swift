//
//  RouterClient.swift
//  The handful of llama-server router endpoints the app needs.
//

import Foundation

nonisolated struct RouterClient: Sendable {
    let baseURL: URL
    let apiKey: String?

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

    private func post(_ path: String, model: String) async throws {
        var request = request(path: path)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["model": model])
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
