//
//  ServerTests.swift
//  GGUF headers, server settings, memory estimates and the launchd daemon.
//

import Foundation
import Testing

/// Builds a minimal GGUF v3 file: metadata, tensor infos, aligned data.
private struct GGUFBuilder {
    var metadata: [(key: String, value: Value)] = []
    var tensors: [(name: String, bytes: Int)] = []

    enum Value {
        case uint32(UInt32), string(String), int32Array([Int32]), stringArray([String]), float(Float)
    }

    func data() -> Data {
        var out = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { out.append(contentsOf: $0) } }
        func append(_ string: String) { append(UInt64(string.utf8.count)); out.append(contentsOf: Array(string.utf8)) }

        append(UInt32(0x4655_4747))
        append(UInt32(3))
        append(UInt64(tensors.count))
        append(UInt64(metadata.count))
        for (key, value) in metadata {
            append(key)
            switch value {
            case .uint32(let number): append(UInt32(4)); append(number)
            case .string(let text): append(UInt32(8)); append(text)
            case .float(let number): append(UInt32(6)); append(number.bitPattern)
            case .int32Array(let numbers):
                append(UInt32(9)); append(UInt32(5)); append(UInt64(numbers.count))
                numbers.forEach { append($0) }
            case .stringArray(let texts):
                append(UInt32(9)); append(UInt32(8)); append(UInt64(texts.count))
                texts.forEach { append($0) }
            }
        }
        var offset: UInt64 = 0
        for tensor in tensors {
            append(tensor.name)
            append(UInt32(1))
            append(UInt64(tensor.bytes))
            append(UInt32(0))
            append(offset)
            offset += UInt64(tensor.bytes)
        }
        while out.count % 32 != 0 { out.append(0) }
        out.append(Data(count: Int(offset)))
        return out
    }
}

private let hybrid = GGUFBuilder(
    metadata: [
        ("general.architecture", .string("qwen4")),
        ("tokenizer.ggml.tokens", .stringArray(["a", "bb", "ccc"])),
        ("qwen4.context_length", .uint32(262_144)),
        ("qwen4.block_count", .uint32(40)),
        ("qwen4.full_attention_interval", .uint32(4)),
        ("qwen4.nextn_predict_layers", .uint32(1)),
        ("qwen4.attention.head_count", .uint32(16)),
        ("qwen4.attention.head_count_kv", .int32Array([2, 2, 4, 2])),
        ("qwen4.attention.key_length", .uint32(256)),
        ("qwen4.attention.value_length", .uint32(256)),
        ("qwen4.rope.freq_base", .float(10_000)),
    ],
    tensors: [("token_embd.weight", 1000), ("blk.0.attn_q.weight", 300), ("per_layer_token_embd.weight", 5000)]
)

@Suite struct GGUFTests {
    @Test func `reads architecture, numbers and tensor sizes`() throws {
        let info = try GGUFReader.parse(hybrid.data())
        #expect(info.architecture == "qwen4")
        #expect(info.contextLength == 262_144)
        #expect(info.integer("attention.head_count_kv") == 4)
        #expect(info.tensors["blk.0.attn_q.weight"] == 300)
        #expect(info.totalBytes == 6300)
        #expect(info.tableBytes == 5000)
    }

    @Test func `only full attention and prediction layers keep a cache`() throws {
        let info = try GGUFReader.parse(hybrid.data())
        #expect(info.cachedLayers == 11)
        #expect(info.cacheValuesPerToken == 11 * 4 * 512)
    }

    @Test func `other files are refused, cut-off ones too`() throws {
        #expect(throws: GGUFError.self) { try GGUFReader.parse(Data("nope, not a model".utf8)) }
        let data = hybrid.data()
        #expect(throws: GGUFError.self) { try GGUFReader.parse(data.prefix(60)) }
    }

