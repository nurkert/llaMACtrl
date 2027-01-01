//
//  StatusServer.swift
//  A small page that says how the server is doing, for a look from another device.
//
//  It answers on this Mac and, if the user set a WireGuard address, there too, for the devices on
//  the tunnel's allow list and nobody else. The page shows states and figures, never a request.
//

import Foundation
import Network

/// Everything the page shows. Built by the watch service on every round.
nonisolated struct StatusReport: Codable, Sendable {
    struct Model: Codable, Sendable {
        var id: String
        var status: String
    }
    struct Slot: Codable, Sendable {
        var busy: Bool
        var tokens: Int
        var context: Int
    }
    struct Event: Codable, Sendable {
        var time: Date
        var title: String
        var note: String
    }

    var time = Date.now
    var serverUp = false
    var serverWanted = false
    var models: [Model] = []
    var slots: [Slot] = []
    /// Tokens per second written and read just now.
    var writing = 0.0
    var reading = 0.0
    var memoryUsed: Int64?
    var memoryTotal: Int64?
    var swapUsed: Int64?
    var gpuPercent: Int?
    var gpuMemory: Int64?
    var diskFree: Int64?
    var chip: Double?
    var storage: Double?
    var fan: Double?
    var power: Double?
    var engine: String?
    var alerts: [Alert] = []
    var events: [Event] = []

    func json() -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return (try? encoder.encode(self)) ?? Data("{}".utf8)
    }
}

