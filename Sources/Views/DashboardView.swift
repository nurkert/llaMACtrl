//
//  DashboardView.swift
//  Speed, load and use at a glance, live. The figures come from memory and are never stored.
//

import Charts
import SwiftUI

struct DashboardView: View {
    @Environment(AppModel.self) private var model

    private var board: Dashboard { model.dashboard }
    // Two charts per row: four never fit, and three leave one alone on the next row.
    private let wide = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]
    private let narrow = Array(repeating: GridItem(.flexible(), spacing: 14), count: 4)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                StatusCard(board: board)
                InsightsCard(insights: Insight.all(system: board.system, isSwapping: board.isSwapping, metrics: board.metrics,
                                                   slots: board.slots, serverRuns: model.server.state == .running,
                                                   modelLoaded: model.loadedModel != nil))
                LazyVGrid(columns: wide, spacing: 14) {
                    MetricCard(title: "Schreiben", symbol: "speedometer", tint: .green,
                               value: Self.number(board.currentSpeed, digits: 1), unit: "Tokens/s",
                               detail: "Spitze \(Self.number(board.peakSpeed, digits: 1)) · Mittel \(board.metrics?.generationSpeed.map { Self.number($0, digits: 1) } ?? "–")",
                               series: board.speed, ceiling: nil)
                    MetricCard(title: "Lesen", symbol: "text.viewfinder", tint: .mint,
                               value: Self.number(board.reading.last?.value ?? 0, digits: 0), unit: "Tokens/s",
                               detail: "Mittel \(board.metrics?.promptSpeed.map { Self.number($0, digits: 0) } ?? "–") beim Einlesen von Prompts",
                               series: board.reading, ceiling: nil)
                    MetricCard(title: "GPU", symbol: "cpu", tint: .orange,
                               value: board.system?.gpuPercent.map(String.init) ?? "–", unit: "% ausgelastet",
                               detail: board.system?.gpuMemory.map { "\(Self.gigabytes($0)) von der GPU belegt" } ?? "Keine Angabe vom Treiber",
                               series: board.gpu, ceiling: 100)
                    MetricCard(title: "Arbeitsspeicher", symbol: "memorychip", tint: .blue,
                               value: board.system.map { Self.number(Double($0.memoryUsed) / 1_073_741_824, digits: 1) } ?? "–",
                               unit: board.system.map { "von \(Self.gigabytes($0.memoryTotal))" } ?? "",
                               detail: board.system.map { $0.swapUsed > 50_000_000 ? "Auslagerung \(Self.gigabytes($0.swapUsed))" : "Keine Auslagerung" } ?? "",
                               series: board.memory,
                               ceiling: board.system.map { Double($0.memoryTotal) / 1_073_741_824 })
                    if let sensors = board.sensors, sensors.chip != nil || sensors.power != nil {
                        MetricCard(title: "Temperatur", symbol: "thermometer.medium", tint: .red,
                                   value: sensors.chip.map { Self.number($0, digits: 0) } ?? "–", unit: "°C am Chip",
                                   detail: Self.cooling(sensors),
                                   series: board.temperature, ceiling: 110)
                        MetricCard(title: "Leistung", symbol: "bolt.fill", tint: .yellow,
                                   value: sensors.power.map { Self.number($0, digits: 0) } ?? "–", unit: "Watt",
                                   detail: Self.efficiency(watts: sensors.power, speed: board.currentSpeed,
                                                           peak: board.power.map(\.value).max()),
                                   series: board.power, ceiling: nil)
                    }
                }
                LazyVGrid(columns: narrow, spacing: 14) {
                    GaugeCard(title: "GPU-Speicher", symbol: "square.stack.3d.up", tint: .orange,
                              fraction: gpuFraction,
                              value: board.system?.gpuMemory.map(Self.gigabytes) ?? "–",
                              detail: model.system.map { "Grenze \(Self.gigabytes($0.gpuBudget))" } ?? "Grenze unbekannt")
                    GaugeCard(title: "Entwurfs-Treffer", symbol: "hare", tint: .green,
                              fraction: board.metrics?.acceptance,
                              value: board.metrics?.acceptance.map { "\(Self.number($0 * 100, digits: 0)) %" } ?? "–",
                              detail: board.metrics.map { "\(Self.tokens($0.acceptedTokens)) von \(Self.tokens($0.draftedTokens)) Vorschlägen übernommen" } ?? "Noch keine Vorschläge")
                    GaugeCard(title: "Größter Kontext", symbol: "arrow.up.left.and.arrow.down.right", tint: .indigo,
                              fraction: contextFraction,
                              value: board.metrics.map { Self.tokens(Double($0.largestContext)) } ?? "–",
                              detail: board.slots.first.map { "von \(ModelSettings.contextLabel($0.context)) pro Anfrage" } ?? "Kein Modell geladen")
                    GaugeCard(title: "Cache-Treffer", symbol: "bolt", tint: .teal,
                              fraction: cacheFraction,
                              value: cacheFraction.map { "\(Self.number($0 * 100, digits: 0)) %" } ?? "–",
                              detail: board.metrics.map { "\(Self.tokens($0.cachedTokens)) Prompt-Tokens nicht neu gelesen" } ?? "Noch keine Anfragen")
                }
                if let system = board.system { MemoryCard(sample: system, isSwapping: board.isSwapping) }
                RequestsCard(board: board, model: model.loadedModel)
                UsageCard(board: board)
                SystemCard(sample: board.system, system: model.system)
            }
            .padding(20)
        }
    }

    /// "Lüfter 3.813 U/min (72 %) · SSD 61 °C"
    static func cooling(_ sensors: SensorSample) -> String {
        var parts: [String] = []
        if let fan = sensors.fan {
            let share = sensors.fanFraction.map { " (\(number($0 * 100, digits: 0)) %)" } ?? ""
            parts.append(fan < 1 ? "Lüfter steht" : "Lüfter \(Int(fan.rounded()).formatted()) U/min\(share)")
        }
        if let storage = sensors.storage { parts.append("SSD \(number(storage, digits: 0)) °C") }
        return parts.isEmpty ? "Der ganze Mac, gemessen am heißesten Punkt" : parts.joined(separator: " · ")
    }

    /// While the model writes, what a token costs; else the highest draw seen.
    static func efficiency(watts: Double?, speed: Double, peak: Double?) -> String {
        let top = peak.map { "Spitze \(number($0, digits: 0)) W" } ?? "Der ganze Mac an der Steckdose"
        guard let watts, watts > 0, speed > 0.5 else { return top }
        return "\(top) · \(number(watts / speed, digits: 1)) Joule pro Token"
    }

    private var gpuFraction: Double? {
        guard let used = board.system?.gpuMemory, let budget = model.system?.gpuBudget, budget > 0 else { return nil }
        return min(Double(used) / Double(budget), 1)
    }

    private var contextFraction: Double? {
        guard let metrics = board.metrics, let context = board.slots.first?.context, context > 0 else { return nil }
        return min(Double(metrics.largestContext) / Double(context), 1)
    }

    // Cached and freshly read tokens together are everything the prompts contained.
    private var cacheFraction: Double? {
        guard let metrics = board.metrics, metrics.cachedTokens + metrics.promptTokens > 0 else { return nil }
        return metrics.cachedTokens / (metrics.cachedTokens + metrics.promptTokens)
    }

    static func number(_ value: Double, digits: Int) -> String {
        value.formatted(.number.precision(.fractionLength(digits)))
    }

    static func gigabytes(_ bytes: Int64) -> String {
        "\(number(Double(bytes) / 1_073_741_824, digits: 1)) GB"
    }

    /// Whole numbers up to 9999, then 12,3K and 1,2M.
    static func tokens(_ count: Double) -> String {
        count < 10_000 ? number(count, digits: 0) : count.formatted(.number.notation(.compactName).precision(.significantDigits(3)))
    }
}

