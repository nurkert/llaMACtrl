//
//  WatchSettings.swift
//  What the watch service needs to know from the app, in a file both read.
//
//  The service runs without the app, so the app's own preferences are out of its reach.
//

import Foundation

nonisolated struct WatchSettings: Codable, Equatable, Sendable {
    var host = "127.0.0.1"
    var port = 8080
    /// Where the status page answers; 0 switches it off.
    var statusPort = 8090
    /// The WireGuard address the status page also answers on, for the devices on the allow list. Empty: this Mac only.
    var tunnelAddress = ""
    /// macOS notifications for trouble.
    var notifies = true
    /// Save what a model has read and put it back after a reload. The files are the conversations themselves.
    var keepsContexts = false

    init() {}

    // A file written by an older version lacks the newer fields; they keep their defaults.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        host = try values.decodeIfPresent(String.self, forKey: .host) ?? host
        port = try values.decodeIfPresent(Int.self, forKey: .port) ?? port
        statusPort = try values.decodeIfPresent(Int.self, forKey: .statusPort) ?? statusPort
        tunnelAddress = try values.decodeIfPresent(String.self, forKey: .tunnelAddress) ?? tunnelAddress
        notifies = try values.decodeIfPresent(Bool.self, forKey: .notifies) ?? notifies
        keepsContexts = try values.decodeIfPresent(Bool.self, forKey: .keepsContexts) ?? keepsContexts
    }

    var serverURL: URL { URL(string: "http://\(host):\(port)") ?? URL(string: "http://127.0.0.1:8080")! }

    static func load() -> WatchSettings {
        guard let data = try? Data(contentsOf: Paths.watchSettings),
              let settings = try? JSONDecoder().decode(WatchSettings.self, from: data) else { return WatchSettings() }
        return settings
    }

    func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(self).write(to: Paths.watchSettings, options: .atomic)
    }
}
