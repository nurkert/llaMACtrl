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
    /// Other names the API accepts for this model, such as the one it had before it was renamed.
    var aliases: [String] = []

    var fileExists: Bool { fileSize != nil }
    /// Tokens one request may use.
    var contextSize: Int { settings.contextPerSlot }
    var draftTokens: Int? { settings.draftTokens }
    var displayName: String { fileURL.deletingPathExtension().lastPathComponent }

    // "Qwen3.8-27B-Uncensored-Q4_K_M" → title "Qwen3.8 27B Uncensored", quantization "Q4_K_M".
    /// A name the user gave is the title, everywhere. Without one the file name is tidied up.
    var title: String { isNamed ? id : Self.split(displayName).title }
    /// Whether the user chose the name, as opposed to the one derived from the file when it was added.
    var isNamed: Bool {
        let derived = Self.presetName(for: fileURL.lastPathComponent)
        // A second file with the same derived name got a number behind it.
        return id != derived && !(id.hasPrefix(derived + "-") && Int(id.dropFirst(derived.count + 1)) != nil)
    }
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

/// A server that was started before a model got its new name still knows it under the old one,
/// which the model keeps as an alias. This finds the name to use for each such model.
nonisolated enum ServerNames {
    /// The model's current name → the name the running server reports, where the two differ.
    static func older(for models: [LocalModel], reported: some Collection<String>) -> [String: String] {
        let reported = Set(reported)
        var names: [String: String] = [:]
        for model in models where !reported.contains(model.id) {
            if let old = model.aliases.first(where: reported.contains) { names[model.id] = old }
        }
        return names
    }

    /// The server's answer, told by the names the models have now.
    static func current<Value>(_ reported: [String: Value], older: [String: String]) -> [String: Value] {
        var result = reported
        for (name, old) in older {
            result[name] = reported[old]
            result[old] = nil
        }
        return result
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
    /// Why a name cannot be used, or nil. A name is the model's id in the API, so it has to survive
    /// URLs, shells and the preset file; and no two models may answer to the same one.
    static func nameProblem(_ name: String, for model: LocalModel, among models: [LocalModel]) -> String? {
        if name.isEmpty { return "Der Name fehlt." }
        if name.count > 48 { return "Höchstens 48 Zeichen." }
        guard name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }),
              name.first.map({ $0.isLetter || $0.isNumber }) == true else {
            return "Erlaubt sind Buchstaben, Ziffern, Punkt, Binde- und Unterstrich, ohne Leerzeichen und Umlaute."
        }
        if models.contains(where: { $0.id != model.id && ($0.id == name || $0.aliases.contains(name)) }) {
            return "So heißt schon ein anderes Modell."
        }
        return nil
    }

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
