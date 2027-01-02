//
//  AppModel.swift
//

import AppKit
import Foundation
import Observation

@Observable
final class AppModel {
    let server = ServerController()
    let tunnel = TunnelController()
    private(set) var models: [LocalModel] = []
    private(set) var unregistered: [URL] = []
    private(set) var keys: [APIKey] = []
    private(set) var piKey: String?
    private(set) var needsRestart = false
    private(set) var isImporting = false
    /// Memory, power settings and the installed daemons; nil until first read.
    private(set) var system: SystemInfo?
    /// Set while an admin change is in progress.
    private(set) var isChangingSystem = false
    /// While set, the server stays down: the measurement needs the memory for itself.
    var isOptimizing = false
    /// The page the main window shows.
    var pane: Pane = .overview
    /// The one temporary conversation of the chat pane.
    let chat = ChatSession()
    let dashboard = Dashboard()
    /// What the watch service goes by. The app writes the file, the service reads it.
    private(set) var watchSettings = WatchSettings.load()
    /// The watch loop inside the app, for a Mac where it is not set up as a login service.
    private var ownWatch: Task<Void, Never>?
    private(set) var engineReport = EngineReport.stored()
    /// The workshop's one run; it lives here so that leaving the pane does not lose it.
    let workshop = AbliterationRun()
    var errorMessage: String?

    var host: String { didSet { Self.defaults.set(host, forKey: "host"); syncWatchSoon() } }
    var port: Int { didSet { Self.defaults.set(port, forKey: "port"); syncWatchSoon() } }
    var startsWithApp: Bool { didSet { Self.defaults.set(startsWithApp, forKey: "startsWithApp") } }
    var reachableInTunnel: Bool {
        didSet {
            Self.defaults.set(reachableInTunnel, forKey: "reachableInTunnel")
            syncTunnel()
        }
    }
    var tunnelAddress: String {
        didSet {
            Self.defaults.set(tunnelAddress, forKey: "tunnelAddress")
            if oldValue != tunnelAddress { syncTunnel() }
        }
    }
    var tunnelDevices: [TunnelDevice] {
        didSet {
            Self.defaults.set(try? JSONEncoder().encode(tunnelDevices), forKey: "tunnelDevices")
            TunnelAllowList.write(tunnelDevices)
            tunnel.setAllowedSources(Set(tunnelDevices.filter(\.isAllowed).map(\.ip)))
        }
    }
    var firewallHost: String { didSet { Self.defaults.set(firewallHost, forKey: "firewallHost") } }
    var firewall = FirewallCheck.unknown
    var pendingDevices: Set<String> = []

    // A scratch home gets its own preferences, so a trial run cannot change the real app's port.
    private static let defaults = ProcessInfo.processInfo.environment["LLAMA_CONTROL_HOME"] == nil
        ? UserDefaults.standard
        : UserDefaults(suiteName: "com.github.nurkert.LlamaControl.scratch") ?? .standard

    init() {
        let defaults = Self.defaults
        defaults.register(defaults: ["host": "127.0.0.1", "port": 8080, "startsWithApp": true, "reachableInTunnel": false])
        host = defaults.string(forKey: "host") ?? "127.0.0.1"
        port = defaults.integer(forKey: "port")
        startsWithApp = defaults.bool(forKey: "startsWithApp")
        reachableInTunnel = defaults.bool(forKey: "reachableInTunnel")
        // WireGuard's "Webservices" tunnel uses 10.0.0.x; prefer it when nothing was chosen yet.
        let addresses = NetworkInterfaces.tunnelAddresses().map(\.ip)
        tunnelAddress = defaults.string(forKey: "tunnelAddress")
            ?? addresses.first { $0.hasPrefix("10.0.0.") } ?? addresses.first ?? ""
        tunnelDevices = defaults.data(forKey: "tunnelDevices")
            .flatMap { try? JSONDecoder().decode([TunnelDevice].self, from: $0) } ?? []
        firewallHost = defaults.string(forKey: "firewallHost") ?? "webservices"
        tunnel.setAllowedSources(Set(tunnelDevices.filter(\.isAllowed).map(\.ip)))
        server.onUnexpectedExit = { [weak self] in
            Task { await self?.start() }
        }
    }

