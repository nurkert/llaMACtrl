//
//  DownloadSheet.swift
//  Fetches a model file from a link, continues a download that broke off, and checks the file.
//

import SwiftUI

struct DownloadSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var checksum = ""
    @State private var run = DownloadRun()
    @State private var task: Task<Void, Never>?

    private var source: Result<DownloadSource, Error> { Result { try ModelDownload.source(link, checksum: checksum) } }
    private var problem: String? {
        guard !link.isEmpty, case .failure(let error) = source else { return nil }
        return error.localizedDescription
    }
    /// A part of this very file is already here.
    private var partSize: Int64? {
        guard case .success(let source) = source else { return nil }
        let size = (try? ModelDownload.partURL(for: source, in: Paths.models).resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        return size.flatMap { $0 > 0 ? Int64($0) : nil }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                IconTile(symbol: "arrow.down.circle.fill", tint: .blue, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Modell laden").font(.headline)
                    Text("Eine GGUF-Datei aus dem Netz in den Modell-Ordner").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(20)

            Form {
                Section {
                    TextField("Link", text: $link, prompt: Text(verbatim: "https://huggingface.co/…/….gguf"))
                    TextField("SHA-256", text: $checksum, prompt: Text("optional"))
                        .font(.body.monospaced())
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if let problem { Text(problem).foregroundStyle(.orange) }
                        if let partSize, !run.isRunning, run.phase == .idle {
                            Text("Von dieser Datei liegen schon \(ByteCountFormatter.string(fromByteCount: partSize, countStyle: .file)) hier. Der Download macht dort weiter.")
                        }
                        Text("Bei Hugging Face nennt der Server die Prüfsumme selbst; das Feld kann dann leer bleiben. Eine Datei, deren Prüfsumme nicht stimmt, wird verworfen. Bricht die Verbindung ab, macht ein neuer Versuch mit demselben Link an der Stelle weiter.")
                    }
                }
                .disabled(run.isRunning)

                if run.phase != .idle {
                    Section { DownloadProgress(run: run) }
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .interactiveDismissDisabled(run.isRunning)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                if run.isRunning {
                    Button("Anhalten") { task?.cancel() }
                        .help("Das bisher Geladene bleibt liegen")
                } else {
                    Button("Schließen") { dismiss() }
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                if run.isRunning {
                    ProgressView().controlSize(.small)
                } else if case .finished = run.phase {
                    Button("Fertig") { dismiss() }
                } else {
                    Button(partSize == nil ? "Laden" : "Fortsetzen") {
                        guard case .success(let source) = source else { return }
                        task = Task { await model.download(source, run: run) }
                    }
                    .disabled((try? source.get()) == nil)
                }
            }
        }
    }
}

private struct DownloadProgress: View {
    let run: DownloadRun

    private func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    var body: some View {
        switch run.phase {
        case .idle:
            EmptyView()
        case .receiving(let received, let total):
            VStack(alignment: .leading, spacing: 6) {
                if let total, total > 0 {
                    ProgressView(value: Double(received), total: Double(total))
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
                HStack {
                    Text(total.map { "\(size(received)) von \(size($0))" } ?? size(received))
                    Spacer()
                    if run.rate > 0 {
                        Text("\(size(Int64(run.rate)))/s" + (run.remaining.map { " · noch \(Duration.seconds($0).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow, maximumUnitCount: 2)))" } ?? ""))
                    }
                }
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        case .checking:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Prüfsumme wird berechnet …")
            }
        case .finished(let name, let checksum, let isVerified):
            VStack(alignment: .leading, spacing: 6) {
                Label(isVerified ? "\(name) ist geladen, geprüft und eingebunden." : "\(name) ist geladen und eingebunden.",
                      systemImage: isVerified ? "checkmark.seal.fill" : "checkmark.circle")
                    .foregroundStyle(isVerified ? .green : .primary)
                if !isVerified {
                    Text("Es gab keine Prüfsumme zum Vergleichen. Die der geladenen Datei steht unten; sie lässt sich mit der Angabe der Quelle vergleichen.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(checksum).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
        case .cancelled:
            Text("Angehalten. Das bisher Geladene bleibt liegen; „Fortsetzen“ macht dort weiter.").foregroundStyle(.secondary)
        }
    }
}
