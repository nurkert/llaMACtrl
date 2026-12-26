//
//  StorageTests.swift
//  ModelLibrary and KeyStore against a scratch home, never the real one.
//

import Foundation
import Testing

// Serialized: LLAMA_CONTROL_HOME is process-wide.
@Suite(.serialized) struct StorageTests {
    let home: URL

    init() throws {
        home = FileManager.default.temporaryDirectory.appending(path: "llama-control-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home.appending(path: "llm-local/models"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appending(path: ".pi/agent"), withIntermediateDirectories: true)
        setenv("LLAMA_CONTROL_HOME", home.path, 1)
        try "; Notiz bleibt\n[alt]\nmodel = /weg.gguf\nctx-size = 8192\n".write(to: Paths.presets, atomically: true, encoding: .utf8)
    }

    private func makeGGUF(named name: String) throws -> URL {
        let url = home.appending(path: name)
        try Data("GGUF".utf8 + [UInt8](repeating: 0, count: 64)).write(to: url)
        return url
    }

    private func permissions(_ url: URL) throws -> Int {
        try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as! Int
    }

    @Test func `import hard-links the file and registers a preset`() async throws {
        let source = try makeGGUF(named: "Test Modell.gguf")
        try await ModelLibrary.importFile(from: source)
        try await ModelLibrary.register(file: Paths.models.appending(path: "Test Modell.gguf"))

        let imported = Paths.models.appending(path: "Test Modell.gguf")
        let links = try FileManager.default.attributesOfItem(atPath: imported.path)[.referenceCount] as? Int
        #expect(links == 2)
        let model = try #require(try ModelLibrary.list().first { $0.id == "test-modell" })
        #expect(model.fileExists)
        #expect(model.contextSize == 32768)
        #expect(try String(contentsOf: Paths.presets, encoding: .utf8).contains("; Notiz bleibt"))
    }

    @Test func `import refuses files that are not GGUF`() async throws {
        let fake = home.appending(path: "fake.gguf")
        try Data("nope".utf8).write(to: fake)
        await #expect(throws: AppError.self) { try await ModelLibrary.importFile(from: fake) }
    }

    @Test func `import refuses a name that already exists`() async throws {
        let source = try makeGGUF(named: "a.gguf")
        try await ModelLibrary.importFile(from: source)
        await #expect(throws: AppError.self) { try await ModelLibrary.importFile(from: source) }
    }

    @Test func `settings switch MTP on and off`() throws {
        let model = try #require(try ModelLibrary.list().first)
        try ModelLibrary.update(model, settings: ModelSettings(contextPerSlot: 4096, draftTokens: 4))
        var updated = try #require(try ModelLibrary.list().first)
        #expect(updated.contextSize == 4096)
        #expect(updated.draftTokens == 4)

        try ModelLibrary.update(updated, settings: ModelSettings(contextPerSlot: 4096, draftTokens: nil))
        updated = try #require(try ModelLibrary.list().first)
        #expect(updated.draftTokens == nil)
        #expect(!(try String(contentsOf: Paths.presets, encoding: .utf8)).contains("spec-"))
    }

    @Test func `deleting moves the file to the Trash and drops the preset`() async throws {
        let source = try makeGGUF(named: "loeschen.gguf")
        try await ModelLibrary.importFile(from: source)
        try await ModelLibrary.register(file: Paths.models.appending(path: "loeschen.gguf"))
        let model = try #require(try ModelLibrary.list().first { $0.id == "loeschen" })

        try ModelLibrary.delete(model)
        #expect(!FileManager.default.fileExists(atPath: model.fileURL.path))
        #expect(FileManager.default.fileExists(atPath: source.path))
        #expect(try ModelLibrary.list().allSatisfy { $0.id != "loeschen" })
    }

    @Test func `a missing key file is created private with one key`() throws {
        let keys = try KeyStore.load()
        #expect(keys.count == 1)
        #expect(try permissions(Paths.keys) == 0o600)
    }

    @Test func `saving keys keeps the file private`() throws {
        try KeyStore.save([APIKey.generate(name: "a"), APIKey.generate(name: "b")])
        #expect(try KeyStore.load().map(\.name) == ["a", "b"])
        #expect(try permissions(Paths.keys) == 0o600)
    }

    @Test func `the pi key is replaced without touching the rest of auth.json`() throws {
        try #"{"llama.cpp":{"type":"api_key","key":"alt","env":{"LLAMA_BASE_URL":"http://127.0.0.1:8080"}},"andere":{"key":"bleibt"}}"#
            .write(to: Paths.piAuth, atomically: true, encoding: .utf8)
        #expect(KeyStore.piKey == "alt")

        try KeyStore.updatePiKey(to: "neu")
        #expect(KeyStore.piKey == "neu")
        let auth = try JSONSerialization.jsonObject(with: Data(contentsOf: Paths.piAuth)) as! [String: Any]
        #expect((auth["andere"] as? [String: String])?["key"] == "bleibt")
        let provider = try #require(auth["llama.cpp"] as? [String: Any])
        #expect((provider["env"] as? [String: String])?["LLAMA_BASE_URL"] == "http://127.0.0.1:8080")
        #expect(try permissions(Paths.piAuth) == 0o600)
    }
}
