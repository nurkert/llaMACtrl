//
//  Journal.swift
//  What happened to the server and its models, and who asked for it. Never what was said.
//
//  With the server's log off, nothing told why a model had been loaded anew or when the server
//  came back. The journal holds one line per event: a time, a kind, a model's name, a cause.
//  No request, no prompt and no answer ever gets in here, so it stays on with the log off.
//

import Foundation

nonisolated struct JournalEntry: Codable, Equatable, Sendable, Identifiable {
    enum Kind: String, Codable, Sendable {
        case watchStarted
        case serverStarted, serverStopped, serverCrashed
        case modelLoading, modelLoaded, modelUnloaded, modelFailed
        /// Somebody asked for something: the entry that explains the event following it.
        case requested
        case contextSaved, contextRestored
        case settingsChanged, settingsRestored
        case engineChanged, presetProblem
        case alertRaised, alertCleared
    }

    /// What a request asks for, in `detail`.
    enum Action: String, Sendable { case start, stop, restart, load, unload }

    var time: Date
    var kind: Kind
    /// The model, or whatever else the event is about.
    var subject: String?
    /// Who or what set it off.
    var cause: String?
    var detail: String?

    var id: String { "\(time.timeIntervalSince1970) \(kind.rawValue) \(subject ?? "")" }

    /// One sentence for the list.
    var title: String {
        let name = subject ?? "Ein Modell"
        switch kind {
        case .watchStarted: return "Wachdienst gestartet"
        case .serverStarted: return "Server gestartet"
        case .serverStopped: return "Server gestoppt"
        case .serverCrashed: return "Server unerwartet beendet"
        case .modelLoading: return "\(name) wird geladen"
        case .modelLoaded: return "\(name) geladen"
        case .modelUnloaded: return "\(name) entladen"
        case .modelFailed: return "\(name) ließ sich nicht laden"
        case .requested:
            switch detail.flatMap(Action.init) {
            case .start: return "Auftrag: Server starten"
            case .stop: return "Auftrag: Server stoppen"
            case .restart: return "Auftrag: Server neu starten"
            case .load: return "Auftrag: \(name) laden"
            case .unload: return "Auftrag: \(name) entladen"
            case nil: return "Auftrag"
            }
        case .contextSaved: return "Kontext von \(name) gesichert"
        case .contextRestored: return "Kontext von \(name) zurückgeholt"
        case .settingsChanged: return "Einstellungen geändert"
        case .settingsRestored: return "Einstellungen zurückgesetzt"
        case .engineChanged: return "Neue Version von llama.cpp"
        case .presetProblem: return "\(name): Einstellung passt nicht zur Engine"
        case .alertRaised: return subject ?? "Warnung"
        case .alertCleared: return "Vorbei: \(subject ?? "Warnung")"
        }
    }

    /// Cause and detail as the list's second line; a request's detail is already in its title.
    var note: String {
        [cause, kind == .requested ? nil : detail].compactMap { $0 }.joined(separator: " · ")
    }
}

nonisolated enum Journal {
    /// The file is cut back to this many lines when it has grown to twice as many.
    static let kept = 2000

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()
    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()

    static func record(_ kind: JournalEntry.Kind, subject: String? = nil, cause: String? = nil, detail: String? = nil,
                       at time: Date = .now) {
        record(JournalEntry(time: time, kind: kind, subject: subject, cause: cause, detail: detail))
    }

    static func request(_ action: JournalEntry.Action, subject: String? = nil, by cause: String) {
        record(.requested, subject: subject, cause: cause, detail: action.rawValue)
    }

    /// The name this program goes by as a cause.
    static var me: String { ProcessInfo.processInfo.processName == "llamactl" ? "llamactl" : "App" }

    /// Appends one line. App, service and command line tool all write here; an append of one short
    /// line is atomic, so they need no lock between them.
    static func record(_ entry: JournalEntry) {
        guard var line = try? encoder.encode(entry) else { return }
        line.append(0x0a)
        let path = Paths.journal.path
        let file = open(path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard file >= 0 else { return }
        defer { close(file) }
        _ = line.withUnsafeBytes { write(file, $0.baseAddress, $0.count) }
    }

    static func parse(_ text: String) -> [JournalEntry] {
        // A line from a newer version with a kind this one does not know is skipped, not an error.
        text.split(separator: "\n").compactMap { try? decoder.decode(JournalEntry.self, from: Data($0.utf8)) }
    }

    /// The newest entries, oldest first.
    static func read(last count: Int = 500) -> [JournalEntry] {
        guard let text = try? String(contentsOf: Paths.journal, encoding: .utf8) else { return [] }
        return parse(text).suffix(count)
    }

    /// The newest request for this action that is not older than `seconds`, to name the cause of what followed.
    static func lastRequest(_ actions: Set<JournalEntry.Action>, subject: String? = nil, within seconds: Double = 45,
                            in entries: [JournalEntry], now: Date) -> JournalEntry? {
        entries.last { entry in
            entry.kind == .requested && entry.detail.flatMap(JournalEntry.Action.init).map(actions.contains) == true
                && (subject == nil || entry.subject == nil || entry.subject == subject)
                && now.timeIntervalSince(entry.time) <= seconds && entry.time <= now.addingTimeInterval(5)
        }
    }

    /// Called by the watch service now and then.
    static func trim() {
        guard let text = try? String(contentsOf: Paths.journal, encoding: .utf8) else { return }
        let lines = text.split(separator: "\n")
        guard lines.count > kept * 2 else { return }
        try? Data((lines.suffix(kept).joined(separator: "\n") + "\n").utf8).write(to: Paths.journal, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Paths.journal.path)
    }
}
