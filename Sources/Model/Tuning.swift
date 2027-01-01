//
//  Tuning.swift
//  The preset values that change speed but never the answers, and what a
//  benchmark run measured for them.
//

import Foundation

nonisolated struct Tuning: Equatable, Sendable {
    /// nil is "MTP off".
    var draftTokens: Int?
    /// nil leaves the choice to llama.cpp.
    var threads: Int?
    /// Tokens the model computes in one go while reading a prompt.
    var microBatch: Int?
    /// Tokens a request hands over at once; it has to be at least the micro batch, and llama.cpp's own is 2048.
    var batch: Int? { microBatch.flatMap { $0 > 2048 ? $0 : nil } }

    init(draftTokens: Int? = nil, threads: Int? = nil, microBatch: Int? = nil) {
        self.draftTokens = draftTokens
        self.threads = threads
        self.microBatch = microBatch
    }

    init(document: IniDocument, section: String) {
        draftTokens = !ModelSettings.speculationTypes(in: document, section: section).contains { $0.hasPrefix("draft-") }
            ? nil : document.value("spec-draft-n-max", in: section).flatMap(Int.init)
        threads = document.value("threads", in: section).flatMap(Int.init)
        microBatch = document.value("ubatch-size", in: section).flatMap(Int.init)
    }

    var label: String {
        var parts = [draftTokens.map { "MTP ×\($0)" } ?? "MTP aus"]
        if let threads { parts.append("\(threads) Threads") }
        if let microBatch { parts.append("Batch \(microBatch)") }
        return parts.joined(separator: " · ")
    }

    func apply(to document: inout IniDocument, section: String) {
        document.setDraftTokens(draftTokens, in: section)
        if let threads {
            document.set("threads", to: String(threads), in: section)
        } else {
            document.remove("threads", in: section)
        }
        if let microBatch {
            document.set("ubatch-size", to: String(microBatch), in: section)
        } else {
            document.remove("ubatch-size", in: section)
        }
        // Only a micro batch above llama.cpp's own batch needs the batch raised with it; one the
        // user set by hand for another reason stays.
        if let batch {
            document.set("batch-size", to: String(batch), in: section)
        } else if let written = document.value("batch-size", in: section).flatMap(Int.init), written > 2048 {
            document.remove("batch-size", in: section)
        }
    }
}

nonisolated struct Measurement: Equatable, Sendable {
    /// Tokens per second while answering.
    var generation: Double
    /// Tokens per second while reading the prompt.
    var prefill: Double

    // Two runs of the same setup differ by a percent or two; less than this is noise.
    private static let margin = 1.03

    func answersFaster(than other: Measurement) -> Bool {
        generation > other.generation * Self.margin
    }

    /// For settings that only touch prompt reading: worth it when answering does not suffer.
    func readsFaster(than other: Measurement) -> Bool {
        prefill > other.prefill * Self.margin && generation >= other.generation * 0.98
    }
}

nonisolated extension IniDocument {
    mutating func setDraftTokens(_ count: Int?, in section: String) {
        guard let count else {
            // Only the drafting goes; text reuse (ngram-mod) is a separate setting and stays.
            let others = ModelSettings.speculationTypes(in: self, section: section).filter { !$0.hasPrefix("draft-") }
            if others.isEmpty { remove("spec-type", in: section) } else { set("spec-type", to: others.joined(separator: ","), in: section) }
            for key in ["spec-draft-n-max", "spec-draft-p-min"] { remove(key, in: section) }
            return
        }
        let types = ModelSettings.speculationTypes(in: self, section: section)
        // An existing draft type stays; a new one follows the draft file, and without a file it is the built-in head.
        if !types.contains(where: { $0.hasPrefix("draft-") }) {
            let file = value("spec-draft-model", in: section)?.lowercased() ?? ""
            set("spec-type", to: ([file.contains("dflash") ? "draft-dflash" : "draft-mtp"] + types).joined(separator: ","), in: section)
        }
        set("spec-draft-n-max", to: String(count), in: section)
        if value("spec-draft-p-min", in: section) == nil { set("spec-draft-p-min", to: "0.6", in: section) }
    }
}