/// What is loaded and whether it is working, in one line across the top.
private struct StatusCard: View {
    @Environment(AppModel.self) private var model
    let board: Dashboard

    private var busy: Bool { board.slots.contains(where: \.isProcessing) }
    private var state: String {
        guard model.server.state == .running else { return model.statusLine }
        guard model.loadedModel != nil else { return "Server läuft, kein Modell geladen" }
        if let reading = board.slots.first(where: \.isReading) {
            return "Liest einen Prompt: \(DashboardView.tokens(Double(reading.promptProcessed))) von \(DashboardView.tokens(Double(reading.promptToRead))) Tokens"
        }
        return busy ? "Schreibt eine Antwort" : "Bereit, wartet auf Anfragen"
    }

    var body: some View {
        HStack(spacing: 14) {
            ActivityTile(activity: model.activity, size: 52)
            VStack(alignment: .leading, spacing: 5) {
                Text(model.loadedModel?.title ?? "Kein Modell geladen").font(.title3.weight(.semibold))
                Text(state).font(.callout).foregroundStyle(.secondary).contentTransition(.opacity)
                if let item = model.loadedModel {
                    FlowLayout(spacing: 5) {
                        if let quantization = item.quantization { Chip(text: quantization) }
                        Chip(text: "\(item.settings.slots) × \(ModelSettings.contextLabel(item.settings.contextPerSlot)) Kontext", symbol: "square.stack")
                        if let draft = item.draftTokens { Chip(text: "Entwurf ×\(draft)", symbol: "hare") }
                        if item.settings.reusesText { Chip(text: "N-Gram", symbol: "repeat") }
                        if let effort = item.settings.reasoningEffort { Chip(text: "Denken: \(effort)", symbol: "brain") }
                        Chip(text: item.hasVision ? "Bilder" : "Keine Bilder", symbol: "photo")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 5) {
                Text(model.apiBaseURL).font(.callout.monospaced()).textSelection(.enabled)
                Text(model.system?.serverVersion.map { "llama.cpp \($0)" } ?? "llama.cpp")
                    .font(.caption).foregroundStyle(.secondary)
                Text("\(model.keys.count) Schlüssel · \(model.models.count) Modelle")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 16, style: .continuous))
    }
}

/// The insights on a tinted card, the way the dashboard shows them.
private struct InsightsCard: View {
    let insights: [Insight]

    var body: some View {
        InsightList(insights: insights)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(InsightList.tint(insights.first?.level ?? .good).opacity(0.12), in: .rect(cornerRadius: 16, style: .continuous))
    }
}

/// What the figures mean, in plain sentences; the most serious first.
struct InsightList: View {
    let insights: [Insight]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(insights) { insight in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: Self.symbol(insight.level))
                        .foregroundStyle(Self.tint(insight.level))
                        .frame(width: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(insight.title).font(.callout.weight(.semibold))
                        Text(insight.detail).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .animation(.snappy, value: insights)
    }

    private static func symbol(_ level: Insight.Level) -> String {
        switch level {
        case .good: "checkmark.circle.fill"
        case .note: "info.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        }
    }

    static func tint(_ level: Insight.Level) -> Color {
        switch level {
        case .good: .green
        case .note: .blue
        case .warning: .orange
        }
    }
}

/// Where the memory goes: one bar split by owner, the swap, and the largest programs.
private struct MemoryCard: View {
    let sample: SystemSample
    let isSwapping: Bool

    private var parts: [(name: String, bytes: Int64, tint: Color)] {
        [("Modell", sample.modelMemory, .indigo),
         ("macOS und Programme", sample.otherMemory, .blue),
         ("Dateicache", sample.fileCache, .teal),
         ("Frei", sample.memoryFree, .gray.opacity(0.35))]
    }

    var body: some View {
        Card(title: "Speicher im Detail", symbol: "chart.bar.xaxis", tint: .blue) {
            GeometryReader { geometry in
                HStack(spacing: 2) {
                    ForEach(parts, id: \.name) { part in
                        Rectangle().fill(part.tint.gradient)
                            .frame(width: max(geometry.size.width * Double(part.bytes) / Double(max(sample.memoryTotal, 1)) - 2, 0))
                    }
                }
                .clipShape(.rect(cornerRadius: 5, style: .continuous))
            }
            .frame(height: 16)
            .animation(.smooth(duration: 1.5), value: sample)
            .accessibilityHidden(true)
            FlowLayout(spacing: 14) {
                ForEach(parts, id: \.name) { part in
                    HStack(spacing: 5) {
                        Circle().fill(part.tint).frame(width: 8, height: 8)
                        Text(part.name).foregroundStyle(.secondary)
                        Text(DashboardView.gigabytes(part.bytes)).monospacedDigit()
                    }
                    .font(.caption)
                    .accessibilityElement(children: .combine)
                }
            }
            Divider()
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Auslagerung").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ProgressView(value: Double(sample.swapUsed), total: Double(max(sample.swapTotal, sample.swapUsed, 1)))
                        .tint(isSwapping ? .orange : .gray)
                    Text(sample.swapUsed < 50_000_000 ? "Nichts ausgelagert"
                         : "\(DashboardView.gigabytes(sample.swapUsed)) belegt · \(isSwapping ? "wird gerade größer" : "ruht")")
                        .font(.caption).monospacedDigit()
                    Text("Druck: \(Self.label(sample.pressure)) · komprimiert \(DashboardView.gigabytes(sample.compressed))")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Größte Programme").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(sample.processes.prefix(5)) { process in
                        HStack {
                            Text(process.name == SystemSample.serverProcess ? "Modell (llama-server)" : process.name)
                                .lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 8)
                            Text(DashboardView.gigabytes(process.bytes)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .font(.caption)
                        .accessibilityElement(children: .combine)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private static func label(_ pressure: SystemSample.Pressure) -> String {
        switch pressure {
        case .normal: "normal"
        case .tight: "erhöht"
        case .critical: "kritisch"
        }
    }
}

/// A share of something with a ring; the ring stays empty while the share is unknown.
private struct GaugeCard: View {
    let title: String
    let symbol: String
    let tint: Color
    let fraction: Double?
    let value: String
    let detail: String

    var body: some View {
        Card(title: title, symbol: symbol, tint: tint) {
            HStack(spacing: 14) {
                Gauge(value: fraction ?? 0) { EmptyView() }
                    .gaugeStyle(.accessoryCircularCapacity)
                    .tint(tint)
                    .animation(.smooth(duration: 1.2), value: fraction)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(value)
                        .font(.system(size: 24, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}

/// The Mac around the server: heat, load, disk, and the services that belong to the setup.
private struct SystemCard: View {
    let sample: SystemSample?
    let system: SystemInfo?

    var body: some View {
        Card(title: "System", symbol: "macmini", tint: .gray) {
            HStack(spacing: 0) {
                Figure(value: sample.map { Self.thermal($0.thermal) } ?? "–", label: "Temperatur")
                Divider().frame(height: 30)
                Figure(value: sample.map { DashboardView.number($0.load, digits: 1) } ?? "–", label: "Last (1 Minute)")
                Divider().frame(height: 30)
                Figure(value: sample.map { DashboardView.gigabytes($0.swapUsed) } ?? "–", label: "Auslagerung")
                Divider().frame(height: 30)
                Figure(value: sample.map { DashboardView.gigabytes($0.diskFree) } ?? "–", label: "Frei auf der SSD")
            }
            if let agents = system?.agents, !agents.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(agents) { agent in
                        StatusBadge(text: agent.title, tint: Self.tint(agent.state))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.quaternary.opacity(0.6), in: .capsule)
                    }
                }
            }
        }
    }

    private static func thermal(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: "Normal"
        case .fair: "Warm"
        case .serious: "Heiß"
        case .critical: "Kritisch"
        @unknown default: "Unbekannt"
        }
    }

    private static func tint(_ state: LoginAgent.State) -> Color {
        switch state {
        case .running: .green
        case .waiting: .blue
        case .failed: .red
        }
    }
}

private struct Card<Content: View>: View {
    let title: String
    let symbol: String
    let tint: Color
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                IconTile(symbol: symbol, tint: tint, size: 22)
                Text(title).font(.headline)
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.separator.opacity(0.5)))
    }
}

private struct MetricCard: View {
    let title: String
    let symbol: String
    let tint: Color
    let value: String
    let unit: String
    let detail: String
    let series: [Dashboard.Point]
    /// The top of the scale; nil lets the chart follow the data.
    let ceiling: Double?

    var body: some View {
        Card(title: title, symbol: symbol, tint: tint) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(value)
                    .font(.system(size: 34, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text(unit).font(.callout).foregroundStyle(.secondary)
            }
            .animation(.snappy, value: value)
            Chart(series) { point in
                AreaMark(x: .value("Zeit", point.id), y: .value(title, point.value))
                    .foregroundStyle(tint.opacity(0.18).gradient)
                    .interpolationMethod(.monotone)
                LineMark(x: .value("Zeit", point.id), y: .value(title, point.value))
                    .foregroundStyle(tint)
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            // A window of fixed width that moves with the newest sample: the curve glides to the left
            // instead of being redrawn, and each step takes as long as the wait for the next sample.
            .chartXScale(domain: ((series.last?.id ?? 0) - Dashboard.capacity)...(series.last?.id ?? 0))
            .animation(.linear(duration: Dashboard.interval), value: series)
            .chartXAxis(.hidden)
            .chartYAxis { AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) }
            .chartYScale(domain: 0...(ceiling ?? max(series.map(\.value).max() ?? 0, 10) * 1.15))
            .frame(height: 70)
            .accessibilityLabel("\(title), Verlauf der letzten 5 Minuten")
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .contain)
    }
}

private struct RequestsCard: View {
    let board: Dashboard
    let model: LocalModel?

    private var busy: Int { board.slots.filter(\.isProcessing).count }

    var body: some View {
        Card(title: "Anfragen", symbol: "arrow.left.arrow.right", tint: .indigo) {
            if let model {
                HStack(spacing: 6) {
                    Text(model.title).font(.callout.weight(.medium))
                    Chip(text: "\(busy) von \(board.slots.count) aktiv")
                    if let waiting = board.metrics?.deferred, waiting > 0 {
                        Chip(text: "\(waiting) warten", symbol: "hourglass")
                    }
                }
                ForEach(board.slots) { slot in
                    HStack(spacing: 10) {
                        Image(systemName: slot.isProcessing ? "circle.fill" : "circle")
                            .imageScale(.small)
                            .foregroundStyle(slot.isProcessing ? AnyShapeStyle(.green) : AnyShapeStyle(.tertiary))
                        Text("Platz \(slot.id + 1)").frame(width: 60, alignment: .leading)
                        ProgressView(value: Double(min(slot.promptTokens + slot.decoded, slot.context)),
                                     total: Double(max(slot.context, 1)))
                            .animation(.linear(duration: Dashboard.interval), value: slot)
                        Text(slot.isReading ? "liest \(DashboardView.tokens(Double(slot.promptProcessed))) von \(DashboardView.tokens(Double(slot.promptToRead)))"
                             : slot.isProcessing ? "schreibt, \(slot.decoded) Tokens" : "frei")
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary).frame(width: 150, alignment: .leading)
                        Text("\(DashboardView.tokens(Double(slot.promptTokens + slot.decoded))) von \(ModelSettings.contextLabel(slot.context))")
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                            .frame(width: 120, alignment: .trailing)
                    }
                    .accessibilityElement(children: .combine)
                }
            } else {
                Text("Kein Modell geladen. Die erste Anfrage lädt eines.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

private struct UsageCard: View {
    let board: Dashboard

    var body: some View {
        Card(title: "Nutzung seit dem Laden des Modells", symbol: "sum", tint: .teal) {
            if let metrics = board.metrics {
                HStack(spacing: 0) {
                    Figure(value: DashboardView.tokens(metrics.promptTokens), label: "Tokens gelesen")
                    Divider().frame(height: 30)
                    Figure(value: DashboardView.tokens(metrics.cachedTokens), label: "Aus dem Cache")
                    Divider().frame(height: 30)
                    Figure(value: DashboardView.tokens(metrics.generatedTokens), label: "Tokens geschrieben")
                    Divider().frame(height: 30)
                    Figure(value: metrics.promptSpeed.map { DashboardView.number($0, digits: 0) } ?? "–", label: "Lesen, Tokens/s")
                    Divider().frame(height: 30)
                    Figure(value: metrics.generationSpeed.map { DashboardView.number($0, digits: 1) } ?? "–", label: "Schreiben, Tokens/s")
                }
                Text("Die Zähler liegen nur im Arbeitsspeicher des Servers. Sie beginnen bei null, wenn ein Modell geladen wird, und werden nirgends gespeichert.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Noch keine Zahlen. Sie erscheinen, sobald ein Modell geladen ist.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

private struct Figure: View {
    let value: String
    let label: String

    var body: some View {
        VStack(spacing: 2) {
            Text(value).font(.title3.weight(.semibold)).monospacedDigit()
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}
