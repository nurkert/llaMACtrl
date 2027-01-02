//
//  OperationView.swift
//  Everything that makes this Mac a server: the daemon, the system settings, the engine.
//

import SwiftUI

struct OperationView: View {
    @Environment(AppModel.self) private var model
    @State private var gpuLimit = 0

    var body: some View {
        Form {
            ServiceSection()
            if let system = model.system {
                if !system.agents.isEmpty { AgentsSection(agents: system.agents) }
                WatchSection()
                WarmSection()
                ContextSection()
                SystemSection(system: system, gpuLimit: $gpuLimit)
                EngineSection(system: system)
                HistorySection()
            } else {
                Section { ProgressView().frame(maxWidth: .infinity) }
            }
        }
        .formStyle(.grouped)
        .disabled(model.isChangingSystem)
        .overlay(alignment: .bottom) {
            if model.isChangingSystem {
                ProgressView("Wird eingerichtet …")
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .glassEffect()
                    .padding(20)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: model.isChangingSystem)
        .toolbar {
            ToolbarItem {
                Button("Aktualisieren", systemImage: "arrow.clockwise") { Task { await model.refreshSystem() } }
                    .help("Systemwerte neu lesen")
            }
        }
        .task {
            await model.refreshSystem()
            if let system = model.system {
                gpuLimit = system.gpuLimitSetting > 0 ? system.gpuLimitSetting : system.recommendedGPULimit
            }
        }
    }
}

private struct ServiceSection: View {
    @Environment(AppModel.self) private var model

    private var installed: Bool { model.system?.serviceInstalled == true }
    private var atLogin: Bool { !installed && model.system?.loginServiceInstalled == true }

