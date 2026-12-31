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
    private(set) var system: SystemSample?
    private(set) var metrics: ServerMetrics?
    private(set) var slots: [SlotState] = []
    private(set) var loadedModel: String?

    static let interval = 2.0
    static let capacity = 150  // five minutes

    private var tick = 0
    private var last: (generated: Double, time: Date)?
    private var lastSwapOuts: UInt64?
    /// True when pages went to swap during the last minute.
    var isSwapping: Bool { swapTicks > 0 }
    private var swapTicks = 0
    private var lastRead: (generated: Double, time: Date)?

    /// Tokens per second over the last interval, all requests together.
    var currentSpeed: Double { speed.last?.value ?? 0 }
    var peakSpeed: Double { speed.map(\.value).max() ?? 0 }

    /// Runs until the task is cancelled, which SwiftUI does when the dashboard leaves the screen.
    func run(app: AppModel) async {
        while !Task.isCancelled {
            await sample(app: app)
            try? await Task.sleep(for: .seconds(Self.interval))
        }
    }

    private func sample(app: AppModel) async {
        tick += 1
        let sample = await SystemSample.read()
        if let lastSwapOuts, sample.swapOuts > lastSwapOuts { swapTicks = 30 } else { swapTicks = max(swapTicks - 1, 0) }
        lastSwapOuts = sample.swapOuts
        system = sample
        append(Double(sample.gpuPercent ?? 0), to: &gpu)
        append(Double(sample.memoryUsed) / 1_073_741_824, to: &memory)

        let model = app.loadedModel?.id
        if model != loadedModel { last = nil; lastRead = nil }
        loadedModel = model
        guard let model, app.server.state == .running else {
            metrics = nil
            slots = []
            append(0, to: &speed)
            append(0, to: &reading)
            return
        }
        slots = (try? await app.client.slots(model: model)) ?? []
        metrics = try? await app.client.metrics(model: model)
        append(Self.rate(from: last, to: metrics?.generatedTokens, at: .now), to: &speed)
        if let generated = metrics?.generatedTokens { last = (generated, .now) }
        append(Self.rate(from: lastRead, to: metrics?.promptTokens, at: .now), to: &reading)
        if let read = metrics?.promptTokens { lastRead = (read, .now) }
    }

    /// Tokens per second between two readings of a counter; a counter that went back means the model restarted.
    static func rate(from last: (generated: Double, time: Date)?, to generated: Double?, at now: Date) -> Double {
        guard let last, let generated, generated >= last.generated else { return 0 }
        let seconds = now.timeIntervalSince(last.time)
        return seconds > 0 ? (generated - last.generated) / seconds : 0
    }

    private func append(_ value: Double, to series: inout [Point]) {
        series.append(Point(id: tick, value: value))
        if series.count > Self.capacity { series.removeFirst(series.count - Self.capacity) }
    }
}