    var baseURL: URL { URL(string: "http://\(host):\(port)") ?? URL(string: "http://127.0.0.1:8080")! }
    var apiBaseURL: String { baseURL.appending(path: "v1").absoluteString }
    var tunnelURL: String { "http://\(tunnelAddress):\(port)/v1" }
    var client: RouterClient { RouterClient(baseURL: baseURL, apiKey: keys.first?.value, names: server.names) }
    var chatClient: ChatClient { ChatClient(baseURL: baseURL, apiKey: keys.first?.value, names: server.names) }
    var isLocalOnly: Bool { host == "127.0.0.1" || host == "localhost" }

    /// The model the overview is about: the one in memory or on its way there, else the first.
    var primaryModel: LocalModel? {
        models.first { server.statuses[$0.id] == .loaded || server.statuses[$0.id] == .loading } ?? models.first
    }
    /// The model a new chat talks to: the one in memory, so the first answer does not wait for a load.
    var loadedModel: LocalModel? { models.first { server.statuses[$0.id] == .loaded } }
    var primaryStatus: ModelStatus? { primaryModel.flatMap { server.statuses[$0.id] } }

    // One sentence for the state of server and model together.
    var statusLine: String {
        switch server.state {
        case .stopped: return "Server gestoppt"
        case .starting: return "Server startet …"
        case .stopping: return "Server stoppt …"
        case .failed(let message): return message
        case .running:
            switch primaryStatus {
            case .loaded: return "Geladen und bereit"
            case .loading: return "Modell wird geladen …"
            case .sleeping: return "Schläft · wacht bei der nächsten Anfrage auf"
            default: return "Bereit · lädt bei der ersten Anfrage"
            }
        }
    }

    var environmentSnippet: String { ConnectionSnippet.environment.text(base: apiBaseURL, key: keys.first?.value ?? "", model: primaryModel?.id ?? "") }

    var usesService: Bool { server.usesService }

    func launch() async {
        Paths.prepareRoot()
        TunnelAllowList.write(tunnelDevices)
        reload()
        // A relaunched app no longer knows what was changed while the server ran; the files do.
        needsRestart = ServerController.runsOlderPresets()
        await refreshSystem()
        if system?.serviceInstalled == true || system?.loginServiceInstalled == true {
            // launchd decides whether it runs; the app only watches.
            server.useService(true, client: client)
        } else {
            server.adoptExistingServer(client: client)
            if startsWithApp, !server.state.isActive { await start() }
        }
        syncTunnel()
        syncWatch()
    }

    func refreshSystem() async {
        system = await SystemInfo.read()
    }

    // MARK: Daemon and system

    /// Hands the server to launchd: from now on it starts at boot, also without a login,
    /// and keeps running when the app quits.
    func installService() async {
        await changeSystem {
            guard Paths.serverBinary != nil else { throw AppError.binaryMissing }
            let wasActive = server.state.isActive
            await server.stop()
            let daemon = LaunchDaemon.server()
            try await Admin.run(daemon.installCommand(),
                                prompt: "Llama Control möchte den Server als Systemdienst einrichten.")
            server.useService(true, client: client)
            if wasActive || primaryModel != nil { await start() }
        }
    }

    /// Back to a server that lives and dies with the app.
    func removeService() async {
        await changeSystem {
            let wasActive = server.state.isActive
            await server.stop()
            try await Admin.run(LaunchDaemon.server().removeCommand,
                                prompt: "Llama Control möchte den Server-Dienst entfernen.")
            try? FileManager.default.removeItem(at: Paths.serviceScript)
            server.useService(false, client: client)
            if wasActive { await start() }
        }
    }

