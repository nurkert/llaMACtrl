//
//  KeyStore.swift
//  The key file itself, and pi's copy of the key in ~/.pi/agent/auth.json.
//

import Foundation

nonisolated enum KeyStore {
    static func load() throws -> [APIKey] {
        guard FileManager.default.fileExists(atPath: Paths.keys.path) else {
            let keys = [APIKey.generate(name: "Standard")]
            try save(keys)
            return keys
        }
        return APIKey.parse(try String(contentsOf: Paths.keys, encoding: .utf8))
    }

    /// llama-server with an empty key file accepts every request, so the last key cannot be removed.
    static func save(_ keys: [APIKey]) throws {
        guard !keys.isEmpty else {
            throw AppError.server("Der letzte Schlüssel bleibt: Ohne Schlüssel nimmt der Server jede Anfrage an.")
        }
        try writePrivately(Data(APIKey.render(keys).utf8), to: Paths.keys)
    }

    static var piKey: String? {
        guard let data = try? Data(contentsOf: Paths.piAuth),
              let auth = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let provider = auth["llama.cpp"] as? [String: Any] else { return keyPiReadsByName }
        return provider["key"] as? String
    }

    /// pi-sync-models lets pi read the key named "Pi" from the key file on every request.
    private static var keyPiReadsByName: String? {
        guard let models = try? String(contentsOf: Paths.piModels, encoding: .utf8),
              models.contains(Paths.keys.lastPathComponent) else { return nil }
        return (try? load())?.first { $0.name == "Pi" }?.value
    }

    static func updatePiKey(to key: String) throws {
        let data = try Data(contentsOf: Paths.piAuth)
        guard var auth = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              var provider = auth["llama.cpp"] as? [String: Any] else { return }
        provider["key"] = key
        auth["llama.cpp"] = provider
        let updated = try JSONSerialization.data(
            withJSONObject: auth, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try writePrivately(updated, to: Paths.piAuth)
    }

    // Created private up front: an atomic write followed by chmod would leave
    // a short window with default permissions.
    private static func writePrivately(_ data: Data, to url: URL) throws {
        let temporary = url.deletingLastPathComponent().appending(path: ".\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil,
                                             attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            let handle = try FileHandle(forWritingTo: temporary)
            defer { try? handle.close() }
            try handle.write(contentsOf: data)
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
            // replaceItemAt carries over the old file's permissions, which may be wider.
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }
}
