//
//  ChatView.swift
//  The chat pane: a quick conversation with the loaded model.
//  Nothing is saved; the conversation is gone with "Neuer Chat" or when the app quits.
//

import SwiftUI

struct ChatView: View {
    @Environment(AppModel.self) private var model
    let session: ChatSession
    @State private var position = ScrollPosition(edge: .bottom)

    private var target: LocalModel? {
        model.models.first { $0.id == session.modelID } ?? model.loadedModel ?? model.primaryModel
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                ForEach(session.messages) { message in
                    MessageView(message: message,
                                isStreaming: session.isResponding && message.id == session.messages.last?.id)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.bottom)
        .scrollPosition($position)
        .overlay {
            if session.messages.isEmpty { EmptyChat(target: target) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                if let question = session.question {
                    QuestionCard(question: question) { session.answer($0) }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                Composer(session: session, isReady: model.server.state == .running && target != nil, submit: submit)
            }
            .frame(maxWidth: 720)
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
            .animation(.snappy, value: session.question)
        }
        .navigationTitle("Chat")
        .toolbar(removing: .title)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                ModelPicker(selection: Binding(get: { target?.id ?? "" }, set: { session.modelID = $0 }))
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Neuer Chat", systemImage: "square.and.pencil") {
                    withAnimation(.snappy) { session.reset() }
                }
                .help("Verlauf verwerfen und neu beginnen")
                .disabled(session.messages.isEmpty)
            }
        }
    }

    private func submit() {
        if let question = session.question, case .text = question.kind {
            let reply = session.draft.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !reply.isEmpty else { return }
            session.draft = ""
            session.answer(.value(reply))
            return
        }
        guard let target, model.server.state == .running else { return }
        session.send(client: model.chatClient, model: target.id)
        position.scrollTo(edge: .bottom)
    }
}

// MARK: - Messages

private struct MessageView: View {
    let message: ChatMessage
    let isStreaming: Bool

    var body: some View {
        switch message.role {
        case .user:
            Text(message.text)
                .textSelection(.enabled)
                .lineSpacing(3)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.quaternary.opacity(0.7), in: .rect(cornerRadius: 18, style: .continuous))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 48)
        case .assistant:
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(message.parts.enumerated()), id: \.offset) { index, part in
                    switch part {
                    case .thinking(let text):
                        ThinkingView(text: text, isActive: isStreaming && index == message.parts.count - 1)
                    case .text(let text):
                        MarkdownText(source: text.trimmingCharacters(in: .whitespacesAndNewlines))
                    case .step(let step):
                        StepRow(step: step)
                    }
                }
                if isStreaming && message.parts.isEmpty {
                    Image(systemName: "ellipsis")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .symbolEffect(.variableColor.iterative, isActive: true)
                        .accessibilityLabel("Antwort kommt")
                }
                if let error = message.error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
                if !isStreaming && !message.text.isEmpty {
                    CopyButton(value: message.text, help: "Antwort kopieren")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The model's reasoning, folded away unless someone wants to read it.
private struct ThinkingView: View {
    let text: String
    let isActive: Bool
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.snappy) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "sparkle")
                        .symbolEffect(.pulse, isActive: isActive)
                    Text(isActive ? "Denkt nach …" : "Gedanken")
                    Image(systemName: "chevron.right")
                        .imageScale(.small)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            if isExpanded {
                Text(text.trimmingCharacters(in: .whitespacesAndNewlines))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
                    .textSelection(.enabled)
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) {
                        Capsule().fill(.quaternary).frame(width: 2)
                    }
                    .transition(.opacity)
            }
        }
    }
}

/// One thing the agent did.
private struct StepRow: View {
    let step: ChatStep

    var body: some View {
        HStack(spacing: 8) {
            Group {
                switch step.state {
                case .running: ProgressView().controlSize(.small)
                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.secondary)
                case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                }
            }
            .frame(width: 16, height: 16)
            Text(step.title).font(.callout.weight(.medium))
            Text(step.detail)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.45), in: .capsule)
        .help(step.detail)
        .accessibilityElement(children: .combine)
    }
}

private struct EmptyChat: View {
    @Environment(AppModel.self) private var model
    let target: LocalModel?

    private var hint: String {
        guard model.server.state == .running else { return "Der Server läuft gerade nicht." }
        guard let target else { return "Es ist noch kein Modell eingebunden." }
        switch model.server.statuses[target.id] {
        case .loaded: return "Nichts wird gespeichert. Beim Beenden ist der Verlauf weg."
        case .loading: return "Das Modell wird gerade geladen."
        default: return "Das Modell lädt bei der ersten Nachricht. Das dauert einen Moment."
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            IconTile(symbol: "bubble.left.and.text.bubble.right.fill", tint: .indigo, size: 56)
                .shadow(color: .indigo.opacity(0.3), radius: 12, y: 5)
            Text("Temporärer Chat").font(.title3.weight(.semibold))
            Text(hint)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if !model.server.state.isActive {
                Button("Server starten") { Task { await model.start() } }
                    .buttonStyle(.glassProminent)
                    .disabled(model.primaryModel == nil || model.isOptimizing)
            }
        }
        .padding(32)
        .frame(maxWidth: 340)
    }
}

