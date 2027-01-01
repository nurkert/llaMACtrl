//
//  Alerts.swift
//  Trouble worth a notification: the Mac has no screen, and nobody watches the dashboard.
//

import Foundation

nonisolated struct Alert: Codable, Equatable, Sendable, Identifiable {
    var id: String
    var title: String
    var detail: String

    /// What the watch service knows at one moment.
    struct Input {
        /// The server is meant to run: launchd keeps it up while its flag file exists.
        var serverWanted = false
        var serverUp = false
        /// The model that has been loading the longest, and for how many seconds.
        var loading: (model: String, seconds: Double)?
        var system: SystemSample?
        var isSwapping = false
        /// The chip's hottest spot in °C.
        var chip: Double?
        var presetProblems = 0
        var probeBroken = false
    }

    static func all(_ input: Input) -> [Alert] {
        var list: [Alert] = []
        if input.serverWanted, !input.serverUp {
            list.append(Alert(id: "server", title: "Der Server antwortet nicht",
                              detail: "Er soll laufen, ist aber nicht erreichbar. Anfragen scheitern gerade."))
        }
        if let loading = input.loading, loading.seconds > 300 {
            list.append(Alert(id: "loading", title: "\(loading.model) lädt seit \(Int(loading.seconds / 60)) Minuten",
                              detail: "So lange dauert kein Laden. Vermutlich reicht der Speicher nicht."))
        }
        if let system = input.system {
            if system.thermal == .serious || system.thermal == .critical {
                let degrees = input.chip.map { " Der Chip hat \(Int($0.rounded())) °C." } ?? ""
                list.append(Alert(id: "heat", title: "Der Mac drosselt wegen Hitze",
                                  detail: "macOS nimmt Leistung weg.\(degrees) Für freie Luft um das Gerät sorgen."))
            }
            if system.pressure == .critical || input.isSwapping {
                list.append(Alert(id: "memory", title: "Der Speicher lagert aus",
                                  detail: "Das Tempo bricht ein. Kontext verkleinern oder andere Programme schließen."))
            }
            if system.diskFree > 0, system.diskFree < 20_000_000_000 {
                list.append(Alert(id: "disk", title: "Die SSD ist fast voll",
                                  detail: "Noch \(system.diskFree / 1_000_000_000) GB frei."))
            }
        }
        if input.presetProblems > 0 {
            list.append(Alert(id: "presets", title: "Einstellungen passen nicht zur Engine",
                              detail: "\(input.presetProblems) Einstellung\(input.presetProblems == 1 ? "" : "en") kennt die installierte Version von llama.cpp nicht. Das betroffene Modell wird nicht laden."))
        }
        if input.probeBroken {
            list.append(Alert(id: "probe", title: "Die Werkstatt passt nicht zur Engine",
                              detail: "Ihre Sonde baut nicht mehr gegen die installierte Version von llama.cpp. Der Server ist davon nicht betroffen."))
        }
        return list
    }
}

/// Lets a condition hold for a few looks before it counts, and be gone for a few before it is over:
/// a single bad reading is no reason to wake somebody.
nonisolated struct AlertTracker {
    static let looks = 3
    private var seen: [String: Int] = [:]
    private var missed: [String: Int] = [:]
    private(set) var active: [Alert] = []

    mutating func update(_ present: [Alert]) -> (raised: [Alert], cleared: [Alert]) {
        var raised: [Alert] = [], cleared: [Alert] = []
        for alert in present {
            missed[alert.id] = nil
            if let index = active.firstIndex(where: { $0.id == alert.id }) {
                active[index] = alert
                continue
            }
            seen[alert.id, default: 0] += 1
            if seen[alert.id] == Self.looks {
                active.append(alert)
                raised.append(alert)
                seen[alert.id] = nil
            }
        }
        for id in seen.keys where !present.contains(where: { $0.id == id }) { seen[id] = nil }
        for alert in active where !present.contains(where: { $0.id == alert.id }) {
            missed[alert.id, default: 0] += 1
            if missed[alert.id] == Self.looks {
                cleared.append(alert)
                missed[alert.id] = nil
            }
        }
        active.removeAll { alert in cleared.contains { $0.id == alert.id } }
        return (raised, cleared)
    }
}

nonisolated enum Notifier {
    /// A macOS notification. A command line tool has no bundle to send one from, so AppleScript does it.
    static func send(title: String, detail: String) {
        let script = "display notification \(Admin.appleScriptString(detail)) with title \"Llama Control\" subtitle \(Admin.appleScriptString(title))"
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }
}
