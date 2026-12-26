//
//  MenuBarPanel.swift
//  The compact panel under the menu bar icon.
//

import SwiftUI

struct MenuBarPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    private var state: ServerState { model.server.state }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                IconTile(symbol: state == .running ? "cpu.fill" : "cpu",
                         tint: state == .running ? (model.primaryStatus == .loading ? .orange : model.primaryStatus == .sleeping ? .indigo : .green) : state.tint, size: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.primaryModel?.title ?? "Llama Control").font(.headline).lineLimit(1)
                    Text(model.statusLine).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
                Toggle("Server", isOn: Binding(
                    get: { state.isActive },
                    set: { on in Task { on ? await model.start() : await model.stop() } }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .disabled(state.isBusy)
            }

            if state == .running {
                VStack(spacing: 2) {
                    PanelButton(title: "API-Key kopieren", symbol: "key") {
                        if let key = model.keys.first { model.copy(key.value) }
                    }
                    PanelButton(title: "Base URL kopieren", symbol: "link") { model.copy(model.apiBaseURL) }
                    if let item = model.primaryModel {
                        if model.primaryStatus == .loaded {
                            PanelButton(title: "Modell entladen", symbol: "eject") { Task { await model.unload(item) } }
                        } else if model.primaryStatus != .loading {
                            PanelButton(title: "Modell jetzt laden", symbol: "bolt") { Task { await model.load(item) } }
                        }
                    }
                }
            }

            Divider()

            VStack(spacing: 2) {
                PanelButton(title: "Chat", symbol: "bubble.left.and.text.bubble.right") {
                    model.pane = .chat
                    openWindow(id: "main")
                    NSApp.activate()
                }
                PanelButton(title: "Llama Control öffnen", symbol: "macwindow") {
                    openWindow(id: "main")
                    NSApp.activate()
                }
                PanelButton(title: "Einstellungen …", symbol: "gearshape") {
                    openSettings()
                    NSApp.activate()
                }
                PanelButton(title: "Beenden", symbol: "power") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 300)
        .animation(.snappy, value: state)
    }
}

private struct PanelButton: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(isHovered ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}
