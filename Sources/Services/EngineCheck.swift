//
//  EngineCheck.swift
//  Do the presets still fit the installed llama.cpp?
//
//  An update may rename or drop an option. The router only finds out when it starts a model with
//  that preset, which is when somebody is waiting for an answer. So after every new version the
//  presets are held against the options the engine itself lists.
//

import Foundation

nonisolated struct PresetProblem: Codable, Equatable, Sendable, Identifiable {
    var model: String
    var key: String
    var reason: String
    var id: String { "\(model) \(key)" }
}

nonisolated struct EngineReport: Codable, Equatable, Sendable {
    /// As the engine prints it, "1.2.0 (build 13368)".
    var version: String
    var checked: Date
    var problems: [PresetProblem]
    /// Why the workshop's probe no longer builds against this version; nil when it does or the workshop is unused.
    var probeProblem: String?
    var isClean: Bool { problems.isEmpty && probeProblem == nil }

    static func stored() -> EngineReport? {
        (try? Data(contentsOf: Paths.engineCheck)).flatMap { try? JSONDecoder().decode(EngineReport.self, from: $0) }
    }

    func store() {
        try? JSONEncoder().encode(self).write(to: Paths.engineCheck, options: .atomic)
    }
}

nonisolated enum EngineCheck {
    /// Settings only a preset file knows; the engine's help does not list them.
    static let presetOnly: Set<String> = ["load-on-startup", "stop-timeout"]
    /// Settings that name a file which has to exist.
    static let files: Set<String> = ["model", "mmproj", "spec-draft-model", "model-draft", "model-vocoder"]

    /// Every name an option goes by, without its dashes, plus the environment names:
    /// "-ctxcp, --ctx-checkpoints, --swa-checkpoints N   …   (env: LLAMA_ARG_CTX_CHECKPOINTS)".
    static func options(inHelp text: String) -> Set<String> {
        var names: Set<String> = []
        for line in text.components(separatedBy: .newlines) {
            if let match = line.firstMatch(of: /\(env: ([A-Z0-9_]+)\)/) { names.insert(String(match.1)) }
            let trimmed = line.drop { $0 == " " }
            guard trimmed.hasPrefix("-") else { continue }
            // The names come first; the value's placeholder or the description ends them.
            for word in trimmed.split(whereSeparator: { $0 == " " || $0 == "," }) {
                guard let name = word.wholeMatch(of: /--?([A-Za-z0-9][A-Za-z0-9-]*)/) else { break }
                names.insert(String(name.1))
            }
        }
        return names
    }

    static func problems(in document: IniDocument, options: Set<String>,
                         fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> [PresetProblem] {
        var found: [PresetProblem] = []
        for section in document.sections {
            for (key, value) in document.entries(in: section) {
                if !options.contains(key), !presetOnly.contains(key) {
                    found.append(PresetProblem(model: section, key: key, reason: "Diese Version von llama.cpp kennt die Einstellung nicht."))
                } else if files.contains(key), value.hasPrefix("/"), !fileExists(value) {
                    found.append(PresetProblem(model: section, key: key, reason: "Die Datei \((value as NSString).lastPathComponent) fehlt."))
                }
            }
        }
        return found
    }

    /// "version: 1.2.0 (build 13368, commit 7b923e60a)" → "1.2.0 (build 13368)"
    static func version(in output: String) -> String? {
        guard let match = output.firstMatch(of: /version: (\S+) \(build (\d+)/) else {
            return output.firstMatch(of: /version: (.+)/).map { String($0.1).trimmingCharacters(in: .whitespaces) }
        }
        return "\(match.1) (build \(match.2))"
    }

    static func installedVersion() -> String? {
        guard let binary = Paths.serverBinary else { return nil }
        return Process.output(of: binary.path, ["--version"]).flatMap(version)
    }

    /// Where the probe's source is: in the app, or next to the probe the workshop built last, which
    /// is where the watch service finds it.
    static var probeSource: URL? {
        [Bundle.main.url(forResource: "probe", withExtension: "cpp"), Paths.workshop.appending(path: "bin/probe.cpp")]
            .compactMap(\.self).first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Builds the workshop's probe against the installed llama.cpp, the way the worker does, and
    /// returns the compiler's complaint. The probe uses the library directly, so a new version can
    /// break it where the server's own options stay the same. Only looked at once the workshop was used.
    static func probeProblem() -> String? {
        let built = Paths.workshop.appending(path: "bin/probe")
        guard FileManager.default.fileExists(atPath: built.path), let source = probeSource,
              let prefix = ["/opt/homebrew", "/usr/local"].first(where: { FileManager.default.fileExists(atPath: $0 + "/include/llama.h") }),
              FileManager.default.isExecutableFile(atPath: "/usr/bin/clang++") else { return nil }
        let trial = FileManager.default.temporaryDirectory.appending(path: "probe-check-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: trial) }
        let output = Process.output(of: "/usr/bin/clang++", ["-std=c++17", "-O0", source.path, "-I\(prefix)/include", "-L\(prefix)/lib",
                                                            "-lllama", "-lggml", "-lggml-base", "-o", trial.path]) ?? ""
        if FileManager.default.fileExists(atPath: trial.path) { return nil }
        let complaint = output.split(separator: "\n").first { $0.contains("error") }.map(String.init) ?? String(output.suffix(200))
        return "Die Sonde der Werkstatt baut nicht mehr gegen diese Version: \(complaint.trimmingCharacters(in: .whitespaces))"
    }

    /// Holds the presets against the installed engine and stores what it found.
    /// - Parameter checksProbe: building takes seconds, so only after an update or when asked.
    @discardableResult
    static func run(version: String? = installedVersion(), checksProbe: Bool = true) -> EngineReport? {
        guard let binary = Paths.serverBinary, let version,
              let help = Process.output(of: binary.path, ["--help"]) else { return nil }
        let options = options(inHelp: help)
        // A help text without the option every preset has means it could not be read, not that everything is wrong.
        guard options.contains("model"), let text = try? String(contentsOf: Paths.presets, encoding: .utf8) else { return nil }
        let report = EngineReport(version: version, checked: .now, problems: problems(in: IniDocument(text: text), options: options),
                                  probeProblem: checksProbe ? probeProblem() : EngineReport.stored()?.probeProblem)
        report.store()
        return report
    }
}
