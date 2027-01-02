//
//  Watcher.swift
//  The watch service: one loop that looks at the server every two seconds and does what follows.
//
//  It writes the journal, loads a model when none is in memory, saves and restores what the models
//  have read, raises alerts, checks the presets after an engine update and feeds the status page.
//  `llamactl watch` runs it as a login service, so all of that works without the app; an app whose
//  user has not set the service up runs the same loop itself for as long as it is open.
//

import Foundation

actor Watcher {
    /// Whether this watcher loads a model by itself when none is in memory. The login service does;
    /// an app that happens to be open must not load twenty gigabytes unasked.
    private let keepsWarm: Bool

    private var watch = ServerWatch()
    private var plan = ContextPlan()
    private var tracker = AlertTracker()
    private let status = StatusServer()

    private var round = 0
    private var lastStatuses: [String: ModelStatus]?
    private var older: [String: String] = [:]
    private var lastServer: pid_t?
    private var lastWarm = Date.distantPast
    private var models: [LocalModel] = []
    private var presetsRead: Date?
    private var system: SystemSample?
    private var sensors: SensorSample?
    private var lastSwapOuts: UInt64?
    private var swapRounds = 0
    private var engine = EngineReport.stored()
    private var slots: [SlotState] = []
    private var slotTime: Date?
    private var writing = 0.0, reading = 0.0
    private var pace = ReadingPace()

    init(keepsWarm: Bool) {
        self.keepsWarm = keepsWarm
    }

    func run() async {
        Journal.record(.watchStarted, cause: Journal.me)
        while !Task.isCancelled {
            await look()
            // A model about to be ready is looked at more often: its context should be back before the first request.
            let loading = lastStatuses?.values.contains(.loading) == true
            try? await Task.sleep(for: .milliseconds(loading ? 400 : 2000))
        }
    }

    private func look() async {
        round += 1
        let settings = WatchSettings.load()
        let key = (try? String(contentsOf: Paths.keys, encoding: .utf8)).flatMap { APIKey.parse($0).first?.value }
        var client = RouterClient(baseURL: settings.serverURL, apiKey: key)
        refreshModels(settings: settings)

        // The server is up when it answers; its process number tells one run from the next.
        let healthy = await client.isHealthy()
        let server: pid_t? = healthy ? Self.recordedPID() ?? -1 : nil
        var statuses: [String: ModelStatus] = [:]
        if healthy {
            // A busy router may miss a question; that is no reason to believe every model is gone.
            guard let answer = try? await client.modelStatuses() else { return }
            statuses = answer
        }
        // A server started before a rename goes by the old names: it is asked under those,
        // and the journal keeps saying what the server itself says.
        older = ServerNames.older(for: models, reported: statuses.keys)
        client.names = older
        let current = ServerNames.current(statuses, older: older)
        if server != lastServer || statuses != lastStatuses {
            let entries = watch.observe(.init(time: .now, server: server, statuses: statuses), journal: Journal.read(last: 60))
            for entry in entries { await react(to: entry, client: client, settings: settings) }
        }
        lastServer = server
        lastStatuses = statuses

        let loaded = models.first { current[$0.id] == .loaded }
        if healthy { await keepWarm(statuses: current, loaded: loaded, client: client) }
        await readSlots(of: loaded, client: client, settings: settings)

        if round % 5 == 1 { await checkMac(server: server, settings: settings) }
        if round % 150 == 1 { checkEngine() } else { recheckChangedPresets() }
        if round % 300 == 0 { Journal.trim() }
        publish(server: server, statuses: current, settings: settings)
    }

    /// Reads the presets again when they have changed, and lets everything that goes by them follow.
    private func refreshModels(settings: WatchSettings) {
        let changed = (try? Paths.presets.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        guard changed != presetsRead || round == 1 else { return }
        presetsRead = changed
        models = (try? ModelLibrary.list()) ?? models
        Contexts.tidy(models: models, isOn: settings.keepsContexts)
        PresetHistory.tidyWorking(models: models)
        // pi learns of changed models, unless the older script for that is still set up.
        if !WatchService.isReplacedAgentInstalled("pi-sync") { PiSync.run(models: models, port: settings.port) }
    }

    private func react(to entry: JournalEntry, client: RouterClient, settings: WatchSettings) async {
        Journal.record(entry)
        switch entry.kind {
        case .modelLoaded:
            guard let reported = entry.subject else { return }
            let id = older.first { $0.value == reported }?.key ?? reported
            PresetHistory.markWorking(id, serverStarted: Self.serverStarted())
            // Right away, not on the next round: the slot has to be full before a request takes it.
            plan = ContextPlan()
            if let model = models.first(where: { $0.id == id }) { await keepContexts(of: model, client: client, settings: settings) }
        case .serverCrashed, .modelFailed:
            if settings.notifies { Notifier.send(title: entry.title, detail: entry.detail ?? "") }
        default:
            break
        }
    }

    // MARK: Keeping a model in memory

    private func keepWarm(statuses: [String: ModelStatus], loaded: LocalModel?, client: RouterClient) async {
        if let loaded {
            // Only the name is remembered, to load the same model after a restart.
            if (try? String(contentsOf: Paths.warmModel, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) != loaded.id {
                try? Data((loaded.id + "\n").utf8).write(to: Paths.warmModel, options: .atomic)
            }
            return
        }
        guard keepsWarm, !FileManager.default.fileExists(atPath: Paths.warmOff.path),
              !statuses.values.contains(where: { $0 == .loading || $0 == .sleeping }),
              Date.now.timeIntervalSince(lastWarm) > 20 else { return }
        let remembered = (try? String(contentsOf: Paths.warmModel, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let wanted = models.first(where: { $0.id == remembered && statuses[$0.id] != nil })
                ?? models.first(where: { statuses[$0.id] != nil }) else { return }
        lastWarm = .now
        Journal.request(.load, subject: wanted.id, by: "Warmhalten")
        try? await client.load(wanted.id)
    }

    // MARK: Contexts and speed

    private func readSlots(of model: LocalModel?, client: RouterClient, settings: WatchSettings) async {
        guard let model, let now = try? await client.slots(model: model.id) else {
            slots = []
            slotTime = nil
            writing = 0
            reading = 0
            pace = ReadingPace()
            if model == nil { plan = ContextPlan() }
            return
        }
        let seconds = slotTime.map { Date.now.timeIntervalSince($0) } ?? 0
        writing = seconds > 0 ? Double(Self.growth(from: slots, to: now, of: \.decoded)) / seconds : 0
        reading = pace.next(tokens: Self.growth(from: slots, to: now, of: \.promptProcessed),
                            isReading: now.contains(where: \.isReading), seconds: seconds)
        slots = now
        slotTime = .now
        await keepContexts(of: model, client: client, settings: settings, slots: now)
    }

    /// Tokens counted since the last look, all working slots together. A count that went back
    /// belongs to a new request and counts from zero.
    static func growth(from last: [SlotState], to slots: [SlotState], of count: KeyPath<SlotState, Int>) -> Int {
        slots.filter(\.isProcessing).reduce(0) { sum, slot in
            let before = last.first { $0.id == slot.id }?[keyPath: count] ?? slot[keyPath: count]
            return sum + (slot[keyPath: count] >= before ? slot[keyPath: count] - before : slot[keyPath: count])
        }
    }

    private func keepContexts(of model: LocalModel, client: RouterClient, settings: WatchSettings, slots known: [SlotState]? = nil) async {
        guard settings.keepsContexts else { return }
        var slots = known
        if slots == nil { slots = try? await client.slots(model: model.id) }
        guard let slots else { return }
        for action in plan.next(model: model.id, slots: slots, onDisk: Contexts.slotsOnDisk(of: model), now: .now) {
            switch action {
            case .restore(let slot):
                if let tokens = try? await client.restoreSlot(slot, model: model.id, file: Contexts.fileName(model, slot: slot)), tokens > 0 {
                    Journal.record(.contextRestored, subject: model.id, detail: "\(tokens) Tokens in Platz \(slot + 1)")
                }
            case .save(let slot):
                guard let state = slots.first(where: { $0.id == slot }),
                      let tokens = try? await client.saveSlot(slot, model: model.id, file: Contexts.fileName(model, slot: slot)) else { continue }
                plan.didSave(state)
                Journal.record(.contextSaved, subject: model.id, detail: "\(tokens) Tokens aus Platz \(slot + 1)")
            }
        }
    }

    // MARK: The Mac and the engine

    private func checkMac(server: pid_t?, settings: WatchSettings) async {
        let sample = await SystemSample.read()
        if let lastSwapOuts, sample.swapOuts > lastSwapOuts { swapRounds = 6 } else { swapRounds = max(swapRounds - 1, 0) }
        lastSwapOuts = sample.swapOuts
        system = sample
        sensors = await SensorReader.shared.read()

        let longest = watch.loadingSince.min { $0.value < $1.value }
        let input = Alert.Input(serverWanted: FileManager.default.fileExists(atPath: Paths.serviceFlag.path), serverUp: server != nil,
                                loading: longest.map { ($0.key, Date.now.timeIntervalSince($0.value)) },
                                system: sample, isSwapping: swapRounds > 0, chip: sensors?.chip,
                                presetProblems: engine?.problems.count ?? 0, probeBroken: engine?.probeProblem != nil)
        let (raised, cleared) = tracker.update(Alert.all(input))
        for alert in raised {
            Journal.record(.alertRaised, subject: alert.title, detail: alert.detail)
            if settings.notifies { Notifier.send(title: alert.title, detail: alert.detail) }
        }
        for alert in cleared { Journal.record(.alertCleared, subject: alert.title) }

        let tunnel = settings.tunnelAddress
        let present = !tunnel.isEmpty && NetworkInterfaces.tunnelAddresses().contains { $0.ip == tunnel }
        status.listen(on: present ? ["127.0.0.1", tunnel] : ["127.0.0.1"], port: settings.statusPort)
    }

    /// After an update of llama.cpp the presets are held against the new version, once.
    private func checkEngine() {
        guard let version = EngineCheck.installedVersion(), version != engine?.version else { return }
        let before = engine?.version
        guard let report = EngineCheck.run(version: version) else { return }
        engine = report
        if let before { Journal.record(.engineChanged, detail: "\(before) → \(version)") }
        for problem in report.problems {
            Journal.record(.presetProblem, subject: problem.model, detail: "\(problem.key): \(problem.reason)")
        }
        if let problem = report.probeProblem { Journal.record(.presetProblem, subject: "Werkstatt", detail: problem) }
    }

    /// Changed presets are checked again, so a problem goes away once it is fixed.
    private func recheckChangedPresets() {
        guard round % 5 == 0, let engine,
              let changed = (try? Paths.presets.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
              changed > engine.checked else { return }
        self.engine = EngineCheck.run(version: engine.version, checksProbe: false) ?? engine
    }

    // MARK: The status page

    private func publish(server: pid_t?, statuses: [String: ModelStatus], settings: WatchSettings) {
        var report = StatusReport()
        report.serverUp = server != nil
        report.serverWanted = FileManager.default.fileExists(atPath: Paths.serviceFlag.path)
        report.models = statuses.sorted { $0.key < $1.key }.map { .init(id: $0.key, status: Self.word(for: $0.value)) }
        report.slots = slots.map { .init(busy: $0.isProcessing, tokens: $0.promptTokens, context: $0.context) }
        report.writing = writing
        report.reading = reading
        report.memoryUsed = system?.memoryUsed
        report.memoryTotal = system?.memoryTotal
        report.swapUsed = system?.swapUsed
        report.gpuPercent = system?.gpuPercent
        report.gpuMemory = system?.gpuMemory
        report.diskFree = system?.diskFree
        report.chip = sensors?.chip
        report.storage = sensors?.storage
        report.fan = sensors?.fan
        report.power = sensors?.power
        report.engine = engine?.version
        report.alerts = tracker.active
        if round % 5 == 1 || events.isEmpty {
            events = Journal.read(last: 30).map { .init(time: $0.time, title: $0.title, note: $0.note) }
        }
        report.events = events
        status.update(report)
    }

    private var events: [StatusReport.Event] = []

    private static func word(for status: ModelStatus) -> String {
        switch status {
        case .unloaded: "unloaded"
        case .loading: "loading"
        case .loaded: "loaded"
        case .sleeping: "sleeping"
        case .other(let raw): raw
        }
    }

    /// The process number the server left in its pid file, if that process is alive.
    private static func recordedPID() -> pid_t? {
        guard let text = try? String(contentsOf: Paths.pid, encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), kill(pid, 0) == 0 else { return nil }
        return pid
    }

    /// The pid file is written when the server starts.
    private static func serverStarted() -> Date? {
        (try? Paths.pid.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }
}
