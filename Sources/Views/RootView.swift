//
//  RootView.swift
//

import SwiftUI

enum Pane: String, CaseIterable, Identifiable {
    case overview = "Übersicht", chat = "Chat", models = "Modelle", operation = "Betrieb", keys = "Schlüssel", tunnel = "WireGuard", log = "Log"
    var id: Self { self }

    var symbol: String {
        switch self {
        case .overview: "gauge.with.dots.needle.67percent"
        case .chat: "bubble.left.and.text.bubble.right"
        case .models: "shippingbox"
        case .operation: "server.rack"
        case .keys: "key"
        case .tunnel: "network.badge.shield.half.filled"
        case .log: "text.alignleft"
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(Pane.allCases, selection: Binding(get: { model.pane }, set: { model.pane = $0 ?? .overview })) { pane in
                Label(pane.rawValue, systemImage: pane.symbol).tag(pane)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 240)
            .safeAreaInset(edge: .bottom) { SidebarStatus() }
        } detail: {
            Group {
                switch model.pane {
                case .overview: OverviewView()
                case .chat: ChatView(session: model.chat)
                case .models: ModelsView()
                case .operation: OperationView()
                case .keys: KeysView()
                case .tunnel: TunnelView()
                case .log: LogView()
                }
            }
            .navigationTitle(model.pane.rawValue)
            .safeAreaInset(edge: .top, spacing: 0) {
                if model.needsRestart {
                    RestartBanner().transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.snappy, value: model.needsRestart)
        }
        .alert("Das hat nicht geklappt", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK") {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

// Answers "is it running?" from every pane.
private struct SidebarStatus: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack {
            StatusBadge(text: model.server.state.label, tint: model.server.state.tint, isBusy: model.server.state.isBusy)
            Spacer()
            if model.tunnel.state == .active {
                Image(systemName: "network.badge.shield.half.filled")
                    .foregroundStyle(.secondary)
                    .help("Im WireGuard-Tunnel erreichbar")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

private struct RestartBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.clockwise.circle.fill")
                .font(.title3)
                .foregroundStyle(.orange)
            Text("Änderungen wirken nach einem Neustart des Servers.")
            Spacer()
            Button("Neu starten") { Task { await model.restart() } }
                .buttonStyle(.glassProminent)
                .tint(.orange)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.orange.opacity(0.1), in: .rect(cornerRadius: 12, style: .continuous))
        .padding([.horizontal, .top], 20)
    }
}
