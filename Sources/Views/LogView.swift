//
//  LogView.swift
//  Two records side by side: the journal of events, always on and free of content, and the
//  server's own log, which is off unless the user wants it for a fault.
//

import SwiftUI

struct LogView: View {
    private enum Record: String, CaseIterable {
        case journal = "Ereignisse", log = "Server-Log"
    }

    @State private var record = Record.journal
    @State private var lines: [String] = []
    @State private var query = ""
    @State private var errorsOnly = false
    @AppStorage(ServerCommand.keepsLogKey) private var keepsLog = false
    private static let tailBytes: UInt64 = 96 * 1024

    private var visible: [String] {
        lines.filter { line in
            (!errorsOnly || Self.isError(line))
                && (query.isEmpty || line.localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        Group {
            if record == .journal {
                JournalView(query: query)
            } else if !keepsLog && lines.isEmpty {
                ContentUnavailableView("Protokoll ist aus", systemImage: "eye.slash",
                                       description: Text("Der Server schreibt nichts über Anfragen auf, weder Inhalte noch Zeiten. Für eine Fehlersuche lässt es sich oben einschalten; das gilt ab dem nächsten Start des Servers."))
            } else if visible.isEmpty {
                ContentUnavailableView(lines.isEmpty ? "Noch kein Log" : "Keine Treffer",
                                       systemImage: lines.isEmpty ? "text.alignleft" : "magnifyingglass")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(visible.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.caption.monospaced())
                                .foregroundStyle(Self.isError(line) ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .textSelection(.enabled)
                    .padding(16)
                }
                .defaultScrollAnchor(.bottom)
            }
        }
        .searchable(text: $query, placement: .toolbar, prompt: record == .journal ? "Ereignisse durchsuchen" : "Log durchsuchen")
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Aufzeichnung", selection: $record) {
                    ForEach(Record.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            ToolbarItemGroup {
                if record == .log {
                    Toggle("Protokoll schreiben", systemImage: "record.circle", isOn: $keepsLog)
                        .help("Server-Protokoll schreiben. Gilt ab dem nächsten Start des Servers.")
                    Toggle("Nur Fehler", systemImage: "exclamationmark.triangle", isOn: $errorsOnly)
                        .help("Nur Fehler zeigen")
                }
                Button("Im Finder zeigen", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([record == .journal ? Paths.journal : Paths.log])
                }
                .help("Datei im Finder zeigen")
            }
        }
        .task {
            while !Task.isCancelled {
                let text = Self.tail()
                lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    // llama.cpp marks levels with a single letter after the timestamp.
    private static func isError(_ line: String) -> Bool {
        line.contains(" E ") || line.localizedCaseInsensitiveContains("error")
    }

    private static func tail() -> String {
        guard let handle = try? FileHandle(forReadingFrom: Paths.log) else { return "" }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > tailBytes ? size - tailBytes : 0)
        let data = (try? handle.readToEnd()) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}
