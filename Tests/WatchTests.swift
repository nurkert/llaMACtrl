//
//  WatchTests.swift
//  The watch service's judgement: what happened, who caused it, and what is worth an alert.
//

import Foundation
import Testing

@Suite struct JournalTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func entriesSurviveTheFileAndUnknownKindsAreSkipped() {
        let text = """
            {"cause":"App","detail":"stop","kind":"requested","time":1800000000}
            {"kind":"somethingNewer","time":1800000001}
            not json
            {"kind":"modelLoaded","subject":"Glimmer","cause":"Warmhalten","detail":"nach 12 s","time":1800000002.5}

            """
        let entries = Journal.parse(text)
        #expect(entries.map(\.kind) == [.requested, .modelLoaded])
        #expect(entries[0].title == "Auftrag: Server stoppen")
        #expect(entries[0].note == "App")
        #expect(entries[1].title == "Glimmer geladen")
        #expect(entries[1].note == "Warmhalten · nach 12 s")
    }

    @Test func aRequestExplainsOnlyWhatFollowsSoon() {
        let stop = JournalEntry(time: start, kind: .requested, cause: "App", detail: "stop")
        let unload = JournalEntry(time: start, kind: .requested, subject: "a", cause: "App", detail: "unload")
        #expect(Journal.lastRequest([.stop, .restart], in: [stop], now: start + 10)?.cause == "App")
        #expect(Journal.lastRequest([.stop], in: [stop], now: start + 120) == nil)
        #expect(Journal.lastRequest([.start], in: [stop], now: start + 1) == nil)
        #expect(Journal.lastRequest([.unload], subject: "a", in: [unload], now: start + 1) != nil)
        #expect(Journal.lastRequest([.unload], subject: "b", in: [unload], now: start + 1) == nil)
    }
}

@Suite struct ServerWatchTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func look(_ watch: inout ServerWatch, _ seconds: Double, server: pid_t?, _ statuses: [String: ModelStatus] = [:],
                      journal: [JournalEntry] = []) -> [JournalEntry] {
        watch.observe(.init(time: start + seconds, server: server, statuses: statuses), journal: journal)
    }

    @Test func theFirstLookReportsNothing() {
        var watch = ServerWatch()
        #expect(look(&watch, 0, server: 7, ["a": .loaded]).isEmpty)
    }

    @Test func aLoadNobodyAnnouncedCameFromARequest() {
        var watch = ServerWatch()
        _ = look(&watch, 0, server: 7, ["a": .unloaded])
        let loading = look(&watch, 2, server: 7, ["a": .loading])
        #expect(loading.map(\.kind) == [.modelLoading])
        #expect(loading[0].cause == "eine Anfrage an die API")
        let loaded = look(&watch, 14, server: 7, ["a": .loaded])
        #expect(loaded.map(\.kind) == [.modelLoaded])
        #expect(loaded[0].cause == "eine Anfrage an die API")
        #expect(loaded[0].detail == "nach 12 s")
    }

    @Test func anAnnouncedLoadCarriesItsCause() {
        var watch = ServerWatch()
        _ = look(&watch, 0, server: 7, ["a": .unloaded])
        let request = JournalEntry(time: start + 1, kind: .requested, subject: "a", cause: "Warmhalten", detail: "load")
        // Quick enough that it was never seen loading.
        let loaded = look(&watch, 2, server: 7, ["a": .loaded], journal: [request])
        #expect(loaded.first?.cause == "Warmhalten")
    }

    @Test func aModelPushedOutNamesTheOneThatTookItsPlace() {
        var watch = ServerWatch()
        _ = look(&watch, 0, server: 7, ["a": .loaded, "b": .unloaded])
        let entries = look(&watch, 2, server: 7, ["a": .unloaded, "b": .loading])
        #expect(entries.map(\.kind) == [.modelUnloaded, .modelLoading])
        #expect(entries[0].cause == "verdrängt von b, das eine Anfrage verlangt hat")
    }

    @Test func aLoadThatEndsUnloadedFailed() {
        var watch = ServerWatch()
        _ = look(&watch, 0, server: 7, ["a": .unloaded])
        _ = look(&watch, 2, server: 7, ["a": .loading])
        #expect(look(&watch, 9, server: 7, ["a": .unloaded]).map(\.kind) == [.modelFailed])
    }

    @Test func aServerThatGoesUnaskedCrashedAndAnAskedOneStopped() {
        var watch = ServerWatch()
        _ = look(&watch, 0, server: 7, ["a": .loaded])
        let crash = look(&watch, 2, server: nil)
        // The models went with the server; that needs no line of its own.
        #expect(crash.map(\.kind) == [.serverCrashed])
        #expect(look(&watch, 12, server: 8, ["a": .unloaded]).map(\.kind) == [.serverStarted])

        let request = JournalEntry(time: start + 20, kind: .requested, cause: "App", detail: "restart")
        let stop = look(&watch, 22, server: nil, journal: [request])
        #expect(stop.map(\.kind) == [.serverStopped])
        #expect(stop[0].cause == "App")
        #expect(look(&watch, 30, server: 9, journal: [request]).first?.cause == "App")
    }

    @Test func aNewProcessWithoutAGapIsARestart() {
        var watch = ServerWatch()
        _ = look(&watch, 0, server: 7, ["a": .loaded])
        #expect(look(&watch, 2, server: 8, ["a": .unloaded]).map(\.kind) == [.serverCrashed, .serverStarted])
    }
}

