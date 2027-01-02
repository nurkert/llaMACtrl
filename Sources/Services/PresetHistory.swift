//
//  PresetHistory.swift
//  Earlier states of the presets, so a change that went wrong can be taken back.
//
//  Before the presets are overwritten the old file goes into a folder, and for every model the
//  section it last loaded with is remembered. The first answers "what did I change", the second
//  "what worked".
//

import Foundation

nonisolated enum PresetHistory {
    struct Snapshot: Identifiable, Equatable, Sendable {
        let url: URL
        /// When this state was replaced.
        let date: Date
        var id: String { url.lastPathComponent }
    }

    static let kept = 40

    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }()

    /// Keeps the text that is about to be replaced. The oldest states beyond `kept` go.
    static func keep(_ old: String, at date: Date = .now) {
        guard !old.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        try? FileManager.default.createDirectory(at: Paths.history, withIntermediateDirectories: true)
        var url = Paths.history.appending(path: "router-\(stamp.string(from: date)).ini")
        // Two changes within one second must not overwrite each other.
        var count = 1
        while FileManager.default.fileExists(atPath: url.path) {
            count += 1
            url = Paths.history.appending(path: "router-\(stamp.string(from: date))-\(count).ini")
        }
        try? old.write(to: url, atomically: true, encoding: .utf8)
        for snapshot in snapshots().dropFirst(kept) { try? FileManager.default.removeItem(at: snapshot.url) }
    }

    /// Newest first.
    static func snapshots() -> [Snapshot] {
        let files = (try? FileManager.default.contentsOfDirectory(at: Paths.history, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { url -> Snapshot? in
            let name = url.deletingPathExtension().lastPathComponent
            guard url.pathExtension == "ini", name.hasPrefix("router-"),
                  let date = stamp.date(from: String(name.dropFirst(7).prefix(15))) else { return nil }
            return Snapshot(url: url, date: date)
        }
        .sorted { ($0.date, $0.id) > ($1.date, $1.id) }
    }

    /// What differs between two states, one line per model: "glimmer: ctx-size 524288 → 262144".
    static func changes(from old: IniDocument, to new: IniDocument) -> [String] {
        var lines: [String] = []
        // A section that went and one that came with the same model file are one model under a new name.
        var formerName: [String: String] = [:]
        for section in new.sections where !old.sections.contains(section) {
            guard let file = new.value("model", in: section) else { continue }
            formerName[section] = old.sections.first { !new.sections.contains($0) && old.value("model", in: $0) == file }
        }
        for section in old.sections where !new.sections.contains(section) && !formerName.values.contains(section) {
            lines.append("\(section) entfernt")
        }
        for section in new.sections {
            let source = formerName[section] ?? section
            guard old.sections.contains(source) else {
                lines.append("\(section) hinzugefügt")
                continue
            }
            if source != section { lines.append("\(source) heißt jetzt \(section)") }
            let before = Dictionary(old.entries(in: source).map { ($0.key, $0.value) }) { first, _ in first }
            let after = Dictionary(new.entries(in: section).map { ($0.key, $0.value) }) { first, _ in first }
            let parts = Set(before.keys).union(after.keys).sorted().compactMap { key -> String? in
                switch (before[key], after[key]) {
                case let (was?, now?) where was != now: "\(key) \(short(was)) → \(short(now))"
                case (nil, let now?): "\(key) = \(short(now))"
                case (.some, nil): "\(key) entfernt"
                default: nil
                }
            }
            if !parts.isEmpty { lines.append("\(section): \(parts.joined(separator: ", "))") }
        }
        return lines
    }

    // Paths are long and only their end tells files apart.
    private static func short(_ value: String) -> String {
        value.hasPrefix("/") ? (value as NSString).lastPathComponent : value
    }

    // MARK: What worked

    private static func workingURL(_ model: String) -> URL {
        let name = model.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-" ? $0 : "_" }
        return Paths.workingPresets.appending(path: "\(String(name)).ini")
    }

    /// Remembers the section a model has just loaded with. Only when the presets are no newer than
    /// the running server: it read them at its start, and a later edit has not been tried yet.
    static func markWorking(_ model: String, serverStarted: Date?) {
        guard let text = try? String(contentsOf: Paths.presets, encoding: .utf8),
              let section = IniDocument(text: text).sectionText(model) else { return }
        if let serverStarted,
           let changed = (try? Paths.presets.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
           changed > serverStarted { return }
        try? FileManager.default.createDirectory(at: Paths.workingPresets, withIntermediateDirectories: true)
        try? section.write(to: workingURL(model), atomically: true, encoding: .utf8)
    }

    /// A renamed model keeps what is known to work; only the header line carries its name.
    static func renameWorking(_ old: String, to new: String) {
        guard let text = try? String(contentsOf: workingURL(old), encoding: .utf8) else { return }
        var document = IniDocument(text: text)
        document.renameSection(old, to: new)
        try? document.text.write(to: workingURL(new), atomically: true, encoding: .utf8)
        try? FileManager.default.removeItem(at: workingURL(old))
    }

    /// Forgets what worked for models that are gone.
    static func tidyWorking(models: [LocalModel]) {
        let wanted = Set(models.map { workingURL($0.id).lastPathComponent })
        for file in (try? FileManager.default.contentsOfDirectory(atPath: Paths.workingPresets.path)) ?? [] where !wanted.contains(file) {
            try? FileManager.default.removeItem(at: Paths.workingPresets.appending(path: file))
        }
    }

    /// The section the model last loaded with, if it differs from the one in the presets now.
    static func working(_ model: String, unlike document: IniDocument) -> String? {
        guard let text = try? String(contentsOf: workingURL(model), encoding: .utf8),
              text != document.sectionText(model) else { return nil }
        return text
    }
}
