//
//  AppError.swift
//

import Foundation

nonisolated enum AppError: LocalizedError {
    case server(String)
    case binaryMissing
    case portBusy(String)
    case notGGUF(String)
    case alreadyExists(String)
    case lastKey

    var errorDescription: String? {
        switch self {
        case .server(let message): message
        case .binaryMissing: "llama-server wurde nicht gefunden. Installieren mit: brew install llama.cpp"
        case .portBusy(let address): "\(address) ist schon belegt. Beende den anderen Dienst oder wähle einen anderen Port."
        case .notGGUF(let name): "\(name) ist keine GGUF-Datei."
        case .alreadyExists(let name): "\(name) ist schon vorhanden."
        case .lastKey: "Der letzte Schlüssel kann nicht gelöscht werden, sonst wäre der Server offen."
        }
    }
}
