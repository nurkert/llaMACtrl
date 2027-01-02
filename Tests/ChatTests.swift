//
//  ChatTests.swift
//

import Foundation
import Testing

@Suite struct ChatStreamTests {
    @Test func `a content chunk becomes text`() {
        let line = Data(#"data: {"choices":[{"delta":{"content":"Hallo"}}]}"#.utf8)
        #expect(ChatClient.events(fromLine: line) == [.text("Hallo")])
    }

    @Test func `reasoning arrives as thinking`() {
        let line = Data(#"data: {"choices":[{"delta":{"reasoning_content":"Hm"}}]}"#.utf8)
        #expect(ChatClient.events(fromLine: line) == [.thinking("Hm")])
    }

    @Test(arguments: ["data: [DONE]", "", ": keep-alive", #"data: {"choices":[{"delta":{"role":"assistant","content":null}}]}"#])
    func `lines without content carry nothing`(line: String) {
        #expect(ChatClient.events(fromLine: Data(line.utf8)).isEmpty)
    }

    @Test func `an error in the stream is reported`() {
        let line = Data(#"data: {"error":{"message":"Kontext voll"}}"#.utf8)
        #expect(ChatClient.events(fromLine: line) == [.failed("Kontext voll")])
    }

    @Test func `a rejected key gets its own message`() {
        #expect(ChatClient.failureMessage(status: 401, body: Data()) == "Der Server hat den API-Key abgelehnt.")
        let body = Data(#"{"error":{"message":"model not found"}}"#.utf8)
        #expect(ChatClient.failureMessage(status: 400, body: body) == "model not found")
    }

    @Test func `records split on line feeds only`() {
        var buffer = LineBuffer()
        let lines = Array("a\u{2028}b\r\nc\n".utf8).compactMap { buffer.push($0) }
        #expect(lines.map { String(decoding: $0, as: UTF8.self) } == ["a\u{2028}b", "c"])
    }
}

@Suite struct ChatMessageTests {
    @Test func `deltas grow the last part and steps split it`() {
        var message = ChatMessage(role: .assistant)
        message.apply(.thinking("Erst "))
        message.apply(.thinking("denken."))
        message.apply(.stepStarted(ChatStep(id: "1", title: "Terminal", detail: "ls")))
        message.apply(.text("Fer"))
        message.apply(.text("tig."))
        message.apply(.stepFinished(id: "1", failed: false))
        #expect(message.parts == [
            .thinking("Erst denken."),
            .step(ChatStep(id: "1", title: "Terminal", detail: "ls", state: .done)),
            .text("Fertig.")
        ])
        #expect(message.text == "Fertig.")
    }

    @Test func `thinking never reaches the text sent back to the model`() {
        var message = ChatMessage(role: .assistant)
        message.apply(.thinking("geheim"))
        message.apply(.text("\n\nAntwort\n"))
        #expect(message.text == "Antwort")
    }
}

@Suite struct AgentRecordTests {
    private func events(_ json: String) -> [ChatEvent] {
        AgentSession.events(fromRecord: Data(json.utf8))
    }

    @Test func `text and thinking deltas`() {
        #expect(events(#"{"type":"message_update","assistantMessageEvent":{"type":"text_delta","contentIndex":0,"delta":"Der"}}"#) == [.text("Der")])
        #expect(events(#"{"type":"message_update","assistantMessageEvent":{"type":"thinking_delta","contentIndex":0,"delta":"x"}}"#) == [.thinking("x")])
        #expect(events(#"{"type":"message_update","assistantMessageEvent":{"type":"toolcall_delta","contentIndex":1,"delta":"{"}}"#).isEmpty)
    }

    @Test func `a tool call shows what it runs`() {
        let start = events(#"{"type":"tool_execution_start","toolCallId":"c1","toolName":"bash","args":{"command":"echo a\necho b"}}"#)
        #expect(start == [.stepStarted(ChatStep(id: "c1", title: "Terminal", detail: "echo a echo b"))])
        let end = events(#"{"type":"tool_execution_end","toolCallId":"c1","toolName":"bash","result":{},"isError":true}"#)
        #expect(end == [.stepFinished(id: "c1", failed: true)])
    }

    @Test func `dialogs become questions and status updates are ignored`() {
        let select = events(#"{"type":"extension_ui_request","id":"q1","method":"select","title":"Welche?","options":["A","B"]}"#)
        #expect(select == [.question(ChatQuestion(id: "q1", title: "Welche?", kind: .choice(["A", "B"])))])
        let confirm = events(#"{"type":"extension_ui_request","id":"q2","method":"confirm","title":"Sicher?","message":"Wirklich"}"#)
        #expect(confirm == [.question(ChatQuestion(id: "q2", title: "Sicher?", message: "Wirklich", kind: .confirm))])
        #expect(events(#"{"type":"extension_ui_request","id":"s","method":"setStatus","statusKey":"goal"}"#).isEmpty)
    }

    @Test func `the run ends when the agent settles`() {
        #expect(events(#"{"type":"agent_settled","aborted":false}"#) == [.finished])
        #expect(events(#"{"type":"agent_end","messages":[],"willRetry":false}"#).isEmpty)
        #expect(events(#"{"id":"prompt","type":"response","command":"prompt","success":false,"error":"busy"}"#) == [.failed("busy"), .finished])
        #expect(events(#"{"type":"message_end","message":{"role":"assistant","stopReason":"error","errorMessage":"503"}}"#) == [.failed("503")])
    }
}

@Suite struct MarkdownBlockTests {
    @Test func `the usual answer structure`() {
        let source = """
        ## Titel
        Ein Absatz
        über zwei Zeilen.

        - eins
          - zwei
        1. drei
        ---
        ```swift
        let a = 1
        ```
        """
        #expect(MarkdownBlock.parse(source) == [
            .heading(level: 2, text: "Titel"),
            .paragraph("Ein Absatz\nüber zwei Zeilen."),
            .item(marker: "•", depth: 0, text: "eins"),
            .item(marker: "•", depth: 1, text: "zwei"),
            .item(marker: "1.", depth: 0, text: "drei"),
            .rule,
            .code(language: "swift", text: "let a = 1")
        ])
    }

    @Test func `code that is still streaming already shows as code`() {
        #expect(MarkdownBlock.parse("```\n# kein Titel\n- kein Punkt") == [.code(language: nil, text: "# kein Titel\n- kein Punkt")])
    }

    @Test func `bold text at a line start is not a list`() {
        #expect(MarkdownBlock.parse("**Wichtig** ist das.") == [.paragraph("**Wichtig** ist das.")])
    }

    @Test func `a table drops its separator row`() {
        #expect(MarkdownBlock.parse("| A | B |\n|---|:-:|\n| 1 | 2 |") == [.table([["A", "B"], ["1", "2"]])])
    }
}

@Suite struct TuningTests {
    private let preset = "[m]\nmodel = /x/m.gguf\nctx-size = 65536\n"

    @Test func `a preset without speed keys is all defaults`() {
        let tuning = Tuning(document: IniDocument(text: preset), section: "m")
        #expect(tuning == Tuning())
        #expect(tuning.label == "MTP aus")
    }

    @Test func `applying and reading back round-trips`() {
        var document = IniDocument(text: preset)
        let tuning = Tuning(draftTokens: 2, threads: 8, microBatch: 2048)
        tuning.apply(to: &document, section: "m")
        #expect(Tuning(document: document, section: "m") == tuning)
        #expect(document.value("spec-type", in: "m") == "draft-mtp")
        #expect(tuning.label == "MTP ×2 · 8 Threads · Batch 2048")
    }

    @Test func `back to defaults leaves the preset as it was`() {
        var document = IniDocument(text: preset)
        Tuning(draftTokens: 3, threads: 8, microBatch: 2048).apply(to: &document, section: "m")
        Tuning().apply(to: &document, section: "m")
        #expect(document.text == preset)
    }

    @Test func `a micro batch above the batch raises the batch with it`() {
        var document = IniDocument(text: preset)
        Tuning(microBatch: 4096).apply(to: &document, section: "m")
        #expect(document.value("batch-size", in: "m") == "4096")
        Tuning(microBatch: 1024).apply(to: &document, section: "m")
        #expect(document.value("batch-size", in: "m") == nil)
        // A smaller batch the user wrote is theirs.
        document.set("batch-size", to: "512", in: "m")
        Tuning().apply(to: &document, section: "m")
        #expect(document.value("batch-size", in: "m") == "512")
    }

    @Test func `a gain inside the noise does not count`() {
        let base = Measurement(generation: 38, prefill: 470)
        #expect(!Measurement(generation: 38.9, prefill: 470).answersFaster(than: base))
        #expect(Measurement(generation: 42, prefill: 470).answersFaster(than: base))
        #expect(Measurement(generation: 38, prefill: 520).readsFaster(than: base))
        #expect(!Measurement(generation: 35, prefill: 600).readsFaster(than: base))
    }
}