    /// Raises the GPU memory limit (also after every restart) and switches system sleep off.
    func prepareMac(gpuLimit megabytes: Int) async {
        await changeSystem {
            try await Admin.run(ServerSetup.command(gpuLimit: megabytes),
                                prompt: "Llama Control möchte den Mac als Server einrichten.")
            needsRestart = server.state == .running
        }
    }

    func resetGPULimit() async {
        await changeSystem {
            try await Admin.run(ServerSetup.resetGPULimitCommand,
                                prompt: "Llama Control möchte die GPU-Grenze zurücksetzen.")
            needsRestart = server.state == .running
        }
    }

    private func changeSystem(_ work: () async throws -> Void) async {
        isChangingSystem = true
        defer { isChangingSystem = false }
        do {
            try await work()
        } catch is CancellationError {
            // The user closed the password prompt.
        } catch {
            errorMessage = error.localizedDescription
        }
        await refreshSystem()
    }

    func reload() {
        attempt {
            models = try ModelLibrary.list()
            server.library = models
            unregistered = ModelLibrary.unregisteredFiles(known: models)
            keys = try KeyStore.load()
            piKey = KeyStore.piKey
        }
    }

    func start() async {
        guard !isOptimizing else { return }
        reload()
        needsRestart = false
        Contexts.tidy(models: models)
        Journal.request(.start, by: "App")
        await server.start(host: host, port: port, client: client)
        syncTunnel()
    }

    func stop() async {
        if let loadedModel { await Contexts.saveIdle(of: loadedModel, client: client) }
        Journal.request(.stop, by: "App")
        tunnel.disable()
        await server.stop()
    }

    func restart() async {
        Journal.request(.restart, by: "App")
        await stop()
        await start()
    }

    // MARK: Watch service

    /// Writes what the service needs to know, and runs the watch loop here while no service does.
    func syncWatch() {
        var settings = watchSettings
        settings.host = host
        settings.port = port
        settings.tunnelAddress = reachableInTunnel ? tunnelAddress : ""
        if settings != WatchSettings.load() { settings.save() }
        watchSettings = settings
        if WatchService.isInstalled {
            ownWatch?.cancel()
            ownWatch = nil
        } else if ownWatch == nil {
            ownWatch = Task.detached { await Watcher(keepsWarm: false).run() }
        }
    }

    func changeWatch(_ change: (inout WatchSettings) -> Void) {
        let before = watchSettings
        change(&watchSettings)
        watchSettings.save()
        if before.keepsContexts != watchSettings.keepsContexts {
            // The server learns its save folder at startup. Switching off removes what was kept at once.
            Contexts.tidy(models: models, isOn: watchSettings.keepsContexts)
            needsRestart = server.state == .running
        }
    }

    func installWatch() async {
        await changeSystem {
            try WatchService.install()
            syncWatch()
        }
    }

    func removeWatch() async {
        await changeSystem {
            WatchService.remove()
            syncWatch()
        }
    }

    func checkEngine() async {
        engineReport = await Task.detached { EngineCheck.run() }.value ?? engineReport
    }

    // MARK: Preset history

    /// Puts an earlier state of all presets back. The state it replaces is kept in turn.
    func restore(_ snapshot: PresetHistory.Snapshot) {
        attempt {
            try ModelLibrary.save(IniDocument(text: try String(contentsOf: snapshot.url, encoding: .utf8)), restoring: true)
            configChanged()
        }
    }

    /// The section a model last loaded with, when its preset has changed since.
    func workingPreset(of model: LocalModel) -> String? {
        (try? ModelLibrary.loadDocument()).flatMap { PresetHistory.working(model.id, unlike: $0) }
    }

