import Foundation
import XCTest
@testable import WatchCore

final class FITTests: XCTestCase {
    static let device = DeviceRef(model: "HUAWEI WATCH GT 7", firmware: "6.1.0.125", deviceKey: "0123456789abcdef")
    static let base: Int64 = 1_700_000_000_000               // 2023-11-14T22:13:20Z
    static let fitStart: UInt64 = 1_068_934_400              // (1_700_000_000 - 631_065_600) FIT seconds

    static func at(_ offsetMs: Int64) -> Date { Date(timeIntervalSince1970: Double(base + offsetMs) / 1000) }

    /// A running workout: 3 route points (one altitude missing), heart rate at 0 s, 1 s and 5 s, distance at 1 s,
    /// and one route point without a time (must not produce a record).
    static func runningWorkout() -> WorkoutRecord {
        let samples = [
            HealthSample(kind: .heartRate, start: at(0), value: 120, origin: "fitness.motion", device: device),
            HealthSample(kind: .heartRate, start: at(1000), value: 125, origin: "fitness.motion", device: device),
            HealthSample(kind: .distance, start: at(1000), value: 100, origin: "fitness.motion", device: device),
            HealthSample(kind: .heartRate, start: at(5000), value: 140, origin: "fitness.motion", device: device),
        ]
        let route = [
            RoutePoint(time: at(0), latitude: 37.7749, longitude: -122.4194, altitude: 16),
            RoutePoint(time: at(1000), latitude: 37.7750, longitude: -122.4190),
            RoutePoint(time: at(2000), latitude: 37.7752, longitude: -122.4185, altitude: 18.5),
            RoutePoint(time: nil, latitude: 37.7760, longitude: -122.4180),
        ]
        return WorkoutRecord(watchWorkoutId: 9, huaweiSportType: 1, activity: .running, start: at(0), end: at(600_000),
                             activeDuration: 540, distanceMeters: 1500.25, activeEnergyKcal: 85.4, averageHeartRate: 130.4,
                             maxHeartRate: 155, totalAscentMeters: 12.6, totalDescentMeters: 11.2, samples: samples,
                             route: route, origin: "p2p.workout", device: device)
    }

    func decode(_ data: Data) throws -> FITTestDecoder.File {
        try FITTestDecoder.decode([UInt8](data))
    }

    // MARK: - Round trip and CRCs

    func testHeaderAndBothCRCsAreValid() throws {
        let data = try FITEncoder.encodeActivity(Self.runningWorkout())
        let file = try decode(data)
        XCTAssertEqual(file.headerSize, 14)
        XCTAssertEqual(file.protocolVersion, 0x20)
        XCTAssertEqual(file.profileVersion, 2132)
        XCTAssertEqual(file.dataType, ".FIT")
        XCTAssertTrue(file.headerCRCValid, "header CRC over the first 12 bytes")
        XCTAssertTrue(file.fileCRCValid, "file CRC over header and data")
        XCTAssertEqual(file.dataSize, data.count - 14 - 2)
    }

    func testCorruptedValueByteFailsFileCRC() throws {
        // Byte count-4 is the event value of the final activity message: a value, not structure, so it still parses.
        var bytes = [UInt8](try FITEncoder.encodeActivity(Self.runningWorkout()))
        bytes[bytes.count - 4] ^= 0x01
        let file = try FITTestDecoder.decode(bytes)
        XCTAssertFalse(file.fileCRCValid)
        XCTAssertTrue(file.headerCRCValid)
    }

    func testCorruptedHeaderCRCIsDetected() throws {
        var bytes = [UInt8](try FITEncoder.encodeActivity(Self.runningWorkout()))
        bytes[12] ^= 0x01   // header CRC low byte
        let file = try FITTestDecoder.decode(bytes)
        XCTAssertFalse(file.headerCRCValid)
        XCTAssertFalse(file.fileCRCValid, "the file CRC also covers the header bytes")
    }

    func testMessageSequenceAndFileId() throws {
        let file = try decode(try FITEncoder.encodeActivity(Self.runningWorkout()))
        XCTAssertEqual(file.messages.map(\.global), [0, 23, 20, 20, 20, 20, 19, 18, 34])
        let fileId = try XCTUnwrap(file.messages(0).first)
        XCTAssertEqual(fileId.uint(0), 4, "file type activity")
        XCTAssertEqual(fileId.uint(1), 255, "manufacturer development")
        XCTAssertEqual(fileId.uint(4), UInt64(Self.fitStart), "time_created in FIT seconds")
        XCTAssertNil(fileId.uint(3), "no serial number is written")
    }

    // MARK: - Records

