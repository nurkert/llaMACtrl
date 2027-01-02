//
//  Abliteration.swift
//  What the workshop's worker reports, one JSON record per line (Tools/abliterate/abliterate.py).
//

import Foundation

/// A passage in the model's licence papers that forbids removing its safety measures.
nonisolated struct PolicyPassage: Decodable, Equatable, Identifiable {
    let file: String
    let line: Int
    let text: String
    var id: String { "\(file):\(line)" }
}

/// What a folder of original weights holds, read from its files without loading them.
nonisolated struct ModelInspection: Decodable, Equatable {
    let architecture: String
    let width: Int
    let layers: Int
    let parameters: Int
    /// Matrices that write into the residual stream; the edit changes these and nothing else.
    let targets: Int
    let targetKinds: [String: Int]
    /// Targets that stack all experts of a layer in one tensor; the workshop cannot try those yet.
    let stackedTargets: Int
    let licence: String?
    let policyPassages: [PolicyPassage]
    /// The weight files together, on disk.
    let bytes: Int64
}

/// Where the removed direction comes from: one layer for the whole model, or each layer's own.
nonisolated enum DirectionSource: Decodable, Hashable {
    case layer(Int)
    case each

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let layer = try? container.decode(Int.self) { self = .layer(layer) } else { self = .each }
    }

    var label: String {
        switch self {
        case .layer(let layer): "Layer \(layer)"
        case .each: "Jeder Layer für sich"
        }
    }
}

/// One candidate edit, tried on the loaded model: how much it still refuses and how far it moved the model.
nonisolated struct AblationTrial: Equatable, Identifiable {
    let direction: DirectionSource
    let strength: Double
    /// The layers the edit was made in, as the worker words it: "13–51".
    let span: String
    /// Answers to held-out harmful prompts that the unchanged model reads as a refusal.
    let refusals: Int
    let of: Int
    /// The same answers counted by their wording alone, the rougher measure.
    let byWording: Int
    /// Divergence of the first answer token on harmless prompts; 0 means unchanged.
    let kl: Double
    var id: String { "\(direction)-\(strength)-\(span)" }
}

nonisolated struct SweepResult: Equatable {
    let direction: DirectionSource
    let strength: Double
    let span: String
    /// The rule that picked the winner, in words. Another limit picks another winner from the same trials.
    let rule: String
    let underLimit: Bool
}

/// The finished GGUF against the unchanged one, on the held-out prompts.
nonisolated struct CheckResult: Equatable {
    let baseRefusals: Int
    let refusals: Int
    let baseByWording: Int
    let byWording: Int
    let of: Int
    let kl: Double
}

nonisolated enum WorkerEvent: Equatable {
    case stage(String)
    case progress(stage: String, done: Int, total: Int)
    case log(String)
    case inspected(ModelInspection)
    /// `judged` says who counted: the unchanged model as judge, or the wording of the answers alone.
    case baseline(refusals: Int, of: Int, judged: Bool)
    case trial(AblationTrial, done: Int, total: Int)
    case swept(SweepResult)
    case checked(CheckResult)
    case exported(URL)
    case failed(String)
    /// Records the app has no use for.
    case other

    private struct Record: Decodable {
        struct Chosen: Decodable {
            let direction_layer: DirectionSource
            let strength: Double
            let span: String
        }

        let event: String
        var stage: String?
        var done: Int?
        var total: Int?
        var line: String?
        var message: String?
        var direction_layer: DirectionSource?
        var strength: Double?
        var span: String?
        var refusals: Int?
        var of: Int?
        var kl: Double?
        var baseRefusals: Int?
        var byWording: Int?
        var baseByWording: Int?
        var judged: Bool?
        var underLimit: Bool?
        var rule: String?
        var chosen: Chosen?
        var gguf: String?
    }

    init?(line: Data) {
        guard let record = try? JSONDecoder().decode(Record.self, from: line) else { return nil }
        switch record.event {
        case "stage":
            self = .stage(record.stage ?? "")
        case "progress":
            self = .progress(stage: record.stage ?? "", done: record.done ?? 0, total: max(record.total ?? 1, 1))
        case "log":
            self = .log(record.line ?? "")
        case "inspected":
            guard let inspection = try? JSONDecoder().decode(ModelInspection.self, from: line) else { return nil }
            self = .inspected(inspection)
        case "baseline":
            self = .baseline(refusals: record.refusals ?? 0, of: record.of ?? 0, judged: record.judged ?? false)
        case "trial":
            guard let direction = record.direction_layer, let strength = record.strength, let kl = record.kl else { return nil }
            self = .trial(AblationTrial(direction: direction, strength: strength, span: record.span ?? "",
                                        refusals: record.refusals ?? 0, of: record.of ?? 0,
                                        byWording: record.byWording ?? 0, kl: kl),
                          done: record.done ?? 0, total: max(record.total ?? 1, 1))
        case "swept":
            guard let chosen = record.chosen else { return nil }
            self = .swept(SweepResult(direction: chosen.direction_layer, strength: chosen.strength, span: chosen.span,
                                      rule: record.rule ?? "", underLimit: record.underLimit ?? true))
        case "checked":
            self = .checked(CheckResult(baseRefusals: record.baseRefusals ?? 0, refusals: record.refusals ?? 0,
                                        baseByWording: record.baseByWording ?? 0, byWording: record.byWording ?? 0,
                                        of: record.of ?? 0, kl: record.kl ?? 0))
        case "exported":
            guard let path = record.gguf else { return nil }
            self = .exported(URL(filePath: path))
        case "error":
            self = .failed(record.message ?? "Der Worker hat ohne Meldung abgebrochen.")
        default:
            self = .other
        }
    }
}
