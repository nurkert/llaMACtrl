//
//  MarkdownText.swift
//  Renders a chat answer: paragraphs, headings, lists, tables and code.
//

import SwiftUI

struct MarkdownText: View {
    let source: String

    @State private var pendingLink: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(MarkdownBlock.parse(source).enumerated()), id: \.offset) { _, block in
                switch block {
                case .paragraph(let text):
                    Text(Self.inline(text))
                case .heading(let level, let text):
                    Text(Self.inline(text))
                        .font(level == 1 ? .title2.weight(.bold) : level == 2 ? .title3.weight(.semibold) : .headline)
                        .padding(.top, 4)
                case .item(let marker, let depth, let text):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(marker).foregroundStyle(.secondary).monospacedDigit()
                        Text(Self.inline(text))
                    }
                    .padding(.leading, CGFloat(depth) * 18)
                    .padding(.top, -4)
                case .code(let language, let text):
                    CodeBlock(language: language, text: text)
                case .table(let rows):
                    TableBlock(rows: rows)
                case .rule:
                    Divider()
                }
            }
        }
        .lineSpacing(3)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        // The model wrote these links. A click shows where one really leads and asks first.
        .environment(\.openURL, OpenURLAction { url in
            pendingLink = url
            return .handled
        })
        .confirmationDialog("Diesen Link öffnen?", isPresented: Binding(get: { pendingLink != nil }, set: { if !$0 { pendingLink = nil } }),
                            presenting: pendingLink) { url in
            Button("Im Browser öffnen") { NSWorkspace.shared.open(url) }
            Button("Abbrechen", role: .cancel) {}
        } message: { url in
            Text(url.absoluteString)
        }
    }

    /// Links survive only when they lead to a web page; anything else (files, network shares,
    /// other apps' schemes) becomes plain text.
    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var result = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        for run in result.runs {
            if let link = run.link, !["http", "https"].contains(link.scheme?.lowercased() ?? "") {
                result[run.range].link = nil
            }
        }
        return result
    }
}

private struct CodeBlock: View {
    let language: String?
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language ?? "Code")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                CopyButton(value: text, help: "Code kopieren")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.quaternary.opacity(0.5))

            ScrollView(.horizontal) {
                Text(text)
                    .font(.callout.monospaced())
                    .lineSpacing(2)
                    .padding(12)
            }
            .scrollIndicators(.hidden)
        }
        .background(.quaternary.opacity(0.35))
        .clipShape(.rect(cornerRadius: 12, style: .continuous))
    }
}

private struct TableBlock: View {
    let rows: [[String]]

    var body: some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 7) {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            Text(MarkdownText.inline(cell)).fontWeight(index == 0 ? .semibold : .regular)
                        }
                    }
                    if index == 0 { Divider() }
                }
            }
            .padding(12)
        }
        .scrollIndicators(.hidden)
        .background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 12, style: .continuous))
    }
}