    @Test func `shards are found by their counter`() {
        let first = URL(filePath: "/m/Qwen4-UD-Q6_K_XL-00001-of-00003.gguf")
        #expect(GGUFReader.otherShards(of: first).map(\.lastPathComponent)
                == ["Qwen4-UD-Q6_K_XL-00002-of-00003.gguf", "Qwen4-UD-Q6_K_XL-00003-of-00003.gguf"])
        #expect(GGUFReader.otherShards(of: URL(filePath: "/m/single.gguf")).isEmpty)
        #expect(GGUFReader.otherShards(of: URL(filePath: "/m/x-00002-of-00003.gguf")).isEmpty)
    }

    @Test func `a split model is read as a whole`() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "gguf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var first = hybrid
        first.tensors = [("token_embd.weight", 1000)]
        let second = GGUFBuilder(metadata: [], tensors: [("per_layer_token_embd.weight", 5000)])
        try first.data().write(to: folder.appending(path: "m-00001-of-00002.gguf"))
        try second.data().write(to: folder.appending(path: "m-00002-of-00002.gguf"))

        let info = try await GGUFReader.read(folder.appending(path: "m-00001-of-00002.gguf"))
        #expect(info.totalBytes == 6000)
        #expect(info.hasTable)
        #expect(info.architecture == "qwen4")
    }
}

@Suite struct ModelSettingsTests {
    @Test func `settings round-trip through the preset`() {
        var document = IniDocument(text: "[m]\nmodel = /m.gguf\n")
        let settings = ModelSettings(contextPerSlot: 131_072, slots: 2, draftTokens: 3, cache: .q8_0,
                                     idleSeconds: 1800, tableOnDisk: true)
        settings.apply(to: &document, section: "m")
        #expect(document.value("ctx-size", in: "m") == "262144")
        #expect(document.value("parallel", in: "m") == "2")
        #expect(document.value("cache-type-v", in: "m") == "q8_0")
        #expect(document.value("override-tensor", in: "m") == "per_layer_token_embd=CPU")
        #expect(document.value("lazy-mode", in: "m") == "on")
        #expect(ModelSettings(document: document, section: "m") == settings)
    }

    @Test func `defaults leave nothing behind`() {
        var document = IniDocument(text: "[m]\nmodel = /m.gguf\n")
        ModelSettings(cache: .q8_0, idleSeconds: 600, tableOnDisk: true).apply(to: &document, section: "m")
        ModelSettings(cache: .f16).apply(to: &document, section: "m")
        for key in ["cache-type-k", "cache-type-v", "sleep-idle-seconds", "override-tensor", "lazy-mode", "spec-type"] {
            #expect(document.value(key, in: "m") == nil, "\(key)")
        }
    }

    @Test func `context labels`() {
        #expect(ModelSettings.contextLabel(262_144) == "256K")
        #expect(ModelSettings.contextLabel(1_048_576) == "1M")
        #expect(ModelSettings.idleLabel(nil) == "Nie")
        #expect(ModelSettings.idleLabel(1800) == "Nach 30 Min.")
    }
}

@Suite struct DraftTypeTests {
    @Test func aModelWithItsOwnDraftFileKeepsItsType() {
        var document = IniDocument(text: "[m]\nspec-type = draft-dflash\nspec-draft-model = /d.gguf\nspec-draft-n-max = 7\n")
        var settings = ModelSettings(document: document, section: "m")
        #expect(settings.draftTokens == 7)
        settings.draftTokens = 5
        settings.apply(to: &document, section: "m")
        #expect(document.value("spec-type", in: "m") == "draft-dflash")
        #expect(document.value("spec-draft-n-max", in: "m") == "5")
        #expect(document.value("spec-draft-model", in: "m") == "/d.gguf")
    }

    @Test func aModelWithoutDraftFileUsesItsBuiltInHead() {
        var document = IniDocument(text: "[m]\n")
        ModelSettings(draftTokens: 2).apply(to: &document, section: "m")
        #expect(document.value("spec-type", in: "m") == "draft-mtp")
    }
}

