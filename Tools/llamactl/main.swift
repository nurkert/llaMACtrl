//
//  main.swift
//  llamactl: the parts of Llama Control a server needs without the app window.
//  Keys are the same file the app edits; the forwarder is the app's own.
//

import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("llamactl: \(message)\n".utf8))
    exit(1)
}

let usage = """
    llamactl key list              Schlüssel mit Namen anzeigen
    llamactl key add <Name>        neuen Schlüssel ausstellen und einmal anzeigen
    llamactl key remove <Name>     Schlüssel löschen
    llamactl forward <Adresse> <Port>
                                   Verbindungen an der WireGuard-Adresse annehmen und an den
                                   Server auf 127.0.0.1 weiterreichen (läuft, bis es beendet wird)
    llamactl watch                 der Wachdienst: Journal, Warmhalten, Kontexte, Warnungen und
                                   Statusseite (läuft, bis es beendet wird)
    llamactl journal [Anzahl]      die letzten Ereignisse anzeigen
    llamactl check                 die Presets gegen die installierte llama.cpp prüfen
    llamactl model list            Modelle mit ihren Namen anzeigen
    llamactl model rename <Name> <neuer Name>
                                   einem Modell den Namen geben, unter dem es überall erscheint;
                                   der alte bleibt als Alias gültig
    llamactl model download <Link> [SHA-256]
                                   eine GGUF-Datei laden, prüfen und einbinden; ein abgebrochener
                                   Download macht beim nächsten Aufruf weiter
    llamactl pi-sync               die Modelle in Pis Liste eintragen
    """

/// llama-server reads the key file only at start; launchd starts the stopped router again.
func restartRouter() {
    guard let text = try? String(contentsOf: Paths.pid, encoding: .utf8),
          let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)), kill(pid, 0) == 0 else {
        print("Der Server läuft gerade nicht; die Änderung gilt ab dem nächsten Start.")
        return
    }
    Journal.request(.restart, by: "llamactl")
    kill(pid, SIGTERM)
    print("Server neu gestartet, damit die Änderung gilt. Das Modell lädt bei der nächsten Anfrage.")
}

func mask(_ value: String) -> String { "\(value.prefix(12))…\(value.suffix(4))" }

