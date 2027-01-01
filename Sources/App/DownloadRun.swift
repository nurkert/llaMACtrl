//
//  DownloadRun.swift
//  One download of a model file, as the sheet shows it.
//

import Foundation

@Observable final class DownloadRun {
    enum Phase: Equatable {
        case idle
        case receiving(received: Int64, total: Int64?)
        case checking
        case finished(name: String, checksum: String, isVerified: Bool)
        case failed(String)
        case cancelled
    }

    var phase = Phase.idle
    /// Bytes per second, smoothed.
    private(set) var rate = 0.0
    private var last: (time: Date, received: Int64)?

    var isRunning: Bool {
        switch phase {
        case .receiving, .checking: true
        default: false
        }
    }

    func take(_ step: ModelDownload.Step) {
        switch step {
        case .receiving(let received, let total):
            if let last, Date.now.timeIntervalSince(last.time) >= 1 {
                let now = Double(received - last.received) / Date.now.timeIntervalSince(last.time)
                rate = rate == 0 ? now : rate * 0.7 + now * 0.3
                self.last = (.now, received)
            } else if last == nil {
                last = (.now, received)
            }
            phase = .receiving(received: received, total: total)
        case .checking:
            phase = .checking
        }
    }

    /// Seconds left at the current rate.
    var remaining: Double? {
        guard case .receiving(let received, let total?) = phase, rate > 0 else { return nil }
        return Double(total - received) / rate
    }
}

extension AppModel {
    /// Fetches the file, checks it and adds it to the models.
    func download(_ source: DownloadSource, run: DownloadRun) async {
        run.phase = .receiving(received: 0, total: nil)
        do {
            let result = try await ModelDownload.fetch(source) { step in
                Task { @MainActor in if run.isRunning { run.take(step) } }
            }
            try await ModelLibrary.register(file: result.file)
            configChanged()
            run.phase = .finished(name: source.fileName, checksum: result.checksum, isVerified: result.isVerified)
        } catch is CancellationError {
            run.phase = .cancelled
        } catch {
            run.phase = Task.isCancelled ? .cancelled : .failed(error.localizedDescription)
        }
    }
}
