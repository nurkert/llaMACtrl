//
//  Contexts.swift
//  Keeps what a model has read across a reload.
//
//  A model that is loaded again has forgotten every conversation, and the next request of a long
//  session reads its whole history anew: minutes for a hundred thousand tokens. The server can
//  write a slot's context to a file and read it back in under a second. The watch service saves a
//  slot once it has been quiet for a while and puts it back the moment the model comes up empty.
//
//  The files hold the conversations themselves, so this is off until the user asks for it.
//

import Foundation

/// Decides when to save and when to restore. It only looks at readings, so it can be tested.
nonisolated struct ContextPlan {
    enum Action: Equatable {
        case save(slot: Int)
        case restore(slot: Int)
    }

    /// A slot is saved after this long without work: a save rewrites the whole file, so not after every answer.
    static let quiet = 60.0
    /// Below this, reading anew is quicker than it is worth keeping a file for.
    static let minimum = 4000

    private var model: String?
    private var hasRestored = false
    private var quietSince: [Int: Date] = [:]
    /// The size each slot had when it was last saved.
    private var saved: [Int: Int] = [:]

    /// - Parameters:
    ///   - model: the loaded model, nil when none is.
    ///   - onDisk: the slots this model has a file for.
    mutating func next(model: String?, slots: [SlotState], onDisk: Set<Int>, now: Date) -> [Action] {
        if model != self.model { self = ContextPlan() }
        self.model = model
        guard model != nil, !slots.isEmpty else { return [] }

        // Only a model that has just come up gets its slots back: one that already works is never overwritten.
        if !hasRestored {
            hasRestored = true
            if slots.allSatisfy({ !$0.isProcessing && $0.promptTokens == 0 }) {
                return slots.map(\.id).filter(onDisk.contains).map(Action.restore)
            }
        }

        var actions: [Action] = []
        for slot in slots {
            guard !slot.isProcessing else {
                quietSince[slot.id] = nil
                continue
            }
            let since = quietSince[slot.id] ?? now
            quietSince[slot.id] = since
            if slot.promptTokens >= Self.minimum, saved[slot.id] != slot.promptTokens, now.timeIntervalSince(since) >= Self.quiet {
                actions.append(.save(slot: slot.id))
            }
        }
        return actions
    }

    mutating func didSave(_ slot: SlotState) { saved[slot.id] = slot.promptTokens }

    /// What a server about to stop should still write: every idle slot that has grown since its last save.
    func unsaved(_ slots: [SlotState]) -> [SlotState] {
        slots.filter { !$0.isProcessing && $0.promptTokens >= Self.minimum && saved[$0.id] != $0.promptTokens }
    }
}

nonisolated enum Contexts {
    static var isOn: Bool { WatchSettings.load().keepsContexts }

    /// Named after the model's file, with its size and date: a context only fits the weights it was
    /// computed with, and it outlives a new name for the model.
    static func fileName(_ model: LocalModel, slot: Int) -> String {
        let date = (try? model.fileURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let stamp = String(UInt64(model.fileSize ?? 0) &+ UInt64(date?.timeIntervalSince1970 ?? 0), radix: 36)
        let name = model.fileURL.deletingPathExtension().lastPathComponent.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-" ? $0 : "_" }
        return "\(String(name))~\(stamp)~\(slot).bin"
    }

    static func slotsOnDisk(of model: LocalModel) -> Set<Int> {
        Set((0..<8).filter { FileManager.default.fileExists(atPath: Paths.contexts.appending(path: fileName(model, slot: $0)).path) })
    }

    /// Makes the folder the server saves into, and removes the files no model can use any more;
    /// all of them when keeping is off.
    static func tidy(models: [LocalModel], isOn: Bool = Contexts.isOn) {
        if isOn {
            try? FileManager.default.createDirectory(at: Paths.contexts, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
        }
        let wanted = isOn ? Set(models.flatMap { model in (0..<8).map { fileName(model, slot: $0) } }) : []
        for file in (try? FileManager.default.contentsOfDirectory(atPath: Paths.contexts.path)) ?? [] where !wanted.contains(file) {
            try? FileManager.default.removeItem(at: Paths.contexts.appending(path: file))
        }
    }

    /// Writes every idle slot that is worth keeping. For the moment before a server is stopped or
    /// a model unloaded on purpose. Returns the tokens saved.
    @discardableResult
    static func saveIdle(of model: LocalModel, client: RouterClient, isOn: Bool = Contexts.isOn) async -> Int {
        guard isOn, let slots = try? await client.slots(model: model.id) else { return 0 }
        var total = 0
        for slot in slots where !slot.isProcessing && slot.promptTokens >= ContextPlan.minimum {
            total += (try? await client.saveSlot(slot.id, model: model.id, file: fileName(model, slot: slot.id))) ?? 0
        }
        if total > 0 { Journal.record(.contextSaved, subject: model.id, cause: Journal.me, detail: "\(total) Tokens, vor dem Entladen") }
        return total
    }
}