@Suite struct SpeculationTests {
    @Test func textReuseIsAddedToTheDraftTypeAndRemovedAgain() {
        var document = IniDocument(text: "[m]\nspec-type = draft-dflash,ngram-mod\nspec-draft-model = /dflash.gguf\nspec-draft-n-max = 7\n")
        var settings = ModelSettings(document: document, section: "m")
        #expect(settings.draftTokens == 7)
        #expect(settings.reusesText)
        settings.reusesText = false
        settings.apply(to: &document, section: "m")
        #expect(document.value("spec-type", in: "m") == "draft-dflash")
        settings.reusesText = true
        settings.apply(to: &document, section: "m")
        #expect(document.value("spec-type", in: "m") == "draft-dflash,ngram-mod")
    }

    @Test func textReuseWorksWithoutADraftAndTheDraftComesBackWithItsType() {
        var document = IniDocument(text: "[m]\nspec-draft-model = /dflash.gguf\n")
        var settings = ModelSettings(reusesText: true)
        settings.apply(to: &document, section: "m")
        #expect(document.value("spec-type", in: "m") == "ngram-mod")
        #expect(ModelSettings(document: document, section: "m").draftTokens == nil)
        settings.draftTokens = 4
        settings.apply(to: &document, section: "m")
        #expect(document.value("spec-type", in: "m") == "draft-dflash,ngram-mod")
    }

    @Test func theThinkingLevelIsWrittenAndClearedAgain() {
        var document = IniDocument(text: "[m]\n")
        var settings = ModelSettings(reasoningEffort: "medium")
        settings.apply(to: &document, section: "m")
        #expect(document.value("reasoning-effort", in: "m") == "medium")
        #expect(ModelSettings(document: document, section: "m").reasoningEffort == "medium")
        settings.reasoningEffort = nil
        settings.apply(to: &document, section: "m")
        #expect(document.value("reasoning-effort", in: "m") == nil)
    }

    @Test func thinkingLevelsComeFromTheTemplate() {
        let glimmer = "{%- set reasoning_effort_map = {'low': 8, 'medium': 32, 'high': 256, 'xhigh': 512} -%}"
        let qwen = "{%- if reasoning_effort not in ('xhigh', 'high', 'low', 'off') -%}"
        #expect(GGUFReader.reasoningLevels(inTemplate: glimmer) == ["low", "medium", "high", "xhigh"])
        #expect(GGUFReader.reasoningLevels(inTemplate: qwen) == ["low", "high", "xhigh"])
        #expect(GGUFReader.reasoningLevels(inTemplate: "{{ 'low' }}").isEmpty)
    }

    @Test func launchdLinesBecomeAgentStates() {
        let states = LoginAgent.parse("PID\tStatus\tLabel\n39329\t0\tcom.github.nurkert.llama-control.server-agent\n-\t0\tcom.github.nurkert.llama-control.pi-sync\n-\t78\tcom.github.nurkert.llama-control.forward\n-\t-15\tcom.github.nurkert.llama-control.open-webui\n501\t0\tcom.apple.Finder\n")
        #expect(states.count == 4)
        #expect(states["com.github.nurkert.llama-control.server-agent"] == .running)
        #expect(states["com.github.nurkert.llama-control.pi-sync"] == .waiting)
        #expect(states["com.github.nurkert.llama-control.forward"] == .failed(78))
        #expect(states["com.github.nurkert.llama-control.open-webui"] == .waiting)
    }
}

@Suite struct TelemetryTests {
    @Test func theServerCountersAreReadFromPrometheusText() {
        let metrics = ServerMetrics.parse("""
            # HELP llamacpp:prompt_tokens_total Number of prompt tokens processed.
            # TYPE llamacpp:prompt_tokens_total counter
            llamacpp:prompt_tokens_total 15214
            llamacpp:prompt_seconds_total 52.1
            llamacpp:tokens_predicted_total 600
            llamacpp:tokens_predicted_seconds_total 30
            llamacpp:requests_processing 1
            llamacpp:requests_deferred 2
            """)
        #expect(metrics.promptTokens == 15214)
        #expect(metrics.generationSpeed == 20)
        #expect(metrics.processing == 1)
        #expect(metrics.deferred == 2)
        #expect(ServerMetrics.parse("").generationSpeed == nil)
    }

