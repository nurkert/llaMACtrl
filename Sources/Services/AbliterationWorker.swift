//
//  AbliterationWorker.swift
//  Runs the workshop's Python worker and hands on what it reports.
//
//  The arithmetic lives in Tools/abliterate/abliterate.py, which ships inside the app together
//  with probe.cpp, a small program the worker builds against the installed llama.cpp.
//  The worker needs a Python with torch, transformers, safetensors and gguf; the app looks for
//  one in ~/llm-local/tools/venv, next to the llama.cpp checkout that converts to GGUF.
//

import Foundation

nonisolated enum AbliterationWorker {
    /// LLAMA_CONTROL_WORKER points a trial run at the script in the source tree.
    static var script: URL? {
        if let path = ProcessInfo.processInfo.environment["LLAMA_CONTROL_WORKER"] { return URL(filePath: path) }
        return Bundle.main.url(forResource: "abliterate", withExtension: "py")
    }

    /// What is missing before a run can start, as one sentence; nil when everything is there.
    static var missingTool: String? {
        if script == nil { return "Das Worker-Skript fehlt in der App." }
        if Paths.workshopPython == nil {
            return "Python-Umgebung fehlt. Einrichten mit: python3 -m venv ~/llm-local/tools/venv && ~/llm-local/tools/venv/bin/pip install torch transformers safetensors gguf sentencepiece"
        }
        if Paths.converter == nil {
            return "convert_hf_to_gguf.py fehlt. Gebraucht wird ein llama.cpp-Checkout unter ~/llm-local/tools."
        }
        if Paths.quantizeBinary == nil { return "llama-quantize wurde nicht gefunden. Installieren mit: brew install llama.cpp" }
        return nil
    }

    /// Starts one worker command. The stream ends when the worker does and throws what it reported
    /// as an error; giving the stream up (a cancelled task) stops the worker.
    static func events(_ arguments: [String]) -> AsyncThrowingStream<WorkerEvent, Error> {
        AsyncThrowingStream { continuation in
            guard let script, let python = Paths.workshopPython else {
                continuation.finish(throwing: AppError.server(missingTool ?? "Der Worker fehlt."))
                return
            }
            try? FileManager.default.createDirectory(at: Paths.workshop, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: Paths.workshopLog.path, contents: nil)

            let process = Process()
            let output = Pipe()
            process.executableURL = python
            process.arguments = [script.path] + arguments
            var environment = ProcessInfo.processInfo.environment
            environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
            environment["PYTHONUNBUFFERED"] = "1"
            environment["TOKENIZERS_PARALLELISM"] = "false"
            // The models are local folders; nothing here needs the Hub.
            environment["HF_HUB_OFFLINE"] = "1"
            process.environment = environment
            process.standardOutput = output
            // Tracebacks and library chatter, for when a step fails.
            process.standardError = (try? FileHandle(forWritingTo: Paths.workshopLog)) ?? FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                continuation.finish(throwing: error)
                return
            }
            let reading = output.fileHandleForReading
            Task.detached {
                var failure: String?
                do {
                    for try await line in reading.bytes.lines {
                        guard let event = WorkerEvent(line: Data(line.utf8)) else { continue }
                        if case .failed(let message) = event { failure = message } else { continuation.yield(event) }
                    }
                } catch {}
                process.waitUntilExit()
                if let failure {
                    continuation.finish(throwing: AppError.server(failure))
                } else if process.terminationStatus != 0 {
                    continuation.finish(throwing: AppError.server("Der Worker ist abgebrochen. Details stehen in \(Paths.workshopLog.path)."))
                } else {
                    continuation.finish()
                }
            }
            continuation.onTermination = { _ in
                if process.isRunning { process.terminate() }
            }
        }
    }
}
