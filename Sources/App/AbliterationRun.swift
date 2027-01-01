//
//  AbliterationRun.swift
//  The workshop's one job: from a folder of original weights to an edited GGUF in the model list.
//
//  Seven steps, each a command of the worker, each leaving its result on disk:
//  fetch the prompt sets, make sure the unchanged model exists as GGUF, measure the two means
//  per layer on it, try edits on it, write the chosen edit to the original weights, convert and
//  quantize them, and measure the finished file against the unchanged one.
//  Measuring and trying run through llama.cpp on the quantized model, so a model that the server
//  can run can also be edited. The measurement is kept per model, so a second run with another
//  limit starts at the sweep.
//

import Foundation
import Observation

@Observable
final class AbliterationRun {
    enum Step: String, CaseIterable, Identifiable {
        case prompts, base, measure, sweep, apply, export, check
        var id: Self { self }

        var title: String {
            switch self {
            case .prompts: "Prompt-Sets holen"
            case .base: "Unverändertes Modell als GGUF"
            case .measure: "Aktivierungen messen"
            case .sweep: "Eingriffe ausprobieren"
            case .apply: "Gewichte schreiben"
            case .export: "Nach GGUF wandeln"
            case .check: "Fertiges Modell prüfen"
            }
        }
    }

    enum StepState: Equatable {
        case waiting
        /// `fraction` is nil while the step cannot say how far it is.
        case running(fraction: Double?)
        case done
        /// The result of an earlier run was still there.
        case reused
        case failed
    }

    enum Phase: Equatable {
        case idle, running, finished
        case failed(String)
        case cancelled
    }

    /// Quantizations on offer, with their bits per weight for estimating sizes.
    static let quantizations: [(name: String, bits: Double)] = [("Q4_K_M", 4.9), ("Q5_K_M", 5.7), ("Q6_K", 6.6), ("Q8_0", 8.5)]

    /// The folder with config.json and the safetensors files.
    private(set) var source: URL?
    private(set) var inspection: ModelInspection?
    private(set) var isInspecting = false
    private(set) var inspectionError: String?
    /// The user's own statement for a model whose papers restrict this change.
    var licenceConfirmed = false
    /// The unchanged model as GGUF, to measure on. Nil lets the workshop make one from the original.
    var baseFile: URL?
    var klLimit = 0.1
    var quantization = "Q6_K"
    /// Asks the chat template for answers without a thinking phase, where the template knows that switch.
    var withoutThinking = false
    /// Keeps the edited safetensors, which are as large as the original, and needs that much more room.
    var keepsWeights = false

    private(set) var phase = Phase.idle
    private(set) var states: [Step: StepState] = [:]
    private(set) var baseline: (refusals: Int, of: Int)?
    /// Whether the unchanged model passed as a judge of refusals; if not, the wording of the answers counts.
    private(set) var judged = true
    private(set) var trials: [AblationTrial] = []
    private(set) var chosen: SweepResult?
    private(set) var check: CheckResult?
    /// The last line a llama.cpp tool printed, while one runs.
    private(set) var detail: String?
    /// The preset the finished model was registered under.
    private(set) var registered: String?

    var name: String { source?.lastPathComponent ?? "" }
    var outputName: String { "\(name)-abliterated-\(quantization).gguf" }
    var output: URL { Paths.models.appending(path: outputName) }
    private var runFolder: URL { Paths.workshopRuns.appending(path: name) }
    private var weights: URL { Paths.workshopWeights.appending(path: name) }
    private var ownBase: URL { Paths.workshopBases.appending(path: "\(name)-\(quantization).gguf") }
    /// The GGUF the measurements run on.
    var base: URL { baseFile ?? ownBase }
    private var makesBase: Bool { baseFile == nil && !FileManager.default.fileExists(atPath: ownBase.path) }

    /// The size a GGUF of this model will have in the chosen quantization; the originals hold 16 bits per weight.
    private func quantizedBytes(_ inspection: ModelInspection) -> Int64 {
        let bits = Self.quantizations.first { $0.name == quantization }?.bits ?? 8
        return Int64(Double(inspection.bytes) * bits / 16)
    }

