//
//  APIKey.swift
//  The key file format llama-server reads: one key per line, "#" for comments.
//  A comment directly above a key is that key's name.
//

import Foundation
import Security

nonisolated struct APIKey: Identifiable, Equatable {
    var name: String
    var value: String
    var id: String { value }

    static func generate(name: String) -> APIKey {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            preconditionFailure("The system random generator failed; never fall back to a weak key.")
        }
        let token = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return APIKey(name: name, value: "sk-local-\(token)")
    }

    static func parse(_ text: String) -> [APIKey] {
        var keys: [APIKey] = []
        var pendingName: String?
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") {
                pendingName = line.dropFirst().trimmingCharacters(in: .whitespaces)
            } else if line.isEmpty {
                pendingName = nil
            } else {
                keys.append(APIKey(name: pendingName ?? "Standard", value: line))
                pendingName = nil
            }
        }
        return keys
    }

    static func render(_ keys: [APIKey]) -> String {
        keys.map { key in
            let name = key.name.components(separatedBy: .newlines).joined(separator: " ")
            return "# \(name)\n\(key.value)\n"
        }.joined()
    }
}
