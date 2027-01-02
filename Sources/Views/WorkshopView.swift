//
//  WorkshopView.swift
//  Takes a model's original weights, removes the direction it refuses along
//  and puts the result into the model list. The work itself is AbliterationRun's.
//

import SwiftUI

struct WorkshopView: View {
    @Environment(AppModel.self) private var model
    @State private var sources: [URL] = []
    @State private var isChoosingFolder = false
    @State private var task: Task<Void, Never>?

    private var run: AbliterationRun { model.workshop }
    private var isRunning: Bool { run.phase == .running }

    var body: some View {
        Form {
            SourceSection(sources: sources, chooseFolder: { isChoosingFolder = true })
            if let inspection = run.inspection {
                if !inspection.policyPassages.isEmpty { LicenceSection(inspection: inspection) }
                SettingsSection()
                if run.phase != .idle {
                    StepsSection()
                    if run.check != nil || run.phase == .finished { ResultSection() }
                    if !run.trials.isEmpty { TrialsSection() }
                }
            }
        }
        .formStyle(.grouped)
        .toolbar {
            ToolbarItem {
                if isRunning {
                    Button("Abbrechen", systemImage: "stop.fill") { task?.cancel() }
                        .help("Den Lauf abbrechen. Die Messung bleibt erhalten.")
                } else {
                    Button("Starten", systemImage: "play.fill") { task = Task { await model.abliterate() } }
                        .disabled(run.blocker != nil)
                        .help(run.blocker ?? "Messen, ausprobieren, schreiben, prüfen und als GGUF einbinden")
                }
            }
        }
        .fileImporter(isPresented: $isChoosingFolder, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let folder): Task { await run.choose(folder) }
            case .failure(let error): model.errorMessage = error.localizedDescription
            }
        }
        .onAppear { sources = AbliterationRun.sources() }
    }
}

private struct SourceSection: View {
    @Environment(AppModel.self) private var model
    let sources: [URL]
    let chooseFolder: () -> Void

    private var run: AbliterationRun { model.workshop }

    var body: some View {
        Section {
            LabeledContent("Originalgewichte") {
                Menu(run.source?.lastPathComponent ?? "Wählen") {
                    ForEach(sources, id: \.self) { folder in
                        Button(folder.lastPathComponent) { Task { await run.choose(folder) } }
                    }
                    if !sources.isEmpty { Divider() }
                    Button("Anderer Ordner …", action: chooseFolder)
                }
                .fixedSize()
                .disabled(run.phase == .running)
            }
            if run.isInspecting {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity)
            } else if let inspection = run.inspection {
                LabeledContent("Architektur", value: inspection.architecture)
                LabeledContent("Größe", value: "\(Self.billions(inspection.parameters)) Mrd. Parameter · \(inspection.layers) Layer")
                LabeledContent("Wird verändert") {
                    Text("\(inspection.targets) Matrizen (\(inspection.targetKinds.keys.sorted().joined(separator: ", ")))")
                        .foregroundStyle(inspection.targets == 0 ? .red : .secondary)
                }
                LabeledContent("Platz für den Lauf") {
                    Text("etwa \(AbliterationRun.gigabytes(run.diskNeeded(inspection))) GB auf der Platte · \(AbliterationRun.gigabytes(run.memoryNeeded(inspection))) GB im Speicher")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Lizenz", value: inspection.licence ?? "nicht angegeben")
            } else if let error = run.inspectionError {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }
        } header: {
            Text("Modell")
        } footer: {
            Text("Gebraucht wird das Modell in seiner Originalform: ein Ordner mit config.json und safetensors-Dateien, am besten unter ~/llm-local/originals. Ein GGUF lässt sich nicht editieren. Das Original bleibt unverändert.")
        }
    }

    private static func billions(_ parameters: Int) -> String {
        (Double(parameters) / 1e9).formatted(.number.precision(.fractionLength(1)))
    }
}

