//
//  PiSync.swift
//  Tells the pi coding agent on this Mac which models the server has, under the names given here.
//
//  pi keeps its own list in ~/.pi/agent/models.json. The provider "lokal" in it is rewritten from
//  the presets whenever they change; every other provider is left alone. A Mac without pi is left alone too.
//

import Foundation

nonisolated enum PiSync {
    static let provider = "lokal"
    /// pi runs this at request time, so the key is stored in the server's key file only.
    static let keyCommand = "!awk 'f{print;exit} /^# Pi$/{f=1}' ~/llm-local/.router-key"

    static var isSetUp: Bool { FileManager.default.fileExists(atPath: Paths.piModels.deletingLastPathComponent().path) }

    /// The reasoning levels a model's chat template knows, by pi's names; nil leaves pi's own mapping.
    static func thinkingLevels(for model: LocalModel) -> [String: Any]? {
        let name = "\(model.id) \(model.fileURL.lastPathComponent)".lowercased()
        if name.contains("glimmer") {
            // Glimmer's template knows only these four levels and cannot switch thinking off.
            return ["off": NSNull(), "minimal": NSNull(), "low": "low", "medium": "medium", "high": "high", "xhigh": "xhigh", "max": NSNull()]
        }
        if name.contains("qwen") {
            // Qwen's template knows none, low, high and xhigh; pi's medium is sent as high.
            return ["off": "none", "minimal": NSNull(), "low": "low", "medium": "high", "high": "high", "xhigh": "xhigh", "max": NSNull()]
        }
        return nil
    }

    static func entry(for model: LocalModel) -> [String: Any] {
        var entry: [String: Any] = [
            "id": model.id,
            "name": model.title,
            "reasoning": true,
            "contextWindow": model.contextSize,
            "maxTokens": 32768,
            "cost": ["input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0],
            "input": model.hasVision ? ["text", "image"] : ["text"],
        ]
        if let levels = thinkingLevels(for: model) { entry["thinkingLevelMap"] = levels }
        return entry
    }

    /// Rewrites pi's list when it differs. Returns whether it wrote.
    /// - Parameter renamed: a model that just got a new name, so pi's default follows it.
    @discardableResult
    static func run(models: [LocalModel], port: Int = WatchSettings.load().port, renamed: (from: String, to: String)? = nil) -> Bool {
        guard isSetUp else { return false }
        var config = read(Paths.piModels) ?? [:]
        var providers = config["providers"] as? [String: Any] ?? [:]
        let existing = providers[provider] as? [String: Any]
        // Without a key named "Pi" and without an entry from before there is nothing pi could log in with.
        guard let key = existing?["apiKey"] ?? ((try? KeyStore.load())?.contains { $0.name == "Pi" } == true ? keyCommand : nil) else { return false }
        var fresh = existing ?? [:]
        fresh["baseUrl"] = "http://127.0.0.1:\(port)/v1"
        fresh["api"] = "openai-completions"
        fresh["apiKey"] = key
        fresh["compat"] = existing?["compat"] ?? ["supportsDeveloperRole": false, "supportsReasoningEffort": true, "maxTokensField": "max_tokens"]
        fresh["models"] = models.filter(\.fileExists).map(entry)

        var wrote = false
        if !(fresh as NSDictionary).isEqual(to: existing ?? [:]) {
            providers[provider] = fresh
            config["providers"] = providers
            if config["$schema"] == nil { config["$schema"] = "https://pi.dev/schemas/models.schema.json" }
            wrote = write(config, to: Paths.piModels)
        }
        if let renamed, var settings = read(Paths.piSettings),
           settings["defaultProvider"] as? String == provider, settings["defaultModel"] as? String == renamed.from {
            settings["defaultModel"] = renamed.to
            wrote = write(settings, to: Paths.piSettings) || wrote
        }
        return wrote
    }

    private static func read(_ url: URL) -> [String: Any]? {
        (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    private static func write(_ object: [String: Any], to url: URL) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return false }
        return (try? (data + Data("\n".utf8)).write(to: url, options: .atomic)) != nil
    }
}
