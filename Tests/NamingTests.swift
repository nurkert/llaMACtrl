//
//  NamingTests.swift
//  The one name a model goes by, and what pi is told about it.
//

import Foundation
import Testing

@Suite struct NamingTests {
    private func model(_ id: String, file: String = "Muse-Glimmer-1.5-30B-Q6_K.gguf", aliases: [String] = [], vision: Bool = false) -> LocalModel {
        LocalModel(id: id, fileURL: URL(filePath: "/models/\(file)"), fileSize: 1, hasVision: vision, aliases: aliases)
    }

    @Test func aGivenNameIsTheTitleAndADerivedOneIsTidiedUp() {
        #expect(model("muse-glimmer-1.5-30b-q6_k").title == "Muse Glimmer 1.5 30B")
        #expect(!model("muse-glimmer-1.5-30b-q6_k").isNamed)
        // The second file with the same derived name.
        #expect(!model("muse-glimmer-1.5-30b-q6_k-2").isNamed)
        #expect(model("Glimmer").isNamed)
        #expect(model("Glimmer").title == "Glimmer")
        #expect(model("Glimmer").quantization == "Q6_K")
    }

    @Test func aNameMustSurviveTheAPIAndBeTheOnlyOne() {
        let glimmer = model("muse-glimmer-1.5-30b-q6_k")
        let others = [glimmer, model("qwen", file: "Qwen.gguf", aliases: ["Q"])]
        #expect(LocalModel.nameProblem("Glimmer", for: glimmer, among: others) == nil)
        #expect(LocalModel.nameProblem("glimmer-1.5_b", for: glimmer, among: others) == nil)
        #expect(LocalModel.nameProblem(glimmer.id, for: glimmer, among: others) == nil)
        for bad in ["", "Glim mer", "Glimmér", "-x", "a/b", "a=b", "[x]", "a;b", String(repeating: "a", count: 49)] {
            #expect(LocalModel.nameProblem(bad, for: glimmer, among: others) != nil, "\(bad)")
        }
        #expect(LocalModel.nameProblem("qwen", for: glimmer, among: others) != nil)
        #expect(LocalModel.nameProblem("Q", for: glimmer, among: others) != nil)
    }

    @Test func aliasesAreReadFromOneLine() {
        #expect(ModelLibrary.aliases("a, b ,,c") == ["a", "b", "c"])
        #expect(ModelLibrary.aliases(nil).isEmpty)
    }

    @Test func piGetsTheNameAndTheLevelsTheTemplateKnows() {
        let entry = PiSync.entry(for: model("Glimmer", vision: true))
        #expect(entry["id"] as? String == "Glimmer")
        #expect(entry["name"] as? String == "Glimmer")
        #expect(entry["input"] as? [String] == ["text", "image"])
        // The family is read from the file as well: the name alone no longer says it.
        let levels = entry["thinkingLevelMap"] as? [String: Any]
        #expect(levels?["medium"] as? String == "medium")
        #expect(levels?["off"] is NSNull)
        #expect(PiSync.thinkingLevels(for: model("Schnell", file: "Qwen4-35B-A3B-Q6_K.gguf"))?["medium"] as? String == "high")
        #expect(PiSync.thinkingLevels(for: model("x", file: "other.gguf")) == nil)
    }

    @Test func aKeptContextIsNamedAfterTheFileNotTheModelsName() {
        #expect(Contexts.fileName(model("Glimmer"), slot: 1) == Contexts.fileName(model("muse-glimmer-1.5-30b-q6_k"), slot: 1))
        #expect(Contexts.fileName(model("Glimmer"), slot: 1).hasPrefix("Muse-Glimmer-1.5-30B-Q6_K~"))
        #expect(Contexts.fileName(model("Glimmer"), slot: 1).hasSuffix("~1.bin"))
    }
}

@Suite struct ServerNamesTests {
    private func model(_ id: String, aliases: [String] = []) -> LocalModel {
        LocalModel(id: id, fileURL: URL(filePath: "/models/\(id).gguf"), fileSize: 1, hasVision: false, aliases: aliases)
    }

    @Test("a server from before a rename is read and asked under the old name")
    func olderServer() {
        let models = [model("Glimmer", aliases: ["muse-glimmer-q6"]), model("qwen")]
        let reported: [String: ModelStatus] = ["muse-glimmer-q6": .loaded, "qwen": .unloaded]
        let older = ServerNames.older(for: models, reported: reported.keys)
        #expect(older == ["Glimmer": "muse-glimmer-q6"])
        #expect(ServerNames.current(reported, older: older) == ["Glimmer": .loaded, "qwen": .unloaded])
    }

    @Test("a server that knows the new name needs no translation")
    func currentServer() {
        let models = [model("Glimmer", aliases: ["muse-glimmer-q6"])]
        #expect(ServerNames.older(for: models, reported: ["Glimmer"]).isEmpty)
    }
}
