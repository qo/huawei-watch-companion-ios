import XCTest
@testable import WatchCore

/// Regression tests on bodies captured from a real HUAWEI WATCH GT 7 (firmware 6.1.0.125) with tools/pc/fetch.py.
/// These pin down behaviour that synthetic tests can't: what the watch actually sends for "no reading".
final class RealDeviceFixtureTests: XCTestCase {
    struct Fitness: Decodable {
        let captured_at: Int
        let totals: String
        let motion_count_response: String
        let motion: [String]
        let sleep_count_response: String
        let sleep: [String]
    }

    let device = DeviceRef(model: "HUAWEI WATCH GT 7", firmware: "6.1.0.125(SP8C00M00)", deviceKey: "fixture")

    func load() throws -> Fitness {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "gt7-6.1.0.125-fitness-awake", withExtension: "json",
                                                  subdirectory: "Fixtures"))
        return try JSONDecoder().decode(Fitness.self, from: Data(contentsOf: url))
    }

    func testMotionEmitsOnlyTheOneRealReading() throws {
        let f = try load()
        XCTAssertEqual(try FitnessParser.count(body: Bytes.fromHex(f.motion_count_response)!), 2)
        let samples = try f.motion.flatMap { try FitnessParser.motionData(body: Bytes.fromHex($0)!, device: device).samples }
        // 15 minutes of records from the watch; all but one are bitmap 0x00 ("nothing measured"). Exactly one SpO2
        // reading (0x61 = 97 %) exists, at minute 8 of the first page. Nothing else may be emitted: no zero steps,
        // no zero heart rate, no filled-in minutes.
        XCTAssertEqual(samples.count, 1)
        let spo2 = try XCTUnwrap(samples.first)
        XCTAssertEqual(spo2.kind, .oxygenSaturation)
        XCTAssertEqual(spo2.value, 97)
        // Page start 0x6B1B06A0 + 8 min, exactly as the watch stamped it
        XCTAssertEqual(spo2.start, Date(timeIntervalSince1970: TimeInterval(0x6B1B_06A0 + 8 * 60)))
    }

    func testAwakeLegacySleepStreamProducesNoSleep() throws {
        let f = try load()
        XCTAssertEqual(try FitnessParser.count(body: Bytes.fromHex(f.sleep_count_response)!), 1)
        let pages = try f.sleep.map { try FitnessParser.sleepData(body: Bytes.fromHex($0)!) }
        XCTAssertEqual(pages.flatMap(\.segments), [], "wearer was awake: type 3 and 0 segments are not sleep")
        XCTAssertTrue(legacySleepSessions(segments: pages.flatMap(\.segments), device: device).isEmpty)
    }

    func testTotalsParse() throws {
        let f = try load()
        let totals = try FitnessParser.fitnessTotals(body: Bytes.fromHex(f.totals)!)
        XCTAssertEqual(totals.steps, 0, "the watch reported 0 steps for the day (a real measurement, not a default)")
    }
}