    var body: some View {
        Section {
            HStack(spacing: 12) {
                IconTile(symbol: "server.rack", tint: installed || atLogin ? .green : .gray, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(installed ? "Läuft als Systemdienst" : atLogin ? "Läuft als Anmeldedienst" : "Läuft mit der App")
                        .font(.headline)
                    Text(installed
                         ? "Startet beim Hochfahren, auch ohne Anmeldung, und läuft weiter, wenn die App beendet wird."
                         : atLogin
                         ? "Startet nach der Anmeldung, kommt nach einem Absturz zurück und läuft weiter, wenn die App beendet wird. Die WireGuard-Weiterleitung läuft dabei als eigener Dienst."
                         : "Der Server startet und endet mit dieser App.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                if installed {
                    Button("Entfernen …", role: .destructive) { Task { await model.removeService() } }
                } else if !atLogin {
                    Button("Als Dienst einrichten …") { Task { await model.installService() } }
                        .buttonStyle(.glassProminent)
                }
            }
            .padding(.vertical, 4)

            if installed && model.reachableInTunnel {
                Label("Die WireGuard-Weiterleitung läuft in der App. Ist sie beendet, antwortet der Server nur auf diesem Mac.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
        } header: {
            Text("Server-Dienst")
        } footer: {
            Text("Als Dienst übernimmt macOS den Server: Er kommt nach einem Absturz von selbst zurück. Einrichten und Entfernen fragen einmal nach dem Admin-Passwort, Starten und Stoppen nicht.")
        }
    }
}

/// The service behind journal, alerts, contexts and the status page.
private struct WatchSection: View {
    @Environment(AppModel.self) private var model
    @State private var asksToRemove = false

    private var installed: Bool { WatchService.isInstalled }

    var body: some View {
        let settings = model.watchSettings
        Section {
            HStack(spacing: 12) {
                IconTile(symbol: "eye", tint: installed ? .green : .gray, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(installed ? "Läuft als Dienst" : "Läuft nur mit der App")
                    Text(installed ? "Startet nach der Anmeldung von selbst und arbeitet ohne die App."
                                   : "Solange die App offen ist, wacht sie selbst. Ein Modell lädt sie dabei nicht von sich aus.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                if installed {
                    Button("Entfernen …") { asksToRemove = true }
                } else {
                    Button("Als Dienst einrichten") { Task { await model.installWatch() } }
                }
            }
            Toggle("Mitteilungen bei Störungen", isOn: Binding(get: { settings.notifies }, set: { isOn in model.changeWatch { $0.notifies = isOn } }))
            Toggle("Statusseite", isOn: Binding(get: { settings.statusPort > 0 }, set: { isOn in model.changeWatch { $0.statusPort = isOn ? 8090 : 0 } }))
            if settings.statusPort > 0 {
                ValueRow(title: "Auf diesem Mac", value: "http://127.0.0.1:\(settings.statusPort)")
                if !settings.tunnelAddress.isEmpty {
                    ValueRow(title: "Im Tunnel", value: "http://\(settings.tunnelAddress):\(settings.statusPort)")
                }
            }
        } header: {
            Text("Wachdienst")
        } footer: {
            Text("Der Wachdienst schreibt auf, was mit Server und Modellen geschieht und wer es ausgelöst hat (unter „Protokoll“), meldet Absturz, Hitze, vollen Speicher und volle Platte als Mitteilung und zeigt den Stand auf einer kleinen Seite. Im Tunnel erreichen sie nur die freigegebenen Geräte. Inhalte von Anfragen kommen nirgends vor.")
        }
        .confirmationDialog("Wachdienst entfernen?", isPresented: $asksToRemove) {
            Button("Entfernen", role: .destructive) { Task { await model.removeWatch() } }
        } message: {
            Text("Journal, Warnungen und Kontexte laufen dann nur noch, solange die App offen ist, und kein Dienst hält ein Modell geladen.")
        }
    }
}

/// One switch: should what a model has read survive its reload?
private struct ContextSection: View {
    @Environment(AppModel.self) private var model
    @State private var last: JournalEntry?

    var body: some View {
        Section {
            Toggle("Gelesenen Kontext über ein Neuladen behalten",
                   isOn: Binding(get: { model.watchSettings.keepsContexts }, set: { isOn in model.changeWatch { $0.keepsContexts = isOn } }))
            if model.watchSettings.keepsContexts, let last {
                LabeledContent("Zuletzt", value: "\(last.title) · \(last.time.formatted(date: .omitted, time: .shortened))")
            }
        } header: {
            Text("Kontext")
        } footer: {
            Text("Ein neu geladenes Modell hat jede Unterhaltung vergessen und liest den Verlauf einer langen Sitzung von vorn, bei 100.000 Tokens dauert das Minuten. Mit diesem Schalter sichert der Wachdienst den gelesenen Stand, sobald eine Anfrage eine Minute zurückliegt, und holt ihn zurück, sobald das Modell wieder geladen ist. Löst erst die Anfrage selbst das Laden aus, kommt sie dem zuvor; darum hilft es am meisten zusammen mit „Warmhalten“. Die Dateien liegen in ~/llm-local/contexts und enthalten die Unterhaltungen selbst; ausschalten löscht sie. Gilt ab dem nächsten Start des Servers.")
        }
        .task {
            last = await Task.detached { Journal.read(last: 200).last { $0.kind == .contextSaved || $0.kind == .contextRestored } }.value
        }
    }
}

/// Earlier states of the presets, each with what the change after it did.
private struct HistorySection: View {
    @Environment(AppModel.self) private var model
    @State private var snapshots: [PresetHistory.Snapshot] = []
    @State private var changes: [String: [String]] = [:]
    @State private var chosen: PresetHistory.Snapshot?

    var body: some View {
        Section {
            if snapshots.isEmpty {
                Text("Noch keine Änderung aufgezeichnet.").foregroundStyle(.secondary)
            }
            ForEach(snapshots.prefix(8)) { snapshot in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Stand bis \(snapshot.date.formatted(date: .abbreviated, time: .shortened))")
                        Text((changes[snapshot.id] ?? []).joined(separator: "\n").isEmpty ? "Danach: nur Notizen geändert"
                             : "Danach: " + (changes[snapshot.id] ?? []).joined(separator: "\n"))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(4)
                    }
                    Spacer(minLength: 12)
                    Button("Zurückholen …") { chosen = snapshot }
                }
            }
        } header: {
            Text("Verlauf der Einstellungen")
        } footer: {
            Text("Vor jeder Änderung an den Presets bleibt der alte Stand erhalten, die letzten \(PresetHistory.kept). Zurückholen ersetzt alle Presets durch diesen Stand; der jetzige kommt dabei selbst in den Verlauf. Pro Modell gibt es auf dessen Seite zusätzlich „Letzter funktionierender Stand“.")
        }
        .confirmationDialog("Diesen Stand zurückholen?", isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } }), presenting: chosen) { snapshot in
            Button("Zurückholen") {
                model.restore(snapshot)
                read()
            }
        } message: { snapshot in
            Text("Alle Presets werden durch den Stand bis \(snapshot.date.formatted(date: .abbreviated, time: .shortened)) ersetzt. Der Server braucht danach einen Neustart.")
        }
        .task(id: model.models) { read() }
    }