/// Keeps the forwarder on the tunnel address across WireGuard reconnects.
func forward(address: String, port: Int) -> Never {
    let forwarder = TCPForwarder()
    // Nobody gets in unless the list names them; it is read again on every round, so switching
    // a device off in the app takes effect here within seconds and ends its open connections.
    forwarder.setAllowedSources(TunnelAllowList.read())
    nonisolated(unsafe) var active = false
    func log(_ message: String) { print("\(Date.now.formatted(.iso8601)) \(message)") }
    setvbuf(stdout, nil, _IOLBF, 0)
    while true {
        let present = NetworkInterfaces.tunnelAddresses().contains { $0.ip == address }
        if !present, active {
            forwarder.stop()
            active = false
            log("\(address) ist weg, warte auf WireGuard")
        } else if present, !active {
            let done = DispatchSemaphore(value: 0)
            forwarder.start(address: address, port: port, targetPort: port) { event in
                switch event {
                case .ready: active = true
                case .failed(let message): print("Start fehlgeschlagen: \(message)")
                }
                done.signal()
            }
            _ = done.wait(timeout: .now() + 5)
            if active { log("leite \(address):\(port) an 127.0.0.1:\(port) weiter") }
        }
        forwarder.setAllowedSources(TunnelAllowList.read())
        sleep(5)
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
do {
    switch (arguments.first, arguments.dropFirst().first) {
    case ("key", "list"):
        for key in try KeyStore.load() { print("\(key.name)\t\(mask(key.value))") }
    case ("key", "add"):
        let name = arguments.dropFirst(2).joined(separator: " ")
        guard !name.isEmpty else { fail("Name fehlt.") }
        let keys = try KeyStore.load()
        guard !keys.contains(where: { $0.name == name }) else { fail("„\(name)“ gibt es schon.") }
        let key = APIKey.generate(name: name)
        try KeyStore.save(keys + [key])
        print(key.value)
        restartRouter()
    case ("key", "remove"):
        let name = arguments.dropFirst(2).joined(separator: " ")
        let keys = try KeyStore.load()
        guard keys.contains(where: { $0.name == name }) else { fail("Kein Schlüssel namens „\(name)“.") }
        try KeyStore.save(keys.filter { $0.name != name })
        print("„\(name)“ gelöscht.")
        restartRouter()
    case ("forward", let address?):
        guard let port = arguments.dropFirst(2).first.flatMap(Int.init) else { fail("Port fehlt.") }
        forward(address: address, port: port)
    case ("model", "list"):
        for model in try ModelLibrary.list() {
            print("\(model.id)\t\(model.fileURL.lastPathComponent)\(model.aliases.isEmpty ? "" : "\tauch: " + model.aliases.joined(separator: ", "))")
        }
    case ("model", "rename"):
        guard arguments.count == 4 else { fail("Aufruf: llamactl model rename <Name> <neuer Name>") }
        guard let model = try ModelLibrary.list().first(where: { $0.id == arguments[2] }) else { fail("Kein Modell namens „\(arguments[2])“.") }
        try ModelLibrary.rename(model, to: arguments[3])
        if !WatchService.isReplacedAgentInstalled("pi-sync") {
            PiSync.run(models: try ModelLibrary.list(), renamed: (model.id, arguments[3]))
        }
        print("„\(model.id)“ heißt jetzt „\(arguments[3])“. Der alte Name bleibt als Alias gültig.")
        restartRouter()
    case ("model", "download"):
        guard (3...4).contains(arguments.count) else { fail("Aufruf: llamactl model download <Link> [SHA-256]") }
        let source = try ModelDownload.source(arguments[2], checksum: arguments.count == 4 ? arguments[3] : "")
        let result = try await ModelDownload.fetch(source) { step in
            guard isatty(STDOUT_FILENO) != 0 else { return }
            switch step {
            case .receiving(let received, let total):
                let size = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
                let of = total.map { " von " + ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? ""
                print("\r\u{1B}[K\(size)\(of)", terminator: "")
            case .checking:
                print("\r\u{1B}[KPrüfsumme wird berechnet …", terminator: "")
            }
            fflush(stdout)
        }
        if isatty(STDOUT_FILENO) != 0 { print("\r\u{1B}[K", terminator: "") }
        try await ModelLibrary.register(file: result.file)
        print("\(source.fileName) geladen\(result.isVerified ? ", Prüfsumme stimmt" : ", ohne Prüfsumme zum Vergleichen") und eingebunden.")
        print("SHA-256 \(result.checksum)")
    case ("pi-sync", nil):
        print(PiSync.run(models: try ModelLibrary.list()) ? "Pis Liste aktualisiert." : "Nichts zu tun (Pi fehlt, kein Schlüssel namens „Pi“, oder die Liste stimmt schon).")
    case ("watch", nil):
        setvbuf(stdout, nil, _IOLBF, 0)
        await Watcher(keepsWarm: true).run()
    case ("journal", let count):
        let time = Date.FormatStyle(date: .numeric, time: .standard)
        for entry in Journal.read(last: count.flatMap(Int.init) ?? 40) {
            print("\(entry.time.formatted(time))  \(entry.title)\(entry.note.isEmpty ? "" : "  (\(entry.note))")")
        }
    case ("check", nil):
        guard let report = EngineCheck.run() else { fail("llama-server oder die Presets ließen sich nicht lesen.") }
        print("llama.cpp \(report.version)")
        if report.problems.isEmpty { print("Alle Presets passen.") }
        for problem in report.problems { print("\(problem.model): \(problem.key): \(problem.reason)") }
        if let problem = report.probeProblem { print(problem) } else if EngineCheck.probeSource != nil, FileManager.default.fileExists(atPath: Paths.workshop.appending(path: "bin/probe").path) { print("Die Sonde der Werkstatt baut.") }
        if !report.isClean { exit(2) }
    default:
        print(usage)
    }
} catch {
    fail(error.localizedDescription)
}
