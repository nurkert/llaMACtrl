//
//  TunnelView.swift
//  Reaching the server from other devices through WireGuard.
//

import SwiftUI

struct TunnelView: View {
    @Environment(AppModel.self) private var model
    @State private var addresses: [NetworkInterfaces.Address] = []
    @State private var isAdding = false
    @State private var removing: TunnelDevice?

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Toggle(isOn: $model.reachableInTunnel) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Im WireGuard-Tunnel erreichbar")
                        Text("Andere Geräte im Tunnel können das Modell nutzen.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if model.reachableInTunnel {
                    LabeledContent("Status") { TunnelStatus() }
                    ValueRow(title: "Base URL", value: model.tunnelURL)
                    Picker("Tunnel-Adresse dieses Macs", selection: $model.tunnelAddress) {
                        ForEach(addresses) { address in
                            Text("\(address.ip)  (\(address.interface))").tag(address.ip)
                        }
                        if !model.tunnelAddress.isEmpty, !addresses.contains(where: { $0.ip == model.tunnelAddress }) {
                            Text("\(model.tunnelAddress)  (nicht verbunden)").tag(model.tunnelAddress)
                        }
                    }
                }
            } footer: {
                Text("Der Server lauscht nur auf dieser Tunnel-Adresse, im WLAN bleibt er unsichtbar. Jede Anfrage braucht zusätzlich den API-Key.")
            }

            Section {
                if model.tunnelDevices.isEmpty {
                    HStack {
                        Text(model.firewall == .checking ? "Suche Geräte …" : "Noch keine Geräte.")
                            .foregroundStyle(.secondary)
                        Spacer()
                        if model.firewall == .checking { ProgressView().controlSize(.small) }
                    }
                }
                ForEach(model.tunnelDevices) { device in
                    DeviceRow(device: device, remove: { removing = device })
                }
            } header: {
                HStack {
                    Text("Geräte mit Zugriff")
                    Spacer()
                    Button("Gerät hinzufügen", systemImage: "plus") { isAdding = true }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Gerät von Hand hinzufügen")
                        .popover(isPresented: $isAdding, arrowEdge: .trailing) { AddDevicePopover() }
                }
            } footer: {
                Text("Nur eingeschaltete Geräte kommen durch. Beim Einschalten setzt die App auf dem Server eine Regel, die genau dieses Gerät zu Port \(model.port, format: .number.grouping(.never)) auf diesem Mac durchlässt, beim Ausschalten entfernt sie sie wieder.")
            }

            Section {
                TextField("SSH-Host", text: $model.firewallHost, prompt: Text("webservices"))
                    .onSubmit { Task { await model.refreshFirewall() } }
                LabeledContent("Verbindung") {
                    HStack(spacing: 10) {
                        FirewallStatus()
                        Button("Prüfen") { Task { await model.refreshFirewall() } }
                            .disabled(model.firewall == .checking)
                    }
                }
            } header: {
                Text("WireGuard-Server")
            } footer: {
                Text("Die App meldet sich per SSH an und ändert dort nur Regeln, die sie selbst angelegt hat (Kommentar „llama-control“).")
            }
        }
        .formStyle(.grouped)
        .animation(.snappy, value: model.reachableInTunnel)
        .animation(.snappy, value: model.tunnelDevices)
        .confirmationDialog("„\(removing?.name ?? "")“ entfernen?",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            presenting: removing) { device in
            Button("Entfernen", role: .destructive) { Task { await model.remove(device) } }
        } message: { _ in
            Text("Das Gerät verliert den Zugriff, und seine Server-Regel wird gelöscht. Beim nächsten Prüfen taucht es wieder gesperrt auf, solange es im Tunnel ist.")
        }
        .task {
            if model.firewall == .unknown { await model.refreshFirewall() }
        }
        .task {
            while !Task.isCancelled {
                addresses = NetworkInterfaces.tunnelAddresses()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }
}

