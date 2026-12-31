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
                WarmSection()
                SystemSection(system: system, gpuLimit: $gpuLimit)
                EngineSection(system: system)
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

/// One switch: should a model always be in memory?
private struct WarmSection: View {
    @State private var keepsWarm = !FileManager.default.fileExists(atPath: Paths.warmOff.path)

    var body: some View {
        Section {
            Toggle("Modell immer geladen halten", isOn: $keepsWarm)
                .onChange(of: keepsWarm) { _, isOn in
                    if isOn {
                        try? FileManager.default.removeItem(at: Paths.warmOff)
                    } else {
                        FileManager.default.createFile(atPath: Paths.warmOff.path, contents: nil)
                    }
                }
        } header: {
            Text("Warmhalten")
        } footer: {
            Text("Ein Modell verlässt den Speicher nur, wenn eine Anfrage ein anderes verlangt. Nach einem Neustart oder Absturz wird das zuletzt genutzte innerhalb von 20 Sekunden wieder geladen. Zum Entladen von Hand diesen Schalter ausstellen.")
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
    let system: SystemInfo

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
        } header: {
            Text("Engine")
        } footer: {
            Text(system.serverVersion == nil
                 ? "Installieren mit: brew install llama.cpp"
                 : "Aktualisieren mit: brew upgrade llama.cpp. Danach den Server neu starten.")
        }
    }
}
