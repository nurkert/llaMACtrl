//
//  TunnelController.swift
//  Keeps the tunnel forwarder alive across WireGuard reconnects.
//

import Foundation
import Observation

@Observable
final class TunnelController {
    enum State: Equatable {
        case off
        case waiting(String)
        case active
    }

    private(set) var state = State.off
    private let forwarder = TCPForwarder()
    private var supervisor: Task<Void, Never>?
    private var generation = 0

    init() {
        forwarder.setAllowedSources([])  // nobody until the app says otherwise
    }

    /// Takes effect for the next connection; running ones are left alone.
    func setAllowedSources(_ sources: Set<String>) {
        forwarder.setAllowedSources(sources)
    }

    func enable(address: String, port: Int) {
        disable()
        generation += 1
        let current = generation
        state = .waiting("Verbinde …")
        // A tunnel that reconnects can drop or change its address; check every few seconds.
        supervisor = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let present = NetworkInterfaces.tunnelAddresses().contains { $0.ip == address }
                if !present {
                    if self.state == .active { self.forwarder.stop() }
                    self.state = .waiting("\(address) ist gerade nicht verbunden. Läuft WireGuard?")
                } else if self.state != .active {
                    self.forwarder.start(address: address, port: port, targetPort: port) { event in
                        Task { @MainActor [weak self] in self?.handle(event, generation: current) }
                    }
                }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    func disable() {
        supervisor?.cancel()
        supervisor = nil
        generation += 1
        forwarder.stop()
        state = .off
    }

    private func handle(_ event: TCPForwarder.Event, generation: Int) {
        guard generation == self.generation else { return }
        switch event {
        case .ready: state = .active
        case .failed(let message): state = .waiting(message)
        }
    }
}
