//
//  DashboardTests.swift
//  The figures the dashboard derives from its readings.
//

import Foundation
import Testing

@Suite struct DashboardTests {
    @Test func sensorReadingsAreSiftedAndDecoded() {
        let found = SensorSample.temperatures([("PMU tdie1", 66.1), ("PMU tdie8", 71.5), ("PMU tdev2", -9201.1),
                                               ("PMU tcal", 51.8), ("NAND CH0 temp", 61)])
        #expect(found.chip == 71.5)
        #expect(found.storage == 61)
        #expect(SensorSample.temperatures([("PMU tdev2", -9201.1)]).chip == nil)
        #expect(SensorSample.number(type: "ui16", bytes: [0x0e, 0xe5]) == 3813)
        #expect(SensorSample.number(type: "flt ", bytes: withUnsafeBytes(of: Float(73.5)) { Array($0) }) == 73.5)
        #expect(SensorSample.number(type: "ch8*", bytes: [1, 2]) == nil)
        #expect(SensorSample(fan: 2950, fanRange: 1000...4900).fanFraction == 0.5)
    }

    @Test func theMacsOwnSensorsAnswer() async {
        // Whatever this Mac reports must be plausible; a Mac that reports nothing passes.
        let sample = await SensorReader.shared.read()
        if let chip = sample.chip { #expect((1...130).contains(chip)) }
        if let power = sample.power { #expect((0...1000).contains(power)) }
        print("sensors:", sample)
    }

    @Test("reading in batches shows as a steady pace, not as peaks")
    func readingPace() {
        var pace = ReadingPace()
        // Nothing is known before the first batch is through.
        #expect(pace.next(tokens: 0, isReading: true, seconds: 1) == 0)
        for _ in 0..<8 { _ = pace.next(tokens: 0, isReading: true, seconds: 1) }
        #expect(pace.next(tokens: 2000, isReading: true, seconds: 1) == 200)
        // It holds while the next batch is being read,
        for _ in 0..<9 { #expect(pace.next(tokens: 0, isReading: true, seconds: 1) == 200) }
        #expect(pace.next(tokens: 2000, isReading: true, seconds: 1) == 200)
        // sinks when a batch is overdue,
        for _ in 0..<19 { _ = pace.next(tokens: 0, isReading: true, seconds: 1) }
        #expect(pace.next(tokens: 0, isReading: true, seconds: 1) == 100)
        // counts the last batch, which arrives with the answer, and then stops.
        #expect(pace.next(tokens: 500, isReading: false, seconds: 5) == 20)
        #expect(pace.next(tokens: 0, isReading: false, seconds: 1) == 0)
    }
}
