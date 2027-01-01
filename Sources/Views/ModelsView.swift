//
//  ModelsView.swift
//

import SwiftUI
import UniformTypeIdentifiers

struct ModelsView: View {
    @Environment(AppModel.self) private var model
    @State private var isImportPresented = false
    @State private var isDownloadPresented = false
    @State private var isDropTargeted = false
    @State private var path: [LocalModel.ID] = []
    @State private var deleting: LocalModel?
    @State private var optimizing: LocalModel?

    var body: some View {
        NavigationStack(path: $path) {
            list
                .navigationDestination(for: LocalModel.ID.self) { id in
                    ModelDetailView(id: id, optimize: { optimizing = $0 }, delete: { deleting = $0 }, renamed: { path = [$0] })
                }
        }
        .sheet(item: $optimizing) { OptimizeSheet(item: $0) }
        .confirmationDialog("„\(deleting?.title ?? "")“ löschen?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { item in
            Button("In den Papierkorb legen", role: .destructive) {
                path = []
                model.delete(item)
            }
        } message: { _ in
            Text("Die Datei wandert in den Papierkorb und lässt sich dort wiederherstellen.")
        }
        .onAppear { model.reload() }
    }

    private var list: some View {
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
                        NavigationLink(value: item.id) {
                            ModelRow(item: item, edit: { path = [item.id] }, optimize: { optimizing = item },
                                     delete: { deleting = item })
                        }
                    }
                } footer: {
                    Text("Ein Klick auf ein Modell zeigt, wie es den Speicher belegt, und alle Einstellungen. GGUF-Dateien lassen sich auch einfach in dieses Fenster ziehen. Der Import legt einen Hardlink an und braucht keinen zusätzlichen Platz.")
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
                Button("Laden", systemImage: "arrow.down.circle") { isDownloadPresented = true }
                    .help("GGUF-Datei aus dem Netz laden")
            }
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
        .sheet(isPresented: $isDownloadPresented) { DownloadSheet() }
        .fileImporter(isPresented: $isImportPresented,
                      allowedContentTypes: [UTType(filenameExtension: "gguf") ?? .data],
                      allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await model.importModels(from: urls) }
            case .failure(let error): model.errorMessage = error.localizedDescription
            }
        }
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

