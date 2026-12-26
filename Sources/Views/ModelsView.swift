//
//  ModelsView.swift
//

import SwiftUI
import UniformTypeIdentifiers

struct ModelsView: View {
    @Environment(AppModel.self) private var model
    @State private var isImportPresented = false
    @State private var isDropTargeted = false
    @State private var editing: LocalModel?
    @State private var deleting: LocalModel?
    @State private var optimizing: LocalModel?

    var body: some View {
        Form {
            if model.models.isEmpty && model.unregistered.isEmpty {
                ContentUnavailableView {
                    Label("Keine Modelle", systemImage: "shippingbox")
                } description: {
                    Text("Zieh eine GGUF-Datei hierher oder importiere sie.")
                } actions: {
                    Button("Importieren …") { isImportPresented = true }
                }
            } else {
                Section {
                    ForEach(model.models) { item in
                        ModelRow(item: item, edit: { editing = item }, optimize: { optimizing = item },
                                 delete: { deleting = item })
                    }
                } footer: {
                    Text("GGUF-Dateien lassen sich auch einfach in dieses Fenster ziehen. Der Import legt einen Hardlink an und braucht keinen zusätzlichen Platz.")
                }
            }

            if !model.unregistered.isEmpty {
                Section("Im Ordner, aber nicht eingebunden") {
                    ForEach(model.unregistered, id: \.self) { file in
                        HStack(spacing: 12) {
                            IconTile(symbol: "doc", tint: .gray)
                            Text(file.deletingPathExtension().lastPathComponent).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button("Einbinden") { model.register(file) }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .toolbar {
            ToolbarItem {
                Button("Importieren", systemImage: "plus") { isImportPresented = true }
                    .help("GGUF-Datei importieren")
                    .disabled(model.isImporting)
            }
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    .background(Color.accentColor.opacity(0.06), in: .rect(cornerRadius: 16, style: .continuous))
                    .overlay {
                        Label("Zum Importieren loslassen", systemImage: "arrow.down.doc")
                            .font(.title3.weight(.medium))
                            .foregroundStyle(Color.accentColor)
                    }
                    .padding(16)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) {
            if model.isImporting {
                ProgressView("Importiere …")
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .glassEffect()
                    .padding(20)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: isDropTargeted)
        .animation(.snappy, value: model.isImporting)
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter { $0.pathExtension.lowercased() == "gguf" }
            guard !files.isEmpty else { return false }
            Task { await model.importModels(from: files) }
            return true
        } isTargeted: { isDropTargeted = $0 }
        .fileImporter(isPresented: $isImportPresented,
                      allowedContentTypes: [UTType(filenameExtension: "gguf") ?? .data],
                      allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await model.importModels(from: urls) }
            case .failure(let error): model.errorMessage = error.localizedDescription
            }
        }
        .sheet(item: $editing) { ModelSettingsSheet(item: $0) }
        .sheet(item: $optimizing) { OptimizeSheet(item: $0) }
        .confirmationDialog("„\(deleting?.title ?? "")“ löschen?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { item in
            Button("In den Papierkorb legen", role: .destructive) { model.delete(item) }
        } message: { _ in
            Text("Die Datei wandert in den Papierkorb und lässt sich dort wiederherstellen.")
        }
        .onAppear { model.reload() }
    }
}

private struct ModelRow: View {
    @Environment(AppModel.self) private var model
    let item: LocalModel
    let edit: () -> Void
    let optimize: () -> Void
    let delete: () -> Void

    private var status: ModelStatus? { model.server.statuses[item.id] }

    var body: some View {
        HStack(spacing: 12) {
            IconTile(symbol: "cpu.fill", tint: item.fileExists ? .indigo : .red, size: 34)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).font(.headline).lineLimit(1)
                HStack(spacing: 5) {
                    if let quantization = item.quantization { Chip(text: quantization) }
                    if let size = item.fileSize {
                        Chip(text: size.formatted(.byteCount(style: .file)))
                    } else {
                        Chip(text: "Datei fehlt", symbol: "exclamationmark.triangle")
                    }
                    if let context = item.contextSize { Chip(text: "\(context / 1024)K") }
                    if let draft = item.draftTokens { Chip(text: "MTP ×\(draft)", symbol: "hare") }
                    if item.hasVision { Chip(text: "Bilder", symbol: "photo") }
                }
            }
            Spacer(minLength: 12)
            if let status {
                Label(status.label, systemImage: status.symbol)
                    .font(.callout)
                    .foregroundStyle(status.tint)
                    .contentTransition(.symbolEffect(.replace))
                switch status {
                case .loaded, .sleeping:
                    Button("Entladen") { Task { await model.unload(item) } }
                case .loading:
                    ProgressView().controlSize(.small)
                default:
                    Button("Laden") { Task { await model.load(item) } }.disabled(!item.fileExists)
                }
            }
            Button("Tempo optimieren", systemImage: "hare", action: optimize)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Misst MTP, Threads und Batch-Größe und stellt das Schnellste ein")
                .disabled(!item.fileExists || model.isOptimizing)
            RowMenu {
                Button("Einstellungen …", systemImage: "slider.horizontal.3", action: edit)
                Button("Tempo optimieren …", systemImage: "hare", action: optimize)
                    .disabled(!item.fileExists || model.isOptimizing)
                Button("Im Finder zeigen", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([item.fileURL])
                }
                .disabled(!item.fileExists)
                Divider()
                Button("Löschen …", systemImage: "trash", role: .destructive, action: delete)
                    .disabled(model.server.state.isActive)
            }
        }
        .padding(.vertical, 4)
        .animation(.snappy, value: status)
        .contextMenu {
            Button("Einstellungen …", action: edit)
            Button("Löschen …", role: .destructive, action: delete).disabled(model.server.state.isActive)
        }
    }
}

private struct ModelSettingsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let item: LocalModel
    @State private var contextK: Int
    @State private var draftTokens: Int

    init(item: LocalModel) {
        self.item = item
        _contextK = State(initialValue: (item.contextSize ?? 32768) / 1024)
        _draftTokens = State(initialValue: item.draftTokens ?? 0)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                IconTile(symbol: "cpu.fill", tint: .indigo, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(.headline)
                    Text(item.quantization ?? item.displayName).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(20)

            Form {
                Section {
                    Stepper(value: $contextK, in: 4...256, step: 4) {
                        LabeledContent("Kontext", value: "\(contextK)K Token")
                    }
                    Picker("MTP-Beschleunigung", selection: $draftTokens) {
                        Text("Aus").tag(0)
                        ForEach(2...6, id: \.self) { Text("×\($0)").tag($0) }
                    }
                } footer: {
                    Text("Mehr Kontext und ein höheres MTP brauchen mehr Speicher. Über der Wired-Grenze des Macs beginnt Swap, und alles wird langsamer.")
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
        }
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Sichern") {
                    model.update(item, contextSize: contextK * 1024, draftTokens: draftTokens == 0 ? nil : draftTokens)
                    dismiss()
                }
            }
        }
    }
}
