//
//  Sensors.swift
//  Temperature, fan and power draw of the Mac, read in-process and without admin rights.
//
//  Apple documents none of this. The chip's sensors come from the HID event system, the fan and
//  the power draw from the System Management Controller; both are what monitoring tools use.
//  Names differ between Macs, so every figure is optional and a Mac without it shows a dash.
//

import Foundation
import IOKit

nonisolated struct SensorSample: Equatable, Sendable {
    /// The hottest spot on the chip, in °C.
    var chip: Double?
    /// The SSD, in °C.
    var storage: Double?
    /// The whole Mac's draw, in watts.
    var power: Double?
    /// Revolutions per minute, with the range the fan can run in.
    var fan: Double?
    var fanRange: ClosedRange<Double>?

    /// The fan's speed within its range, 0 to 1.
    var fanFraction: Double? {
        guard let fan, let fanRange, fanRange.upperBound > fanRange.lowerBound else { return nil }
        return min(max((fan - fanRange.lowerBound) / (fanRange.upperBound - fanRange.lowerBound), 0), 1)
    }

    /// Picks the figures out of the named temperature sensors. Sensors that are not fitted report
    /// nonsense far below zero, and each die sensor appears once per measuring channel.
    static func temperatures(_ sensors: [(name: String, value: Double)]) -> (chip: Double?, storage: Double?) {
        let sane = sensors.filter { (1...130).contains($0.value) }
        let die = sane.filter { $0.name.contains("tdie") }.map(\.value)
        // Macs without "tdie" sensors name them after the cores.
        let cores = sane.filter { $0.name.contains("MTR Temp") || $0.name.contains("SOC") }.map(\.value)
        return ((die.isEmpty ? cores : die).max(), sane.filter { $0.name.contains("NAND") }.map(\.value).max())
    }

    /// An SMC value as a number; the controller's own types are big-endian integers and native floats.
    static func number(type: String, bytes: [UInt8]) -> Double? {
        switch type {
        case "flt ":
            guard bytes.count == 4 else { return nil }
            return Double(bytes.withUnsafeBytes { $0.loadUnaligned(as: Float.self) })
        case "ui8 ", "ui16", "ui32":
            return bytes.isEmpty ? nil : Double(bytes.reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
        default:
            return nil
        }
    }
}

/// Holds the two connections open between readings.
actor SensorReader {
    static let shared = SensorReader()

    private var controller: io_connect_t?
    private var thermometers: AnyObject?

    func read() -> SensorSample {
        let temperatures = SensorSample.temperatures(readThermometers())
        var sample = SensorSample(chip: temperatures.chip, storage: temperatures.storage)
        sample.power = value("PSTR")
        if let fans = value("FNum"), fans >= 1 {
            sample.fan = value("F0Ac")
            if let low = value("F0Mn"), let high = value("F0Mx"), high > low { sample.fanRange = low...high }
        }
        return sample
    }

    // MARK: HID temperature sensors

    private func readThermometers() -> [(name: String, value: Double)] {
        let temperature: Int64 = 15
        if thermometers == nil {
            let client = IOHIDEventSystemClientCreate(kCFAllocatorDefault).takeRetainedValue()
            // Apple's vendor page, usage "temperature sensor".
            _ = IOHIDEventSystemClientSetMatching(client, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
            thermometers = client
        }
        guard let thermometers,
              let services = IOHIDEventSystemClientCopyServices(thermometers)?.takeRetainedValue() as? [AnyObject] else { return [] }
        return services.compactMap { service in
            guard let name = IOHIDServiceClientCopyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String,
                  let event = IOHIDServiceClientCopyEvent(service, temperature, 0, 0)?.takeRetainedValue() else { return nil }
            return (name, IOHIDEventGetFloatValue(event, Int32(temperature << 16)))
        }
    }

    // MARK: System Management Controller

    /// The structure the controller's user client exchanges; its layout is fixed at 80 bytes.
    private struct Message {
        var key: UInt32 = 0
        var version: (UInt8, UInt8, UInt8, UInt8, UInt16) = (0, 0, 0, 0, 0)
        var limits: (UInt16, UInt16, UInt32, UInt32, UInt32) = (0, 0, 0, 0, 0)
        var size: UInt32 = 0
        var type: UInt32 = 0
        var attributes: UInt8 = 0
        var padding: UInt16 = 0
        var result: UInt8 = 0
        var status: UInt8 = 0
        var command: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
    }

    private func value(_ key: String) -> Double? {
        if controller == nil {
            let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
            defer { IOObjectRelease(service) }
            var connection: io_connect_t = 0
            guard service != 0, IOServiceOpen(service, mach_task_self_, 0, &connection) == kIOReturnSuccess else { return nil }
            controller = connection
        }
        let code = key.utf8.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        // First what the key holds, then the bytes themselves.
        var question = Message(key: code, command: 9)
        guard let info = exchange(&question) else { return nil }
        var request = Message(key: code, size: info.size, command: 5)
        guard let answer = exchange(&request) else { return nil }
        let bytes = withUnsafeBytes(of: answer.bytes) { Array($0.prefix(Int(min(info.size, 32)))) }
        let type = String(decoding: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: info.type >> $0) }, as: UTF8.self)
        return SensorSample.number(type: type, bytes: bytes)
    }

    private func exchange(_ message: inout Message) -> Message? {
        guard let controller, MemoryLayout<Message>.size == 80 else { return nil }
        var answer = Message()
        var size = MemoryLayout<Message>.size
        let result = IOConnectCallStructMethod(controller, 2, &message, MemoryLayout<Message>.size, &answer, &size)
        return result == kIOReturnSuccess && answer.result == 0 ? answer : nil
    }
}

// The HID event system's client functions are exported by IOKit but declared in no public header.
@_silgen_name("IOHIDEventSystemClientCreate")
nonisolated private func IOHIDEventSystemClientCreate(_ allocator: CFAllocator?) -> Unmanaged<AnyObject>
@_silgen_name("IOHIDEventSystemClientSetMatching")
nonisolated private func IOHIDEventSystemClientSetMatching(_ client: AnyObject, _ matching: CFDictionary) -> Int32
@_silgen_name("IOHIDEventSystemClientCopyServices")
nonisolated private func IOHIDEventSystemClientCopyServices(_ client: AnyObject) -> Unmanaged<CFArray>?
@_silgen_name("IOHIDServiceClientCopyProperty")
nonisolated private func IOHIDServiceClientCopyProperty(_ service: AnyObject, _ key: CFString) -> Unmanaged<CFTypeRef>?
@_silgen_name("IOHIDServiceClientCopyEvent")
nonisolated private func IOHIDServiceClientCopyEvent(_ service: AnyObject, _ type: Int64, _ options: Int32, _ timestamp: Int64) -> Unmanaged<AnyObject>?
@_silgen_name("IOHIDEventGetFloatValue")
nonisolated private func IOHIDEventGetFloatValue(_ event: AnyObject, _ field: Int32) -> Double
