//
//  DownloadTests.swift
//  What a pasted link turns into, and a real download that breaks off and continues.
//

import Foundation
import Testing

@Suite struct DownloadSourceTests {
    @Test func aHubPageBecomesTheFileItself() throws {
        let source = try ModelDownload.source(" https://huggingface.co/org/repo/blob/main/sub/Model-Q4_K_M.gguf?download=true \n")
        #expect(source.url.absoluteString == "https://huggingface.co/org/repo/resolve/main/sub/Model-Q4_K_M.gguf?download=true")
        #expect(source.fileName == "Model-Q4_K_M.gguf")
        #expect(source.checksum == nil)
        // Another host's path is left as it is.
        #expect(try ModelDownload.source("https://example.org/blob/x.gguf").url.path == "/blob/x.gguf")
    }

    @Test func onlySecureLinksToGGUFFilesAreTaken() {
        for bad in ["", "model.gguf", "http://example.org/m.gguf", "https://example.org/m.bin", "https://example.org/.gguf",
                    "https://example.org/a%3Bb.gguf", "file:///tmp/m.gguf"] {
            #expect(throws: (any Error).self, "\(bad)") { try ModelDownload.source(bad) }
        }
    }

    @Test func aChecksumIsTidiedAndMustBeOne() throws {
        let sum = String(repeating: "aB", count: 32)
        #expect(try ModelDownload.source("https://example.org/m.gguf", checksum: " sha256:\(sum) ").checksum == sum.lowercased())
        #expect(throws: (any Error).self) { try ModelDownload.source("https://example.org/m.gguf", checksum: "abc") }
        #expect(throws: (any Error).self) { try ModelDownload.source("https://example.org/m.gguf", checksum: String(repeating: "g", count: 64)) }
    }

    @Test func theChecksumOfAFileIsItsSHA256() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "sum-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("abc".utf8).write(to: file)
        #expect(try ModelDownload.sha256(of: file) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
}

/// Needs a server that can send a part of a file and that drops the first connection halfway:
/// LLAMA_CONTROL_TEST_DOWNLOAD is the file's address there, LLAMA_CONTROL_TEST_DOWNLOAD_SUM its SHA-256.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["LLAMA_CONTROL_TEST_DOWNLOAD"] != nil))
struct DownloadTransferTests {
    private let address = URL(string: ProcessInfo.processInfo.environment["LLAMA_CONTROL_TEST_DOWNLOAD"] ?? "http://127.0.0.1")!
    private let sum = ProcessInfo.processInfo.environment["LLAMA_CONTROL_TEST_DOWNLOAD_SUM"] ?? ""

    @Test func aBrokenDownloadContinuesAndIsChecked() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "download-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = DownloadSource(url: address, fileName: address.lastPathComponent, checksum: sum)
        let part = ModelDownload.partURL(for: source, in: folder)

        // The first try loses its connection and leaves what it got.
        await #expect(throws: (any Error).self) { try await ModelDownload.fetch(source, into: folder) }
        let kept = try #require(try part.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(kept > 0)
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: source.fileName).path))

        // The second asks for the rest only.
        let result = try await ModelDownload.fetch(source, into: folder)
        #expect(result.checksum == sum)
        #expect(result.isVerified)
        #expect(!FileManager.default.fileExists(atPath: part.path))

        // Here already: not fetched again over the file.
        await #expect(throws: (any Error).self) { try await ModelDownload.fetch(source, into: folder) }

        // A part that is already the whole file only needs the check.
        try FileManager.default.moveItem(at: result.file, to: part)
        #expect(try await ModelDownload.fetch(source, into: folder).checksum == sum)

        // A wrong checksum throws the file away.
        try FileManager.default.removeItem(at: result.file)
        var wrong = source
        wrong.checksum = String(repeating: "0", count: 64)
        await #expect(throws: (any Error).self) { try await ModelDownload.fetch(wrong, into: folder) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }
}
