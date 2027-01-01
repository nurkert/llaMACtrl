//
//  Dashboard.swift
//  Samples the server and the Mac every two seconds and keeps the last few minutes for the charts.
//

import Foundation

@Observable
final class Dashboard {
    struct Point: Identifiable, Equatable {
        let id: Int
        let value: Double
    }

    private(set) var speed: [Point] = []
    /// Prompt tokens read per second.
    private(set) var reading: [Point] = []
    private(set) var gpu: [Point] = []
    private(set) var memory: [Point] = []
    /// The chip's hottest spot in °C and the Mac's draw in watts; empty on a Mac that reports neither.
    private(set) var temperature: [Point] = []
    private(set) var power: [Point] = []
    private(set) var sensors: SensorSample?
    private(set) var system: SystemSample?
    private(set) var metrics: ServerMetrics?
    private(set) var slots: [SlotState] = []
    private(set) var loadedModel: String?

    static let interval = 1.0
    static let capacity = 300  // five minutes

    /// Counts the samples; the charts use it as their time axis.
    private(set) var tick = 0
    private var lastSlots: [SlotState] = []
    private var lastTime: Date?
    private var pace = ReadingPace()
    private var lastSwapOuts: UInt64?
    /// True when pages went to swap during the last minute.
    var isSwapping: Bool { swapTicks > 0 }
    private var swapTicks = 0

    /// Tokens per second over the last interval, all requests together.
    var currentSpeed: Double { speed.last?.value ?? 0 }
    var peakSpeed: Double { speed.map(\.value).max() ?? 0 }

    /// Runs until the task is cancelled, which SwiftUI does when the dashboard leaves the screen.
    func run(app: AppModel) async {
        // Readings from before the view went away would make the first speed a bogus average.
        lastSlots = []
        lastTime = nil
        pace = ReadingPace()
        while !Task.isCancelled {
            await sample(app: app)
            try? await Task.sleep(for: .seconds(Self.interval))
        }
    }

    private func sample(app: AppModel) async {
        tick += 1
        // Reading the Mac starts two programs, so it happens every other second; the server is asked every second.
        if tick % 2 == 1 || system == nil {
            let sample = await SystemSample.read()
            if let lastSwapOuts, sample.swapOuts > lastSwapOuts { swapTicks = 30 } else { swapTicks = max(swapTicks - 1, 0) }
            lastSwapOuts = sample.swapOuts
            system = sample
        }
        let sensors = await SensorReader.shared.read()
        self.sensors = sensors
        if let chip = sensors.chip { append(chip, to: &temperature) }
        if let watts = sensors.power { append(watts, to: &power) }
        append(Double(system?.gpuPercent ?? 0), to: &gpu)
        append(Double(system?.memoryUsed ?? 0) / 1_073_741_824, to: &memory)

        let model = app.loadedModel?.id
        if model != loadedModel { lastSlots = [] }
        loadedModel = model
        guard let model, app.server.state == .running else {
            metrics = nil
            slots = []
            append(0, to: &speed)
            append(0, to: &reading)
            pace = ReadingPace()
            return
        }
        slots = (try? await app.client.slots(model: model)) ?? []
        metrics = try? await app.client.metrics(model: model)
        // The server's totals only move when a request ends, so the live speed comes from the slots.
        let now = Date.now
        let seconds = lastTime.map { now.timeIntervalSince($0) } ?? 0
        append(smoothed(Self.rate(from: lastSlots, to: slots, seconds: seconds, of: \.decoded), after: speed), to: &speed)
        let read = Self.tokens(from: lastSlots, to: slots, of: \.promptProcessed)
        append(pace.next(tokens: read, isReading: slots.contains(where: \.isReading), seconds: seconds), to: &reading)
        lastSlots = slots
        lastTime = now
    }

    /// Tokens per second between two readings of the slots, all working slots together.
    /// A count that went back belongs to a new request and counts from zero.
    static func rate(from last: [SlotState], to slots: [SlotState], seconds: Double, of count: KeyPath<SlotState, Int>) -> Double {
        seconds > 0 ? Double(tokens(from: last, to: slots, of: count)) / seconds : 0
    }

    static func tokens(from last: [SlotState], to slots: [SlotState], of count: KeyPath<SlotState, Int>) -> Int {
        slots.filter(\.isProcessing).reduce(0) { sum, slot in
            let before = last.first { $0.id == slot.id }?[keyPath: count] ?? slot[keyPath: count]
            return sum + (slot[keyPath: count] >= before ? slot[keyPath: count] - before : slot[keyPath: count])
        }
    }

    /// The server reports progress in batches, so single readings jump between zero and double;
    /// the mean with the two readings before is what the eye should see. A full stop stays a stop.
    private func smoothed(_ value: Double, after series: [Point]) -> Double {
        let recent = series.suffix(3).map(\.value)
        guard value > 0 || recent.contains(where: { $0 > 0 }) else { return 0 }
        guard value > 0 || recent.last ?? 0 > 0 else { return 0 }
        return (recent.reduce(0, +) + value) / Double(recent.count + 1)
    }

    private func append(_ value: Double, to series: inout [Point]) {
        series.append(Point(id: tick, value: value))
        if series.count > Self.capacity { series.removeFirst(series.count - Self.capacity) }
    }
}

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
