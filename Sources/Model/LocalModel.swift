//
//  LocalModel.swift
//  A GGUF file (or the first of its shards) and its router preset.
//

import Foundation

nonisolated struct LocalModel: Identifiable, Equatable {
    let id: String
    let fileURL: URL
    /// All shards together; nil when the (first) file is missing.
    let fileSize: Int64?
    var settings = ModelSettings()
    var hasVision = false

    var fileExists: Bool { fileSize != nil }
    /// Tokens one request may use.
    var contextSize: Int { settings.contextPerSlot }
    var draftTokens: Int? { settings.draftTokens }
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
        // Unsloth's dynamic quantizations: "UD-Q6_K_XL" is one name.
        if parts.count > 1, parts.last == "UD" {
            parts.removeLast()
            return (parts.joined(separator: " "), "UD-" + last)
        }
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
        let stem = (fileName as NSString).deletingPathExtension.replacing(/-\d{5}-of-\d{5}$/, with: "").lowercased()
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789.-_")
        let mapped = String(stem.map { allowed.contains($0) ? $0 : "-" })
        return mapped.isEmpty ? "modell" : mapped
    }

    /// A new model starts as a server model: loaded until stopped, with a full-precision KV cache,
    /// since a quantized cache turns off the fused attention on Metal and halves prompt speed.
    /// Settings that depend on the model itself are added by `ModelSettings.apply`.
    static func defaultPreset(path: String) -> [(key: String, value: String)] {
        [("model", path), ("ctx-size", "32768"), ("flash-attn", "on"),
         ("n-gpu-layers", "99"), ("parallel", "1")]
    }
}
