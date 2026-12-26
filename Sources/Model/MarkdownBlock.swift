//
//  MarkdownBlock.swift
//  Just enough Markdown structure for chat answers: the blocks models actually write.
//  Inline styling is left to AttributedString.
//

import Foundation

nonisolated enum MarkdownBlock: Equatable {
    case paragraph(String)
    case heading(level: Int, text: String)
    case code(language: String?, text: String)
    case item(marker: String, depth: Int, text: String)
    case table([[String]])
    case rule

    /// Tolerates an unfinished document, so it can run on every streamed token.
    static func parse(_ source: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var table: [[String]] = []
        var code: (language: String?, lines: [String])?

        func flushParagraph() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
            paragraph = []
        }
        func flushTable() {
            if !table.isEmpty { blocks.append(.table(table)) }
            table = []
        }

        for rawLine in source.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if let open = code {
                if line.hasPrefix("```") {
                    blocks.append(.code(language: open.language, text: open.lines.joined(separator: "\n")))
                    code = nil
                } else {
                    code?.lines.append(rawLine)
                }
                continue
            }
            if line.hasPrefix("```") {
                flushParagraph()
                flushTable()
                let language = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
                code = (language.isEmpty ? nil : language, [])
                continue
            }
            if line.hasPrefix("|"), line.count > 1 {
                flushParagraph()
                let cells = Self.cells(line)
                if !cells.allSatisfy(Self.isSeparator) { table.append(cells) }
                continue
            }
            flushTable()
            if line.isEmpty {
                flushParagraph()
            } else if let heading = Self.heading(line) {
                flushParagraph()
                blocks.append(heading)
            } else if ["---", "***", "___"].contains(line) {
                flushParagraph()
                blocks.append(.rule)
            } else if let item = Self.item(rawLine) {
                flushParagraph()
                blocks.append(item)
            } else {
                paragraph.append(line)
            }
        }
        flushParagraph()
        flushTable()
        if let code { blocks.append(.code(language: code.language, text: code.lines.joined(separator: "\n"))) }
        return blocks
    }

    private static func heading(_ line: String) -> MarkdownBlock? {
        let level = line.prefix { $0 == "#" }.count
        guard (1...6).contains(level), line.dropFirst(level).first == " " else { return nil }
        return .heading(level: level, text: line.dropFirst(level).trimmingCharacters(in: .whitespaces))
    }

    private static func item(_ rawLine: String) -> MarkdownBlock? {
        guard let match = rawLine.wholeMatch(of: /(\s*)([-*+]|\d+[.)])\s+(.+)/) else { return nil }
        let marker = match.2.first?.isNumber == true ? String(match.2) : "•"
        return .item(marker: marker, depth: match.1.count / 2, text: String(match.3))
    }

    private static func cells(_ line: String) -> [String] {
        var cells = line.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        if cells.first?.isEmpty == true { cells.removeFirst() }
        if cells.last?.isEmpty == true { cells.removeLast() }
        return cells
    }

    private static func isSeparator(_ cell: String) -> Bool {
        cell.wholeMatch(of: /:?-+:?/) != nil
    }
}