    private func read() {
        snapshots = PresetHistory.snapshots()
        // What came after a state is the difference to the next newer one, or to the presets now.
        var newer = (try? ModelLibrary.loadDocument()) ?? IniDocument(text: "")
        for snapshot in snapshots.prefix(8) {
            let document = IniDocument(text: (try? String(contentsOf: snapshot.url, encoding: .utf8)) ?? "")
            changes[snapshot.id] = PresetHistory.changes(from: document, to: newer)
            newer = document
        }
    }
}

/// One switch: should a model always be in memory?
private struct WarmSection: View {
    var body: some View {
        Section {
            KeepWarmToggle()
        } header: {
            Text("Warmhalten")
        } footer: {
            Text("Ein Modell verlässt den Speicher nur, wenn eine Anfrage ein anderes verlangt. Nach einem Neustart oder Absturz wird das zuletzt genutzte innerhalb von 20 Sekunden wieder geladen. Zum Entladen von Hand diesen Schalter ausstellen. Das Laden übernimmt der Wachdienst, wenn er als Dienst eingerichtet ist.")
        }
    }
}

private struct AgentsSection: View {
    let agents: [LoginAgent]

    var body: some View {
        Section {
            ForEach(agents) { agent in
                HStack(spacing: 12) {
                    IconTile(symbol: agent.symbol, tint: Self.tint(agent.state), size: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(agent.title)
                        Text(agent.detail).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 12)
                    Text(Self.label(agent.state)).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        } header: {
            Text("Dienste")
        } footer: {
            Text("Diese Dienste starten nach der Anmeldung von selbst. „Bereit“ heißt: Der Dienst läuft nur bei Bedarf oder nach Zeitplan und ist zuletzt ohne Fehler geendet.")
        }
    }

    private static func tint(_ state: LoginAgent.State) -> Color {
        switch state {
        case .running: .green
        case .waiting: .blue
        case .failed: .red
        }
    }

    private static func label(_ state: LoginAgent.State) -> String {
        switch state {
        case .running: "Läuft"
        case .waiting: "Bereit"
        case .failed(let code): code == 0 ? "Nicht geladen" : "Fehler \(code)"
        }
    }
}

private struct SystemSection: View {
    @Environment(AppModel.self) private var model
    let system: SystemInfo
    @Binding var gpuLimit: Int

    private var totalMB: Int { Int(system.totalMemory / 1_048_576) }

    var body: some View {
        Section {
            LabeledContent("Arbeitsspeicher", value: Self.gigabytes(totalMB))
            LabeledContent("GPU-Grenze jetzt") {
                HStack(spacing: 6) {
                    Text(Self.gigabytes(Int(system.gpuBudget / 1_048_576)))
                    if system.gpuLimitSetting == 0 { Chip(text: "macOS-Standard") }
                    if system.gpuLimitSetting > 0 && !system.gpuLimitAtBoot { Chip(text: "nur bis zum Neustart", symbol: "exclamationmark.triangle") }
                }
            }
            Stepper(value: $gpuLimit, in: (totalMB * 3 / 4)...(totalMB - 2048), step: 512) {
                LabeledContent("Neue GPU-Grenze") {
                    HStack(spacing: 6) {
                        Text(Self.gigabytes(gpuLimit)).monospacedDigit()
                        if gpuLimit == system.recommendedGPULimit { Chip(text: "empfohlen") }
                    }
                }
            }
            LabeledContent("Ruhezustand") {
                PowerValue(text: system.sleepMinutes.map { $0 == 0 ? "Aus" : "Nach \($0) Min." } ?? "Unbekannt",
                           good: system.sleepMinutes == 0)
            }
            LabeledContent("Nach Stromausfall") {
                PowerValue(text: system.restartsAfterPowerLoss.map { $0 ? "Startet neu" : "Bleibt aus" } ?? "Unbekannt",
                           good: system.restartsAfterPowerLoss == true)
            }
            HStack {
                if system.gpuLimitSetting > 0 {
                    Button("GPU-Grenze zurücksetzen …") { Task { await model.resetGPULimit() } }
                }
                Spacer()
                Button(system.isPrepared ? "Übernehmen …" : "Mac als Server einrichten …") {
                    Task { await model.prepareMac(gpuLimit: gpuLimit) }
                }
                .buttonStyle(.glassProminent)
                .disabled(system.isPrepared && gpuLimit == system.gpuLimitSetting)
            }
        } header: {
            Text("Mac als Server")
        } footer: {
            Text("Die GPU darf bis zu dieser Grenze Speicher fest belegen, den Rest behält macOS. Die Grenze wird bei jedem Start neu gesetzt. Dazu wird der Ruhezustand ausgeschaltet, der Mac startet nach einem Stromausfall von selbst und wacht bei Netzwerkzugriff auf. Ein laufendes Modell merkt die neue Grenze nach einem Neustart des Servers.")
        }
    }

    static func gigabytes(_ megabytes: Int) -> String {
        String(format: "%.1f GB", Double(megabytes) / 1024)
    }
}

private struct PowerValue: View {
    let text: String
    let good: Bool

    var body: some View {
        Label(text, systemImage: good ? "checkmark.circle.fill" : "exclamationmark.circle")
            .foregroundStyle(good ? AnyShapeStyle(.green) : AnyShapeStyle(.orange))
    }
}

private struct EngineSection: View {
    @Environment(AppModel.self) private var model
    let system: SystemInfo
    @State private var isChecking = false

    var body: some View {
        Section {
            LabeledContent("llama.cpp") {
                if let version = system.serverVersion {
                    Text(version)
                } else {
                    Label("Nicht installiert", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                }
            }
            if let binary = Paths.serverBinary {
                ValueRow(title: "Programm", value: binary.path)
            }
            LabeledContent("Presets") {
                HStack(spacing: 10) {
                    if let report = model.engineReport {
                        if report.isClean {
                            Label("Passen zur Engine", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                                .help("Geprüft gegen llama.cpp \(report.version)")
                        } else {
                            Label(report.problems.isEmpty ? "Werkstatt passt nicht" : "\(report.problems.count) passen nicht", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                    } else {
                        Text("Noch nicht geprüft").foregroundStyle(.secondary)
                    }
                    Button("Prüfen") {
                        isChecking = true
                        Task {
                            await model.checkEngine()
                            isChecking = false
                        }
                    }
                    .disabled(isChecking || system.serverVersion == nil)
                }
            }
            ForEach(model.engineReport?.problems ?? []) { problem in
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(problem.model): \(problem.key)").font(.body.monospaced())
                    Text(problem.reason).font(.caption).foregroundStyle(.secondary)
                }
            }
            if let problem = model.engineReport?.probeProblem {
                Text(problem).font(.caption).foregroundStyle(.orange).textSelection(.enabled)
            }
        } header: {
            Text("Engine")
        } footer: {
            Text(system.serverVersion == nil
                 ? "Installieren mit: brew install llama.cpp"
                 : "Aktualisieren mit: brew upgrade llama.cpp. Danach den Server neu starten. Nach jeder neuen Version hält der Wachdienst die Presets gegen die Optionen, die die Engine selbst auflistet, und meldet, was sie nicht mehr kennt.")
        }
        .task { if model.engineReport == nil { await model.checkEngine() } }
    }
}
