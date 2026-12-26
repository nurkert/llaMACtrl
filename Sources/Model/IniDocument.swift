//
//  IniDocument.swift
//  Line-preserving editor for llama.cpp preset files.
//
//  router.ini carries hand-written tuning notes, so edits touch single lines
//  and never re-render the file.
//

import Foundation

nonisolated struct IniDocument: Equatable {
    private var lines: [String]

    init(text: String) {
        lines = text.components(separatedBy: "\n")
    }

    var text: String { lines.joined(separator: "\n") }

    var sections: [String] {
        lines.compactMap(Self.sectionName)
    }

    func value(_ key: String, in section: String) -> String? {
        guard let range = range(of: section) else { return nil }
        return lines[range].lazy.compactMap(Self.entry).first { $0.key == key }?.value
    }

    mutating func set(_ key: String, to value: String, in section: String) {
        guard let range = range(of: section) else { return }
        let line = "\(key) = \(value)"
        if let index = range.first(where: { Self.entry(lines[$0])?.key == key }) {
            lines[index] = line
        } else {
            let last = range.last { !lines[$0].trimmingCharacters(in: .whitespaces).isEmpty } ?? range.lowerBound
            lines.insert(line, at: last + 1)
        }
    }

    mutating func remove(_ key: String, in section: String) {
        guard let range = range(of: section),
              let index = range.first(where: { Self.entry(lines[$0])?.key == key }) else { return }
        lines.remove(at: index)
    }

    mutating func addSection(_ name: String, values: [(key: String, value: String)]) {
        guard !sections.contains(name) else { return }
        while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
        if !lines.isEmpty { lines.append("") }
        lines.append("[\(name)]")
        lines += values.map { "\($0.key) = \($0.value)" }
        lines.append("")
    }

    mutating func removeSection(_ name: String) {
        guard let range = range(of: name) else { return }
        lines.removeSubrange(range)
    }

    // The header line plus everything up to the next header.
    private func range(of section: String) -> Range<Int>? {
        guard let start = lines.firstIndex(where: { Self.sectionName($0) == section }) else { return nil }
        let end = lines[(start + 1)...].firstIndex { Self.sectionName($0) != nil } ?? lines.endIndex
        return start..<end
    }

    private static func sectionName(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("["), trimmed.hasSuffix("]"), trimmed.count > 2 else { return nil }
        return String(trimmed.dropFirst().dropLast())
    }

    private static func entry(_ line: String) -> (key: String, value: String)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.hasPrefix(";"), !trimmed.hasPrefix("#"),
              let separator = trimmed.firstIndex(of: "=") else { return nil }
        return (trimmed[..<separator].trimmingCharacters(in: .whitespaces),
                trimmed[trimmed.index(after: separator)...].trimmingCharacters(in: .whitespaces))
    }
}