    @Test func slotsAreReadWithEitherShapeOfTheNextToken() {
        let json = #"[{"id":0,"n_ctx":262144,"is_processing":true,"n_prompt_tokens":990,"next_token":[{"n_decoded":42}]},{"id":1,"n_ctx":262144,"is_processing":false,"next_token":{"n_decoded":7}}]"#
        let slots = SlotState.parse(Data(json.utf8))
        #expect(slots.count == 2)
        #expect(slots[0] == SlotState(id: 0, context: 262144, isProcessing: true, promptTokens: 990, decoded: 42))
        #expect(slots[1].decoded == 7)
        #expect(SlotState.parse(Data("{}".utf8)).isEmpty)
    }

    @Test func theGraphicsDriverLineGivesLoadAndMemory() {
        let reading = SystemSample.parseGraphics(#""PerformanceStatistics" = {"In use system memory"=32341639168,"Device Utilization %"=95}"#)
        #expect(reading.percent == 95)
        #expect(reading.memory == 32341639168)
        #expect(SystemSample.parseGraphics("").percent == nil)
    }

    @Test func speedIsTheCounterGrowthPerSecondAndZeroAfterARestart() {
        func slot(_ decoded: Int, busy: Bool = true) -> SlotState {
            SlotState(id: 0, context: 1000, isProcessing: busy, promptTokens: 0, decoded: decoded)
        }
        #expect(Dashboard.rate(from: [slot(100)], to: [slot(140)], seconds: 2, of: \.decoded) == 20)
        #expect(Dashboard.rate(from: [slot(100)], to: [slot(6)], seconds: 2, of: \.decoded) == 3)
        #expect(Dashboard.rate(from: [slot(100)], to: [slot(140, busy: false)], seconds: 2, of: \.decoded) == 0)
        #expect(Dashboard.rate(from: [], to: [slot(140)], seconds: 2, of: \.decoded) == 0)
    }
}

@Suite struct HostileFileTests {
    /// A header with no tensors and one metadata entry of the given type and payload.
    private func file(type: UInt32, payload: [UInt8], tensors: UInt64 = 0) -> Data {
        var data = Data("GGUF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        append(UInt32(3)); append(tensors); append(UInt64(1))
        append(UInt64(1)); data.append(contentsOf: Array("k".utf8)); append(type)
        data.append(contentsOf: payload)
        return data
    }

    @Test func nestedArraysAreRefusedInsteadOfRecursing() {
        // array of arrays of ... each claiming one element
        let nested = [UInt8]([9, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0] + [9, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0])
        #expect(throws: GGUFError.self) { try GGUFReader.parse(file(type: 9, payload: nested)) }
    }

    @Test func aTensorOffsetBeyondAnyFileIsRefused() {
        var data = file(type: 4, payload: [1, 0, 0, 0], tensors: 1)
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        append(UInt64(1)); data.append(contentsOf: Array("t".utf8)); append(UInt32(0)); append(UInt32(0)); append(UInt64.max)
        #expect(throws: GGUFError.self) { try GGUFReader.parse(data) }
    }
}

@Suite struct TunnelAllowListTests {
    @Test func onlyAllowedDevicesAreWrittenAndAMissingFileAdmitsNobody() {
        let devices = [TunnelDevice(ip: "10.0.0.3", name: "a", isAllowed: true), TunnelDevice(ip: "10.0.0.2", name: "b"),
                       TunnelDevice(ip: "10.0.0.1", name: "c", isAllowed: true)]
        #expect(TunnelAllowList.render(devices) == "10.0.0.1\n10.0.0.3\n")
        #expect(TunnelAllowList.parse("10.0.0.1\n # note\n\n 10.0.0.3 \n") == ["10.0.0.1", "10.0.0.3"])
        #expect(TunnelAllowList.parse("").isEmpty)
    }
}

@Suite struct InsightTests {
    private func sample(swap: Int64 = 0, pressure: SystemSample.Pressure = .normal) -> SystemSample {
        var sample = SystemSample(memoryUsed: 30 << 30, memoryTotal: 48 << 30, swapUsed: swap, load: 1, diskFree: 200 << 30)
        sample.pressure = pressure
        return sample
    }

