//
//  OptimizationRun.swift
//  Tries speed settings one after another and keeps the fastest.
//
//  Only settings that leave the answers untouched are tried. The search goes
//  dimension by dimension, most effective first, and carries the winner on:
//  measuring every combination would take an hour, this takes minutes.
//

import Foundation
import Observation

@Observable
final class OptimizationRun {
    struct Trial: Identifiable {
        enum Outcome {
            case running
            case measured(Measurement)
            case failed(String)
        }

        let id = UUID()
        let tuning: Tuning
        var outcome = Outcome.running
    }

    enum Phase: Equatable {
        case idle
        case running
        /// `gain` is how much faster answers come, 0.12 for 12 %.
        case finished(best: Tuning, gain: Double, changed: Bool)
        case failed(String)
        case cancelled
    }

    private(set) var trials: [Trial] = []
    var phase = Phase.idle
    /// How much faster the winner reads a prompt, 0.12 for 12 %.
    private(set) var readingGain = 0.0

    /// What drafting costs while a prompt is read: the draft model has to read it too. Nothing can be
    /// set to avoid that, so it is only said. nil when both were not measured or the cost is small.
    var draftReadingCost: (with: Double, without: Double)? {
        func reading(_ drafting: Bool) -> Double? {
            trials.compactMap { trial -> Double? in
                guard case .measured(let result) = trial.outcome, (trial.tuning.draftTokens != nil) == drafting else { return nil }
                return result.prefill
            }.max()
        }
        guard let with = reading(true), let without = reading(false), without > with * 1.1 else { return nil }
        return (with, without)
    }

    /// Returns the fastest tuning and what it gains over the current one.
    func search(document: IniDocument, section: String) async throws -> (best: Tuning, gain: Double, changed: Bool) {
        trials = []
        readingGain = 0
        phase = .running
        let current = Tuning(document: document, section: section)
        guard let baseline = try await measure(current, document: document, section: section) else {
            throw AppError.server("Schon die aktuelle Einstellung ließ sich nicht messen. Details stehen im Log.")
        }
        var best = (tuning: current, result: baseline)

        // MTP: the draft head predicts several tokens at once. Whether that pays
        // depends on the model, the quantization and the Mac, so it is measured.
        var drafts: [(tuning: Tuning, result: Measurement)] = []
        for draft in [nil, 2, 3, 4] as [Int?] where draft != current.draftTokens {
            var candidate = current
            candidate.draftTokens = draft
            guard let result = try await measure(candidate, document: document, section: section) else { continue }
            drafts.append((candidate, result))
            // When a short draft already costs this much, longer ones only cost more.
            if draft != nil, result.generation < baseline.generation * 0.8 { break }
        }
        if let fastest = drafts.max(by: { $0.result.generation < $1.result.generation }),
           fastest.result.answersFaster(than: best.result) {
            best = fastest
        }

        // Threads: efficiency cores can slow the performance cores down.
        if best.tuning.threads != Benchmark.performanceCores {
            var candidate = best.tuning
            candidate.threads = Benchmark.performanceCores
            if let result = try await measure(candidate, document: document, section: section),
               result.answersFaster(than: best.result) {
                best = (candidate, result)
            }
        }

        // Batches only change how fast a prompt is read, and that is what a long session waits for
        // after every reload. Each size is tried; a larger one that gains nothing ends the row.
        for size in [1024, 2048, 4096] where size != best.tuning.microBatch {
            var candidate = best.tuning
            candidate.microBatch = size
            guard let result = try await measure(candidate, document: document, section: section) else { break }
            if result.readsFaster(than: best.result) {
                best = (candidate, result)
            } else if size > (best.tuning.microBatch ?? 512) {
                break
            }
        }
        readingGain = baseline.prefill > 0 ? best.result.prefill / baseline.prefill - 1 : 0

        return (best.tuning, best.result.generation / baseline.generation - 1, best.tuning != current)
    }

    func isBest(_ trial: Trial) -> Bool {
        guard case .finished(let best, _, _) = phase else { return false }
        return trial.tuning == best
    }

    // A setup the model cannot run counts as a failed trial, not as a failed search.
    private func measure(_ tuning: Tuning, document: IniDocument, section: String) async throws -> Measurement? {
        try Task.checkCancellation()
        var candidate = document
        tuning.apply(to: &candidate, section: section)
        trials.append(Trial(tuning: tuning))
        let index = trials.count - 1
        do {
            let result = try await Benchmark.measure(candidate, model: section)
            trials[index].outcome = .measured(result)
            return result
        } catch {
            if Task.isCancelled {
                trials.remove(at: index)
                throw CancellationError()
            }
            trials[index].outcome = .failed(error.localizedDescription)
            return nil
        }
    }
}

extension AppModel {
    /// Stops the server for the measurement, saves the winner and brings the server back.
    func optimize(_ item: LocalModel, run: OptimizationRun) async {
        let wasActive = server.state.isActive
        isOptimizing = true
        await stop()
        do {
            let document = try ModelLibrary.loadDocument()
            let outcome = try await run.search(document: document, section: item.id)
            if outcome.changed {
                // Loaded again, in case the file was edited while the measurement ran.
                var latest = try ModelLibrary.loadDocument()
                outcome.best.apply(to: &latest, section: item.id)
                try ModelLibrary.save(latest)
            }
            run.phase = .finished(best: outcome.best, gain: outcome.gain, changed: outcome.changed)
        } catch is CancellationError {
            run.phase = .cancelled
        } catch {
            run.phase = .failed(error.localizedDescription)
        }
        isOptimizing = false
        reload()
        if wasActive { await start() }
    }
}
