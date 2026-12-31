//
//  Telemetry.swift
//  Live figures for the dashboard: what the server counts in memory and what the Mac reports.
//  Nothing here is written to disk; the counters start at zero whenever a model loads.
//

import Darwin
import Foundation

/// The counters behind llama-server's /metrics endpoint.
nonisolated struct ServerMetrics: Equatable, Sendable {
    var promptTokens = 0.0
    var generatedTokens = 0.0
    var promptSeconds = 0.0
    var generationSeconds = 0.0
    var processing = 0
    var deferred = 0
    /// Prompt tokens taken from the cache instead of being read again.
    var cachedTokens = 0.0
    /// Tokens the draft head proposed, and how many of them the model kept.
    var draftedTokens = 0.0
    var acceptedTokens = 0.0
    /// The longest context a request has filled so far.
    var largestContext = 0

    var acceptance: Double? { draftedTokens > 0 ? acceptedTokens / draftedTokens : nil }
    var promptSpeed: Double? { promptSeconds > 0 ? promptTokens / promptSeconds : nil }
    var generationSpeed: Double? { generationSeconds > 0 ? generatedTokens / generationSeconds : nil }

    /// Prometheus text: one "name value" pair per line, comments start with "#".
    static func parse(_ text: String) -> ServerMetrics {
        var values: [String: Double] = [:]
        for line in text.split(separator: "\n") where !line.hasPrefix("#") {
            let parts = line.split(separator: " ")
            guard parts.count == 2, let value = Double(parts[1]) else { continue }
            values[parts[0].replacingOccurrences(of: "llamacpp:", with: "")] = value
        }
        return ServerMetrics(
            promptTokens: values["prompt_tokens_total"] ?? 0,
            generatedTokens: values["tokens_predicted_total"] ?? 0,
            promptSeconds: values["prompt_seconds_total"] ?? 0,
            generationSeconds: values["tokens_predicted_seconds_total"] ?? 0,
            processing: Int(values["requests_processing"] ?? 0),
            deferred: Int(values["requests_deferred"] ?? 0),
            cachedTokens: values["prompt_tokens_cached_total"] ?? 0,
            draftedTokens: values["spec_decode_num_draft_tokens_total"] ?? 0,
            acceptedTokens: values["spec_decode_num_accepted_tokens_total"] ?? 0,
            largestContext: Int(values["n_tokens_max"] ?? 0))
    }
}

/// One request slot of the loaded model, from /slots.
nonisolated struct SlotState: Equatable, Sendable, Identifiable {
    var id: Int
    var context: Int
    var isProcessing: Bool
    /// Tokens of the prompt the slot is reading or has read.
    var promptTokens: Int
    /// Tokens written for the current answer.
    var decoded: Int
    /// Prompt tokens read so far for the current request.
    var promptProcessed = 0
    /// Prompt tokens the slot still had from the request before and did not read again.
    var promptCached = 0

    /// Prompt tokens this request has to read, and whether it is still doing so.
    var promptToRead: Int { max(promptTokens - promptCached, 0) }
    var isReading: Bool { isProcessing && decoded == 0 }

    static func parse(_ data: Data) -> [SlotState] {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list.map { slot in
            // Older builds report one object, newer ones a list with one entry per sequence.
            let next = (slot["next_token"] as? [[String: Any]])?.first ?? slot["next_token"] as? [String: Any]
            return SlotState(id: slot["id"] as? Int ?? 0,
                             context: slot["n_ctx"] as? Int ?? 0,
                             isProcessing: slot["is_processing"] as? Bool ?? false,
                             promptTokens: slot["n_prompt_tokens"] as? Int ?? 0,
                             decoded: next?["n_decoded"] as? Int ?? 0,
                             promptProcessed: slot["n_prompt_tokens_processed"] as? Int ?? 0,
                             promptCached: slot["n_prompt_tokens_cache"] as? Int ?? 0)
        }
    }
}

