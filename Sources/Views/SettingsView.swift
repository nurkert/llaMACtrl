//
//  SettingsView.swift
//  The ⌘, window: rarely changed things live here, not in the main window.
//

import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Toggle("Server beim Öffnen der App starten", isOn: $model.startsWithApp)
                    .disabled(model.usesService)
            } footer: {
                if model.usesService {
                    Text("Der Server läuft als Systemdienst und startet mit dem Mac. Einstellen unter Betrieb.")
                } else {
                    Text("Beim Beenden der App stoppt auch der Server. Das Fenster zu schließen lässt ihn weiterlaufen, er bleibt in der Menüleiste.")
                }
            }

            Section("Auf diesem Mac") {
                TextField("Adresse", text: $model.host)
                TextField("Port", value: $model.port, format: .number.grouping(.never))
                if !model.isLocalOnly {
                    Label("Damit ist der Server nicht nur auf diesem Mac erreichbar.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
            .disabled(model.server.state.isActive)

            Section("Speicherort") {
                LabeledContent("Ordner") {
                    HStack {
                        Text("~/llm-local").foregroundStyle(.secondary)
                        Button("Im Finder zeigen", systemImage: "folder") {
                            NSWorkspace.shared.activateFileViewerSelecting([Paths.presets])
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Im Finder zeigen")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
    }
}
