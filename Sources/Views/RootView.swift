//
//  RootView.swift
//

import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    /// Services launchd reports as failed; the sidebar counts them next to their pane.
    private var failedServices: Int {
        model.system?.agents.filter { if case .failed = $0.state { true } else { false } }.count ?? 0
    }

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(selection: Binding(get: { model.pane }, set: { model.pane = $0 ?? .overview })) {
                ForEach(Pane.groups, id: \.title) { group in
                    Section {
                        ForEach(group.panes) { pane in
                            Label(pane.rawValue, systemImage: pane.symbol)
                                .badge(pane == .operation ? failedServices : 0)
                                .tag(pane)
                        }
                    } header: {
                        if let title = group.title { Text(title) }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 240)
            .safeAreaInset(edge: .bottom) { SidebarStatus() }
        } detail: {
            Group {
                switch model.pane {
                case .overview: OverviewView()
                case .dashboard: DashboardView()
                case .chat: ChatView(session: model.chat)
                case .models: ModelsView()
                case .workshop: WorkshopView()
                case .operation: OperationView()
                case .keys: KeysView()
                case .tunnel: TunnelView()
                case .log: LogView()
                }
            }
            .navigationTitle(model.pane.rawValue)
            .toolbar {
                ToolbarItem(placement: .principal) { ServerControl() }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if model.needsRestart {
                    RestartBanner().transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.snappy, value: model.needsRestart)
        }
        // One sampler for the whole window: every pane and the toolbar read the same live figures.
        .task {
            if model.system == nil { await model.refreshSystem() }
            await model.dashboard.run(app: model)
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

/// The model in memory and the server's state, in the middle of the toolbar on every pane.
/// Its menu switches the model and starts or stops the server without leaving the page.
private struct ServerControl: View {
    @Environment(AppModel.self) private var model

    private var state: ServerState { model.server.state }
    private var tint: Color {
        guard state == .running else { return state.tint }
        switch model.primaryStatus {
        case .loading: return .orange
        case .loaded: return .green
        default: return .blue
        }
    }
    private var title: String {
        guard state == .running else { return state.label }
        return model.primaryStatus == .loaded || model.primaryStatus == .loading
            ? model.primaryModel?.title ?? state.label : "Kein Modell geladen"
    }

    var body: some View {
        Menu {
            if state == .running {
                Section("Modell im Speicher") {
                    ForEach(model.models) { item in
                        let status = model.server.statuses[item.id]
                        Button {
                            Task { await model.load(item) }
                        } label: {
                            if status == .loaded { Label(item.title, systemImage: "checkmark") } else { Text(item.title) }
                        }
                        .disabled(status == .loaded || status == .loading || !item.fileExists)
                    }
                    if let loaded = model.loadedModel {
                        Button("Entladen", systemImage: "eject") { Task { await model.unload(loaded) } }
                    }
                }
            }
            Section("Server") {
                Button(state.isActive ? "Stoppen" : "Starten", systemImage: state.isActive ? "stop.fill" : "play.fill") {
                    Task { state.isActive ? await model.stop() : await model.start() }
                }
                .disabled(state.isBusy)
                Button("Neu starten", systemImage: "arrow.clockwise") { Task { await model.restart() } }
                    .disabled(state != .running)
            }
            Section {
                Button("Base URL kopieren", systemImage: "link") { model.copy(model.apiBaseURL) }
                Button("API-Key kopieren", systemImage: "key") { if let key = model.keys.first { model.copy(key.value) } }
            }
        } label: {
            HStack(spacing: 7) {
                if model.activity == .off || model.activity == .idle {
                    Circle().fill(tint).frame(width: 8, height: 8)
                        .shadow(color: tint.opacity(0.7), radius: 3)
                        .frame(width: 20, height: 20)
                } else {
                    ThinkingOrb(state: model.activity.orb, size: .px20)
                }
                Text(title).lineLimit(1)
                if state == .running, model.dashboard.currentSpeed > 0 {
                    Text("\(DashboardView.number(model.dashboard.currentSpeed, digits: 0)) T/s")
                        .monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 6)
            .animation(.snappy, value: title)
        }
        .menuIndicator(.visible)
        .help("Modell wechseln, Server starten und stoppen")
        .accessibilityLabel("Server: \(title)")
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