    func testRecordFieldValuesRoundTrip() throws {
        let file = try decode(try FITEncoder.encodeActivity(Self.runningWorkout()))
        let records = file.messages(20)
        XCTAssertEqual(records.count, 4)

        // 1) route point at 0 s: position, altitude 16 m, heart rate 120 (exact time match)
        let r0 = records[0]
        XCTAssertEqual(r0.uint(253), UInt64(Self.fitStart))
        XCTAssertEqual(degrees(r0.int32(0)), 37.7749, accuracy: 1e-7)
        XCTAssertEqual(degrees(r0.int32(1)), -122.4194, accuracy: 1e-7)
        XCTAssertEqual(altitude(r0.uint(2)), 16, accuracy: 0.0001)
        XCTAssertEqual(r0.uint(3), 120)
        XCTAssertNil(r0.uint(5), "no distance reading at this point")

        // 2) route point at 1 s: no altitude reported (field absent, not zero), heart rate 125 and distance 100 m
        let r1 = records[1]
        XCTAssertEqual(r1.uint(253), UInt64(Self.fitStart + 1))
        XCTAssertNil(r1.uint(2), "altitude is absent when the watch did not report it")
        XCTAssertEqual(r1.uint(3), 125)
        XCTAssertEqual(r1.uint(5), 10_000, "100 m in centimeters")

        // 3) route point at 2 s: altitude 18.5 m; its only heart-rate reading (1 s) is already attached to the 1 s point
        let r2 = records[2]
        // FIT altitude resolution is 0.2 m: 18.5 m is stored as (518.5 * 5) rounded = 2593, read back as 18.6 m.
        XCTAssertEqual(altitude(r2.uint(2)), 18.6, accuracy: 0.0001)
        XCTAssertNil(r2.uint(3))

        // 4) heart-rate reading at 5 s matches no route point within 2 s: its own record, no position
        let r3 = records[3]
        XCTAssertEqual(r3.uint(253), UInt64(Self.fitStart + 5))
        XCTAssertEqual(r3.fieldNumbers, [253, 3])
        XCTAssertEqual(r3.uint(3), 140)
    }

    func testRecordsWithoutRouteAndInvalidReadingsProduceNoRecords() throws {
        let samples = [
            HealthSample(kind: .heartRate, start: Self.at(0), value: 0, origin: "o", device: Self.device),     // 0 = no reading
            HealthSample(kind: .heartRate, start: Self.at(1000), value: 255, origin: "o", device: Self.device), // 255 = no reading
        ]
        let workout = WorkoutRecord(watchWorkoutId: 1, huaweiSportType: 1, activity: .treadmill, start: Self.at(0),
                                    end: Self.at(10_000), samples: samples, origin: "o", device: Self.device)
        let file = try decode(try FITEncoder.encodeActivity(workout))
        XCTAssertTrue(file.messages(20).isEmpty, "invalid heart-rate values must not become records")
        XCTAssertEqual(file.messages.map(\.global), [0, 23, 19, 18, 34])
    }

    func testDeviceInfoIsOptional() throws {
        let file = try decode(try FITEncoder.encodeActivity(Self.runningWorkout(),
                                                            options: FITEncoder.Options(includeDeviceInfo: false)))
        XCTAssertTrue(file.messages(23).isEmpty)
        XCTAssertTrue(file.headerCRCValid && file.fileCRCValid)
    }

    // MARK: - Lap, session, activity

    func testLapSessionAndActivityValues() throws {
        let file = try decode(try FITEncoder.encodeActivity(Self.runningWorkout()))
        let lap = try XCTUnwrap(file.messages(19).first)
        XCTAssertEqual(lap.uint(0), 9, "event lap")
        XCTAssertEqual(lap.uint(1), 1, "event_type stop")
        XCTAssertEqual(lap.uint(2), UInt64(Self.fitStart))
        XCTAssertEqual(lap.uint(7), 600_000, "total_elapsed_time, scale 1000 (ms)")
        XCTAssertEqual(lap.uint(8), 540_000, "total_timer_time from activeDuration")
        XCTAssertEqual(lap.uint(9), 150_025, "1500.25 m in centimeters")
        XCTAssertEqual(lap.uint(25), 1, "sport running")

        let session = try XCTUnwrap(file.messages(18).first)
        XCTAssertEqual(session.uint(0), 8, "event session")
        XCTAssertEqual(session.uint(5), 1, "sport running")
        XCTAssertEqual(session.uint(6), 0, "sub_sport generic")
        XCTAssertEqual(session.uint(7), 600_000)
        XCTAssertEqual(session.uint(8), 540_000)
        XCTAssertEqual(session.uint(9), 150_025)
        XCTAssertEqual(session.uint(11), 85, "85.4 kcal rounds to 85")
        XCTAssertEqual(session.uint(16), 130, "average heart rate")
        XCTAssertEqual(session.uint(17), 155, "max heart rate")
        XCTAssertEqual(session.uint(22), 13, "ascent 12.6 m rounds to 13")
        XCTAssertEqual(session.uint(23), 11, "descent 11.2 m rounds to 11")
        XCTAssertEqual(session.uint(26), 1, "one lap")

        let activity = try XCTUnwrap(file.messages(34).first)
        XCTAssertEqual(activity.uint(0), 1, "num_sessions")
        XCTAssertEqual(activity.uint(1), 0, "type manual")
        XCTAssertEqual(activity.uint(2), 26, "event activity")
        XCTAssertEqual(activity.uint(3), 1, "event_type stop")
    }

