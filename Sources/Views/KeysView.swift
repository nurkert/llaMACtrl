//
//  KeysView.swift
//

import SwiftUI

struct KeysView: View {
    @Environment(AppModel.self) private var model
    @State private var isAdding = false
    @State private var regenerating: APIKey?
    @State private var deleting: APIKey?

    var body: some View {
        Form {
            Section {
                ForEach(model.keys) { key in
                    KeyRow(key: key, isUsedByPi: key.value == model.piKey,
                           regenerate: { regenerating = key }, delete: { deleting = key })
                }
            } footer: {
                Text("Jedes Programm bekommt am besten seinen eigenen Schlüssel, dann lässt sich der Zugriff einzeln entziehen. Gespeichert in ~/llm-local/.router-key, nur für dich lesbar.")
            }
        }
        .formStyle(.grouped)
        .toolbar {
            ToolbarItem {
                Button("Neuer Schlüssel", systemImage: "plus") { isAdding = true }
                    .help("Neuen Schlüssel erzeugen")
                    .popover(isPresented: $isAdding, arrowEdge: .bottom) { NewKeyPopover() }
            }
        }
        .confirmationDialog("„\(regenerating?.name ?? "")“ ersetzen?",
                            isPresented: Binding(get: { regenerating != nil }, set: { if !$0 { regenerating = nil } }),
                            presenting: regenerating) { key in
            Button("Ersetzen", role: .destructive) { model.regenerate(key) }
        } message: { key in
            Text(key.value == model.piKey
                 ? "pi wird automatisch auf den neuen Schlüssel umgestellt. Andere Programme mit dem alten Schlüssel verlieren den Zugriff."
                 : "Programme mit dem alten Schlüssel verlieren den Zugriff.")
        }
        .confirmationDialog("„\(deleting?.name ?? "")“ löschen?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { key in
            Button("Löschen", role: .destructive) { model.delete(key) }
        } message: { _ in
            Text("Programme mit diesem Schlüssel verlieren den Zugriff.")
        }
        .onAppear { model.reload() }
    }
}

private struct NewKeyPopover: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Neuer Schlüssel").font(.headline)
            TextField("Wofür, z. B. Laptop", text: $name)
                .textFieldStyle(.roundedBorder)
                .frame(width: 240)
                .onSubmit(create)
            HStack {
                Spacer()
                Button("Abbrechen") { dismiss() }
                Button("Erzeugen", action: create)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
    }

    private func create() {
        model.addKey(named: name.trimmingCharacters(in: .whitespaces))
        dismiss()
    }
}

private struct KeyRow: View {
    @Environment(AppModel.self) private var model
    let key: APIKey
    let isUsedByPi: Bool
    let regenerate: () -> Void
    let delete: () -> Void
    @State private var name: String
    @State private var isRevealed = false
    @FocusState private var isEditing: Bool

    init(key: APIKey, isUsedByPi: Bool, regenerate: @escaping () -> Void, delete: @escaping () -> Void) {
        self.key = key
        self.isUsedByPi = isUsedByPi
        self.regenerate = regenerate
        self.delete = delete
        _name = State(initialValue: key.name)
    }

    var body: some View {
        HStack(spacing: 12) {
            IconTile(symbol: "key.fill", tint: .orange, size: 34)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    TextField("Name", text: $name)
                        .labelsHidden()
                        .textFieldStyle(.plain)
                        .font(.headline)
                        .focused($isEditing)
                        .onSubmit { model.renameKey(key, to: name) }
                        .onChange(of: isEditing) { _, editing in
                            if !editing, name != key.name { model.renameKey(key, to: name) }
                        }
                        .fixedSize()
                    if isUsedByPi { Chip(text: "pi", symbol: "terminal") }
                }
                Text(isRevealed ? key.value : String(key.value.prefix(9)) + String(repeating: "•", count: 14))
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .contentTransition(.opacity)
            }
            Spacer(minLength: 12)
            Button(isRevealed ? "Verbergen" : "Anzeigen", systemImage: isRevealed ? "eye.slash" : "eye") {
                withAnimation(.snappy) { isRevealed.toggle() }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .contentTransition(.symbolEffect(.replace))
            .help(isRevealed ? "Verbergen" : "Anzeigen")
            CopyButton(value: key.value, help: "Schlüssel kopieren")
            RowMenu {
                Button("Umbenennen", systemImage: "pencil") { isEditing = true }
                Button("Ersetzen …", systemImage: "arrow.triangle.2.circlepath", action: regenerate)
                Divider()
                Button("Löschen …", systemImage: "trash", role: .destructive, action: delete)
                    .disabled(model.keys.count == 1 || isUsedByPi)
            }
        }
        .padding(.vertical, 4)
    }
}
