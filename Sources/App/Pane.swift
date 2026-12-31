//
//  Pane.swift
//  The sections of the main window; the app model remembers which one is open.
//

enum Pane: String, CaseIterable, Identifiable {
    case overview = "Übersicht", dashboard = "Dashboard", chat = "Chat", models = "Modelle", operation = "Betrieb", keys = "Schlüssel", tunnel = "WireGuard", log = "Log"
    var id: Self { self }

    var symbol: String {
        switch self {
        case .overview: "gauge.with.dots.needle.67percent"
        case .dashboard: "chart.xyaxis.line"
        case .chat: "bubble.left.and.text.bubble.right"
        case .models: "shippingbox"
        case .operation: "server.rack"
        case .keys: "key"
        case .tunnel: "network.badge.shield.half.filled"
        case .log: "text.alignleft"
        }
    }
}