    @Test func aQuietMachineGetsOneGoodLine() {
        let list = Insight.all(system: sample(), isSwapping: false, metrics: ServerMetrics(), slots: [], serverRuns: true, modelLoaded: true)
        #expect(list.map(\.level) == [.good])
    }

    @Test func restingSwapIsANoteAndGrowingSwapAWarning() {
        let resting = Insight.all(system: sample(swap: 1 << 30), isSwapping: false, metrics: nil, slots: [], serverRuns: true, modelLoaded: true)
        #expect(resting.map(\.level) == [.note])
        let growing = Insight.all(system: sample(swap: 1 << 30), isSwapping: true, metrics: nil, slots: [], serverRuns: true, modelLoaded: true)
        #expect(growing.map(\.level) == [.warning])
    }

    @Test func aNearlyFullSlotAndWaitingRequestsAreNamed() {
        var metrics = ServerMetrics()
        metrics.deferred = 2
        let slot = SlotState(id: 1, context: 1000, isProcessing: true, promptTokens: 850, decoded: 10)
        let list = Insight.all(system: sample(), isSwapping: false, metrics: metrics, slots: [slot], serverRuns: true, modelLoaded: true)
        #expect(list.map(\.title) == ["Anfragen warten", "Platz 2 ist fast voll"])
    }

    @Test func programsAreSummedByNameAndSortedBySize() {
        let list = ProcessUse.parse("  1024 /usr/bin/a\n 4096 /opt/homebrew/bin/llama-server\n 2048 /usr/bin/a\n")
        #expect(list == [ProcessUse(name: "llama-server", bytes: 4096 * 1024), ProcessUse(name: "a", bytes: 3072 * 1024)])
    }
}

@Suite struct MemoryEstimateTests {
    @Test func `the table on disk leaves the GPU`() throws {
        let info = try GGUFReader.parse(hybrid.data())
        let resident = MemoryEstimate(info: info, settings: ModelSettings(contextPerSlot: 1024, cache: .f16))
        let lazy = MemoryEstimate(info: info, settings: ModelSettings(contextPerSlot: 1024, cache: .f16, tableOnDisk: true))
        #expect(resident.weights == 6300)
        #expect(lazy.weights == 1300)
        #expect(lazy.onDisk == 5000)
        #expect(resident.cache == Int64(11 * 4 * 512 * 1024 * 2))
    }

    @Test func `a Q8 cache is about half as large`() throws {
        let info = try GGUFReader.parse(hybrid.data())
        let full = try #require(MemoryEstimate(info: info, settings: ModelSettings(contextPerSlot: 262_144, cache: .f16)).cache)
        let q8 = try #require(MemoryEstimate(info: info, settings: ModelSettings(contextPerSlot: 262_144, cache: .q8_0)).cache)
        #expect(abs(Double(q8) / Double(full) - 0.531) < 0.001)
    }

    @Test func `the verdict compares with the budget`() {
        let estimate = MemoryEstimate(weights: 90, onDisk: 0, cache: 0, buffers: 0)
        #expect(estimate.verdict(budget: 100) == .fits)
        #expect(estimate.verdict(budget: 92) == .tight)
        #expect(estimate.verdict(budget: 80) == .tooLarge)
    }
}

@Suite struct LaunchTests {
    @Test func `quoting keeps every character literal`() {
        #expect(Shell.quote("a b") == "'a b'")
        #expect(Shell.quote("it's") == #"'it'\''s'"#)
    }

    @Test func `the script logs, records its pid and replaces itself with the server`() {
        let script = ServerCommand.script(binary: URL(filePath: "/opt/homebrew/bin/llama-server"),
                                          arguments: ServerCommand.arguments(host: "127.0.0.1", port: 8080, keepsLog: true),
                                          keepsLog: true)
        let lines = script.components(separatedBy: "\n")
        #expect(lines[0] == "#!/bin/sh")
        #expect(script.contains("exec >>'\(Paths.log.path)' 2>&1"))
        #expect(script.contains(#"echo "$$" >'"# + Paths.pid.path + "'"))
        #expect(script.contains("exec '/opt/homebrew/bin/llama-server' '--models-preset'"))
        #expect(script.contains("'--port' '8080'"))
    }

