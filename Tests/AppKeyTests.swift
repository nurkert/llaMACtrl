//
//  AppKeyTests.swift
//  What the "Schlüssel" pane does: the app model issues, renames and revokes keys in the key file.
//

import Foundation
import Testing

extension StorageTests {
    @Test func theAppIssuesAndRevokesKeys() throws {
        let model = AppModel()
        model.reload()
        #expect(model.keys.map(\.name) == ["Standard"])

        model.addKey(named: "Laptop")
        #expect(model.errorMessage == nil)
        #expect(model.keys.map(\.name) == ["Standard", "Laptop"])
        let stored = APIKey.parse(try String(contentsOf: Paths.keys, encoding: .utf8))
        #expect(stored == model.keys)
        #expect(stored[1].value.hasPrefix("sk-local-"))
        #expect(stored[1].value != stored[0].value)
        let mode = try FileManager.default.attributesOfItem(atPath: Paths.keys.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)

        model.delete(stored[1])
        #expect(model.keys.map(\.name) == ["Standard"])
        #expect(APIKey.parse(try String(contentsOf: Paths.keys, encoding: .utf8)).count == 1)
    }
}
