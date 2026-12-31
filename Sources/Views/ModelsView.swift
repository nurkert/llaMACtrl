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
                            Button("Einbinden") { Task { await model.register(file) } }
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
                FlowLayout(spacing: 5) {
                    if let quantization = item.quantization { Chip(text: quantization) }
                    if let size = item.fileSize {
                        Chip(text: size.formatted(.byteCount(style: .file)))
                    } else {
                        Chip(text: "Datei fehlt", symbol: "exclamationmark.triangle")
                    }
                    Chip(text: ModelSettings.contextLabel(item.contextSize))
                    if item.settings.slots > 1 { Chip(text: "\(item.settings.slots) parallel", symbol: "square.stack") }
                    if let draft = item.draftTokens { Chip(text: "Entwurf ×\(draft)", symbol: "hare") }
                    if item.settings.reusesText { Chip(text: "N-Gram", symbol: "repeat") }
                    if let effort = item.settings.reasoningEffort { Chip(text: "Denken: \(effort)", symbol: "brain") }
                    if item.settings.tableOnDisk { Chip(text: "Tabelle auf SSD", symbol: "internaldrive") }
                    if item.hasVision { Chip(text: "Bilder", symbol: "photo") }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let status {
                Label(status.label, systemImage: status.symbol)
                    .font(.callout)
                    .fixedSize()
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
    @State private var settings: ModelSettings
    @State private var info: GGUFInfo?
    @State private var readError: String?

    init(item: LocalModel) {
        self.item = item
        _settings = State(initialValue: item.settings)
    }

    // What the model was trained for; the current value stays selectable even when it is larger.
    private var contextChoices: [Int] {
        let limit = info?.contextLength ?? 1_048_576
        return Set(ModelSettings.contextChoices.filter { $0 <= limit } + [settings.contextPerSlot]).sorted()
    }

    private var draftTokens: Binding<Int> {
        Binding(get: { settings.draftTokens ?? 0 }, set: { settings.draftTokens = $0 == 0 ? nil : $0 })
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
                    Picker("Kontext pro Anfrage", selection: $settings.contextPerSlot) {
                        ForEach(contextChoices, id: \.self) { Text("\(ModelSettings.contextLabel($0)) Token").tag($0) }
                    }
                    Stepper(value: $settings.slots, in: 1...4) {
                        LabeledContent("Gleichzeitige Anfragen", value: "\(settings.slots)")
                    }
                } header: {
                    Text("Anfragen")
                } footer: {
                    if settings.slots > 1 {
                        Text("Jede Anfrage bekommt ihren eigenen Kontext: zusammen \(ModelSettings.contextLabel(settings.totalContext)) Token im KV-Cache. Eine weitere Anfrage wartet, bis eine fertig ist.")
                    } else {
                        Text("Eine Anfrage nach der anderen, jede mit dem vollen Kontext. Weitere Anfragen warten.")
                    }
                }

                Section {
                    Picker("Entwurfs-Beschleunigung (MTP/DFlash)", selection: draftTokens) {
                        Text("Aus").tag(0)
                        ForEach(1...8, id: \.self) { Text("×\($0)").tag($0) }
                    }
                    Toggle("Vorhandenen Text wiederverwenden (N-Gram)", isOn: $settings.reusesText)
                    if let levels = info?.reasoningLevels, !levels.isEmpty || settings.reasoningEffort != nil {
                        Picker("Denkstufe ohne Angabe", selection: $settings.reasoningEffort) {
                            Text("Vorgabe des Modells").tag(String?.none)
                            ForEach(Set(levels + [settings.reasoningEffort].compactMap(\.self)).sorted {
                                (GGUFReader.reasoningOrder.firstIndex(of: $0) ?? 9) < (GGUFReader.reasoningOrder.firstIndex(of: $1) ?? 9)
                            }, id: \.self) { Text($0).tag(String?.some($0)) }
                        }
                    }
                    Picker("KV-Cache", selection: $settings.cache) {
                        ForEach(CacheType.allCases) { Text($0.label).tag($0) }
                    }
                    if settings.cache != .f16 {
                        Text("Ein komprimierter Cache spart Speicher, schaltet auf dem Mac aber die schnelle Attention ab: Prompts laufen etwa halb so schnell.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if info?.hasTable == true || settings.tableOnDisk {
                        Toggle("N-Gram-Tabelle von der SSD lesen", isOn: $settings.tableOnDisk)
                    }
                    Picker("Aus dem Speicher nehmen", selection: $settings.idleSeconds) {
                        ForEach(ModelSettings.idleChoices, id: \.self) { Text(ModelSettings.idleLabel($0)).tag($0) }
                    }
                } header: {
                    Text("Tempo und Speicher")
                } footer: {
                    Text("MTP lässt das Modell mehrere Token auf einmal vorschlagen, „Tempo optimieren“ findet den besten Wert. N-Gram schlägt Text vor, der schon im Gespräch steht, und hilft beim Bearbeiten von Code. Die Denkstufe gilt für Anfragen, die keine eigene nennen. Die N-Gram-Tabelle wird nur zeilenweise gebraucht und kann auf der SSD bleiben. Für einen Server bleibt das Modell am besten immer geladen.")
                }

                Section("Speicher") {
                    if let info, let system = model.system {
                        MemoryBreakdown(estimate: MemoryEstimate(info: info, settings: settings),
                                        budget: system.gpuBudget, context: settings.totalContext)
                    } else if let readError {
                        Label(readError, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                    } else {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 520, height: 680)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Sichern") {
                    model.update(item, settings: settings)
                    dismiss()
                }
            }
        }
        .task {
            if model.system == nil { await model.refreshSystem() }
            guard item.fileExists else {
                readError = "Die Modelldatei fehlt."
                return
            }
            do {
                info = try await GGUFReader.read(item.fileURL)
            } catch {
                readError = error.localizedDescription
            }
        }
    }
}

