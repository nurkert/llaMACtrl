//
//  ModelLibrary.swift
//  The models folder and router.ini, kept in step.
//

import Foundation

nonisolated enum ModelLibrary {
    static func loadDocument() throws -> IniDocument {
        guard FileManager.default.fileExists(atPath: Paths.presets.path) else { return IniDocument(text: "") }
        return IniDocument(text: try String(contentsOf: Paths.presets, encoding: .utf8))
    }

    /// Writes the presets. The state they replace is kept, and the journal notes what changed.
    static func save(_ document: IniDocument, restoring: Bool = false) throws {
        let old = (try? String(contentsOf: Paths.presets, encoding: .utf8)) ?? ""
        guard old != document.text else { return }
        PresetHistory.keep(old)
        try document.text.write(to: Paths.presets, atomically: true, encoding: .utf8)
        let changes = PresetHistory.changes(from: IniDocument(text: old), to: document)
        Journal.record(restoring ? .settingsRestored : .settingsChanged, cause: Journal.me,
                       detail: changes.isEmpty ? "nur Notizen" : changes.joined(separator: "; "))
    }

    static func list() throws -> [LocalModel] {
        let document = try loadDocument()
        let presets = document.sections.compactMap { section -> LocalModel? in
            guard let path = document.value("model", in: section) else { return nil }
            let url = URL(filePath: path)
            return LocalModel(id: section, fileURL: url, fileSize: size(ofModel: url),
                              settings: ModelSettings(document: document, section: section),
                              hasVision: document.value("mmproj", in: section) != nil,
                              aliases: aliases(document.value("alias", in: section)))
        }
        return presets.sorted { $0.id < $1.id }
    }

    // Plain files in the folder that no preset points at, for example after a manual copy.
    // Of a split model only the first shard is listed: it stands for the whole model.
    static func unregisteredFiles(known: [LocalModel]) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: Paths.models, includingPropertiesForKeys: nil)) ?? []
        let knownPaths = Set(known.map(\.fileURL.standardizedFileURL.path))
        return files.filter {
            $0.pathExtension.lowercased() == "gguf"
                && !$0.lastPathComponent.lowercased().hasPrefix("mmproj")
                && !isLaterShard($0)
                && !knownPaths.contains($0.standardizedFileURL.path)
        }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func isLaterShard(_ url: URL) -> Bool {
        guard let match = url.lastPathComponent.firstMatch(of: /-(\d{5})-of-\d{5}\.gguf$/) else { return false }
        return Int(match.1) != 1
    }

    // A hard link is instant and costs no disk space; other volumes fall back to a copy.
    // The other shards of a split model come along.
    @concurrent
    static func importFile(from source: URL) async throws {
        guard isGGUF(source) else { throw AppError.notGGUF(source.lastPathComponent) }
        try FileManager.default.createDirectory(at: Paths.models, withIntermediateDirectories: true)
        for file in [source] + GGUFReader.otherShards(of: source) {
            let destination = Paths.models.appending(path: file.lastPathComponent)
            guard !FileManager.default.fileExists(atPath: destination.path) else {
                throw AppError.alreadyExists(file.lastPathComponent)
            }
            do {
                try FileManager.default.linkItem(at: file, to: destination)
            } catch {
                try FileManager.default.copyItem(at: file, to: destination)
            }
        }
    }

    /// Adds a preset for the file. When its header can be read, the preset fits the model:
    /// a context it supports, MTP when it has a prediction head, the n-gram table on the SSD.
    @concurrent
    static func register(file: URL) async throws {
        // The path goes into the preset file as it is. A line break would add settings of its own,
        // and "#" or ";" start a comment there and cut the path short.
        guard file.path.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0 != "#" && $0 != ";" }) else {
            throw AppError.server("Der Dateiname enthält Zeichen, die in der Konfiguration nicht erlaubt sind (#, ; oder Steuerzeichen). Bitte umbenennen.")
        }
        let info = try? await GGUFReader.read(file)
        var document = try loadDocument()
        // Two files can map to one name; the second gets a number instead of the first one's settings.
        let base = LocalModel.presetName(for: file.lastPathComponent)
        var name = base
        var number = 2
        while document.sections.contains(name) {
            name = "\(base)-\(number)"
            number += 1
        }
        document.addSection(name, values: LocalModel.defaultPreset(path: file.path))
        if let info {
            var settings = ModelSettings(document: document, section: name)
            settings.contextPerSlot = min(info.contextLength ?? settings.contextPerSlot, settings.contextPerSlot)
            if (info.integer("nextn_predict_layers") ?? 0) > 0 { settings.draftTokens = 2 }
            settings.tableOnDisk = info.hasTable
            settings.apply(to: &document, section: name)
        }
        try save(document)
    }

    static func delete(_ model: LocalModel) throws {
        for file in [model.fileURL] + GGUFReader.otherShards(of: model.fileURL)
        where FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.trashItem(at: file, resultingItemURL: nil)
        }
        var document = try loadDocument()
        document.removeSection(model.id)
        try save(document)
    }

    static func aliases(_ value: String?) -> [String] {
        (value ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Gives a model the name it goes by in the app, the API and every client. The name it had
    /// stays valid as an alias unless `keepingOld` is false, so nothing that uses it breaks.
    static func rename(_ model: LocalModel, to name: String, keepingOld: Bool = true) throws {
        if let problem = LocalModel.nameProblem(name, for: model, among: try list()) { throw AppError.server(problem) }
        guard name != model.id else { return }
        var document = try loadDocument()
        document.renameSection(model.id, to: name)
        var others = model.aliases.filter { $0 != name }
        if keepingOld, !others.contains(model.id) { others.append(model.id) }
        setAliases(others, of: name, in: &document)
        try save(document)
        // What is kept under the model's name follows it.
        if (try? String(contentsOf: Paths.warmModel, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) == model.id {
            try? Data((name + "\n").utf8).write(to: Paths.warmModel, options: .atomic)
        }
        PresetHistory.renameWorking(model.id, to: name)
    }

    static func removeAliases(of model: LocalModel) throws {
        var document = try loadDocument()
        setAliases([], of: model.id, in: &document)
        try save(document)
    }

    private static func setAliases(_ aliases: [String], of section: String, in document: inout IniDocument) {
        if aliases.isEmpty {
            document.remove("alias", in: section)
        } else {
            document.set("alias", to: aliases.joined(separator: ","), in: section)
        }
    }

    static func update(_ model: LocalModel, settings: ModelSettings) throws {
        var document = try loadDocument()
        settings.apply(to: &document, section: model.id)
        try save(document)
    }

    /// The first file and every other shard; nil when the first is missing.
    static func size(ofModel url: URL) -> Int64? {
        guard let first = size(of: url) else { return nil }
        return GGUFReader.otherShards(of: url).reduce(first) { $0 + (size(of: $1) ?? 0) }
    }

    private static func size(of url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? nil
    }

    private static func isGGUF(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 4)) == Data("GGUF".utf8)
    }
}
