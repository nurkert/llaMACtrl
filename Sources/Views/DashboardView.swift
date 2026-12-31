//
//  DashboardView.swift
//  Speed, load and use at a glance, live. The figures come from memory and are never stored.
//

import Charts
import SwiftUI

struct DashboardView: View {
    @Environment(AppModel.self) private var model

    private var board: Dashboard { model.dashboard }
    private let columns = [GridItem(.adaptive(minimum: 250), spacing: 14)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                LazyVGrid(columns: columns, spacing: 14) {
                    MetricCard(title: "Tempo", symbol: "speedometer", tint: .green,
                               value: Self.number(board.currentSpeed, digits: 1), unit: "Tokens/s",
                               detail: "Spitze \(Self.number(board.peakSpeed, digits: 1)) in den letzten 5 Minuten",
                               series: board.speed, ceiling: nil)
                    MetricCard(title: "GPU", symbol: "cpu", tint: .orange,
                               value: board.system?.gpuPercent.map(String.init) ?? "–", unit: "%",
                               detail: board.system?.gpuMemory.map { "\(Self.gigabytes($0)) von der GPU belegt" } ?? "Keine Angabe vom Treiber",
                               series: board.gpu, ceiling: 100)
                    MetricCard(title: "Arbeitsspeicher", symbol: "memorychip", tint: .blue,
                               value: board.system.map { Self.number(Double($0.memoryUsed) / 1_073_741_824, digits: 1) } ?? "–",
                               unit: board.system.map { "von \(Self.gigabytes($0.memoryTotal))" } ?? "",
                               detail: memoryDetail,
                               series: board.memory,
                               ceiling: board.system.map { Double($0.memoryTotal) / 1_073_741_824 })
                }
                RequestsCard(board: board, model: model.loadedModel)
                UsageCard(board: board)
            }
            .padding(20)
        }
        .task { await board.run(app: model) }
    }

    private var memoryDetail: String {
        guard let system = board.system else { return "" }
        let swap = system.swapUsed > 50_000_000 ? "Auslagerung \(Self.gigabytes(system.swapUsed))" : "Keine Auslagerung"
        return "\(swap) · Last \(Self.number(system.load, digits: 1))"
    }

    static func number(_ value: Double, digits: Int) -> String {
        value.formatted(.number.precision(.fractionLength(digits)))
    }

    static func gigabytes(_ bytes: Int64) -> String {
        "\(number(Double(bytes) / 1_073_741_824, digits: 1)) GB"
    }

    static func tokens(_ count: Double) -> String {
        count.formatted(.number.notation(.compactName).precision(.significantDigits(3)))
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
                LineMark(x: .value("Zeit", point.id), y: .value(title, point.value))
                    .foregroundStyle(tint)
            }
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
