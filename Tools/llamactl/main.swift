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
    """

/// llama-server reads the key file only at start; launchd starts the stopped router again.
func restartRouter() {
    guard let text = try? String(contentsOf: Paths.pid, encoding: .utf8),
          let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)), kill(pid, 0) == 0 else {
        print("Der Server läuft gerade nicht; die Änderung gilt ab dem nächsten Start.")
        return
    }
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
    default:
        print(usage)
    }
} catch {
    fail(error.localizedDescription)
}