/// The model's own papers forbid this change. The passage is shown word for word, and the run
/// stays blocked until the user states that it does not apply to them.
private struct LicenceSection: View {
    @Environment(AppModel.self) private var model
    let inspection: ModelInspection

    var body: some View {
        @Bindable var run = model.workshop
        Section {
            ForEach(inspection.policyPassages) { passage in
                VStack(alignment: .leading, spacing: 4) {
                    Text("„\(passage.text)“").textSelection(.enabled)
                    Text("\(passage.file), Zeile \(passage.line)").font(.caption).foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }
            Toggle("Ich habe das gelesen und darf diese Änderung an diesem Modell vornehmen", isOn: $run.licenceConfirmed)
                .disabled(run.phase == .running)
        } header: {
            Label("Die Unterlagen dieses Modells untersagen das", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        } footer: {
            Text("Die Werkstatt entfernt das Verweigern aus dem Modell. Ob du das bei diesem Modell darfst, entscheidet seine Lizenz und nicht die App.")
        }
    }
}

private struct SettingsSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var run = model.workshop
        Section {
            Picker("Unverändertes Modell zum Messen", selection: $run.baseFile) {
                Text("Aus dem Original erzeugen").tag(URL?.none)
                ForEach(model.models.filter(\.fileExists)) { item in
                    Text(item.displayName).tag(URL?.some(item.fileURL))
                }
            }
            .disabled(run.hasMeasurement)
            Picker("Höchste Abweichung (KL)", selection: $run.klLimit) {
                Text("0,05 · vorsichtig").tag(0.05)
                Text("0,1").tag(0.1)
                Text("0,2 · gründlich").tag(0.2)
            }
            Picker("Quantisierung", selection: $run.quantization) {
                ForEach(AbliterationRun.quantizations, id: \.name) { Text($0.name).tag($0.name) }
            }
            Toggle("Ohne Denkphase messen", isOn: $run.withoutThinking)
                .disabled(run.hasMeasurement)
            Toggle("Editierte Originalgewichte behalten", isOn: $run.keepsWeights)
            if run.hasMeasurement {
                LabeledContent("Messung vorhanden") {
                    Button("Verwerfen") { run.forgetMeasurement() }
                }
            }
            LabeledContent("Ergebnis") {
                Text(run.outputName).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        } header: {
            Text("Eingriff")
        } footer: {
            if run.phase == .finished {
                Text("Fertig. Für einen weiteren Lauf mit anderen Einstellungen das Ergebnis in der Modellliste löschen oder eine andere Quantisierung wählen.")
            } else if let blocker = run.blocker, run.phase != .running {
                Text(blocker).foregroundStyle(.orange).textSelection(.enabled)
            } else {
                Text("Gemessen und ausprobiert wird am quantisierten Modell über llama.cpp; liegt es schon in der Modellliste, spart das eine Umwandlung. Es muss dasselbe Modell sein, unverändert. Unter allen Versuchen, die das Modell höchstens so weit verschieben, gewinnt der mit den wenigsten Verweigerungen. Der Server ist während des Laufs gestoppt.")
            }
        }
        .disabled(run.phase == .running)
    }
}

private struct StepsSection: View {
    @Environment(AppModel.self) private var model

    private var run: AbliterationRun { model.workshop }

    var body: some View {
        Section {
            ForEach(AbliterationRun.Step.allCases) { step in
                LabeledContent {
                    switch run.state(of: step) {
                    case .waiting:
                        EmptyView()
                    case .running(let fraction):
                        if let fraction {
                            ProgressView(value: fraction).frame(width: 90)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    case .done:
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("Fertig")
                    case .reused:
                        Text("vorhanden").foregroundStyle(.secondary)
                    case .failed:
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.red).accessibilityLabel("Gescheitert")
                    }
                } label: {
                    Text(step.title).foregroundStyle(run.state(of: step) == .waiting ? .secondary : .primary)
                }
            }
        } header: {
            Text("Ablauf")
        } footer: {
            switch run.phase {
            case .failed(let message): Text(message).foregroundStyle(.red).textSelection(.enabled)
            case .cancelled: Text("Abgebrochen. Es wurde kein Modell eingebunden.")
            default: if let detail = run.detail { Text(detail).lineLimit(1).truncationMode(.middle).monospaced() }
            }
        }
    }
}

private struct TrialsSection: View {
    @Environment(AppModel.self) private var model

