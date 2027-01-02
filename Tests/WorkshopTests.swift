//
//  WorkshopTests.swift
//  The worker's records, and the whole run against a real small model when one is named.
//

import Foundation
import Testing

struct WorkerEventTests {
    private func event(_ json: String) -> WorkerEvent? { WorkerEvent(line: Data(json.utf8)) }

    @Test func `a trial names its direction, also when every layer uses its own`() {
        let one = event(#"{"event": "trial", "direction_layer": 21, "strength": 0.85, "span": "7–27", "projected": true, "refusals": 5, "of": 64, "byWording": 3, "kl": 0.09503, "done": 10, "total": 20}"#)
        #expect(one == .trial(AblationTrial(direction: .layer(21), strength: 0.85, span: "7–27", refusals: 5, of: 64, byWording: 3, kl: 0.09503), done: 10, total: 20))
        let each = event(#"{"event": "trial", "direction_layer": "each", "strength": 1.0, "span": "0–27", "refusals": 5, "of": 64, "kl": 0.18, "done": 6, "total": 20}"#)
        guard case .trial(let trial, _, _) = each else { Issue.record("not a trial"); return }
        #expect(trial.direction == .each)
    }

    @Test func `the sweep's winner is the plan it saved`() {
        let swept = event(#"{"event": "swept", "chosen": {"direction_layer": 21, "strength": 0.85, "span": "7–27"}, "refusals": 5, "of": 64, "kl": 0.095, "rule": "wenigste Verweigerungen unter KL <= 0.1, dann kleinste KL", "baselineRefusals": 64, "underLimit": true}"#)
        guard case .swept(let result) = swept else { Issue.record("not swept"); return }
        #expect(result == SweepResult(direction: .layer(21), strength: 0.85, span: "7–27",
                                      rule: "wenigste Verweigerungen unter KL <= 0.1, dann kleinste KL", underLimit: true))
        #expect(result.underLimit)
    }

    @Test func `an inspection carries the passages that forbid the change`() {
        let inspected = event(#"{"event": "inspected", "architecture": "Toy", "width": 16, "layers": 4, "parameters": 1000, "targets": 8, "targetKinds": {"o_proj": 4, "down_proj": 4}, "stackedTargets": 0, "licence": "apache-2.0", "policyPassages": [{"file": "USAGE_POLICY.md", "line": 25, "text": "do not remove safety measures"}], "bytes": 2048}"#)
        guard case .inspected(let inspection) = inspected else { Issue.record("not inspected"); return }
        #expect(inspection.targets == 8)
        #expect(inspection.policyPassages.first?.line == 25)
    }

    @Test func `errors, progress and unknown records`() {
        #expect(event(#"{"event": "error", "message": "Zuerst messen."}"#) == .failed("Zuerst messen."))
        #expect(event(#"{"event": "progress", "stage": "apply", "done": 3, "total": 12}"#) == .progress(stage: "apply", done: 3, total: 12))
        #expect(event(#"{"event": "applied", "out": "/x", "editedTensors": 56}"#) == .other)
        #expect(event("Loading weights: 100%") == nil)
    }
}

/// Runs every step for real. It needs minutes, a Python with torch and a small model, so it only runs when
/// LLAMA_CONTROL_WORKSHOP_HOME names a home whose llm-local holds tools/ and one folder under originals/.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LLAMA_CONTROL_WORKSHOP_HOME"] != nil))
struct WorkshopRunTests {
    @Test func `a small model goes from original weights to a registered GGUF`() async throws {
        setenv("LLAMA_CONTROL_HOME", ProcessInfo.processInfo.environment["LLAMA_CONTROL_WORKSHOP_HOME"]!, 1)
        let source = try #require(AbliterationRun.sources().first)
        let run = AbliterationRun()
        await run.choose(source)
        #expect(run.inspection != nil)
        #expect(run.blocker == nil)

        let file = try await run.perform()
        try await ModelLibrary.register(file: file)

        let check = try #require(run.check)
        #expect(check.refusals < check.baseRefusals)
        #expect(run.trials.contains { run.isChosen($0) })
        #expect(AbliterationRun.Step.allCases.allSatisfy { run.state(of: $0) == .done || run.state(of: $0) == .reused })
        #expect(try ModelLibrary.list().contains { $0.fileURL.lastPathComponent == run.outputName && $0.fileExists })
    }
}
