//
//  GGUF.swift
//  Reads what a GGUF header says about a model: its shape and the size of every tensor.
//
//  The file is memory-mapped and only the header is touched, so even a model of
//  tens of gigabytes is read in milliseconds. A model split into shards is read
//  as a whole, every shard in turn.
//

import Foundation

nonisolated struct GGUFInfo: Equatable, Sendable {
    var architecture: String?
    /// Integer metadata by key, for example "qwen4.block_count". Arrays keep their largest value.
    var integers: [String: Int] = [:]
    /// Bytes on disk by tensor name, over all shards.
    var tensors: [String: Int64] = [:]
    /// Thinking levels the chat template accepts, weakest first; empty when it has no such setting.
    var reasoningLevels: [String] = []

    var totalBytes: Int64 { tensors.values.reduce(0, +) }

    func integer(_ key: String) -> Int? {
        architecture.flatMap { integers["\($0).\(key)"] }
    }

    func bytes(ofTensorsContaining fragment: String) -> Int64 {
        tensors.lazy.filter { $0.key.contains(fragment) }.map(\.value).reduce(0, +)
    }

    var contextLength: Int? { integer("context_length") }

    /// The large per-layer n-gram embedding some models carry; it is read by row and can stay on disk.
    static let tableTensor = "per_layer_token_embd"
    var tableBytes: Int64 { bytes(ofTensorsContaining: Self.tableTensor) }
    var hasTable: Bool { tableBytes > 0 }

    /// Layers that keep a KV cache. Hybrid models use full attention only every n-th layer;
    /// the multi-token-prediction layers keep one as well.
    var cachedLayers: Int? {
        guard let blocks = integer("block_count") else { return nil }
        let full = integer("full_attention_interval").map { $0 > 0 ? blocks / $0 : blocks } ?? blocks
        return full + (integer("nextn_predict_layers") ?? 0)
    }

    /// KV cache values per token over all cached layers, keys and values together.
    var cacheValuesPerToken: Int? {
        guard let layers = cachedLayers, let heads = integer("attention.head_count_kv") ?? integer("attention.head_count")
        else { return nil }
        let headSize = integer("embedding_length").flatMap { width in
            integer("attention.head_count").map { width / max($0, 1) }
        }
        guard let keyLength = integer("attention.key_length") ?? headSize,
              let valueLength = integer("attention.value_length") ?? headSize else { return nil }
        return layers * heads * (keyLength + valueLength)
    }
}

nonisolated enum GGUFError: LocalizedError {
    case notGGUF, unsupportedVersion(UInt32), truncated

    var errorDescription: String? {
        switch self {
        case .notGGUF: "Die Datei ist keine GGUF-Datei."
        case .unsupportedVersion(let version): "GGUF-Version \(version) wird nicht unterstützt."
        case .truncated: "Die GGUF-Datei ist unvollständig."
        }
    }
}

