//
//  ServerWatch.swift
//  Turns what the watch service sees from one look to the next into journal entries, and names causes.
//
//  Nothing tells the service why a model left the memory. It can only join what it sees with what
//  somebody announced shortly before: a stop asked for in the app, a load by the keep-warm part.
//  What nobody announced came from outside: a request for another model, or a crash.
//

import Foundation

nonisolated struct ServerWatch {
    struct Observation {
        var time: Date
        /// The router's process while it answers, nil otherwise.
        var server: pid_t?
        var statuses: [String: ModelStatus] = [:]
    }

    private var isFirst = true
    private var server: pid_t?
    private var statuses: [String: ModelStatus] = [:]
    /// Since when each model has been loading.
    private(set) var loadingSince: [String: Date] = [:]
    /// The cause found when a model began to load, kept for the entry that says it is there.
    private var loadCause: [String: String] = [:]

    /// - Parameter journal: the newest entries, to find the request behind a change.
    mutating func observe(_ now: Observation, journal: [JournalEntry]) -> [JournalEntry] {
        defer {
            isFirst = false
            server = now.server
            statuses = now.server == nil ? [:] : now.statuses
        }
        // The first look has nothing to compare with: what is there was there before.
        guard !isFirst else {
            for (model, status) in now.statuses where status == .loading { loadingSince[model] = now.time }
            return []
        }
        var entries: [JournalEntry] = []
        func note(_ kind: JournalEntry.Kind, _ subject: String? = nil, cause: String? = nil, detail: String? = nil) {
            entries.append(JournalEntry(time: now.time, kind: kind, subject: subject, cause: cause, detail: detail))
        }
        func request(_ actions: Set<JournalEntry.Action>, _ subject: String? = nil) -> String? {
            Journal.lastRequest(actions, subject: subject, in: journal, now: now.time)?.cause
        }

        if server != now.server {
            if server != nil {
                loadingSince = [:]
                loadCause = [:]
                if let cause = request([.stop, .restart]) {
                    note(.serverStopped, cause: cause)
                } else {
                    note(.serverCrashed, detail: "Niemand hatte das verlangt: ein Absturz, oder von außen beendet.")
                }
            }
            if now.server != nil {
                note(.serverStarted, cause: request([.start, .restart]) ?? "launchd oder von Hand")
            }
        }
        guard now.server != nil else { return entries }

        let before = server == now.server ? statuses : [:]
        for model in Set(before.keys).union(now.statuses.keys).sorted() {
            let was = before[model] ?? .unloaded, status = now.statuses[model] ?? .unloaded
            guard was != status else { continue }
            switch status {
            case .loading:
                loadingSince[model] = now.time
                loadCause[model] = request([.load], model) ?? "eine Anfrage an die API"
                note(.modelLoading, model, cause: loadCause[model])
            case .loaded:
                // A load quicker than two looks is never seen loading.
                let cause = loadCause[model] ?? request([.load], model) ?? (was == .sleeping ? "aufgewacht durch eine Anfrage" : "eine Anfrage an die API")
                let seconds = loadingSince[model].map { Int(now.time.timeIntervalSince($0).rounded()) }
                note(.modelLoaded, model, cause: cause, detail: seconds.map { "nach \($0) s" })
                loadingSince[model] = nil
                loadCause[model] = nil
            case .sleeping:
                note(.modelUnloaded, model, cause: "Leerlauf", detail: "schläft und wacht bei der nächsten Anfrage auf")
            case .unloaded, .other:
                let asked = request([.unload], model)
                if was == .loading, asked == nil {
                    note(.modelFailed, model, detail: "Das Laden brach ab. Häufig reicht der Speicher nicht, oder eine Einstellung passt nicht.")
                } else if was == .loaded || was == .loading || was == .sleeping {
                    let next = now.statuses.first { $0.key != model && ($0.value == .loading || $0.value == .loaded) }?.key
                    note(.modelUnloaded, model,
                         cause: asked ?? next.map { "verdrängt von \($0), das eine Anfrage verlangt hat" } ?? "der Server selbst oder ein Client")
                }
                if case .other(let raw) = status, was != .loading { note(.modelFailed, model, detail: "Zustand „\(raw)“") }
                loadingSince[model] = nil
                loadCause[model] = nil
            }
        }
        return entries
    }
}