nonisolated final class StatusServer: @unchecked Sendable {
    private let lock = NSLock()
    private var listeners: [String: NWListener] = [:]
    private var port = 0
    private var report = Data("{}".utf8)
    private let queue = DispatchQueue(label: "status")

    func update(_ report: StatusReport) {
        let data = report.json()
        lock.withLock { self.report = data }
    }

    /// Answers on exactly these addresses from now on. An address that failed is tried again on the next call.
    func listen(on addresses: Set<String>, port: Int) {
        lock.lock()
        defer { lock.unlock() }
        if port != self.port {
            listeners.values.forEach { $0.cancel() }
            listeners = [:]
            self.port = port
        }
        for (address, listener) in listeners where !addresses.contains(address) {
            listener.cancel()
            listeners[address] = nil
        }
        guard port > 0, let number = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return }
        for address in addresses where listeners[address] == nil {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(address), port: number)
            parameters.allowLocalEndpointReuse = true
            guard let listener = try? NWListener(using: parameters) else { continue }
            listener.newConnectionHandler = { [weak self] connection in self?.serve(connection, on: address) }
            listener.stateUpdateHandler = { [weak self] state in
                guard case .failed = state, let self else { return }
                listener.cancel()
                self.lock.withLock { if self.listeners[address] === listener { self.listeners[address] = nil } }
            }
            listeners[address] = listener
            listener.start(queue: queue)
        }
    }

    /// Everyone on this Mac may look; from the tunnel only the devices the user allowed.
    static func admits(_ peer: String, on address: String, allowed: Set<String>) -> Bool {
        address == "127.0.0.1" || allowed.contains(peer)
    }

    private func serve(_ connection: NWConnection, on address: String) {
        var peer = ""
        if case .hostPort(let host, _) = connection.endpoint {
            // An address may carry its interface, "10.0.0.5%utun4".
            peer = String("\(host)".split(separator: "%").first ?? "")
        }
        guard Self.admits(peer, on: address, allowed: TunnelAllowList.read()) else {
            connection.cancel()
            return
        }
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            guard let self, let data, let line = String(decoding: data, as: UTF8.self).split(separator: "\r\n").first else {
                connection.cancel()
                return
            }
            let response = self.response(to: String(line))
            connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    /// The whole answer to a request line such as "GET /status.json HTTP/1.1".
    func response(to requestLine: String) -> Data {
        let words = requestLine.split(separator: " ")
        let path = words.count >= 2 && words[0] == "GET" ? String(words[1].split(separator: "?").first ?? "") : ""
        let (status, type, body): (String, String, Data) = switch path {
        case "/": ("200 OK", "text/html; charset=utf-8", Data(Self.page.utf8))
        case "/status.json": ("200 OK", "application/json", lock.withLock { report })
        default: ("404 Not Found", "text/plain; charset=utf-8", Data("Nicht gefunden\n".utf8))
        }
        let head = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\n"
            + "X-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n"
        return Data(head.utf8) + body
    }

    /// One file, no outside resources: the page must work on a tunnel without internet.
    static let page = """
        <!doctype html>
        <html lang="de"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
        <title>Llama Control</title>
        <style>
        :root { color-scheme: light dark; --line: color-mix(in srgb, currentColor 14%, transparent); --soft: color-mix(in srgb, currentColor 60%, transparent); }
        body { font: 15px/1.45 -apple-system, system-ui, sans-serif; margin: 0 auto; padding: 20px 16px 40px; max-width: 760px; }
        h1 { font-size: 20px; margin: 0 0 2px; } h2 { font-size: 13px; text-transform: uppercase; letter-spacing: .04em; color: var(--soft); margin: 26px 0 8px; }
        .state { display: flex; align-items: center; gap: 8px; color: var(--soft); }
        .dot { width: 10px; height: 10px; border-radius: 50%; background: #999; } .ok { background: #2fbf71; } .bad { background: #e5484d; } .busy { background: #f5a524; }
        .grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(150px, 1fr)); gap: 10px; }
        .card { border: 1px solid var(--line); border-radius: 12px; padding: 10px 12px; }
        .card b { display: block; font-size: 22px; font-variant-numeric: tabular-nums; } .card span { color: var(--soft); font-size: 12px; }
        .alert { border-left: 4px solid #e5484d; padding: 8px 12px; margin: 8px 0; background: color-mix(in srgb, #e5484d 10%, transparent); border-radius: 6px; }
        .alert b { display: block; }
        table { width: 100%; border-collapse: collapse; } td { padding: 6px 0; border-top: 1px solid var(--line); vertical-align: top; }
        td:first-child { color: var(--soft); white-space: nowrap; padding-right: 12px; font-variant-numeric: tabular-nums; } td small { color: var(--soft); display: block; }
        #stale { color: #e5484d; display: none; }
        </style></head><body>
        <h1>Llama Control</h1>
        <div class="state"><span id="dot" class="dot"></span><span id="line">…</span><span id="stale">· keine Verbindung zum Wachdienst</span></div>
        <div id="alerts"></div>
        <h2>Jetzt</h2><div id="now" class="grid"></div>
        <h2>Ereignisse</h2><table id="events"></table>
        <script>
        const gb = n => (n / 1073741824).toFixed(1).replace('.', ',') + ' GB';
        const num = (n, d = 0) => n.toFixed(d).replace('.', ',');
        const text = s => { const e = document.createElement('span'); e.textContent = s; return e.innerHTML; };
        const card = (value, label) => `<div class="card"><b>${text(value)}</b><span>${text(label)}</span></div>`;
        async function load() {
          let s;
          try { s = await (await fetch('status.json', { cache: 'no-store' })).json(); } catch { document.getElementById('stale').style.display = 'inline'; return; }
          document.getElementById('stale').style.display = Date.now() / 1000 - s.time > 30 ? 'inline' : 'none';
          const model = (s.models || []).find(m => m.status === 'loaded') || (s.models || []).find(m => m.status === 'loading');
          const busy = (s.slots || []).filter(x => x.busy).length;
          document.getElementById('dot').className = 'dot ' + (!s.serverUp ? (s.serverWanted ? 'bad' : '') : model && model.status === 'loading' ? 'busy' : 'ok');
          document.getElementById('line').textContent = !s.serverUp ? (s.serverWanted ? 'Der Server antwortet nicht' : 'Der Server ist aus')
            : !model ? 'Server läuft · kein Modell geladen' : model.status === 'loading' ? model.id + ' wird geladen …'
            : model.id + (busy ? ` · ${busy} Anfrage${busy > 1 ? 'n' : ''} in Arbeit` : ' · bereit');
          document.getElementById('alerts').innerHTML = (s.alerts || []).map(a => `<div class="alert"><b>${text(a.title)}</b>${text(a.detail)}</div>`).join('');
          const now = [];
          if (s.serverUp && model) { now.push(card(num(s.writing, 1), 'Tokens/s schreiben')); now.push(card(num(s.reading), 'Tokens/s lesen')); }
          (s.slots || []).forEach((x, i) => { if (x.tokens) now.push(card(num(x.tokens / 1000, 1) + 'K', `Kontext Platz ${i + 1} von ${Math.round(x.context / 1000)}K`)); });
          if (s.gpuPercent != null) now.push(card(s.gpuPercent + ' %', 'GPU' + (s.gpuMemory ? ' · ' + gb(s.gpuMemory) : '')));
          if (s.memoryUsed != null) now.push(card(gb(s.memoryUsed), 'Speicher von ' + gb(s.memoryTotal) + (s.swapUsed > 5e7 ? ' · Swap ' + gb(s.swapUsed) : '')));
          if (s.chip != null) now.push(card(num(s.chip) + ' °C', 'Chip' + (s.fan != null ? ' · Lüfter ' + num(s.fan) + ' U/min' : '')));
          if (s.power != null) now.push(card(num(s.power) + ' W', 'Leistung'));
          if (s.diskFree != null) now.push(card(Math.round(s.diskFree / 1e9) + ' GB', 'frei auf der SSD'));
          if (s.engine) now.push(card(s.engine.split(' ')[0], 'llama.cpp ' + s.engine.split(' ').slice(1).join(' ')));
          document.getElementById('now').innerHTML = now.join('');
          const day = new Intl.DateTimeFormat('de', { day: '2-digit', month: '2-digit', hour: '2-digit', minute: '2-digit', second: '2-digit' });
          document.getElementById('events').innerHTML = (s.events || []).slice().reverse().map(e =>
            `<tr><td>${day.format(new Date(e.time * 1000))}</td><td>${text(e.title)}<small>${text(e.note)}</small></td></tr>`).join('');
        }
        load(); setInterval(load, 5000);
        </script></body></html>

        """
}
