//
//  ModelTests.swift
//

import Foundation
import Testing

private let sample = """
; Kopfzeile bleibt
[a]
; Notiz
model = /x/a.gguf
ctx-size = 65536
spec-draft-n-max = 4

[b]
model = /x/b.gguf
"""

@Suite struct IniDocumentTests {
    @Test func `reads sections and values`() {
        let ini = IniDocument(text: sample)
        #expect(ini.sections == ["a", "b"])
        #expect(ini.value("ctx-size", in: "a") == "65536")
        #expect(ini.value("ctx-size", in: "b") == nil)
    }

    @Test func `an unchanged file round-trips byte for byte`() {
        #expect(IniDocument(text: sample).text == sample)
    }

    @Test func `changing a value keeps comments and neighbours`() {
        var ini = IniDocument(text: sample)
        ini.set("ctx-size", to: "1024", in: "a")
        #expect(ini.text == sample.replacingOccurrences(of: "65536", with: "1024"))
    }

    @Test func `a new key lands in its own section`() {
        var ini = IniDocument(text: sample)
        ini.set("parallel", to: "1", in: "a")
        #expect(ini.value("parallel", in: "a") == "1")
        #expect(ini.value("parallel", in: "b") == nil)
        #expect(ini.text.contains("spec-draft-n-max = 4\nparallel = 1\n"))
    }

    @Test func `removing a section leaves the others alone`() {
        var ini = IniDocument(text: sample)
        ini.removeSection("a")
        #expect(ini.sections == ["b"])
        #expect(ini.value("model", in: "b") == "/x/b.gguf")
        #expect(ini.text.contains("Kopfzeile"))
    }

    @Test func `a commented-out key is not a value`() {
        let ini = IniDocument(text: "[a]\n; ctx-size = 1\n")
        #expect(ini.value("ctx-size", in: "a") == nil)
    }

    @Test func `adding a section twice changes nothing`() {
        var ini = IniDocument(text: sample)
        ini.addSection("a", values: [("model", "/y")])
        #expect(ini.value("model", in: "a") == "/x/a.gguf")
    }
}

@Suite struct APIKeyTests {
    @Test func `a bare existing key is kept`() {
        #expect(APIKey.parse("sk-local-abc\n") == [APIKey(name: "Standard", value: "sk-local-abc")])
    }

    @Test func `names survive a round trip`() {
        let keys = [APIKey(name: "pi", value: "a"), APIKey(name: "Laptop", value: "b")]
        #expect(APIKey.parse(APIKey.render(keys)) == keys)
    }

    @Test func `a line break in a name cannot become a key`() {
        let keys = [APIKey(name: "x\nsk-evil", value: "a")]
        #expect(APIKey.parse(APIKey.render(keys)).map(\.value) == ["a"])
    }

    @Test func `generated keys are unique and single-line`() {
        let first = APIKey.generate(name: "x"), second = APIKey.generate(name: "x")
        #expect(first.value != second.value)
        #expect(first.value.hasPrefix("sk-local-"))
        #expect(!first.value.contains("\n"))
    }
}

@Suite struct PresetNameTests {
    @Test(arguments: [
        ("Qwen3.8-27B-Uncensored-Q4_K_M.gguf", "qwen3.8-27b-uncensored-q4_k_m"),
        ("Mein Modell.gguf", "mein-modell"),
    ])
    func `file names become safe ids`(file: String, expected: String) {
        #expect(LocalModel.presetName(for: file) == expected)
    }

    @Test(arguments: [
        ("Qwen3.8-27B-Uncensored-Q4_K_M", "Qwen3.8 27B Uncensored", "Q4_K_M"),
        ("Qwen3.8-27B-Uncensored-IQ4_XS", "Qwen3.8 27B Uncensored", "IQ4_XS"),
        ("Mein-Modell", "Mein Modell", nil),
    ])
    func `names split into title and quantization`(name: String, title: String, quantization: String?) {
        #expect(LocalModel.split(name).title == title)
        #expect(LocalModel.split(name).quantization == quantization)
    }
}

@Suite struct ShardNameTests {
    @Test func `the shard counter is not part of the title`() {
        let name = LocalModel.split("Qwen4-35B-A3B-Q4_K_M-00001-of-00002")
        #expect(name.title == "Qwen4 35B A3B")
        #expect(name.quantization == "Q4_K_M")
    }

    @Test func `Unsloth's dynamic quantizations keep their UD prefix`() {
        let name = LocalModel.split("Qwen4-35B-A3B-UD-Q6_K_XL-00001-of-00002")
        #expect(name.title == "Qwen4 35B A3B")
        #expect(name.quantization == "UD-Q6_K_XL")
    }

    @Test func `the preset name of a split model has no shard counter`() {
        #expect(LocalModel.presetName(for: "Qwen4-35B-A3B-UD-Q6_K_XL-00001-of-00002.gguf") == "qwen4-35b-a3b-ud-q6_k_xl")
    }
}