/// A program and the memory it holds, all its processes together.
nonisolated struct ProcessUse: Equatable, Sendable, Identifiable {
    var name: String
    var bytes: Int64
    var id: String { name }

    /// `ps -axo rss=,comm=`: kilobytes, then the path of the executable.
    static func parse(_ output: String) -> [ProcessUse] {
        var sums: [String: Int64] = [:]
        for line in output.split(separator: "\n") {
            let parts = line.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1)
            guard parts.count == 2, let kilobytes = Int64(parts[0]) else { continue }
            let name = String(parts[1].split(separator: "/").last ?? parts[1])
            sums[name, default: 0] += kilobytes * 1024
        }
        return sums.map { ProcessUse(name: $0.key, bytes: $0.value) }.sorted { $0.bytes > $1.bytes }
    }
}

/// What the Mac is doing right now.
nonisolated struct SystemSample: Equatable, Sendable {
    enum Pressure: Sendable { case normal, tight, critical }

    /// Share of time the GPU was busy, 0…100; nil when the driver does not report it.
    var gpuPercent: Int?
    /// Memory the GPU driver holds, in bytes.
    var gpuMemory: Int64?
    /// Active, wired and compressed memory: what Activity Monitor calls "used", without the file cache.
    var memoryUsed: Int64
    var memoryTotal: Int64
    var swapUsed: Int64
    /// Runnable processes averaged over one minute.
    var load: Double
    /// Free space on the volume with the models, in bytes.
    var diskFree: Int64 = 0
    var thermal: ProcessInfo.ThermalState = .nominal
    /// Files macOS keeps in memory and gives back the moment something needs the room.
    var fileCache: Int64 = 0
    var compressed: Int64 = 0
    var swapTotal: Int64 = 0
    /// Pages written to swap since boot; a rising count means the Mac is swapping right now.
    var swapOuts: UInt64 = 0
    var pressure: Pressure = .normal
    /// Programs by memory, largest first.
    var processes: [ProcessUse] = []

    static let serverProcess = "llama-server"
    /// The server's own memory or what the GPU holds, whichever is larger: the weights on the GPU
    /// are not part of the process's resident size, and nothing else here uses the GPU to speak of.
    var modelMemory: Int64 {
        let resident = processes.first { $0.name == Self.serverProcess }?.bytes ?? 0
        return resident > 0 ? min(max(resident, gpuMemory ?? 0), memoryUsed) : 0
    }
    /// Used memory that is not the model: macOS and every other program.
    var otherMemory: Int64 { max(memoryUsed - modelMemory, 0) }
    var memoryFree: Int64 { max(memoryTotal - memoryUsed - fileCache, 0) }

    @concurrent
    static func read() async -> SystemSample {
        let graphics = parseGraphics(Process.output(of: "/usr/sbin/ioreg", ["-r", "-d", "1", "-c", "IOAccelerator"]) ?? "")
        var loads = [Double](repeating: 0, count: 3)
        getloadavg(&loads, 3)
        var sample = SystemSample(gpuPercent: graphics.percent, gpuMemory: graphics.memory,
                                  memoryUsed: 0, memoryTotal: Int64(ProcessInfo.processInfo.physicalMemory),
                                  swapUsed: 0, load: loads[0], diskFree: diskFree(),
                                  thermal: ProcessInfo.processInfo.thermalState)
        sample.readMemory()
        sample.processes = Array(ProcessUse.parse(Process.output(of: "/bin/ps", ["-axo", "rss=,comm="]) ?? "").prefix(8))
        return sample
    }

    /// The driver's performance statistics: `"Device Utilization %"=95` and `"In use system memory"=32341639168`.
    static func parseGraphics(_ output: String) -> (percent: Int?, memory: Int64?) {
        let percent = output.firstMatch(of: /"Device Utilization %"=(\d+)/).flatMap { Int($0.1) }
        let memory = output.firstMatch(of: /"In use system memory"=(\d+)/).flatMap { Int64($0.1) }
        return (percent, memory)
    }

    private mutating func readMemory() {
        var statistics = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &statistics) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        if result == KERN_SUCCESS {
            let page = Int64(sysconf(_SC_PAGESIZE))
            compressed = Int64(statistics.compressor_page_count) * page
            fileCache = Int64(statistics.external_page_count) * page
            // Active pages include the file cache that is in use; the cache is counted once, as cache.
            let active = max(Int64(statistics.active_count) + Int64(statistics.inactive_count)
                             - Int64(statistics.external_page_count), 0)
            memoryUsed = (active + Int64(statistics.wire_count)) * page + compressed
            swapOuts = statistics.swapouts
        }
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 {
            swapUsed = Int64(usage.xsu_used)
            swapTotal = Int64(usage.xsu_total)
        }
        var level: Int32 = 0
        var levelSize = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &levelSize, nil, 0) == 0 {
            pressure = level >= 4 ? .critical : level >= 2 ? .tight : .normal
        }
    }

    private static func diskFree() -> Int64 {
        let values = try? Paths.root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }
}

