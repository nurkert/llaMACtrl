//
//  OverviewView.swift
//  The model at a glance, one primary action, and everything needed to connect.
//

import SwiftUI

struct OverviewView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(ServerCommand.keepsLogKey) private var keepsLog = false
    @State private var selectedKey: APIKey.ID?

    private var key: APIKey? { model.keys.first { $0.id == selectedKey } ?? model.keys.first }

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                if model.server.state == .running { LiveRow(board: model.dashboard) }
                if let item = model.primaryModel { FactsRow(item: item) }
            } header: {
                Hero()
            }

            if model.models.count > 1 {
                Section {
                    ForEach(model.models) { item in ModelSwitchRow(item: item) }
                } header: {
                    Text("Modelle")
                } footer: {
                    HStack {
                        Text("Es passt immer ein Modell in den Speicher. Laden tauscht es gegen das geladene aus.")
                        Spacer()
                        Button("Alle Einstellungen") { model.pane = .models }.buttonStyle(.link)
                    }
                }
            }

            Section {
                if model.keys.count > 1 {
                    Picker("Schlüssel", selection: Binding(get: { key?.id }, set: { selectedKey = $0 })) {
                        ForEach(model.keys) { Text($0.name).tag(Optional($0.id)) }
                    }
                }
                ValueRow(title: "Base URL", value: model.apiBaseURL)
                if let key { ValueRow(title: "API-Key", value: key.value, secret: true) }
                if let item = model.primaryModel { ValueRow(title: "Modell", value: item.id) }
            } header: {
                Text("Verbindung")
            } footer: {
                HStack {
                    Text("Kompatibel mit der OpenAI-API.")
                    Spacer()
                    Menu("Kopieren als …") {
                        ForEach(ConnectionSnippet.allCases) { snippet in
                            Button(snippet.rawValue) {
                                model.copy(snippet.text(base: model.apiBaseURL, key: key?.value ?? "", model: model.primaryModel?.id ?? ""))
                            }
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    Button("Schlüssel verwalten") { model.pane = .keys }.buttonStyle(.link)
                }
            }

            Section {
                KeepWarmToggle()
                Toggle("Server mit der App starten", isOn: $model.startsWithApp)
                Toggle("Protokoll schreiben", isOn: $keepsLog)
            } header: {
                Text("Verhalten")
            } footer: {
                Text(keepsLog ? "Das Protokoll enthält Zeiten und Token-Zahlen, keine Inhalte. Es gilt ab dem nächsten Start des Servers."
                     : "Der Server schreibt nichts mit: keine Anfragen, keine Antworten, kein Protokoll.")
            }

            Section {
                LabeledContent("Auf diesem Mac") { StatusBadge(text: "\(model.host):\(model.port)", tint: model.server.state == .running ? .green : .gray) }
                if model.system?.agents.contains(where: { $0.id.hasSuffix("open-webui") }) == true {
                    LabeledContent("Open WebUI im Heimnetz") {
                        Link("http://\(ProcessInfo.processInfo.hostName):3000", destination: URL(string: "http://\(ProcessInfo.processInfo.hostName):3000")!)
                    }
                }
                if model.reachableInTunnel {
                    LabeledContent("WireGuard") { TunnelStatus() }
                    ValueRow(title: "Base URL im Tunnel", value: model.tunnelURL)
                } else {
                    LabeledContent("WireGuard") {
                        Button("Einrichten") { model.pane = .tunnel }.buttonStyle(.link)
                    }
                }
            } header: {
                Text("Erreichbar über")
            } footer: {
                if model.reachableInTunnel {
                    Text("Freigegeben für \(model.tunnelDevices.filter(\.isAllowed).count) Gerät(e). Verwalten unter WireGuard.")
                }
            }

            if let agents = model.system?.agents, !agents.isEmpty {
                Section("Dienste") {
                    FlowLayout(spacing: 8) {
                        ForEach(agents) { agent in
                            StatusBadge(text: agent.title, tint: agent.state == .running ? .green : agent.state == .waiting ? .blue : .red)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(.quaternary.opacity(0.6), in: .capsule)
                                .help(agent.detail)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .formStyle(.grouped)
        .animation(.snappy, value: model.reachableInTunnel)
        .task {
            if model.system == nil { await model.refreshSystem() }
            await model.dashboard.run(app: model)
        }
    }
}

/// The three figures that say whether the machine is working, live; a click opens the dashboard.
private struct LiveRow: View {
    @Environment(AppModel.self) private var model
    let board: Dashboard

    private var activity: String {
        if let reading = board.slots.first(where: \.isReading) {
            return "liest \(DashboardView.tokens(Double(reading.promptProcessed))) von \(DashboardView.tokens(Double(reading.promptToRead)))"
        }
        let busy = board.slots.filter(\.isProcessing).count
        return busy > 0 ? "\(busy) von \(board.slots.count) Plätzen schreiben" : "wartet auf Anfragen"
    }

    var body: some View {
        Button { model.pane = .dashboard } label: {
            HStack(spacing: 0) {
                Live(value: DashboardView.number(board.currentSpeed, digits: 1), label: "Tokens/s", symbol: "speedometer", tint: .green)
                Divider().frame(height: 30)
                Live(value: board.system?.gpuPercent.map { "\($0) %" } ?? "–", label: "GPU", symbol: "cpu", tint: .orange)
                Divider().frame(height: 30)
                Live(value: board.system.map { DashboardView.gigabytes($0.memoryUsed) } ?? "–", label: "Speicher belegt", symbol: "memorychip", tint: .blue)
                Divider().frame(height: 30)
                Live(value: "\(board.slots.filter(\.isProcessing).count)/\(max(board.slots.count, 1))", label: activity, symbol: "arrow.left.arrow.right", tint: .indigo)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.vertical, 4)
        .help("Zum Dashboard")
    }
}

private struct Live: View {
    let value: String
    let label: String
    let symbol: String
    let tint: Color

    var body: some View {
        VStack(spacing: 3) {
            HStack(spacing: 5) {
                Image(systemName: symbol).foregroundStyle(tint).imageScale(.small)
                Text(value)
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(.snappy, value: value)
            }
            Text(label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// One model with its state and the one action that makes sense for it.
private struct ModelSwitchRow: View {
    @Environment(AppModel.self) private var model
    let item: LocalModel

    private var status: ModelStatus? { model.server.statuses[item.id] }

    var body: some View {
        HStack(spacing: 10) {
            IconTile(symbol: "cpu.fill", tint: status == .loaded ? .green : status == .loading ? .orange : .gray, size: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                Text([item.quantization, item.fileSize?.formatted(.byteCount(style: .file)),
                      "\(item.settings.slots) × \(ModelSettings.contextLabel(item.settings.contextPerSlot))",
                      item.hasVision ? "Bilder" : nil].compactMap(\.self).joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            switch status {
            case .loaded:
                Text("Geladen").foregroundStyle(.green)
            case .loading:
                ProgressView().controlSize(.small)
            default:
                Button("Laden") { Task { await model.load(item) } }
                    .disabled(model.server.state != .running || !item.fileExists)
            }
        }
        .animation(.snappy, value: status)
    }
}

private struct Hero: View {
    @Environment(AppModel.self) private var model

    private var state: ServerState { model.server.state }

    // Running and ready is green even before the model loads; grey would read as "off".
    private var tint: Color {
        guard state == .running else { return state.tint }
        switch model.primaryStatus {
        case .loading: return .orange
        case .sleeping: return .indigo
        default: return .green
        }
    }

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: state == .running ? "cpu.fill" : "cpu")
                .font(.system(size: 40, weight: .medium))
                .foregroundStyle(.white)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.pulse, isActive: state.isBusy || model.primaryStatus == .loading)
                .frame(width: 84, height: 84)
                .background(tint.gradient, in: .rect(cornerRadius: 22, style: .continuous))
                .shadow(color: tint.opacity(0.35), radius: 14, y: 6)
                .animation(.smooth, value: tint)

            VStack(spacing: 4) {
                Text(model.primaryModel?.title ?? "Kein Modell")
                    .font(.title2.weight(.semibold))
                Text(model.statusLine)
                    .font(.callout)
                    .foregroundStyle(state.isFailure ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .multilineTextAlignment(.center)
                    .contentTransition(.opacity)
                    .animation(.smooth, value: model.statusLine)
            }

            HStack(spacing: 10) {
                if state.isActive {
                    Button { Task { await model.stop() } } label: {
                        Label("Stoppen", systemImage: "stop.fill").frame(minWidth: 110)
                    }
                    .buttonStyle(.glass)
                    .disabled(state == .stopping)
                    if state == .running, let item = model.primaryModel {
                        switch model.primaryStatus {
                        case .loaded:
                            Button("Entladen", systemImage: "eject") { Task { await model.unload(item) } }
                                .buttonStyle(.glass)
                                .help("Gibt den Speicher sofort frei")
                        case .loading:
                            EmptyView()
                        default:
                            Button("Jetzt laden", systemImage: "bolt") { Task { await model.load(item) } }
                                .buttonStyle(.glass)
                                .help("Lädt das Modell vor, damit die erste Anfrage nicht wartet")
                        }
                    }
                } else {
                    Button { Task { await model.start() } } label: {
                        Label("Starten", systemImage: "play.fill").frame(minWidth: 110)
                    }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.primaryModel == nil)
                }
            }
            .controlSize(.large)
            .animation(.snappy, value: state)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
        .padding(.bottom, 18)
        .textCase(nil)
        .foregroundStyle(.primary)
    }
}

private struct FactsRow: View {
    @Environment(AppModel.self) private var model
    let item: LocalModel

    var body: some View {
        HStack(spacing: 0) {
            Fact(value: ModelSettings.contextLabel(item.contextSize),
                 label: item.settings.slots > 1 ? "Kontext · \(item.settings.slots) parallel" : "Kontext")
            Divider().frame(height: 30)
            Fact(value: item.draftTokens.map { "×\($0)" } ?? "Aus", label: "MTP")
            Divider().frame(height: 30)
            Fact(value: item.hasVision ? "An" : "Aus", label: "Bilder")
            Divider().frame(height: 30)
            Fact(value: item.quantization ?? "–", label: item.fileSize?.formatted(.byteCount(style: .file)) ?? "Datei fehlt")
        }
        .padding(.vertical, 4)
    }
}

private struct Fact: View {
    let value: String
    let label: String

    var body: some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

struct TunnelStatus: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.tunnel.state {
        case .active:
            StatusBadge(text: "Aktiv auf \(model.tunnelAddress)", tint: .green)
        case .waiting(let reason):
            StatusBadge(text: reason, tint: .orange, isBusy: true)
        case .off:
            StatusBadge(text: model.server.state == .running ? "Aus" : "Startet mit dem Server", tint: .gray)
        }
    }
}

extension ServerState {
    var isFailure: Bool {
        if case .failed = self { true } else { false }
    }
}
