//
//  Harness.swift
//  Draws the app's panes into pictures without showing a window: for a Mac whose screen is off,
//  for looking at a change from a terminal, and for the screenshots in the README.
//  Built and run by Tools/render-panes.sh, which says how to use it.
//

import AppKit
import SwiftUI

@main struct Harness {
    static func main() async {
        let arguments = CommandLine.arguments
        guard arguments.count >= 2 else {
            FileHandle.standardError.write(Data("usage: harness <folder> [pane ...]\n".utf8))
            exit(2)
        }
        let folder = URL(filePath: arguments[1])
        let wanted = arguments.dropFirst(2).map { $0.lowercased() }
        let panes = Pane.allCases.filter { wanted.isEmpty || wanted.contains("\($0)") }
        // Two pages that are no panes of their own: the first model's page and the download sheet.
        let extras = ["model", "download"].filter { wanted.isEmpty || wanted.contains($0) }
        let environment = ProcessInfo.processInfo.environment
        let size = NSSize(width: Double(environment["RENDER_WIDTH"] ?? "") ?? 1436, height: Double(environment["RENDER_HEIGHT"] ?? "") ?? 900)
        let settle = Double(environment["RENDER_SETTLE"] ?? "") ?? 6

        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let model = AppModel()
        await model.launch()

        // The window's own chrome cannot be drawn without a screen: sidebar and toolbar sit on materials
        // that a snapshot leaves blank. So each picture is the pane itself under its title.
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: environment["RENDER_LIGHT"] == nil ? .darkAqua : .aqua)
        let hosting = NSHostingView(rootView: PaneFrame().environment(model).frame(width: size.width, height: size.height))
        window.contentView = hosting
        // The one sampler the real window starts; every pane reads its figures.
        Task { await model.dashboard.run(app: model) }

        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for pane in panes {
            model.pane = pane
            // The charts need a few samples, and every pane loads its data after it appears.
            try? await Task.sleep(for: .seconds(pane == panes.first ? settle : 1.5))
            hosting.layoutSubtreeIfNeeded()
            guard let picture = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { continue }
            hosting.cacheDisplay(in: hosting.bounds, to: picture)
            let file = folder.appending(path: "\(pane).png")
            try? picture.representation(using: .png, properties: [:])?.write(to: file)
            print(file.path)
        }
        for extra in extras {
            let page = NSHostingView(rootView: ExtraPage(name: extra).environment(model).frame(width: size.width, height: size.height))
            window.contentView = page
            try? await Task.sleep(for: .seconds(1.5))
            page.layoutSubtreeIfNeeded()
            guard let picture = page.bitmapImageRepForCachingDisplay(in: page.bounds) else { continue }
            page.cacheDisplay(in: page.bounds, to: picture)
            let file = folder.appending(path: "\(extra).png")
            try? picture.representation(using: .png, properties: [:])?.write(to: file)
            print(file.path)
        }
        exit(0)
    }
}

/// One pane as the window's detail column shows it, under its title.
private struct PaneFrame: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(model.pane.rawValue, systemImage: model.pane.symbol).font(.title3.weight(.semibold))
                Spacer()
                Text(model.statusLine).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            Divider()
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
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct ExtraPage: View {
    @Environment(AppModel.self) private var model
    let name: String

    var body: some View {
        Group {
            if name == "download" {
                DownloadSheet()
            } else if let first = model.models.first {
                NavigationStack { ModelDetailView(id: first.id, optimize: { _ in }, delete: { _ in }, renamed: { _ in }) }
            } else {
                Text("Kein Modell eingebunden").foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
