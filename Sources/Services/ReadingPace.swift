//
//  ReadingPace.swift
//

import Foundation

/// How fast a prompt is being read. The server reads a prompt in batches of a few thousand tokens
/// and moves its count only when a batch is through, so the count stands still for seconds and
/// then jumps. The pace is therefore a batch over the time it took, and it holds until the next
/// batch says otherwise; a batch that is overdue lowers it.
nonisolated struct ReadingPace {
    /// Seconds since the count last moved, or since reading began.
    private var waited = 0.0
    private var batch = 0
    private var pace = 0.0

    /// Takes the prompt tokens counted since the last call and the seconds since then.
    mutating func next(tokens: Int, isReading: Bool, seconds: Double) -> Double {
        waited += seconds
        if tokens > 0, waited > 0 {
            pace = Double(tokens) / waited
            batch = tokens
            waited = 0
            // The last batch of a prompt arrives when the answer has already begun.
            let reached = pace
            if !isReading { self = ReadingPace() }
            return reached
        }
        guard isReading else {
            self = ReadingPace()
            return 0
        }
        return min(pace, waited > 0 ? Double(batch) / waited : pace)
    }
}
