// Tests for the stress parser (Huawei/Stress/HuaweiStressParser.swift) on hand-built RRI files that follow the layout of
// Gadgetbridge's HuaweiStressParser.parseRri (AGPL-3.0). No device data is used.
import XCTest
@testable import WatchCore

final class StressParserTests: XCTestCase {
    private let device = DeviceRef(model: "HUAWEI WATCH GT 7", firmware: "6.1.0.125",
                                   deviceKey: DeviceRef.key(forSerial: "TEST-SERIAL"))

    /// 48-byte header: fileSize int64, bitmap int16, version int16, unknown bytes
    private func header(version: Int16 = 3) -> [UInt8] {
        Bytes.bigEndian(Int64(1000)) + Bytes.bigEndian(Int16(0)) + Bytes.bigEndian(version)
            + [UInt8](repeating: 0, count: 36)
    }

    /// 66-byte entry: start int32, end int32, algorithm int32, score int8, 5 flag bytes, 12 float32 features
    private func entry(start: Int32, end: Int32, score: UInt8, flags: [UInt8] = [1, 0, 0, 0, 0]) -> [UInt8] {
        let features = [UInt8](repeating: 0, count: 48)
        return Bytes.bigEndian(start) + Bytes.bigEndian(end) + Bytes.bigEndian(Int32(0))
            + [score] + flags + features
    }

    private func date(_ s: Int32) -> Date { Date(timeIntervalSince1970: TimeInterval(s)) }

    func testValidEntriesBecomeStressSamples() {
        let t: Int32 = 1_800_000_000
        let bytes = header() + entry(start: t, end: t + 300, score: 42) + entry(start: t + 300, end: t + 600, score: 100)
        let samples = HuaweiStressParser.parse(bytes, device: device)

        XCTAssertEqual(samples.count, 2)
        XCTAssertEqual(samples[0].kind, .stress)
        XCTAssertEqual(samples[0].start, date(t))
        XCTAssertEqual(samples[0].end, date(t + 300))
        XCTAssertEqual(samples[0].value, 42)
        XCTAssertEqual(samples[0].origin, "file.rri")
        XCTAssertEqual(samples[1].value, 100)
        XCTAssertEqual(samples[1].syncID.count, 32)
    }

    func testSentinelAndInvalidScoresAreDropped() {
        let t: Int32 = 1_800_000_000
        let bytes = header()
            + entry(start: t, end: t + 60, score: 0)        // 0: no reading
            + entry(start: t + 60, end: t + 120, score: 0xFF) // -1 sentinel
            + entry(start: t + 120, end: t + 180, score: 101) // outside 0...100
            + entry(start: t + 180, end: t + 240, score: 55)  // kept
        let samples = HuaweiStressParser.parse(bytes, device: device)
        XCTAssertEqual(samples.map(\.value), [55])
        XCTAssertEqual(samples.map(\.start), [date(t + 180)])
    }

    func testZeroTimesAndInvertedWindowAreDropped() {
        let t: Int32 = 1_800_000_000
        let bytes = header()
            + entry(start: 0, end: t, score: 30)              // zero start
            + entry(start: t, end: 0, score: 30)              // zero end
            + entry(start: t + 100, end: t, score: 30)        // end before start
            + entry(start: t, end: t + 60, score: 30)         // kept
        let samples = HuaweiStressParser.parse(bytes, device: device)
        XCTAssertEqual(samples.count, 1)
        XCTAssertEqual(samples[0].start, date(t))
    }

    func testSamplesSortedByEndTimeStably() {
        let t: Int32 = 1_800_000_000
        let bytes = header()
            + entry(start: t + 600, end: t + 900, score: 10)
            + entry(start: t, end: t + 300, score: 20)
            + entry(start: t + 60, end: t + 300, score: 30)   // same end as above: keeps file order
        let samples = HuaweiStressParser.parse(bytes, device: device)
        XCTAssertEqual(samples.map(\.value), [20, 30, 10])
    }

    func testOtherVersionOrShortFileYieldsNothing() {
        let t: Int32 = 1_800_000_000
        XCTAssertEqual(HuaweiStressParser.parse(header(version: 2) + entry(start: t, end: t + 60, score: 40),
                                                device: device), [])
        XCTAssertEqual(HuaweiStressParser.parse([UInt8](repeating: 0, count: 47), device: device), [])
    }

    func testPartialTrailingEntryIsIgnored() {
        let t: Int32 = 1_800_000_000
        let bytes = header() + entry(start: t, end: t + 60, score: 40) + [UInt8](repeating: 0x7F, count: 30)
        XCTAssertEqual(HuaweiStressParser.parse(bytes, device: device).map(\.value), [40])
    }
}