/// One model on its own page: where its memory goes, every setting with what it does, and the file.
private struct ModelDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let id: LocalModel.ID
    let optimize: (LocalModel) -> Void
    let delete: (LocalModel) -> Void
    /// Called with the new id: the page is found by it.
    let renamed: (LocalModel.ID) -> Void
    /// The settings as edited and not yet saved; nil while they match the preset.
    @State private var draft: ModelSettings?
    @State private var info: GGUFInfo?
    @State private var readError: String?

    private var item: LocalModel? { model.models.first { $0.id == id } }

    var body: some View {
        if let item {
            page(item)
        } else {
            ContentUnavailableView("Modell entfernt", systemImage: "shippingbox")
        }
    }

    private func page(_ item: LocalModel) -> some View {
        let settings = Binding(get: { draft ?? item.settings }, set: { draft = $0 == item.settings ? nil : $0 })
        let current = settings.wrappedValue
        let status = model.server.statuses[item.id]
        // What the model was trained for; the current value stays selectable even when it is larger.
        let limit = info?.contextLength ?? 1_048_576
        let contextChoices = Set(ModelSettings.contextChoices.filter { $0 <= limit } + [current.contextPerSlot]).sorted()
        let draftTokens = Binding(get: { current.draftTokens ?? 0 }, set: { settings.wrappedValue.draftTokens = $0 == 0 ? nil : $0 })

        return Form {
            if let working = model.workingPreset(of: item) {
                Section {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Geändert seit dem letzten Laden")
                            Text("Mit den jetzigen Einstellungen hat dieses Modell noch nicht geladen. Der letzte Stand, mit dem es lief, ist aufgehoben.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 12)
                        Button("Letzter funktionierender Stand") {
                            draft = nil
                            model.restoreWorkingPreset(of: item)
                        }
                        .help(working)
                    }
                }
            }
            Section {
                if let info, let system = model.system {
                    MemoryPlan(estimate: MemoryEstimate(info: info, settings: current), settings: current,
                               budget: system.gpuBudget, total: system.totalMemory,
                               measured: status == .loaded ? model.dashboard.system?.gpuMemory : nil)
                } else if let readError {
                    Label(readError, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            } header: {
                DetailHeader(item: item, status: status, optimize: { optimize(item) })
            } footer: {
                Text("Die Rechnung folgt den Einstellungen darunter, noch bevor sie gesichert sind. Die GPU-Grenze lässt sich unter „Dienste & System“ verschieben.")
            }

            NameSection(item: item, renamed: renamed)

            Section {
                Picker("Kontext pro Anfrage", selection: settings.contextPerSlot) {
                    ForEach(contextChoices, id: \.self) { Text("\(ModelSettings.contextLabel($0)) Token").tag($0) }
                }
                Stepper(value: settings.slots, in: 1...4) {
                    LabeledContent("Gleichzeitige Anfragen", value: "\(current.slots)")
                }
            } header: {
                Text("Anfragen")
            } footer: {
                if current.slots > 1 {
                    Text("Jede Anfrage bekommt ihren eigenen Kontext: zusammen \(ModelSettings.contextLabel(current.totalContext)) Token im KV-Cache. Eine weitere Anfrage wartet, bis eine fertig ist.")
                } else {
                    Text("Eine Anfrage nach der anderen, jede mit dem vollen Kontext. Weitere Anfragen warten.")
                }
            }

            Section {
                Picker("Entwurfs-Beschleunigung (MTP/DFlash)", selection: draftTokens) {
                    Text("Aus").tag(0)
                    ForEach(1...8, id: \.self) { Text("×\($0)").tag($0) }
                }
                Toggle("Vorhandenen Text wiederverwenden (N-Gram)", isOn: settings.reusesText)
                if let levels = info?.reasoningLevels, !levels.isEmpty || current.reasoningEffort != nil {
                    Picker("Denkstufe ohne Angabe", selection: settings.reasoningEffort) {
                        Text("Vorgabe des Modells").tag(String?.none)
                        ForEach(Set(levels + [current.reasoningEffort].compactMap(\.self)).sorted {
                            (GGUFReader.reasoningOrder.firstIndex(of: $0) ?? 9) < (GGUFReader.reasoningOrder.firstIndex(of: $1) ?? 9)
                        }, id: \.self) { Text($0).tag(String?.some($0)) }
                    }
                }
            } header: {
                Text("Tempo")
            } footer: {
                Text("MTP lässt das Modell mehrere Token auf einmal vorschlagen, „Tempo optimieren“ findet den besten Wert. N-Gram schlägt Text vor, der schon im Gespräch steht, und hilft beim Bearbeiten von Code. Die Denkstufe gilt für Anfragen, die keine eigene nennen.")
            }

            Section {
                Picker("KV-Cache", selection: settings.cache) {
                    ForEach(CacheType.allCases) { Text($0.label).tag($0) }
                }
                if info?.hasTable == true || current.tableOnDisk {
                    Toggle("N-Gram-Tabelle von der SSD lesen", isOn: settings.tableOnDisk)
                }
                Picker("Aus dem Speicher nehmen", selection: settings.idleSeconds) {
                    ForEach(ModelSettings.idleChoices, id: \.self) { Text(ModelSettings.idleLabel($0)).tag($0) }
                }
            } header: {
                Text("Speicher")
            } footer: {
                Text(current.cache != .f16
                     ? "Ein komprimierter Cache spart Speicher, schaltet auf dem Mac aber die schnelle Attention ab: Prompts laufen etwa halb so schnell."
                     : "Der volle KV-Cache ist am schnellsten. Die N-Gram-Tabelle wird nur zeilenweise gebraucht und kann auf der SSD bleiben. Für einen Server bleibt das Modell am besten immer geladen.")
            }

            Section("Datei") {
                ValueRow(title: "Name in der API", value: item.id)
                if let architecture = info?.architecture { LabeledContent("Architektur", value: architecture) }
                if let quantization = item.quantization { LabeledContent("Quantisierung", value: quantization) }
                LabeledContent("Größe", value: item.fileSize?.formatted(.byteCount(style: .file)) ?? "Datei fehlt")
                if let trained = info?.contextLength {
                    LabeledContent("Trainiert für", value: "\(ModelSettings.contextLabel(trained)) Token Kontext")
                }
                LabeledContent("Bilder", value: item.hasVision ? "Ja" : "Nein")
                LabeledContent("Ort") {
                    HStack {
                        Text(item.fileURL.lastPathComponent).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        Button("Im Finder zeigen", systemImage: "folder") {
                            NSWorkspace.shared.activateFileViewerSelecting([item.fileURL])
                        }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).disabled(!item.fileExists)
                        .help("Im Finder zeigen")
                    }
                }
            }

            Section {
                Button("Modell löschen …", role: .destructive) { delete(item) }
                    .disabled(model.server.state.isActive)
            } footer: {
                if model.server.state.isActive { Text("Löschen geht nur bei gestopptem Server.") }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(item.title)
        .toolbar {
            if draft != nil {
                ToolbarItem(placement: .cancellationAction) { Button("Verwerfen") { draft = nil } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sichern") {
                        model.update(item, settings: current)
                        draft = nil
                    }
                    .buttonStyle(.glassProminent)
                }
            }
        }
        .animation(.snappy, value: draft)
        .task {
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

/// The one name a model goes by: in the app, in the API and in every client that lists the models.
private struct NameSection: View {
    @Environment(AppModel.self) private var model
    let item: LocalModel
    let renamed: (LocalModel.ID) -> Void
    @State private var name = ""

    private var problem: String? { LocalModel.nameProblem(name, for: item, among: model.models) }

    var body: some View {
        Section {
            LabeledContent("Name") {
                HStack(spacing: 10) {
                    TextField("Name", text: $name, prompt: Text("zum Beispiel Glimmer"))
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                        .frame(maxWidth: 260)
                        .onSubmit(rename)
                    Button("Umbenennen", action: rename)
                        .disabled(name == item.id || problem != nil)
                }
            }
            if name != item.id, !name.isEmpty, let problem {
                Text(problem).font(.caption).foregroundStyle(.orange)
            }
            if WatchService.isReplacedAgentInstalled("pi-sync") {
                // The older script tells the model families apart by their long lowercase names.
                Label("Der alte Pi-Abgleich ist noch eingerichtet und kommt mit eigenen Namen nicht zurecht. Erst unter „Dienste & System“ den Wachdienst einrichten; er löst ihn ab.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
            if !item.aliases.isEmpty {
                LabeledContent("Auch erreichbar als") {
                    HStack(spacing: 10) {
                        Text(item.aliases.joined(separator: ", ")).font(.body.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                            .multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
                        Button("Entfernen") { model.removeAliases(of: item) }
                            .help("Die früheren Namen nicht mehr annehmen")
                    }
                }
            }
        } footer: {
            Text("Unter diesem Namen erscheint das Modell in der App, in der API und in jedem Client, der die Modelle auflistet, auch in Pi. Groß- und Kleinschreibung zählt. Der bisherige Name bleibt als Alias gültig, damit nichts bricht, was ihn noch benutzt. Gilt ab dem nächsten Start des Servers.")
        }
        .onAppear { name = item.id }
    }

    private func rename() {
        guard name != item.id, problem == nil, model.rename(item, to: name) else { return }
        renamed(name)
    }
}

private struct DetailHeader: View {
    @Environment(AppModel.self) private var model
    let item: LocalModel
    let status: ModelStatus?
    let optimize: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            IconTile(symbol: "cpu.fill", tint: status == .loaded ? .green : status == .loading ? .orange : .indigo, size: 52)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.title2.weight(.semibold)).foregroundStyle(.primary)
                if let status {
                    Label(status.label, systemImage: status.symbol).font(.callout).foregroundStyle(status.tint)
                } else {
                    Text("Server gestoppt").font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 12)
            Button("Tempo optimieren …", systemImage: "hare", action: optimize)
                .disabled(!item.fileExists || model.isOptimizing)
            switch status {
            case .loaded, .sleeping:
                Button("Entladen", systemImage: "eject") { Task { await model.unload(item) } }
            case .loading:
                ProgressView().controlSize(.small)
            case .some:
                Button("Laden", systemImage: "bolt") { Task { await model.load(item) } }
                    .buttonStyle(.glassProminent).disabled(!item.fileExists)
            case nil:
                EmptyView()
            }
        }
        .textCase(nil)
        .padding(.bottom, 10)
        .animation(.snappy, value: status)
    }
}

/// The whole memory of the Mac as one bar: what this setup puts on the GPU, what is left under
/// the GPU limit, and what stays with macOS. Each request slot shows as its own piece of KV cache.
private struct MemoryPlan: View {
    let estimate: MemoryEstimate
    let settings: ModelSettings
    let budget: Int64
    let total: Int64
    /// What the GPU driver reports right now, while this model is loaded.
    let measured: Int64?

    private struct Part: Identifiable {
        let id: String
        let bytes: Int64
        let tint: Color
    }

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
        case .tooLarge: "Passt nicht: \(Self.size(estimate.gpu - budget)) zu viel"
        }
    }
    private var slotCache: Int64 { (estimate.cache ?? 0) / Int64(max(settings.slots, 1)) }

    private var parts: [Part] {
        var list = [Part(id: "Gewichte", bytes: estimate.weights, tint: .indigo)]
        for slot in 0..<settings.slots {
            list.append(Part(id: "Kontext \(slot + 1)", bytes: slotCache, tint: slot.isMultiple(of: 2) ? .teal : .cyan))
        }
        list.append(Part(id: "Rechenpuffer", bytes: estimate.buffers, tint: .orange))
        list.append(Part(id: "Frei unter der Grenze", bytes: max(budget - estimate.gpu, 0), tint: .gray.opacity(0.35)))
        return list
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Label(verdictText, systemImage: verdict == .tooLarge ? "xmark.octagon.fill" : "checkmark.circle.fill")
                    .foregroundStyle(tint).font(.headline)
                Spacer()
                Text("\(Self.size(estimate.gpu)) von \(Self.size(budget))").monospacedDigit().foregroundStyle(.secondary)
            }
            GeometryReader { geometry in
                let scale = geometry.size.width / Double(max(total, estimate.gpu, 1))
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.quaternary.opacity(0.5))
                    HStack(spacing: 1.5) {
                        ForEach(parts) { part in
                            Rectangle().fill(part.tint.gradient)
                                .frame(width: max(Double(part.bytes) * scale - 1.5, 0))
                                .help("\(part.id): \(Self.size(part.bytes))")
                        }
                    }
                    .clipShape(.rect(cornerRadius: 6, style: .continuous))
                    // The GPU limit: everything to the right of it stays with macOS.
                    Rectangle().fill(.primary).frame(width: 2, height: 30)
                        .offset(x: Double(budget) * scale - 1)
                }
                .frame(height: 22)
                .frame(maxHeight: .infinity)
            }
            .frame(height: 30)
            .animation(.smooth, value: estimate)
            .accessibilityHidden(true)

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                row(.indigo, "Gewichte auf der GPU", estimate.weights)
                row(.teal, settings.slots > 1
                        ? "KV-Cache: \(settings.slots) × \(ModelSettings.contextLabel(settings.contextPerSlot)) Token, je \(Self.size(slotCache))"
                        : "KV-Cache für \(ModelSettings.contextLabel(settings.contextPerSlot)) Token", estimate.cache)
                row(.orange, "Rechenpuffer (geschätzt)", estimate.buffers)
                row(.gray.opacity(0.5), "Frei unter der GPU-Grenze", max(budget - estimate.gpu, 0))
                row(.clear, "Bleibt für macOS und Programme", max(total - budget, 0))
                if estimate.onDisk > 0 { row(.clear, "Von der SSD gelesen, nicht im Speicher", estimate.onDisk) }
            }
            .font(.callout)

            if let measured {
                Label("Gemessen: Die GPU hält gerade \(Self.size(measured)).", systemImage: "ruler")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
    }

    private func row(_ tint: Color, _ title: String, _ bytes: Int64?) -> some View {
        GridRow {
            Circle().fill(tint).frame(width: 9, height: 9)
            Text(title)
            Text(bytes.map(Self.size) ?? "Unbekannt").monospacedDigit().foregroundStyle(.secondary)
                .gridColumnAlignment(.trailing)
        }
    }

    static func size(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .memory))
    }
}
