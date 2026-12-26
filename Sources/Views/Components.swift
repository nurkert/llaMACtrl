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
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(.quaternary.opacity(0.6), in: .capsule)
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
