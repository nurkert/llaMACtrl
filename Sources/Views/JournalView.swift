//
//  JournalView.swift
//  What happened to the server and its models, newest first. No request is ever in here.
//

import SwiftUI

struct JournalView: View {
    let query: String
    @State private var entries: [JournalEntry] = []

    private var visible: [JournalEntry] {
        entries.reversed().filter { entry in
            query.isEmpty || entry.title.localizedCaseInsensitiveContains(query) || entry.note.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        Group {
            if visible.isEmpty {
                ContentUnavailableView(entries.isEmpty ? "Noch keine Ereignisse" : "Keine Treffer",
                                       systemImage: entries.isEmpty ? "list.bullet.clipboard" : "magnifyingglass",
                                       description: Text(entries.isEmpty ? "Hier steht, wann der Server gestartet, ein Modell geladen oder entladen wurde und wer das ausgelöst hat. Inhalte von Anfragen stehen nie darin." : ""))
            } else {
                List(visible) { entry in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Image(systemName: Self.symbol(entry.kind))
                            .foregroundStyle(Self.tint(entry.kind))
                            .frame(width: 18)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.title)
                            if !entry.note.isEmpty {
                                Text(entry.note).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                        }
                        Spacer(minLength: 12)
                        Text(entry.time, format: Self.time(entry.time))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .task {
            while !Task.isCancelled {
                let read = await Task.detached { Journal.read(last: 500) }.value
                if read != entries { entries = read }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    // Today needs no date.
    private static func time(_ date: Date) -> Date.FormatStyle {
        Calendar.current.isDateInToday(date)
            ? Date.FormatStyle(date: .omitted, time: .standard)
            : Date.FormatStyle(date: .numeric, time: .standard)
    }

    static func symbol(_ kind: JournalEntry.Kind) -> String {
        switch kind {
        case .watchStarted: "eye"
        case .serverStarted: "play.circle"
        case .serverStopped: "stop.circle"
        case .serverCrashed: "bolt.trianglebadge.exclamationmark"
        case .modelLoading: "arrow.down.circle"
        case .modelLoaded: "checkmark.circle"
        case .modelUnloaded: "eject"
        case .modelFailed: "xmark.octagon"
        case .requested: "hand.tap"
        case .contextSaved: "square.and.arrow.down"
        case .contextRestored: "arrow.uturn.backward.circle"
        case .settingsChanged: "slider.horizontal.3"
        case .settingsRestored: "clock.arrow.circlepath"
        case .engineChanged: "shippingbox"
        case .presetProblem, .alertRaised: "exclamationmark.triangle"
        case .alertCleared: "checkmark.seal"
        }
    }

    static func tint(_ kind: JournalEntry.Kind) -> Color {
        switch kind {
        case .serverCrashed, .modelFailed: .red
        case .presetProblem, .alertRaised: .orange
        case .modelLoaded, .serverStarted, .alertCleared, .contextRestored: .green
        default: .secondary
        }
    }
}