    func restoreWorkingPreset(of model: LocalModel) {
        attempt {
            var document = try ModelLibrary.loadDocument()
            guard let section = PresetHistory.working(model.id, unlike: document) else { return }
            document.replaceSection(model.id, with: section)
            try ModelLibrary.save(document, restoring: true)
            configChanged()
        }
    }

    // The forwarder follows the server: it only makes sense while something answers on 127.0.0.1.
    // Property observers run during init as well, before the watch settings exist for sure.
    private func syncWatchSoon() {
        Task { self.syncWatch() }
    }

    func syncTunnel() {
        syncWatchSoon()
        if reachableInTunnel, server.state == .running, !tunnelAddress.isEmpty {
            tunnel.enable(address: tunnelAddress, port: port)
        } else {
            tunnel.disable()
        }
    }

    func load(_ model: LocalModel) async {
        Journal.request(.load, subject: model.id, by: "App")
        await attemptAsync { try await client.load(model.id) }
    }
    func unload(_ model: LocalModel) async {
        await Contexts.saveIdle(of: model, client: client)
        Journal.request(.unload, subject: model.id, by: "App")
        await attemptAsync { try await client.unload(model.id) }
    }

    func importModels(from urls: [URL]) async {
        for url in urls { await importModel(from: url) }
    }

    func importModel(from url: URL) async {
        isImporting = true
        defer { isImporting = false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        await attemptAsync {
            try await ModelLibrary.importFile(from: url)
            try await ModelLibrary.register(file: Paths.models.appending(path: url.lastPathComponent))
            configChanged()
        }
    }

    func register(_ file: URL) async {
        await attemptAsync {
            try await ModelLibrary.register(file: file)
            configChanged()
        }
    }

    func delete(_ model: LocalModel) {
        attempt {
            try ModelLibrary.delete(model)
            configChanged()
        }
    }

    /// Gives a model the name it goes by everywhere. Returns whether that worked.
    @discardableResult
    func rename(_ model: LocalModel, to name: String) -> Bool {
        var done = false
        attempt {
            try ModelLibrary.rename(model, to: name)
            configChanged()
            // pi's default model follows the new name; the older sync script would not know to do that.
            if !WatchService.isReplacedAgentInstalled("pi-sync") {
                PiSync.run(models: models, port: port, renamed: (model.id, name))
            }
            done = true
        }
        return done
    }

    func removeAliases(of model: LocalModel) {
        attempt {
            try ModelLibrary.removeAliases(of: model)
            configChanged()
        }
    }

    func update(_ model: LocalModel, settings: ModelSettings) {
        attempt {
            try ModelLibrary.update(model, settings: settings)
            configChanged()
        }
    }

    func addKey(named name: String) {
        attempt {
            try KeyStore.save(keys + [APIKey.generate(name: name.isEmpty ? "Neuer Schlüssel" : name)])
            configChanged()
        }
    }

    func renameKey(_ key: APIKey, to name: String) {
        attempt {
            try KeyStore.save(keys.map { $0.id == key.id ? APIKey(name: name, value: $0.value) : $0 })
            reload()
        }
    }

    func regenerate(_ key: APIKey) {
        attempt {
            let replacement = APIKey.generate(name: key.name)
            try KeyStore.save(keys.map { $0.id == key.id ? replacement : $0 })
            if key.value == piKey { try KeyStore.updatePiKey(to: replacement.value) }
            configChanged()
        }
    }

    func delete(_ key: APIKey) {
        attempt {
            guard keys.count > 1 else { throw AppError.lastKey }
            try KeyStore.save(keys.filter { $0.id != key.id })
            configChanged()
        }
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // llama-server reads keys and presets once, at startup.
    func configChanged() {
        reload()
        needsRestart = server.state == .running
    }

    private func attempt(_ work: () throws -> Void) {
        do { try work() } catch { errorMessage = error.localizedDescription }
    }

    private func attemptAsync(_ work: () async throws -> Void) async {
        do { try await work() } catch { errorMessage = error.localizedDescription }
    }
}