@Suite struct AlertTests {
    private func system(thermal: ProcessInfo.ThermalState = .nominal, disk: Int64 = 100_000_000_000) -> SystemSample {
        SystemSample(gpuPercent: nil, gpuMemory: nil, memoryUsed: 0, memoryTotal: 48, swapUsed: 0, load: 0, diskFree: disk, thermal: thermal)
    }

    @Test func troubleIsNamedAndAQuietMacHasNone() {
        #expect(Alert.all(.init(serverWanted: true, serverUp: true, system: system())).isEmpty)
        #expect(Alert.all(.init(serverWanted: false, serverUp: false)).isEmpty)
        #expect(Alert.all(.init(serverWanted: true, serverUp: false)).map(\.id) == ["server"])
        #expect(Alert.all(.init(serverUp: true, loading: ("a", 200))).isEmpty)
        #expect(Alert.all(.init(serverUp: true, loading: ("a", 400))).map(\.id) == ["loading"])
        let hot = Alert.all(.init(serverUp: true, system: system(thermal: .serious, disk: 5_000_000_000), isSwapping: true, chip: 104.4, presetProblems: 2))
        #expect(hot.map(\.id) == ["heat", "memory", "disk", "presets"])
        #expect(hot[0].detail.contains("104 °C"))
    }

    @Test func anAlertNeedsThreeLooksToRiseAndThreeToEnd() {
        var tracker = AlertTracker()
        let alert = Alert(id: "heat", title: "heiß", detail: "")
        #expect(tracker.update([alert]).raised.isEmpty)
        // One good reading in between starts the count again.
        #expect(tracker.update([]).raised.isEmpty)
        #expect(tracker.update([alert]).raised.isEmpty)
        #expect(tracker.update([alert]).raised.isEmpty)
        #expect(tracker.update([alert]).raised == [alert])
        #expect(tracker.active == [alert])
        #expect(tracker.update([alert]).raised.isEmpty)
        #expect(tracker.update([]).cleared.isEmpty)
        #expect(tracker.update([]).cleared.isEmpty)
        #expect(tracker.update([]).cleared == [alert])
        #expect(tracker.active.isEmpty)
    }
}

@Suite struct EngineCheckTests {
    private let help = """
        ----- common params -----

        -h,    --help, --usage                  print usage and exit
        -m,    --model FNAME                    model path to load
                                                (env: LLAMA_ARG_MODEL)
        -c,    --ctx-size N                     size of the prompt context (default: 0, 0 = loaded from model)
        -lzm,  --lazy-mode MODE                 on-demand reading of certain tensors
                                                - on: read the rows of such tensors from disk on demand
        -ctxcp, --ctx-checkpoints, --swa-checkpoints N
                                                max number of context checkpoints to create per slot
        --spec-draft-threads-batch, -tbd, --threads-batch-draft N
                                                number of threads to use during batch and prompt processing
        -kvu,  --kv-unified, -no-kvu, --no-kv-unified
                                                use single unified KV buffer
        """

    @Test func everyNameOfAnOptionIsFound() {
        let options = EngineCheck.options(inHelp: help)
        for name in ["model", "m", "ctx-size", "c", "ctx-checkpoints", "swa-checkpoints", "threads-batch-draft", "tbd",
                     "no-kv-unified", "LLAMA_ARG_MODEL", "lazy-mode"] {
            #expect(options.contains(name), "\(name)")
        }
        // Words of a description are no options.
        #expect(!options.contains("on"))
        #expect(!options.contains("FNAME"))
    }

    @Test func unknownSettingsAndMissingFilesAreReported() {
        let document = IniDocument(text: """
            [a]
            model = /models/a.gguf
            ctx-size = 4096
            ; cache-reuse = 1
            swa-checkpoints = 8
            load-on-startup = true
            [b]
            model = /models/gone.gguf
            ctx-sizes = 1
            """)
        let problems = EngineCheck.problems(in: document, options: EngineCheck.options(inHelp: help)) { $0 == "/models/a.gguf" }
        #expect(problems.map(\.id) == ["b model", "b ctx-sizes"])
        #expect(problems[0].reason == "Die Datei gone.gguf fehlt.")
    }