    func testEpochConversionAtFITEpoch() throws {
        var workout = Self.runningWorkout()
        workout.start = Date(timeIntervalSince1970: 631_065_600)   // 1989-12-31T00:00:00Z
        workout.end = workout.start.addingTimeInterval(60)
        workout.route = []
        workout.samples = []
        let file = try decode(try FITEncoder.encodeActivity(workout))
        XCTAssertEqual(try XCTUnwrap(file.messages(0).first).uint(4), 0, "time_created at the FIT epoch is 0")
        XCTAssertEqual(try XCTUnwrap(file.messages(18).first).uint(2), 0, "session start_time is 0")
        XCTAssertEqual(try XCTUnwrap(file.messages(18).first).uint(253), 60, "session end one minute later")
    }

    func testTimestampBeforeFITEpochIsRejected() {
        var workout = Self.runningWorkout()
        workout.start = Date(timeIntervalSince1970: 0)
        XCTAssertThrowsError(try FITEncoder.encodeActivity(workout))
    }

    func testAltitudeOutOfRangeIsRejectedNotClamped() {
        var workout = Self.runningWorkout()
        workout.route = [RoutePoint(time: Self.at(0), latitude: 1, longitude: 1, altitude: 20_000)]
        XCTAssertThrowsError(try FITEncoder.encodeActivity(workout))
    }

    // MARK: - Sport mapping

    func testEveryActivityKindMapsAndEncodes() throws {
        for kind in ActivityKind.allCases {
            var workout = Self.runningWorkout()
            workout.activity = kind
            let file = try decode(try FITEncoder.encodeActivity(workout))
            XCTAssertTrue(file.fileCRCValid, "\(kind)")
            let session = try XCTUnwrap(file.messages(18).first)
            let codes = FITEncoder.sportCodes(for: kind)
            XCTAssertEqual(session.uint(5), UInt64(codes.sport), "\(kind) sport")
            XCTAssertEqual(session.uint(6), UInt64(codes.subSport), "\(kind) sub_sport")
        }
    }

    func testTreadmillSportMapping() {
        XCTAssertEqual(FITEncoder.sportCodes(for: .treadmill).sport, 1, "running")
        XCTAssertEqual(FITEncoder.sportCodes(for: .treadmill).subSport, 1, "sub_sport treadmill")
        XCTAssertEqual(FITEncoder.sportCodes(for: .indoorCycling).sport, 2, "cycling")
    }

    // MARK: - CRC

    func testBitwiseCRCMatchesStandardCheckValue() {
        // CRC-16/ARC check value for "123456789"
        XCTAssertEqual(FITTestDecoder.bitwiseCRC16(Array("123456789".utf8)), 0xBB3D)
    }

    func testNibbleTableCRCEqualsBitwiseCRC() {
        var state: UInt64 = 0x2545F4914F6CDD1D
        var bytes: [UInt8] = []
        for _ in 0..<4096 {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            bytes.append(UInt8(truncatingIfNeeded: state))
        }
        XCTAssertEqual(FITCRC.checksum(bytes), FITTestDecoder.bitwiseCRC16(bytes))
        XCTAssertEqual(FITCRC.checksum(bytes[100...]), FITTestDecoder.bitwiseCRC16(Array(bytes[100...])))
    }

    func testFileCRCAppendedResidueIsZero() throws {
        // For this CRC (no final XOR), a message followed by its own little-endian CRC has CRC 0.
        let data = [UInt8](try FITEncoder.encodeActivity(Self.runningWorkout()))
        XCTAssertEqual(FITTestDecoder.bitwiseCRC16(data), 0)
    }

    // MARK: - Helpers

    private func degrees(_ semicircles: Int32?) -> Double {
        Double(semicircles ?? 0) * 180.0 / 2_147_483_648.0
    }

    private func altitude(_ stored: UInt64?) -> Double {
        Double(stored ?? 0) / 5.0 - 500.0
    }
}
