//
//  ModelSettings.swift
//  The per-model preset values the app lets the user choose, and what they cost in memory.
//

import Foundation

nonisolated enum CacheType: String, CaseIterable, Identifiable, Sendable {
    case f16, q8_0, q4_0

    var id: Self { self }

    var label: String {
        switch self {
        case .f16: "F16 (voll, am schnellsten)"
        case .q8_0: "Q8 (halb, langsamer)"
        case .q4_0: "Q4 (viertel, langsamer, Verlust)"
        }
    }

    /// Bytes per cached value; the quantized types store 32 values plus a 2-byte scale per block.
    var bytesPerValue: Double {
        switch self {
        case .f16: 2
        case .q8_0: 34.0 / 32
        case .q4_0: 18.0 / 32
        }
    }
}

nonisolated struct ModelSettings: Equatable, Sendable {
    /// Tokens one request may use. llama.cpp splits ctx-size evenly over the slots.
    var contextPerSlot: Int
    /// Requests answered at the same time.
    var slots: Int
    /// nil is "MTP off".
    var draftTokens: Int?
    var cache: CacheType
    /// Seconds without requests before the model leaves memory; nil keeps it loaded.
    var idleSeconds: Int?
    /// Reads the n-gram table from the SSD row by row instead of keeping it in memory.
    var tableOnDisk: Bool
    /// The thinking level requests get when they name none; nil leaves the model's own default.
    var reasoningEffort: String?
    /// Proposes text that already stands in the context, on top of the draft head or on its own.
    var reusesText: Bool

    static let textReuseType = "ngram-mod"
    static let contextChoices = [8192, 16384, 32768, 65536, 131_072, 262_144, 524_288, 1_048_576]
    static let idleChoices: [Int?] = [nil, 600, 1800, 3600]

    init(contextPerSlot: Int = 32768, slots: Int = 1, draftTokens: Int? = nil, cache: CacheType = .f16,
         idleSeconds: Int? = nil, tableOnDisk: Bool = false, reasoningEffort: String? = nil, reusesText: Bool = false) {
        self.contextPerSlot = contextPerSlot
        self.slots = slots
        self.draftTokens = draftTokens
        self.cache = cache
        self.idleSeconds = idleSeconds
        self.tableOnDisk = tableOnDisk
        self.reasoningEffort = reasoningEffort
        self.reusesText = reusesText
    }

    init(document: IniDocument, section: String) {
        let slots = max(document.value("parallel", in: section).flatMap(Int.init) ?? 1, 1)
        let total = document.value("ctx-size", in: section).flatMap(Int.init) ?? 32768
        self.init(
            contextPerSlot: total / slots,
            slots: slots,
            draftTokens: Self.speculationTypes(in: document, section: section).contains { $0.hasPrefix("draft-") }
                ? document.value("spec-draft-n-max", in: section).flatMap(Int.init) : nil,
            cache: document.value("cache-type-k", in: section).flatMap(CacheType.init) ?? .f16,
            idleSeconds: document.value("sleep-idle-seconds", in: section).flatMap(Int.init),
            tableOnDisk: document.value("override-tensor", in: section)?.contains(GGUFInfo.tableTensor) == true,
            reasoningEffort: document.value("reasoning-effort", in: section),
            reusesText: Self.speculationTypes(in: document, section: section).contains(Self.textReuseType)
        )
    }

    /// The entries of spec-type, which llama.cpp takes as a comma-separated list.
    static func speculationTypes(in document: IniDocument, section: String) -> [String] {
        (document.value("spec-type", in: section) ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    var totalContext: Int { contextPerSlot * slots }

    func apply(to document: inout IniDocument, section: String) {
        document.set("ctx-size", to: String(totalContext), in: section)
        document.set("parallel", to: String(slots), in: section)
        document.setDraftTokens(draftTokens, in: section)
        var types = Self.speculationTypes(in: document, section: section).filter { $0 != Self.textReuseType }
        if reusesText { types.append(Self.textReuseType) }
        if types.isEmpty {
            document.remove("spec-type", in: section)
        } else {
            document.set("spec-type", to: types.joined(separator: ","), in: section)
        }
        if let reasoningEffort {
            document.set("reasoning-effort", to: reasoningEffort, in: section)
        } else {
            document.remove("reasoning-effort", in: section)
        }
        if cache == .f16 {
            document.remove("cache-type-k", in: section)
            document.remove("cache-type-v", in: section)
        } else {
            document.set("cache-type-k", to: cache.rawValue, in: section)
            document.set("cache-type-v", to: cache.rawValue, in: section)
        }
        if let idleSeconds {
            document.set("sleep-idle-seconds", to: String(idleSeconds), in: section)
        } else {
            document.remove("sleep-idle-seconds", in: section)
        }
        // The table stays in a CPU buffer, and lazy mode reads its rows from the mapped file on demand.
        if tableOnDisk {
            document.set("override-tensor", to: "\(GGUFInfo.tableTensor)=CPU", in: section)
            document.set("lazy-mode", to: "on", in: section)
        } else {
            document.remove("override-tensor", in: section)
            document.remove("lazy-mode", in: section)
        }
    }

    static func contextLabel(_ tokens: Int) -> String {
        tokens >= 1_048_576 && tokens % 1_048_576 == 0 ? "\(tokens / 1_048_576)M" : "\(tokens / 1024)K"
    }

    static func idleLabel(_ seconds: Int?) -> String {
        guard let seconds else { return "Nie" }
        return seconds >= 3600 ? "Nach \(seconds / 3600) Std." : "Nach \(seconds / 60) Min."
    }
}

/// Where the memory of a loaded model goes, as far as the header tells.
nonisolated struct MemoryEstimate: Equatable, Sendable {
    /// Weights the GPU holds.
    var weights: Int64
    /// The n-gram table, when it is read from the SSD instead.
    var onDisk: Int64
    /// The KV cache for all slots; nil when the header does not describe the attention.
    var cache: Int64?
    /// Compute buffers. Not in the header: a rule of thumb that grows with the context.
    var buffers: Int64

    var gpu: Int64 { weights + (cache ?? 0) + buffers }

    enum Verdict: Equatable {
        case fits, tight, tooLarge
    }

    /// Fits with room to spare, fits with less than about 5 %, or does not fit.
    func verdict(budget: Int64) -> Verdict {
        if gpu <= budget * 95 / 100 { return .fits }
        return gpu <= budget ? .tight : .tooLarge
    }

    init(weights: Int64, onDisk: Int64, cache: Int64?, buffers: Int64) {
        self.weights = weights
        self.onDisk = onDisk
        self.cache = cache
        self.buffers = buffers
    }

    init(info: GGUFInfo, settings: ModelSettings, extra: Int64 = 0) {
        let table = settings.tableOnDisk ? info.tableBytes : 0
        weights = info.totalBytes - table + extra
        onDisk = table
        cache = info.cacheValuesPerToken.map {
            Int64((Double($0) * Double(settings.totalContext) * settings.cache.bytesPerValue).rounded())
        }
        // About 1 GiB at small contexts, growing to roughly 2 GiB at a million tokens.
        buffers = 1_073_741_824 + Int64(settings.totalContext) * 1024
    }
}
