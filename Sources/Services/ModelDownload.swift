//
//  ModelDownload.swift
//  Fetches a GGUF file from the web into the models folder.
//
//  Model files are tens of gigabytes and the line they come over is not always kind, so a
//  download that broke off continues where it stopped: the unfinished file stays under the name
//  "<file>.part" and the next try asks the server for the rest only. Before the file gets its real
//  name its SHA-256 is compared with the one the user gave or, for Hugging Face, the one the hub
//  states for the file. A file that does not match is deleted, not kept.
//

import CryptoKit
import Foundation

nonisolated struct DownloadSource: Equatable, Sendable {
    var url: URL
    var fileName: String
    /// Lowercase hex, when the user gave one.
    var checksum: String?
}

nonisolated struct DownloadResult: Sendable {
    var file: URL
    var checksum: String
    /// Whether there was a checksum to compare with. Without one the file is merely complete.
    var isVerified: Bool
}

nonisolated enum ModelDownload {
    enum Step: Sendable, Equatable {
        case receiving(received: Int64, total: Int64?)
        case checking
    }

    /// Reads what the user pasted: a direct link to a .gguf file, or the page of one on Hugging Face.
    static func source(_ text: String, checksum: String = "") throws -> DownloadSource {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: text), parts.scheme == "https", let host = parts.host, !host.isEmpty else {
            throw AppError.server("Das ist kein Link, der mit https:// beginnt.")
        }
        // The hub's page of a file shows it; "resolve" hands it out.
        if host == "huggingface.co" || host.hasSuffix(".huggingface.co") {
            parts.path = parts.path.replacing("/blob/", with: "/resolve/", maxReplacements: 1)
        }
        guard let url = parts.url else { throw AppError.server("Der Link ließ sich nicht lesen.") }
        let name = url.lastPathComponent
        guard name.lowercased().hasSuffix(".gguf"), name.count > 5 else {
            throw AppError.server("Der Link muss auf eine .gguf-Datei zeigen.")
        }
        // The same rule as for imported files: the path goes into the preset file as it is.
        guard name.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0 != "#" && $0 != ";" && $0 != "/" }) else {
            throw AppError.server("Der Dateiname enthält Zeichen, die in der Konfiguration nicht erlaubt sind.")
        }
        let sum = checksum.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacing(/^sha-?256:/, with: "")
        guard sum.isEmpty || isChecksum(sum) else {
            throw AppError.server("Eine SHA-256-Prüfsumme hat 64 Zeichen aus 0–9 und a–f.")
        }
        return DownloadSource(url: url, fileName: name, checksum: sum.isEmpty ? nil : sum)
    }

    static func isChecksum(_ text: String) -> Bool {
        text.count == 64 && text.allSatisfy { $0.isHexDigit && $0.isASCII }
    }

    static func partURL(for source: DownloadSource, in folder: URL) -> URL {
        folder.appending(path: source.fileName + ".part")
    }

    @concurrent
    static func fetch(_ source: DownloadSource, into folder: URL = Paths.models,
                      progress: @escaping @Sendable (Step) -> Void = { _ in }) async throws -> DownloadResult {
        let destination = folder.appending(path: source.fileName)
        guard !FileManager.default.fileExists(atPath: destination.path) else { throw AppError.alreadyExists(source.fileName) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let part = partURL(for: source, in: folder)
        // Which version of the file the part belongs to, so that a file replaced on the server starts over.
        let tag = part.appendingPathExtension("etag")

        let transfer = try Transfer(part: part, tag: tag, progress: progress)
        var request = URLRequest(url: source.url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if transfer.offset > 0 {
            request.setValue("bytes=\(transfer.offset)-", forHTTPHeaderField: "Range")
            if let known = try? String(contentsOf: tag, encoding: .utf8), !known.isEmpty {
                request.setValue(known, forHTTPHeaderField: "If-Range")
            }
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 7 * 24 * 3600
        let session = URLSession(configuration: configuration, delegate: transfer, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                transfer.start(continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }

        progress(.checking)
        try Task.checkCancellation()
        let sum = try sha256(of: part)
        let expected = source.checksum ?? transfer.statedChecksum
        if let expected, expected != sum {
            try? FileManager.default.removeItem(at: part)
            try? FileManager.default.removeItem(at: tag)
            throw AppError.server("Die Prüfsumme stimmt nicht: erwartet \(expected.prefix(12))…, geladen \(sum.prefix(12))…. Die Datei wurde verworfen.")
        }
        try FileManager.default.moveItem(at: part, to: destination)
        try? FileManager.default.removeItem(at: tag)
        return DownloadResult(file: destination, checksum: sum, isVerified: expected != nil)
    }

    static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 8 << 20), !chunk.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Receives one file. URLSession calls it on its own serial queue, so its state needs no lock
    /// once the task runs; the continuation is set before that.
    private final class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let part: URL
        let tag: URL
        let progress: @Sendable (Step) -> Void
        /// Bytes of the file already here when the request went out.
        let offset: Int64
        private let handle: FileHandle
        private var continuation: CheckedContinuation<Void, Error>?
        private var failure: Error?
        private var received: Int64 = 0
        private var total: Int64?
        private var lastReport = Date.distantPast
        /// The hub names an LFS file's SHA-256 in the answer that points to its storage.
        private(set) var statedChecksum: String?

        init(part: URL, tag: URL, progress: @escaping @Sendable (Step) -> Void) throws {
            self.part = part
            self.tag = tag
            self.progress = progress
            if !FileManager.default.fileExists(atPath: part.path) {
                FileManager.default.createFile(atPath: part.path, contents: nil)
            }
            handle = try FileHandle(forWritingTo: part)
            offset = Int64(try handle.seekToEnd())
        }

        func start(_ continuation: CheckedContinuation<Void, Error>) { self.continuation = continuation }

        private func note(_ response: HTTPURLResponse) {
            for header in ["X-Linked-Etag", "ETag"] {
                let value = (response.value(forHTTPHeaderField: header) ?? "").replacing("W/", with: "").replacing("\"", with: "").lowercased()
                if statedChecksum == nil, ModelDownload.isChecksum(value), header == "X-Linked-Etag" { statedChecksum = value }
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            note(response)
            // Only ever to https: a model file is code-sized trust.
            completionHandler(request.url?.scheme == "https" ? request : nil)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
            guard let response = response as? HTTPURLResponse else { return completionHandler(.cancel) }
            note(response)
            do {
                switch response.statusCode {
                case 206:
                    // The rest, from where the part ends.
                    received = offset
                    total = response.value(forHTTPHeaderField: "Content-Range")
                        .flatMap { $0.split(separator: "/").last }.flatMap { Int64($0) }
                case 200:
                    // The whole file: nothing was here yet, or the file on the server is another one now.
                    try handle.truncate(atOffset: 0)
                    received = 0
                    total = response.expectedContentLength > 0 ? response.expectedContentLength : nil
                    try? (response.value(forHTTPHeaderField: "ETag") ?? "").write(to: tag, atomically: true, encoding: .utf8)
                case 416:
                    // Nothing is left to send: the part already is the whole file.
                    received = offset
                    total = offset
                    return completionHandler(.cancel)
                case 401, 403:
                    throw AppError.server("Der Server verweigert die Datei (\(response.statusCode)). Manche Modelle verlangen eine Anmeldung oder das Annehmen ihrer Lizenz auf der Webseite.")
                case 404:
                    throw AppError.server("Unter dem Link liegt keine Datei (404).")
                default:
                    throw AppError.server("Der Server antwortet mit \(response.statusCode).")
                }
                progress(.receiving(received: received, total: total))
                completionHandler(.allow)
            } catch {
                failure = error
                completionHandler(.cancel)
            }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            do {
                try handle.write(contentsOf: data)
                received += Int64(data.count)
                if Date.now.timeIntervalSince(lastReport) > 0.25 {
                    lastReport = .now
                    progress(.receiving(received: received, total: total))
                }
            } catch {
                failure = error
                dataTask.cancel()
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            try? handle.close()
            defer { continuation = nil }
            if let failure { continuation?.resume(throwing: failure); return }
            if let total, received == total { continuation?.resume(); return }
            if let error = error as? URLError, error.code == .cancelled {
                continuation?.resume(throwing: CancellationError())
            } else if let error {
                continuation?.resume(throwing: AppError.server("Abgebrochen nach \(ByteCountFormatter.string(fromByteCount: received, countStyle: .file)): \(error.localizedDescription) Ein neuer Versuch macht dort weiter."))
            } else if total == nil {
                // No length was stated, so the end of the answer is the end of the file.
                continuation?.resume()
            } else {
                continuation?.resume(throwing: AppError.server("Die Verbindung endete vor dem Ende der Datei. Ein neuer Versuch macht dort weiter."))
            }
        }
    }
}