// MARK: - Input

private struct Composer: View {
    @Bindable var session: ChatSession
    let isReady: Bool
    let submit: () -> Void
    @FocusState private var isFocused: Bool

    private var isAnswering: Bool {
        if case .text = session.question?.kind { true } else { false }
    }

    private var placeholder: String {
        if case .text(let placeholder) = session.question?.kind { return placeholder }
        return session.usesAgent ? "Aufgabe für den Agenten" : "Nachricht"
    }

    private var canSubmit: Bool {
        let hasText = !session.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return isAnswering ? hasText : isReady && session.canSend
    }

    private var agentHelp: String {
        if Paths.agentBinary == nil { return "Der Agent pi ist nicht installiert." }
        if !session.messages.isEmpty { return "Der Modus gilt für den ganzen Chat. Beginne einen neuen, um zu wechseln." }
        return "Mit Agent kann das Modell Befehle ausführen, Dateien lesen und ändern und nachfragen. Es fragt vor Befehlen nicht um Erlaubnis."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(placeholder, text: $session.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...8)
                .focused($isFocused)
                .onSubmit(submit)
                .padding(.horizontal, 4)

            HStack(spacing: 8) {
                Button {
                    session.usesAgent.toggle()
                } label: {
                    Label("Agent", systemImage: "wand.and.sparkles")
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .foregroundStyle(session.usesAgent ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                        .background(session.usesAgent ? AnyShapeStyle(Color.accentColor.opacity(0.16))
                                                      : AnyShapeStyle(.quaternary.opacity(0.5)), in: .capsule)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .disabled(!session.messages.isEmpty || Paths.agentBinary == nil)
                .help(agentHelp)
                .accessibilityAddTraits(session.usesAgent ? .isSelected : [])

                Spacer()

                if session.isResponding && !isAnswering {
                    RoundButton(symbol: "stop.fill", isEnabled: true, help: "Antwort abbrechen", action: session.stop)
                        .keyboardShortcut(".", modifiers: .command)
                } else {
                    RoundButton(symbol: "arrow.up", isEnabled: canSubmit, help: "Senden", action: submit)
                }
            }
        }
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 22, style: .continuous))
        .onAppear { isFocused = true }
        .onChange(of: session.question) { isFocused = true }
        .animation(.snappy, value: session.usesAgent)
    }
}

private struct RoundButton: View {
    let symbol: String
    let isEnabled: Bool
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(isEnabled ? AnyShapeStyle(.white) : AnyShapeStyle(.tertiary))
                .frame(width: 28, height: 28)
                .background(isEnabled ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary), in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// The agent asks, the chat waits. Free-text questions are answered in the composer below.
private struct QuestionCard: View {
    let question: ChatQuestion
    let answer: (ChatReply) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(question.title, systemImage: "questionmark.bubble.fill")
                .font(.callout.weight(.semibold))
            if !question.message.isEmpty {
                Text(question.message).font(.callout).foregroundStyle(.secondary)
            }
            switch question.kind {
            case .choice(let options):
                VStack(spacing: 6) {
                    ForEach(options, id: \.self) { option in
                        Button { answer(.value(option)) } label: {
                            Text(option).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.glass)
                    }
                }
            case .confirm:
                HStack {
                    Button("Ja") { answer(.confirmed(true)) }.buttonStyle(.glassProminent)
                    Button("Nein") { answer(.confirmed(false)) }.buttonStyle(.glass)
                }
            case .text:
                Text("Schreib die Antwort unten ins Feld.").font(.caption).foregroundStyle(.secondary)
            }
            Button("Überspringen") { answer(.cancelled) }
                .buttonStyle(.link)
                .font(.caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .glassEffect(.regular, in: .rect(cornerRadius: 18, style: .continuous))
    }
}

/// Which model answers. With a single model there is nothing to choose, so it is just a label.
private struct ModelPicker: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: String

    private var current: LocalModel? { model.models.first { $0.id == selection } }

    private var label: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(model.server.state == .running ? (model.server.statuses[selection]?.tint ?? .secondary) : Color.gray)
                .frame(width: 7, height: 7)
            Text(current?.title ?? "Kein Modell").fontWeight(.medium)
        }
    }

    var body: some View {
        if model.models.count > 1 {
            Menu {
                Picker("Modell", selection: $selection) {
                    ForEach(model.models) { item in
                        Label(item.title, systemImage: model.server.statuses[item.id]?.symbol ?? "circle.dashed")
                            .tag(item.id)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                label
            }
            .help("Modell für diesen Chat")
        } else {
            label.padding(.horizontal, 8)
        }
    }
}