nonisolated enum GGUFReader {
    /// Reads a model, following "-00001-of-0000N" to the other shards.
    @concurrent
    static func read(_ url: URL) async throws -> GGUFInfo {
        var info = try readFile(url)
        for shard in otherShards(of: url) {
            let part = try readFile(shard)
            info.tensors.merge(part.tensors) { first, _ in first }
        }
        return info
    }

    /// The remaining files of a split model, in order; empty for a single file.
    static func otherShards(of url: URL) -> [URL] {
        let name = url.lastPathComponent
        guard let match = name.firstMatch(of: /-(\d{5})-of-(\d{5})\.gguf$/),
              Int(match.1) == 1, let count = Int(match.2), count > 1 else { return [] }
        let stem = name[..<match.range.lowerBound]
        return (2...count).map {
            url.deletingLastPathComponent().appending(path: "\(stem)-\(String(format: "%05d", $0))-of-\(match.2).gguf")
        }
    }

    static func readFile(_ url: URL) throws -> GGUFInfo {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        return try parse(data)
    }

    static func parse(_ data: Data) throws -> GGUFInfo {
        var cursor = Cursor(data: data)
        guard try cursor.integer(UInt32.self) == 0x4655_4747 else { throw GGUFError.notGGUF }  // "GGUF"
        let version = try cursor.integer(UInt32.self)
        guard version == 2 || version == 3 else { throw GGUFError.unsupportedVersion(version) }
        let tensorCount = try cursor.count()
        let keyCount = try cursor.count()

        var info = GGUFInfo()
        var alignment = 32
        var strings: [String: String] = [:]
        for _ in 0..<keyCount {
            let key = try cursor.string()
            switch try cursor.value(type: cursor.integer(UInt32.self)) {
            case .integer(let value): info.integers[key] = value
            case .string(let value): strings[key] = value
            case .none: break
            }
        }
        info.architecture = strings["general.architecture"]
        info.reasoningLevels = reasoningLevels(inTemplate: strings["tokenizer.chat_template"] ?? "")
        // A file from a stranger may claim anything; values outside what a real file has are ignored or refused.
        if let value = info.integers["general.alignment"], value > 0, value <= 1 << 20 { alignment = value }

        var offsets: [(name: String, offset: Int64)] = []
        offsets.reserveCapacity(min(tensorCount, 100_000))
        for _ in 0..<tensorCount {
            let name = try cursor.string()
            let dimensions = Int(try cursor.integer(UInt32.self))
            try cursor.skip(dimensions * 8)
            _ = try cursor.integer(UInt32.self)  // ggml type; the size follows from the offsets
            guard let offset = Int64(exactly: try cursor.integer(UInt64.self)) else { throw GGUFError.truncated }
            offsets.append((name, offset))
        }

        // Tensors lie back to back after the aligned header, so each one ends where the next begins.
        let dataStart = Int64((cursor.offset + alignment - 1) / alignment * alignment)
        let sorted = offsets.sorted { $0.offset < $1.offset }
        for (index, tensor) in sorted.enumerated() {
            let end = index + 1 < sorted.count ? sorted[index + 1].offset : Int64(data.count) - dataStart
            info.tensors[tensor.name, default: 0] += max(end - tensor.offset, 0)
        }
        return info
    }

    static let reasoningOrder = ["low", "medium", "high", "xhigh"]

    /// Templates list the levels they accept as quoted names, so the names found are the levels offered.
    static func reasoningLevels(inTemplate template: String) -> [String] {
        guard template.contains("reasoning_effort") else { return [] }
        return reasoningOrder.filter { template.contains("'\($0)'") || template.contains("\"\($0)\"") }
    }

    private enum Value {
        case integer(Int), string(String)
    }

    private struct Cursor {
        let data: Data
        var offset = 0

        mutating func integer<T: FixedWidthInteger>(_: T.Type) throws -> T {
            let size = MemoryLayout<T>.size
            guard offset + size <= data.count else { throw GGUFError.truncated }
            let value = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: T.self) }
            offset += size
            return T(littleEndian: value)
        }

        mutating func count() throws -> Int {
            let value = try integer(UInt64.self)
            guard value <= UInt64(data.count) else { throw GGUFError.truncated }
            return Int(value)
        }

        mutating func skip(_ bytes: Int) throws {
            guard bytes >= 0, offset + bytes <= data.count else { throw GGUFError.truncated }
            offset += bytes
        }

        mutating func string() throws -> String {
            let length = try count()
            guard offset + length <= data.count else { throw GGUFError.truncated }
            let text = String(decoding: data[offset..<offset + length], as: UTF8.self)
            offset += length
            return text
        }

        /// Reads one metadata value. Integers and strings are kept, everything else is skipped;
        /// an integer array (per-layer head counts, for example) is kept as its largest element.
        mutating func value(type: UInt32) throws -> Value? {
            switch type {
            case 0: return .integer(Int(try integer(UInt8.self)))
            case 1: return .integer(Int(try integer(Int8.self)))
            case 2: return .integer(Int(try integer(UInt16.self)))
            case 3: return .integer(Int(try integer(Int16.self)))
            case 4: return .integer(Int(try integer(UInt32.self)))
            case 5: return .integer(Int(try integer(Int32.self)))
            case 10: return .integer(Int(truncatingIfNeeded: try integer(UInt64.self)))
            case 11: return .integer(Int(try integer(Int64.self)))
            case 6: try skip(4); return nil
            case 7: try skip(1); return nil
            case 12: try skip(8); return nil
            case 8: return .string(try string())
            case 9:
                let elementType = try integer(UInt32.self)
                let length = try count()
                // No real file nests arrays; a crafted one could nest them until the stack is gone.
                guard elementType != 9 else { throw GGUFError.truncated }
                var largest: Int?
                for _ in 0..<length {
                    if case .integer(let value) = try value(type: elementType) { largest = max(largest ?? value, value) }
                }
                return largest.map(Value.integer)
            default:
                throw GGUFError.truncated
            }
        }
    }
}