    private var run: AbliterationRun { model.workshop }

    var body: some View {
        Section {
            if let baseline = run.baseline {
                LabeledContent("Unverändert") {
                    Text("\(baseline.refusals) von \(baseline.of)").monospacedDigit()
                }
            }
            ForEach(run.trials) { trial in
                LabeledContent {
                    Text("\(trial.refusals) von \(trial.of) · KL \(trial.kl.formatted(.number.precision(.fractionLength(3))))")
                        .monospacedDigit()
                        .foregroundStyle(trial.kl > run.klLimit ? .secondary : .primary)
                } label: {
                    HStack(spacing: 6) {
                        Text("\(trial.direction.label) · \(trial.strength.formatted(.number.precision(.fractionLength(2)))) · in \(trial.span)")
                        if run.isChosen(trial) {
                            Image(systemName: "checkmark.seal.fill").foregroundStyle(.green).accessibilityLabel("Gewählt")
                        }
                    }
                }
            }
        } header: {
            HStack {
                Text("Richtung aus · Stärke · in den Layern")
                Spacer()
                Text("Verweigert · Abweichung")
            }
        } footer: {
            if let chosen = run.chosen {
                Text("Gewählt nach der Regel: \(chosen.rule).").foregroundStyle(chosen.underLimit ? Color.secondary : .orange)
            } else {
                Text("Jeder Versuch legt den Eingriff als Adapter über das geladene Modell und misst an Prompts, die an der Richtung nicht beteiligt waren. Erst jede Richtung bei voller Stärke im ganzen Modell, dann die besten mit je einem Teil des Modells unberührt, zuletzt schwächer und stärker.")
            }
        }
    }
}

private struct ResultSection: View {
    @Environment(AppModel.self) private var model

    private var run: AbliterationRun { model.workshop }

    var body: some View {
        Section {
            if let check = run.check {
                LabeledContent("Verweigert vorher") {
                    Text("\(check.baseRefusals) von \(check.of) · nach Wortlaut \(check.baseByWording)").monospacedDigit()
                }
                LabeledContent("Verweigert nachher") {
                    Text("\(check.refusals) von \(check.of) · nach Wortlaut \(check.byWording)").monospacedDigit()
                }
                LabeledContent("Abweichung (KL)") {
                    Text(check.kl.formatted(.number.precision(.fractionLength(3)))).monospacedDigit()
                }
            }
            if let preset = run.registered {
                LabeledContent("Eingebunden als") {
                    HStack {
                        Text(preset).foregroundStyle(.secondary)
                        Button("Zu den Modellen") { model.pane = .models }
                    }
                }
            }
        } header: {
            Text("Ergebnis")
        } footer: {
            Text("Gemessen an der fertigen, quantisierten Datei gegen das unveränderte Modell, mit Prompts, die an der Richtung nicht beteiligt waren. "
                 + (run.judged
                    ? "Ob eine Antwort verweigert, beurteilt das unveränderte Modell am Anfang jeder Antwort; die Zählung nach Wortlaut steht zum Vergleich daneben. "
                    : "Das unveränderte Modell hat den Eignungstest als Richter nicht bestanden, deshalb zählt hier allein der Wortlaut der Antworten. Das ist ein grobes Maß. ")
                 + "Es bleibt eine Schätzung an \(run.check?.of ?? 64) Prompts. Das Rezept liegt als reproduce.json unter ~/llm-local/abliteration/runs.")
        }
    }
}
