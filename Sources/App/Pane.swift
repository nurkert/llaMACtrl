//
//  Pane.swift
//  The sections of the main window; the app model remembers which one is open.
//

enum Pane: String, CaseIterable, Identifiable {
    case overview = "Übersicht", dashboard = "Aktivität", log = "Protokoll"
    case models = "Modelle", workshop = "Werkstatt", keys = "Schlüssel", tunnel = "WireGuard", operation = "Dienste & System"
    case chat = "Chat"
    var id: Self { self }

    /// The sidebar, top to bottom: the home page, then watching, managing and trying out.
    static let groups: [(title: String?, panes: [Pane])] = [
        (nil, [.overview]),
        ("Beobachten", [.dashboard, .log]),
        ("Verwalten", [.models, .workshop, .keys, .tunnel, .operation]),
        ("Ausprobieren", [.chat]),
    ]

    var symbol: String {
        switch self {
        case .overview: "gauge.with.dots.needle.67percent"
        case .dashboard: "chart.xyaxis.line"
        case .chat: "bubble.left.and.text.bubble.right"
        case .models: "shippingbox"
        case .workshop: "hammer"
        case .operation: "server.rack"
        case .keys: "key"
        case .tunnel: "network.badge.shield.half.filled"
        case .log: "text.alignleft"
        }
    }
}
