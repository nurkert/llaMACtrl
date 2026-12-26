//
//  OverviewView.swift
//  The model at a glance, one primary action, and everything needed to connect.
//

import SwiftUI

struct OverviewView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section {
                if let item = model.primaryModel { FactsRow(item: item) }
            } header: {
                Hero()
            }

            Section {
                ValueRow(title: "Base URL", value: model.apiBaseURL)
                if let key = model.keys.first { ValueRow(title: "API-Key", value: key.value, secret: true) }
                if let item = model.primaryModel { ValueRow(title: "Modell", value: item.id) }
            } header: {
                Text("Verbindung")
            } footer: {
                HStack {
                    Text("Kompatibel mit der OpenAI-API.")
                    Spacer()
                    Button("Als Umgebungsvariablen kopieren") { model.copy(model.environmentSnippet) }
                        .buttonStyle(.link)
                }
            }

            if model.reachableInTunnel {
                Section {
                    LabeledContent("Status") { TunnelStatus() }
                    ValueRow(title: "Base URL", value: model.tunnelURL)
                } header: {
                    Text("WireGuard")
                } footer: {
                    Text("Freigegeben für \(model.tunnelDevices.filter(\.isAllowed).count) Gerät(e). Verwalten unter WireGuard.")
                }
            }
        }
        .formStyle(.grouped)
        .animation(.snappy, value: model.reachableInTunnel)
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
