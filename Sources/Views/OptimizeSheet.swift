//
//  OptimizeSheet.swift
//  Measures a few speed settings for one model and keeps the fastest.
//

import SwiftUI

struct OptimizeSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let item: LocalModel
    @State private var run = OptimizationRun()
    @State private var task: Task<Void, Never>?

    private var summary: (text: String, tint: Color)? {
        switch run.phase {
        case .idle, .running:
            nil
        case .finished(let best, let gain, let changed):
            changed
                ? ("\(best.label) ist \(gain.formatted(.percent.precision(.fractionLength(0)))) schneller und jetzt eingestellt.", .green)
                : ("Die bisherige Einstellung ist schon die schnellste. Es wurde nichts geändert.", .secondary)
        case .failed(let message):
            (message, .red)
        case .cancelled:
            ("Abgebrochen. Es wurde nichts geändert.", .secondary)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                IconTile(symbol: "hare.fill", tint: .orange, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tempo optimieren").font(.headline)
                    Text(item.title).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(20)

            Form {
                if run.trials.isEmpty {
                    Section {
                        Text("Die App probiert MTP, die Zahl der Threads und die Batch-Größe durch, misst jeweils die Token pro Sekunde und stellt das Schnellste ein. Die Antworten des Modells ändern sich dadurch nicht.")
                    } footer: {
                        Text("Das dauert einige Minuten. Der Server ist solange gestoppt und startet danach wieder.")
                    }
                } else {
                    Section {
                        ForEach(run.trials) { trial in
                            TrialRow(trial: trial, isBest: run.isBest(trial))
                        }
                    } header: {
                        HStack {
                            Text("Einstellung")
                            Spacer()
                            Text("Antworten · Lesen")
                        }
                    } footer: {
                        if let summary {
                            Text(summary.text).foregroundStyle(summary.tint)
                        } else {
                            Text("Jede Zeile lädt das Modell neu. Bitte den Mac solange nicht stark belasten.")
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(run.trials.count < 7)
        }
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .interactiveDismissDisabled(run.phase == .running)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                if run.phase == .running {
                    Button("Abbrechen") { task?.cancel() }
                } else if run.phase == .idle {
                    Button("Schließen") { dismiss() }
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                switch run.phase {
                case .idle:
                    Button("Messen") { task = Task { await model.optimize(item, run: run) } }
                case .running:
                    ProgressView().controlSize(.small)
                default:
                    Button("Fertig") { dismiss() }
                }
            }
        }
    }
}

private struct TrialRow: View {
    let trial: OptimizationRun.Trial
    let isBest: Bool

    var body: some View {
        LabeledContent {
            switch trial.outcome {
            case .running:
                ProgressView().controlSize(.small)
            case .measured(let result):
                Text("\(result.generation.formatted(.number.precision(.fractionLength(1)))) · \(result.prefill.formatted(.number.precision(.fractionLength(0)))) tok/s")
                    .monospacedDigit()
            case .failed(let message):
                Text("Nicht möglich").help(message)
            }
        } label: {
            HStack(spacing: 6) {
                Text(trial.tuning.label)
                if isBest {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                        .accessibilityLabel("Schnellste Einstellung")
                }
            }
        }
    }
}
