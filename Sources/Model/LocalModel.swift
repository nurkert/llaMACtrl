//
//  LocalModel.swift
//  A GGUF file and/or its router preset.
//

import Foundation

nonisolated struct LocalModel: Identifiable, Equatable {
    let id: String
    let fileURL: URL
    let fileSize: Int64?
    var contextSize: Int?
    var draftTokens: Int?
    var hasVision = false

    var fileExists: Bool { fileSize != nil }
    var displayName: String { fileURL.deletingPathExtension().lastPathComponent }

    // "Qwen3.8-27B-Uncensored-Q4_K_M" → title "Qwen3.8 27B Uncensored", quantization "Q4_K_M".
    var title: String { Self.split(displayName).title }
    var quantization: String? { Self.split(displayName).quantization }

    static func split(_ name: String) -> (title: String, quantization: String?) {
        // A model split into shards is named after its first file, "…-00001-of-00002".
        var parts = name.replacing(/-\d{5}-of-\d{5}$/, with: "").components(separatedBy: "-")
        guard parts.count > 1, let last = parts.last,
              last.range(of: #"^(I?Q\d.*|B?F16|F32|MXFP4.*)$"#, options: [.regularExpression, .caseInsensitive]) != nil
        else { return (parts.joined(separator: " "), nil) }
        parts.removeLast()
        return (parts.joined(separator: " "), last)
    }
}

nonisolated enum ModelStatus: Equatable {
    case unloaded, loading, loaded, sleeping
    case other(String)

    init(_ value: String) {
        switch value {
        case "unloaded": self = .unloaded
        case "loading": self = .loading
        case "loaded": self = .loaded
        case "sleeping": self = .sleeping
        default: self = .other(value)
        }
    }

    var label: String {
        switch self {
        case .unloaded: "Nicht geladen"
        case .loading: "Lädt …"
        case .loaded: "Geladen"
        case .sleeping: "Schläft"
        case .other(let value): value
        }
    }
}

nonisolated extension LocalModel {
    // Preset names double as the API model id, so they stay URL- and shell-friendly.
    static func presetName(for fileName: String) -> String {
        let stem = (fileName as NSString).deletingPathExtension.lowercased()
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789.-_")
        let mapped = String(stem.map { allowed.contains($0) ? $0 : "-" })
        return mapped.isEmpty ? "modell" : mapped
    }

    static func defaultPreset(path: String) -> [(key: String, value: String)] {
        [("model", path), ("ctx-size", "32768"), ("flash-attn", "on"),
         ("n-gpu-layers", "99"), ("parallel", "1"), ("sleep-idle-seconds", "600")]
    }
}