/// One sentence of judgement for the dashboard, derived from the live figures.
nonisolated struct Insight: Equatable, Sendable, Identifiable {
    enum Level: Sendable { case good, note, warning }
    var level: Level
    var title: String
    var detail: String
    var id: String { title }

    static func all(system: SystemSample?, isSwapping: Bool, metrics: ServerMetrics?, slots: [SlotState],
                    serverRuns: Bool, modelLoaded: Bool) -> [Insight] {
        var list: [Insight] = []
        if !serverRuns {
            list.append(Insight(level: .warning, title: "Der Server läuft nicht", detail: "Anfragen werden gerade nicht beantwortet."))
        } else if !modelLoaded {
            list.append(Insight(level: .note, title: "Kein Modell geladen", detail: "Die nächste Anfrage wartet, bis eines geladen ist."))
        }
        if let system {
            if system.pressure == .critical {
                list.append(Insight(level: .warning, title: "Der Speicher ist voll", detail: "macOS lagert aus und das Tempo bricht ein. Kontext verkleinern oder andere Programme schließen."))
            } else if isSwapping || system.pressure == .tight {
                list.append(Insight(level: .warning, title: "Der Speicher ist knapp", detail: "macOS lagert gerade aus. Bleibt das so, den Kontext des Modells verkleinern."))
            } else if system.swapUsed > 200_000_000 {
                list.append(Insight(level: .note, title: "Auslagerung ist ein Überbleibsel",
                                    detail: "Es liegen Daten anderer Programme im Swap, aber gerade wird nichts ausgelagert. Das Tempo leidet nicht; ein Neustart des Macs leert ihn."))
            }
            if system.thermal == .serious || system.thermal == .critical {
                list.append(Insight(level: .warning, title: "Der Mac ist heiß", detail: "macOS drosselt die Leistung. Für freie Luft um das Gerät sorgen."))
            }
            if system.diskFree < 20_000_000_000 {
                list.append(Insight(level: .note, title: "Die SSD wird voll", detail: "Für ein weiteres Modell reicht der Platz bald nicht mehr."))
            }
        }
        if let metrics {
            if metrics.deferred > 0 {
                list.append(Insight(level: .note, title: "Anfragen warten", detail: "Alle Plätze sind belegt. Mehr parallele Plätze kosten Kontext pro Anfrage."))
            }
            if let acceptance = metrics.acceptance, metrics.draftedTokens > 500, acceptance < 0.3 {
                list.append(Insight(level: .note, title: "Der Entwurf trifft selten",
                                    detail: "Weniger als ein Drittel der Vorschläge wird übernommen. Bei freiem Text ist das üblich, bei Code spricht es für kürzere Entwürfe."))
            }
        }
        if let full = slots.first(where: { $0.context > 0 && Double($0.promptTokens + $0.decoded) / Double($0.context) > 0.8 }) {
            list.append(Insight(level: .note, title: "Platz \(full.id + 1) ist fast voll", detail: "Die Unterhaltung füllt über 80 % des Kontexts."))
        }
        if list.isEmpty {
            list.append(Insight(level: .good, title: "Alles im grünen Bereich", detail: "Speicher, Temperatur und Warteschlange sind unauffällig."))
        }
        return list
    }
}