/// What a model setup costs on the GPU, against what the GPU may use.
private struct MemoryBreakdown: View {
    let estimate: MemoryEstimate
    let budget: Int64
    let context: Int

    private var verdict: MemoryEstimate.Verdict { estimate.verdict(budget: budget) }

    private var tint: Color {
        switch verdict {
        case .fits: .green
        case .tight: .orange
        case .tooLarge: .red
        }
    }

    private var verdictText: String {
        switch verdict {
        case .fits: "Passt in den GPU-Speicher"
        case .tight: "Passt knapp, wenig Reserve"
        case .tooLarge: "Passt nicht: kleinerer Kontext, komprimierter Cache oder höhere GPU-Grenze unter Betrieb"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(verdictText, systemImage: verdict == .tooLarge ? "xmark.octagon.fill" : "checkmark.circle.fill")
                .foregroundStyle(tint)
                .font(.callout.weight(.medium))
            Gauge(value: min(Double(estimate.gpu) / Double(max(budget, 1)), 1)) {
                EmptyView()
            } currentValueLabel: {
                Text("\(Self.size(estimate.gpu)) von \(Self.size(budget))")
            }
            .gaugeStyle(.linearCapacity)
            .tint(tint)
        }
        .padding(.vertical, 4)
        LabeledContent("Gewichte auf der GPU", value: Self.size(estimate.weights))
        LabeledContent("KV-Cache für \(ModelSettings.contextLabel(context)) Token",
                       value: estimate.cache.map(Self.size) ?? "Unbekannt")
        LabeledContent("Rechenpuffer (geschätzt)", value: Self.size(estimate.buffers))
        if estimate.onDisk > 0 {
            LabeledContent("Von der SSD gelesen", value: Self.size(estimate.onDisk))
        }
    }

    static func size(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .memory))
    }
}