private struct DeviceRow: View {
    @Environment(AppModel.self) private var model
    let device: TunnelDevice
    let remove: () -> Void
    @State private var name: String
    @FocusState private var isEditing: Bool

    init(device: TunnelDevice, remove: @escaping () -> Void) {
        self.device = device
        self.remove = remove
        _name = State(initialValue: device.name)
    }

    private var access: DeviceAccess { model.access(for: device) }
    private var isPending: Bool { model.pendingDevices.contains(device.ip) }

    var body: some View {
        HStack(spacing: 12) {
            IconTile(symbol: device.symbol, tint: device.isAllowed ? .teal : .gray, size: 34)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    TextField("Name", text: $name)
                        .labelsHidden()
                        .textFieldStyle(.plain)
                        .font(.headline)
                        .focused($isEditing)
                        .onSubmit { model.rename(device, to: name) }
                        .onChange(of: isEditing) { _, editing in
                            if !editing, name != device.name { model.rename(device, to: name) }
                        }
                        .fixedSize()
                    Text(device.ip).font(.callout.monospaced()).foregroundStyle(.secondary)
                }
                AccessLabel(access: access)
            }
            Spacer(minLength: 12)
            if access == .blockedByServer {
                Button("Erneut freigeben") { Task { await model.setAccess(device, allowed: true) } }
                    .controlSize(.small)
                    .disabled(isPending)
            }
            if isPending {
                ProgressView().controlSize(.small)
            }
            Toggle("Zugriff", isOn: Binding(
                get: { device.isAllowed },
                set: { allowed in Task { await model.setAccess(device, allowed: allowed) } }
            ))
            .toggleStyle(.switch)
            .labelsHidden()
            .disabled(isPending)
            .help(device.isAllowed ? "Zugriff sperren" : "Zugriff erlauben")
            RowMenu {
                Button("Umbenennen", systemImage: "pencil") { isEditing = true }
                if !device.isServer {
                    Button("Server-Befehl kopieren", systemImage: "terminal") { model.copyFirewallCommand(for: device) }
                }
                Divider()
                Button("Entfernen …", systemImage: "trash", role: .destructive, action: remove)
            }
        }
        .padding(.vertical, 3)
    }
}

private struct AccessLabel: View {
    let access: DeviceAccess

    var body: some View {
        switch access {
        case .direct: Label("Freigegeben · direkt verbunden", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .open: Label("Freigegeben", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .blockedByServer: Label("Server-Firewall blockiert noch", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .unknown: Label("Freigegeben · Server nicht geprüft", systemImage: "questionmark.circle").foregroundStyle(.secondary)
        case .closed: Label("Gesperrt", systemImage: "lock.fill").foregroundStyle(.secondary)
        }
    }
}

private struct FirewallStatus: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.firewall {
        case .unknown: StatusBadge(text: "Nicht geprüft", tint: .gray)
        case .checking: StatusBadge(text: "Prüfe …", tint: .orange, isBusy: true)
        case .ready: StatusBadge(text: "Verbunden", tint: .green)
        case .failed(let message): StatusBadge(text: message, tint: .red).lineLimit(2).help(message)
        }
    }
}

private struct AddDevicePopover: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var ip = ""
    @State private var name = ""

    private var isValid: Bool { IPv4.isValid(ip.trimmingCharacters(in: .whitespaces)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Gerät hinzufügen").font(.headline)
            TextField("Tunnel-Adresse, z. B. 10.0.0.4", text: $ip)
                .textFieldStyle(.roundedBorder)
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(add)
            Text("Neue Geräte sind zunächst gesperrt.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Abbrechen") { dismiss() }
                Button("Hinzufügen", action: add)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isValid)
            }
        }
        .padding(16)
        .frame(width: 280)
    }

    private func add() {
        guard isValid else { return }
        model.addDevice(ip: ip, name: name.trimmingCharacters(in: .whitespaces))
        dismiss()
    }
}
