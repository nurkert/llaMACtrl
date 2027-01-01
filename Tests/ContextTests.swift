//
//  ContextTests.swift
//  Keeping what a model has read across a reload.
//

import Foundation
import Testing

@Suite struct ContextTests {
    @Test("a context is saved once its slot is quiet and put back only into an empty model")
    func contextPlan() {
        func slot(_ id: Int, tokens: Int, busy: Bool = false) -> SlotState {
            SlotState(id: id, context: 100_000, isProcessing: busy, promptTokens: tokens, decoded: 0)
        }
        let start = Date(timeIntervalSince1970: 0)
        var plan = ContextPlan()
        // A model that has just come up gets back the slots it has a file for, once.
        #expect(plan.next(model: "a", slots: [slot(0, tokens: 0), slot(1, tokens: 0)], onDisk: [0], now: start) == [.restore(slot: 0)])
        #expect(plan.next(model: "a", slots: [slot(0, tokens: 0), slot(1, tokens: 0)], onDisk: [0], now: start + 5).isEmpty)
        // Working slots are left alone; a quiet one is saved after a minute, and not again until it has grown.
        let grown = slot(0, tokens: 50_000)
        #expect(plan.next(model: "a", slots: [slot(0, tokens: 50_000, busy: true)], onDisk: [0], now: start + 10).isEmpty)
        #expect(plan.next(model: "a", slots: [grown], onDisk: [0], now: start + 20).isEmpty)
        #expect(plan.next(model: "a", slots: [grown], onDisk: [0], now: start + 81) == [.save(slot: 0)])
        #expect(plan.unsaved([grown, slot(1, tokens: 100)]) == [grown])
        plan.didSave(grown)
        #expect(plan.next(model: "a", slots: [grown], onDisk: [0], now: start + 200).isEmpty)
        #expect(plan.unsaved([grown]).isEmpty)
        // Another model in memory starts over, and one that already holds a conversation is never overwritten.
        #expect(plan.next(model: "b", slots: [slot(0, tokens: 9000)], onDisk: [0], now: start + 300).isEmpty)
        #expect(plan.next(model: "b", slots: [slot(0, tokens: 0)], onDisk: [0], now: start + 305).isEmpty)
    }

    @Test func theSaveFolderIsOnlyPassedWhenContextsAreKept() {
        #expect(!ServerCommand.arguments(host: "127.0.0.1", port: 8080, keepsLog: false, keepsContexts: false).contains("--slot-save-path"))
        let kept = ServerCommand.arguments(host: "127.0.0.1", port: 8080, keepsLog: false, keepsContexts: true)
        #expect(kept.suffix(2) == ["--slot-save-path", Paths.contexts.path])
    }
}

/// Against a running router with a model that has read something: `LLAMA_CONTROL_TEST_ROUTER=http://127.0.0.1:8097/small`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["LLAMA_CONTROL_TEST_ROUTER"] != nil))
struct SlotFileTests {
    @Test func aSlotIsSavedAndReadBackThroughTheRouter() async throws {
        let address = try #require(URL(string: ProcessInfo.processInfo.environment["LLAMA_CONTROL_TEST_ROUTER"] ?? ""))
        let client = RouterClient(baseURL: address.deletingLastPathComponent(), apiKey: nil)
        let model = address.lastPathComponent
        let slot = try #require(try await client.slots(model: model).max { $0.promptTokens < $1.promptTokens })
        let saved = try await client.saveSlot(slot.id, model: model, file: "test~\(slot.id).bin")
        #expect(saved > 0 && saved == slot.promptTokens)
        try await client.unload(model)
        try await Task.sleep(for: .seconds(3))
        try await client.load(model)
        while try await client.modelStatuses()[model] != .loaded { try await Task.sleep(for: .seconds(1)) }
        #expect(try await client.restoreSlot(slot.id, model: model, file: "test~\(slot.id).bin") == saved)
    }
}