    @Test func `without a log the server is told to stay silent and its output is discarded`() {
        let arguments = ServerCommand.arguments(host: "127.0.0.1", port: 8080, keepsLog: false)
        let script = ServerCommand.script(binary: URL(filePath: "/opt/homebrew/bin/llama-server"),
                                          arguments: arguments, keepsLog: false)
        #expect(arguments.last == "--log-disable")
        #expect(script.contains("exec >>/dev/null 2>&1"))
        #expect(!script.contains(Paths.log.path))
        #expect(!ServerCommand.arguments(host: "127.0.0.1", port: 8080, keepsLog: true).contains("--log-disable"))
    }

    @Test func `the server daemon runs as the user while the flag exists`() throws {
        let daemon = LaunchDaemon.server(user: "tester")
        let plist = try #require(try PropertyListSerialization.propertyList(from: daemon.plist(), format: nil) as? [String: Any])
        #expect(plist["Label"] as? String == LaunchDaemon.serverLabel)
        #expect(plist["UserName"] as? String == "tester")
        #expect(plist["ProgramArguments"] as? [String] == ["/bin/sh", Paths.serviceScript.path])
        let keepAlive = try #require(plist["KeepAlive"] as? [String: Any])
        #expect((keepAlive["PathState"] as? [String: Bool])?[Paths.serviceFlag.path] == true)
        #expect(plist["RunAtLoad"] == nil)
    }

    @Test func `install carries the plist inside the command and stops at the first failure`() throws {
        let daemon = LaunchDaemon.gpuLimit(megabytes: 43008)
        let command = try daemon.installCommand()
        let target = "'/Library/LaunchDaemons/\(LaunchDaemon.gpuLimitLabel).plist'"
        #expect(command.hasPrefix("/bin/launchctl bootout system/\(LaunchDaemon.gpuLimitLabel) 2>/dev/null; umask 022 && /bin/echo '"))
        #expect(command.contains(try daemon.plist().base64EncodedString()))
        #expect(command.hasSuffix("| /usr/bin/base64 -D -o \(target) && /usr/sbin/chown root:wheel \(target) && /bin/chmod 644 \(target) && /bin/launchctl bootstrap system \(target)"))
        #expect(!command.contains("/tmp") && !command.contains("/var/folders"))
        #expect(try ServerSetup.command(gpuLimit: 43008).hasSuffix("; } && \(ServerSetup.powerCommand)"))
    }

    @Test func `the last key cannot be removed`() {
        #expect(throws: AppError.self) { try KeyStore.save([]) }
    }

    @Test func `switching drafting off keeps text reuse, and switching it on adds to it`() {
        var document = IniDocument(text: "[m]\nspec-type = draft-mtp,ngram-mod\nspec-draft-n-max = 2\n")
        document.setDraftTokens(nil, in: "m")
        #expect(document.value("spec-type", in: "m") == "ngram-mod")
        #expect(document.value("spec-draft-n-max", in: "m") == nil)
        document.setDraftTokens(3, in: "m")
        #expect(document.value("spec-type", in: "m") == "draft-mtp,ngram-mod")
    }

    @Test func `AppleScript strings escape quotes and backslashes`() {
        #expect(Admin.appleScriptString(#"echo "a\b""#) == #""echo \"a\\b\"""#)
    }

    @Test(arguments: [(Int64(48) << 30, 44032), (Int64(16) << 30, 12288), (Int64(128) << 30, 125_952)])
    func `the recommended GPU limit leaves macOS about 5 GB`(total: Int64, expected: Int) {
        #expect(ServerSetup.recommendedGPULimit(totalMemory: total) == expected)
    }

    @Test func `pmset output becomes numbers`() {
        let output = "System-wide power settings:\nCurrently in use:\n standby              0\n sleep                1 (sleep prevented by powerd)\n autorestart          0\n"
        let power = SystemInfo.parsePower(output)
        #expect(power["sleep"] == 1)
        #expect(power["autorestart"] == 0)
        #expect(power["Currently"] == nil)
    }
}
