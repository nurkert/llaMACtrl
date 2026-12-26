//
//  LlamaControlApp.swift
//

import AppKit
import SwiftUI

@main
struct LlamaControlApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private var model: AppModel { delegate.model }

    var body: some Scene {
        Window("Llama Control", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 760, minHeight: 520)
        }
        .defaultSize(width: 880, height: 640)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) { ChatCommands().environment(model) }
            CommandMenu("Server") {
                ServerCommands().environment(model)
            }
        }

        Settings {
            SettingsView()
                .environment(model)
        }

        MenuBarExtra {
            MenuBarPanel()
                .environment(model)
        } label: {
            Image(systemName: model.server.state == .running ? "cpu.fill" : "cpu")
        }
        .menuBarExtraStyle(.window)
    }
}

private struct ChatCommands: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Neuer Chat") {
            model.chat.reset()
            model.pane = .chat
            openWindow(id: "main")
        }
            .keyboardShortcut("n", modifiers: [.command])
    }
}

private struct ServerCommands: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button(model.server.state.isActive ? "Server stoppen" : "Server starten") {
            Task { model.server.state.isActive ? await model.stop() : await model.start() }
        }
        .keyboardShortcut("r", modifiers: [.command])
        .disabled(model.server.state.isBusy)

        Button("Server neu starten") { Task { await model.restart() } }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(model.server.state != .running)

        Divider()

        Button("API-Key kopieren") { if let key = model.keys.first { model.copy(key.value) } }
            .keyboardShortcut("c", modifiers: [.command, .shift])
    }
}

// Quitting stops the app's own server; closing the window does not, the menu bar item stays.
// A server run by launchd keeps running when the app quits.
// The delegate owns the model so the server starts even when macOS restores the app without a window.
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { await model.launch() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        model.chat.reset()
        guard model.server.state.isActive, !model.usesService else { return .terminateNow }
        Task {
            await model.stop()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