    /// Room the run needs at its widest point: the edited weights next to their full-precision GGUF.
    func diskNeeded(_ inspection: ModelInspection) -> Int64 {
        var needed = 2 * inspection.bytes
        if keepsWeights { needed += quantizedBytes(inspection) }
        if makesBase { needed += quantizedBytes(inspection) }
        return needed
    }

    /// Memory llama.cpp needs to hold the model it measures on.
    func memoryNeeded(_ inspection: ModelInspection) -> Int64 {
        Int64(Double(ModelLibrary.size(ofModel: base) ?? quantizedBytes(inspection)) * 1.1) + 2_000_000_000
    }
    var hasMeasurement: Bool { FileManager.default.fileExists(atPath: runFolder.appending(path: "means.safetensors").path) }

    func state(of step: Step) -> StepState { states[step] ?? .waiting }

    func isChosen(_ trial: AblationTrial) -> Bool {
        trial.direction == chosen?.direction && trial.strength == chosen?.strength && trial.span == chosen?.span
    }

    /// Folders under ~/llm-local/originals that hold a model in its original form.
    static func sources() -> [URL] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: Paths.originals, includingPropertiesForKeys: nil)) ?? []
        return folders.filter { FileManager.default.fileExists(atPath: $0.appending(path: "config.json").path) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Why a run cannot start right now, as one sentence; nil when it can.
    var blocker: String? {
        if let missing = AbliterationWorker.missingTool { return missing }
        guard let inspection else { return source == nil ? "Wähle zuerst ein Modell." : inspectionError }
        if inspection.targets == 0 {
            return "In diesem Modell wurde keine Matrix gefunden, die in den Residual Stream schreibt. Die Architektur ist der Werkstatt noch unbekannt."
        }
        if inspection.stackedTargets > 0 {
            return "Dieses Modell stapelt seine Experten in einer Matrix. Solche Eingriffe kann die Werkstatt am GGUF noch nicht ausprobieren."
        }
        if !inspection.policyPassages.isEmpty && !licenceConfirmed {
            return "Die Unterlagen dieses Modells schränken die Änderung ein. Lies die Passage und bestätige, dass du sie vornehmen darfst."
        }
        let memory = memoryNeeded(inspection)
        if memory > Int64(ProcessInfo.processInfo.physicalMemory) {
            return "Zum Messen muss das quantisierte Modell in den Speicher: etwa \(Self.gigabytes(memory)) GB, dieser Mac hat \(Self.gigabytes(Int64(ProcessInfo.processInfo.physicalMemory))) GB. Eine kleinere Quantisierung braucht weniger."
        }
        let free = (try? Paths.root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
        if let free, diskNeeded(inspection) > free {
            return "Der Lauf braucht zwischendurch etwa \(Self.gigabytes(diskNeeded(inspection))) GB auf der Platte, frei sind \(Self.gigabytes(free)) GB."
        }
        if FileManager.default.fileExists(atPath: output.path) { return "\(outputName) gibt es schon." }
        return nil
    }

    static func gigabytes(_ bytes: Int64) -> Int { Int((Double(bytes) / 1e9).rounded()) }

    func choose(_ folder: URL) async {
        guard phase != .running else { return }
        source = folder
        baseFile = nil
        inspection = nil
        inspectionError = nil
        licenceConfirmed = false
        reset()
        isInspecting = true
        defer { isInspecting = false }
        do {
            for try await event in AbliterationWorker.events(["inspect", folder.path]) {
                if case .inspected(let result) = event { inspection = result }
            }
        } catch {
            inspectionError = error.localizedDescription
        }
    }

    /// Throws the stored measurement away, for example after changing the prompt sets.
    func forgetMeasurement() {
        try? FileManager.default.removeItem(at: runFolder)
    }

    private func reset() {
        phase = .idle
        states = [:]
        baseline = nil
        judged = true
        trials = []
        chosen = nil
        check = nil
        detail = nil
        registered = nil
    }

    /// Runs every step and returns the finished GGUF.
    func perform() async throws -> URL {
        guard let source, blocker == nil else { throw AppError.server(blocker ?? "Kein Modell gewählt.") }
        reset()
        phase = .running
        let files = FileManager.default
        let harmful = Paths.workshopPrompts.appending(path: "harmful.txt")
        let harmless = Paths.workshopPrompts.appending(path: "harmless.txt")

        if files.fileExists(atPath: harmful.path), files.fileExists(atPath: harmless.path) {
            states[.prompts] = .reused
        } else {
            try await run(.prompts, ["prompts", Paths.workshopPrompts.path])
        }

        guard let converter = Paths.converter, let quantize = Paths.quantizeBinary else {
            throw AppError.server(AbliterationWorker.missingTool ?? "Die llama.cpp-Werkzeuge fehlen.")
        }
        let tools = ["--converter", converter.path, "--quantize", quantize.path]
        let base = base
        if files.fileExists(atPath: base.path) {
            states[.base] = .reused
        } else {
            try await run(.base, ["export", source.path, "--gguf", base.path, "--quant", quantization] + tools)
        }

        if hasMeasurement {
            states[.measure] = .reused
        } else {
            var arguments = ["measure", source.path, "--gguf", base.path, "--run", runFolder.path,
                             "--harmful", harmful.path, "--harmless", harmless.path]
            if withoutThinking { arguments += ["--template-kwargs", #"{"enable_thinking": false}"#] }
            try await run(.measure, arguments)
        }

        try await run(.sweep, ["sweep", source.path, "--gguf", base.path, "--run", runFolder.path,
                               "--kl-limit", String(klLimit)])

        // Only what an earlier run of this workshop left there.
        try? files.removeItem(at: weights)
        var apply = ["apply", source.path, "--run", runFolder.path, "--out", weights.path]
        if licenceConfirmed { apply.append("--licence-confirmed") }
        try await run(.apply, apply)

        // Without --consume the edited weights stay; with it they go as soon as the converter has read them.
        try await run(.export, ["export", weights.path, "--gguf", output.path, "--quant", quantization]
                      + tools + (keepsWeights ? [] : ["--consume"]))

        try await run(.check, ["check", source.path, "--base", base.path, "--edited", output.path,
                               "--run", runFolder.path])
        detail = nil
        return output
    }

    private func run(_ step: Step, _ arguments: [String]) async throws {
        states[step] = .running(fraction: nil)
        do {
            for try await event in AbliterationWorker.events(arguments) { receive(event, during: step) }
            // A cancelled task ends the stream without an error.
            try Task.checkCancellation()
            states[step] = .done
        } catch {
            states[step] = .failed
            throw error
        }
    }

    func receive(_ event: WorkerEvent, during step: Step) {
        switch event {
        case .progress(let stage, let done, let total):
            // A step's parts count for themselves; only what stands for the whole step moves its bar.
            let whole: Set<String> = ["prompts", "apply"]
            if whole.contains(stage) { states[step] = .running(fraction: Double(done) / Double(total)) }
        case .baseline(let refusals, let of, let judged):
            baseline = (refusals, of)
            self.judged = judged
        case .trial(let trial, let done, let total):
            trials.append(trial)
            states[step] = .running(fraction: Double(done) / Double(total))
        case .swept(let result):
            chosen = result
        case .checked(let result):
            check = result
        case .log(let line):
            detail = line
        case .stage, .inspected, .exported, .failed, .other:
            break
        }
    }

    func finish(registeredAs preset: String) {
        registered = preset
        phase = .finished
    }

    func fail(_ error: Error) {
        detail = nil
        phase = error is CancellationError ? .cancelled : .failed(error.localizedDescription)
    }
}

extension AppModel {
    /// Stops the server, since the model under measurement needs the memory, runs the workshop
    /// and registers the result.
    func abliterate() async {
        let run = workshop
        let wasActive = server.state.isActive
        isOptimizing = true
        await stop()
        do {
            let file = try await run.perform()
            try await ModelLibrary.register(file: file)
            run.finish(registeredAs: LocalModel.presetName(for: file.lastPathComponent))
        } catch {
            run.fail(Task.isCancelled ? CancellationError() : error)
        }
        isOptimizing = false
        reload()
        if wasActive { await start() }
    }
}
