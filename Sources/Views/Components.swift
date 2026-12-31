//
//  Components.swift
//  Small building blocks shared by every pane.
//

import AppKit
import SwiftUI

extension ServerState {
    var label: String {
        switch self {
        case .stopped: "Gestoppt"
        case .starting: "Startet …"
        case .running: "Läuft"
        case .stopping: "Stoppt …"
        case .failed: "Fehler"
        }
    }

    var tint: Color {
        switch self {
        case .running: .green
        case .starting, .stopping: .orange
        case .failed: .red
        case .stopped: .gray
        }
    }

    var isBusy: Bool { self == .starting || self == .stopping }
}

extension ModelStatus {
    var tint: Color {
        switch self {
        case .loaded: .green
        case .loading: .orange
        case .sleeping: .indigo
        default: .secondary
        }
    }

    var symbol: String {
        switch self {
        case .loaded: "bolt.fill"
        case .loading: "arrow.down.circle"
        case .sleeping: "moon.zzz.fill"
        default: "circle.dashed"
        }
    }
}

/// The rounded, gradient-filled glyph System Settings puts in front of each row.
struct IconTile: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 26

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(tint.gradient, in: .rect(cornerRadius: size * 0.27, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// A small capsule for facts such as "56K" or "Bilder".
struct Chip: View {
    let text: String
    var symbol: String?

    var body: some View {
        HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol).imageScale(.small) }
            Text(text)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(.quaternary.opacity(0.6), in: .capsule)
    }
}

/// Whether a model always stays in memory; the keep-warm service reads the same flag file.
struct KeepWarmToggle: View {
    @State private var keepsWarm = !FileManager.default.fileExists(atPath: Paths.warmOff.path)

    var body: some View {
        Toggle("Modell immer geladen halten", isOn: $keepsWarm)
            .onChange(of: keepsWarm) { _, isOn in
                if isOn {
                    try? FileManager.default.removeItem(at: Paths.warmOff)
                } else {
                    FileManager.default.createFile(atPath: Paths.warmOff.path, contents: nil)
                }
            }
    }
}

/// Lays chips out in rows and starts a new row when one is full, so no chip is squeezed.
struct FlowLayout: Layout {
    var spacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(for: subviews, width: proposal.width ?? .infinity)
        return CGSize(width: rows.map(\.width).max() ?? 0,
                      height: rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(for: subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: .unspecified)
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private func rows(for subviews: Subviews, width: CGFloat) -> [(indices: [Int], width: CGFloat, height: CGFloat)] {
        var rows: [(indices: [Int], width: CGFloat, height: CGFloat)] = []
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if let last = rows.last, last.width + spacing + size.width <= width {
                rows[rows.count - 1] = (last.indices + [index], last.width + spacing + size.width, max(last.height, size.height))
            } else {
                rows.append(([index], size.width, size.height))
            }
        }
        return rows
    }
}

/// A coloured dot with a label; the dot breathes while something is in progress.
struct StatusBadge: View {
    let text: String
    let tint: Color
    var isBusy = false

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(tint)
                .frame(width: 7, height: 7)
                .shadow(color: tint.opacity(0.6), radius: isBusy ? 3 : 0)
                .phaseAnimator([false, true], trigger: isBusy) { dot, phase in
                    dot.opacity(isBusy && phase ? 0.35 : 1)
                }
            Text(text)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
}

/// Copies a value and confirms it with a checkmark that swaps back on its own.
struct CopyButton: View {
    let value: String
    var help = "Kopieren"
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
            copied = true
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(copied ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                .frame(width: 18)
        }
        .buttonStyle(.borderless)
        .help(copied ? "Kopiert" : help)
        .accessibilityLabel(help)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.4))
            copied = false
        }
    }
}

/// A labelled value that can be copied, and hidden when it is secret.
struct ValueRow: View {
    let title: String
    let value: String
    var secret = false
    @State private var isRevealed = false

    var body: some View {
        LabeledContent {
            HStack(spacing: 10) {
                Text(secret && !isRevealed ? String(repeating: "•", count: 18) : value)
                    .font(.body.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .contentTransition(.opacity)
                if secret {
                    Button(isRevealed ? "Verbergen" : "Anzeigen", systemImage: isRevealed ? "eye.slash" : "eye") {
                        withAnimation(.snappy) { isRevealed.toggle() }
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .contentTransition(.symbolEffect(.replace))
                    .help(isRevealed ? "Verbergen" : "Anzeigen")
                }
                CopyButton(value: value, help: "\(title) kopieren")
            }
        } label: {
            Text(title)
        }
    }
}

/// The "…" menu at the end of a row.
struct RowMenu<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        Menu {
            content
        } label: {
            Image(systemName: "ellipsis.circle")
                .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Weitere Aktionen")
        .accessibilityLabel("Weitere Aktionen")
    }
}

/// What the server is doing, as one of the dotted orbs (ThinkingOrbs, vendored under Sources/Vendor).
/// One activity, one animation, everywhere in the app: the overview, the dashboard, the toolbar.
enum Activity: Equatable {
    case off, connecting, loading, idle, reading, writing

    var orb: OrbState {
        switch self {
        case .off, .idle: .breathing
        case .connecting: .connecting
        case .loading: .weaving
        case .reading: .searching
        case .writing: .composing
        }
    }

    var tint: Color {
        switch self {
        case .off: .gray
        case .connecting, .loading: .orange
        case .idle: .blue
        case .reading: .mint
        case .writing: .green
        }
    }
}

extension AppModel {
    var activity: Activity {
        switch server.state {
        case .stopped, .failed: return .off
        case .starting, .stopping: return .connecting
        case .running:
            if primaryStatus == .loading { return .loading }
            guard loadedModel != nil else { return .off }
            if dashboard.slots.contains(where: \.isReading) { return .reading }
            return dashboard.slots.contains(where: \.isProcessing) ? .writing : .idle
        }
    }
}

/// The orb on a tinted tile, the app's large status glyph. It stands still while the server is off.
struct ActivityTile: View {
    let activity: Activity
    var size: CGFloat = 84
    /// The failed state keeps its red even though nothing moves.
    var tint: Color?

    var body: some View {
        ThinkingOrb(state: activity.orb, size: .px64, theme: .dark, paused: activity == .off, displaySize: size * 0.72)
            .frame(width: size, height: size)
            .background((tint ?? activity.tint).gradient, in: .rect(cornerRadius: size * 0.26, style: .continuous))
            .shadow(color: (tint ?? activity.tint).opacity(0.35), radius: size / 6, y: size / 14)
            .animation(.smooth, value: activity)
    }
}
