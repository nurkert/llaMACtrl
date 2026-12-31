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

    static func parse(_ data: Data) -> [SlotState] {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list.map { slot in
            // Older builds report one object, newer ones a list with one entry per sequence.
            let next = (slot["next_token"] as? [[String: Any]])?.first ?? slot["next_token"] as? [String: Any]
            return SlotState(id: slot["id"] as? Int ?? 0,
                             context: slot["n_ctx"] as? Int ?? 0,
                             isProcessing: slot["is_processing"] as? Bool ?? false,
                             promptTokens: slot["n_prompt_tokens"] as? Int ?? 0,
                             decoded: next?["n_decoded"] as? Int ?? 0)
        }
    }
}

/// What the Mac is doing right now.
nonisolated struct SystemSample: Equatable, Sendable {
    /// Share of time the GPU was busy, 0…100; nil when the driver does not report it.
    var gpuPercent: Int?
    /// Memory the GPU driver holds, in bytes.
    var gpuMemory: Int64?
    var memoryUsed: Int64
    var memoryTotal: Int64
    var swapUsed: Int64
    /// Runnable processes averaged over one minute.
    var load: Double
    /// Free space on the volume with the models, in bytes.
    var diskFree: Int64 = 0
    var thermal: ProcessInfo.ThermalState = .nominal

    @concurrent
    static func read() async -> SystemSample {
        let graphics = parseGraphics(Process.output(of: "/usr/sbin/ioreg", ["-r", "-d", "1", "-c", "IOAccelerator"]) ?? "")
        var loads = [Double](repeating: 0, count: 3)
        getloadavg(&loads, 3)
        return SystemSample(gpuPercent: graphics.percent, gpuMemory: graphics.memory,
                            memoryUsed: memoryUsed(), memoryTotal: Int64(ProcessInfo.processInfo.physicalMemory),
                            swapUsed: swapUsed(), load: loads[0], diskFree: diskFree(),
                            thermal: ProcessInfo.processInfo.thermalState)
    }

    /// The driver's performance statistics: `"Device Utilization %"=95` and `"In use system memory"=32341639168`.
    static func parseGraphics(_ output: String) -> (percent: Int?, memory: Int64?) {
        let percent = output.firstMatch(of: /"Device Utilization %"=(\d+)/).flatMap { Int($0.1) }
        let memory = output.firstMatch(of: /"In use system memory"=(\d+)/).flatMap { Int64($0.1) }
        return (percent, memory)
    }

    // Active, wired and compressed pages: what Activity Monitor calls "used", without the file cache.
    private static func memoryUsed() -> Int64 {
        var statistics = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &statistics) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        let pages = Int64(statistics.active_count) + Int64(statistics.wire_count) + Int64(statistics.compressor_page_count)
        return pages * Int64(sysconf(_SC_PAGESIZE))
    }

    private static func diskFree() -> Int64 {
        let values = try? Paths.root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    private static func swapUsed() -> Int64 {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return 0 }
        return Int64(usage.xsu_used)
    }
}