    @Test func theVersionIsReadFromTheEnginesOwnLine() {
        #expect(EngineCheck.version(in: "version: 1.2.0 (build 13368, commit 7b923e60a)\nbuilt with clang") == "1.2.0 (build 13368)")
        #expect(EngineCheck.version(in: "nothing") == nil)
    }
}

@Suite struct PresetHistoryTests {
    @Test func changesAreSaidPerModelAndARenameIsOne() {
        let old = IniDocument(text: "[long-name]\nmodel = /m/a.gguf\nctx-size = 524288\nparallel = 2\n\n[gone]\nmodel = /m/g.gguf\n")
        let new = IniDocument(text: "[Glimmer]\nmodel = /m/a.gguf\nctx-size = 262144\nalias = long-name\n\n[fresh]\nmodel = /m/f.gguf\n")
        #expect(PresetHistory.changes(from: old, to: new) == [
            "gone entfernt",
            "long-name heißt jetzt Glimmer",
            "Glimmer: alias = long-name, ctx-size 524288 → 262144, parallel entfernt",
            "fresh hinzugefügt",
        ])
        #expect(PresetHistory.changes(from: old, to: old).isEmpty)
    }

    @Test func aSectionIsReadReplacedAndRenamedWithItsNotes() {
        var document = IniDocument(text: "; head\n[a]\nmodel = x\n; a note\nctx-size = 1\n\n[b]\nmodel = y\n")
        #expect(document.sectionText("a") == "[a]\nmodel = x\n; a note\nctx-size = 1")
        #expect(document.entries(in: "a").map(\.key) == ["model", "ctx-size"])
        document.replaceSection("a", with: "[a]\nmodel = z")
        #expect(document.text == "; head\n[a]\nmodel = z\n\n[b]\nmodel = y\n")
        document.renameSection("b", to: "Glimmer")
        #expect(document.sections == ["a", "Glimmer"])
        // A name that is taken stays taken.
        document.renameSection("a", to: "Glimmer")
        #expect(document.sections == ["a", "Glimmer"])
    }
}

@Suite struct StatusPageTests {
    @Test func onlyTheAllowedDevicesSeeThePageInTheTunnel() {
        #expect(StatusServer.admits("127.0.0.1", on: "127.0.0.1", allowed: []))
        #expect(StatusServer.admits("10.0.0.5", on: "10.0.0.9", allowed: ["10.0.0.5"]))
        #expect(!StatusServer.admits("10.0.0.6", on: "10.0.0.9", allowed: ["10.0.0.5"]))
        #expect(!StatusServer.admits("10.0.0.6", on: "10.0.0.9", allowed: []))
    }

    @Test func thePageAndItsFiguresAreServedAndNothingElse() throws {
        let server = StatusServer()
        var report = StatusReport()
        report.serverUp = true
        report.models = [.init(id: "Glimmer", status: "loaded")]
        server.update(report)
        func answer(_ line: String) -> (head: String, body: String) {
            let parts = String(decoding: server.response(to: line), as: UTF8.self).components(separatedBy: "\r\n\r\n")
            return (parts[0], parts.dropFirst().joined(separator: "\r\n\r\n"))
        }
        #expect(answer("GET / HTTP/1.1").head.hasPrefix("HTTP/1.1 200 OK"))
        #expect(answer("GET / HTTP/1.1").body.contains("<title>Llama Control</title>"))
        let figures = answer("GET /status.json?x=1 HTTP/1.1")
        #expect(figures.head.contains("application/json"))
        let object = try #require(try JSONSerialization.jsonObject(with: Data(figures.body.utf8)) as? [String: Any])
        #expect(object["serverUp"] as? Bool == true)
        #expect(answer("GET /../router.ini HTTP/1.1").head.hasPrefix("HTTP/1.1 404"))
        #expect(answer("POST / HTTP/1.1").head.hasPrefix("HTTP/1.1 404"))
    }

    @Test func settingsFromAnOlderVersionKeepTheNewDefaults() throws {
        let settings = try JSONDecoder().decode(WatchSettings.self, from: Data(#"{"port": 9000, "keepsContexts": true}"#.utf8))
        #expect(settings.port == 9000)
        #expect(settings.keepsContexts)
        #expect(settings.statusPort == 8090)
        #expect(settings.notifies)
    }

    @Test func theLoginServiceRunsTheToolsWatchCommand() throws {
        let data = try WatchService.plist(tool: URL(filePath: "/x/bin/llamactl"), root: URL(filePath: "/x"))
        let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(plist["ProgramArguments"] as? [String] == ["/x/bin/llamactl", "watch"])
        #expect(plist["KeepAlive"] as? Bool == true)
        #expect(plist["Label"] as? String == "com.github.nurkert.llama-control.watch")
    }
}
