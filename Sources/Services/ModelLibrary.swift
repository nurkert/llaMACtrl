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

    static func save(_ document: IniDocument) throws {
        try document.text.write(to: Paths.presets, atomically: true, encoding: .utf8)
    }

    static func list() throws -> [LocalModel] {
        let document = try loadDocument()
        let presets = document.sections.compactMap { section -> LocalModel? in
            guard let path = document.value("model", in: section) else { return nil }
            let url = URL(filePath: path)
            return LocalModel(id: section, fileURL: url, fileSize: size(of: url),
                              contextSize: document.value("ctx-size", in: section).flatMap(Int.init),
                              draftTokens: document.value("spec-type", in: section) == nil
                                  ? nil : document.value("spec-draft-n-max", in: section).flatMap(Int.init),
                              hasVision: document.value("mmproj", in: section) != nil)
        }
        return presets.sorted { $0.id < $1.id }
    }

    // Plain files in the folder that no preset points at, for example after a manual copy.
    static func unregisteredFiles(known: [LocalModel]) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: Paths.models, includingPropertiesForKeys: nil)) ?? []
        let knownPaths = Set(known.map(\.fileURL.standardizedFileURL.path))
        return files.filter {
            $0.pathExtension.lowercased() == "gguf"
                && !$0.lastPathComponent.lowercased().hasPrefix("mmproj")
                && !knownPaths.contains($0.standardizedFileURL.path)
        }
    }

    // A hard link is instant and costs no disk space; other volumes fall back to a copy.
    @concurrent
    static func importFile(from source: URL) async throws {
        guard isGGUF(source) else { throw AppError.notGGUF(source.lastPathComponent) }
        let destination = Paths.models.appending(path: source.lastPathComponent)
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw AppError.alreadyExists(source.lastPathComponent)
        }
        try FileManager.default.createDirectory(at: Paths.models, withIntermediateDirectories: true)
        do {
            try FileManager.default.linkItem(at: source, to: destination)
        } catch {
            try FileManager.default.copyItem(at: source, to: destination)
        }
    }

    static func register(file: URL) throws {
        var document = try loadDocument()
        document.addSection(LocalModel.presetName(for: file.lastPathComponent),
                            values: LocalModel.defaultPreset(path: file.path))
        try save(document)
    }

    static func delete(_ model: LocalModel) throws {
        if model.fileExists {
            try FileManager.default.trashItem(at: model.fileURL, resultingItemURL: nil)
        }
        var document = try loadDocument()
        document.removeSection(model.id)
        try save(document)
    }

    static func update(_ model: LocalModel, contextSize: Int, draftTokens: Int?) throws {
        var document = try loadDocument()
        document.set("ctx-size", to: String(contextSize), in: model.id)
        document.setDraftTokens(draftTokens, in: model.id)
        try save(document)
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
