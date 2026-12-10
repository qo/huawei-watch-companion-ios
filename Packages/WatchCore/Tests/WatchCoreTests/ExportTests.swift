import Foundation
import XCTest
@testable import WatchCore

final class ExportTests: XCTestCase {
    // Fixed device key so golden output does not depend on hashing details.
    static let device = DeviceRef(model: "HUAWEI WATCH GT 7", firmware: "6.1.0.125", deviceKey: "0123456789abcdef")
    /// 2023-11-14T22:13:20Z
    static let base: Int64 = 1_700_000_000_000

    static func at(_ offsetMs: Int64) -> Date { Date(timeIntervalSince1970: Double(base + offsetMs) / 1000) }

    // Expected timestamps for the offsets used below.
    static let T0 = "2023-11-14T22:13:20.000Z"
    static let T1 = "2023-11-14T22:13:21.000Z"
    static let T2 = "2023-11-14T22:13:22.000Z"
    static let T3 = "2023-11-14T22:13:23.000Z"
    static let T4 = "2023-11-14T22:13:30.000Z"

    // MARK: UTC timestamps

    func testUTCTimestampKnownValues() {
        XCTAssertEqual(UTCTimestamp.string(milliseconds: 0), "1970-01-01T00:00:00.000Z")
        XCTAssertEqual(UTCTimestamp.string(milliseconds: 1_700_000_000_123), "2023-11-14T22:13:20.123Z")
        XCTAssertEqual(UTCTimestamp.string(milliseconds: -1), "1969-12-31T23:59:59.999Z")
        // 2024-02-29 (leap day), 1704067200 = 2024-01-01T00:00:00Z
        XCTAssertEqual(UTCTimestamp.string(milliseconds: 1_709_164_800_000), "2024-02-29T00:00:00.000Z")
        // FIT epoch 1989-12-31T00:00:00Z
        XCTAssertEqual(UTCTimestamp.string(milliseconds: FITEncoder.fitEpochUnixSeconds * 1000), "1989-12-31T00:00:00.000Z")
        XCTAssertEqual(UTCTimestamp.string(Date(timeIntervalSince1970: 1_700_000_000.5)), "2023-11-14T22:13:20.500Z")
    }

    // MARK: JSON

    func testJSONGoldenStructure() throws {
        let sample = HealthSample(kind: .heartRate, start: Self.at(0), value: 60.5, origin: "fitness.motion", device: Self.device)
        let session = SleepSession(start: Self.at(0), end: Self.at(1000),
                                   segments: [SleepSegment(stage: .deep, start: Self.at(0), end: Self.at(1000))],
                                   origin: "file.sleep_state", device: Self.device)
        let data = try JSONExporter.export(ExportBundle(device: Self.device, samples: [sample], sleep: [session]))
        let expected = """
        {"device":{"deviceKey":"0123456789abcdef","firmware":"6.1.0.125","model":"HUAWEI WATCH GT 7"},\
        "format":"watchcore-export",\
        "samples":[{"end":"\(Self.T0)","kind":"heartRate","origin":"fitness.motion","start":"\(Self.T0)",\
        "syncID":"\(sample.syncID)","unit":"count/min","value":60.5}],\
        "sleep":[{"end":"\(Self.T1)","isNap":false,"origin":"file.sleep_state",\
        "segments":[{"end":"\(Self.T1)","stage":"deep","start":"\(Self.T0)"}],\
        "start":"\(Self.T0)","syncID":"\(session.syncID)"}],\
        "version":1,"workouts":[]}
        """
        XCTAssertEqual(String(decoding: data, as: UTF8.self), expected)
    }

    func testJSONIsDeterministicRegardlessOfInputOrder() throws {
        let samples = (0..<20).map { i in
            HealthSample(kind: i % 2 == 0 ? .steps : .heartRate, start: Self.at(Int64(i) * 500), value: Double(i),
                         origin: "test", device: Self.device)
        }
        let forward = try JSONExporter.export(ExportBundle(device: Self.device, samples: samples))
        let shuffled = try JSONExporter.export(ExportBundle(device: Self.device, samples: samples.reversed()))
        XCTAssertEqual(forward, shuffled)
    }

    func testJSONOmitsUnreportedOptionals() throws {
        let workout = WorkoutRecord(watchWorkoutId: 7, huaweiSportType: 1, activity: .walking, start: Self.at(0),
                                    end: Self.at(60_000), origin: "p2p.workout", device: Self.device)
        let data = try JSONExporter.export(ExportBundle(device: Self.device, workouts: [workout]))
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("null"), "unreported values must be omitted, not written as null")
        XCTAssertFalse(text.contains("steps"))
        XCTAssertFalse(text.contains("distanceMeters"))
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let workouts = object?["workouts"] as? [[String: Any]]
        XCTAssertEqual(workouts?.first?["activity"] as? String, "walking")
        XCTAssertEqual(workouts?.first?["watchWorkoutId"] as? Int, 7)
    }

    func testJSONRejectsNonFiniteValues() {
        let bad = HealthSample(kind: .heartRate, start: Self.at(0), value: .nan, origin: "x", device: Self.device)
        XCTAssertThrowsError(try JSONExporter.export(ExportBundle(device: Self.device, samples: [bad])))
    }

    // MARK: CSV

    func testCSVSamplesGoldenWithRFC4180Quoting() throws {
        let hr = HealthSample(kind: .heartRate, start: Self.at(0), value: 60.5, origin: "fitness, motion", device: Self.device)
        let steps = HealthSample(kind: .steps, start: Self.at(1000), end: Self.at(2000), value: 12, origin: "say \"hi\"",
                                 device: Self.device)
        let csv = try CSVExporter.samples(ExportBundle(device: Self.device, samples: [hr, steps]))
        let expected = "kind,start,end,value,unit,origin,sync_id\r\n"
            + "heartRate,\(Self.T0),\(Self.T0),60.5,count/min,\"fitness, motion\",\(hr.syncID)\r\n"
            + "steps,\(Self.T1),\(Self.T2),12,count,\"say \"\"hi\"\"\",\(steps.syncID)\r\n"
        XCTAssertEqual(csv, expected)
    }

    func testCSVSleepSegmentsGolden() {
        let session = SleepSession(start: Self.at(0), end: Self.at(2000),
                                   segments: [SleepSegment(stage: .light, start: Self.at(0), end: Self.at(1000)),
                                              SleepSegment(stage: .rem, start: Self.at(1000), end: Self.at(2000))],
                                   score: 82, origin: "file.sleep_state", device: Self.device)
        let csv = CSVExporter.sleepSegments(ExportBundle(device: Self.device, sleep: [session]))
        let expected = "session_sync_id,session_start,session_end,is_nap,score,stage,segment_start,segment_end\r\n"
            + "\(session.syncID),\(Self.T0),\(Self.T2),false,82,light,\(Self.T0),\(Self.T1)\r\n"
            + "\(session.syncID),\(Self.T0),\(Self.T2),false,82,rem,\(Self.T1),\(Self.T2)\r\n"
        XCTAssertEqual(csv, expected)
    }

    func testCSVWorkoutsSummaryGoldenLeavesUnreportedEmpty() throws {
        let workout = WorkoutRecord(watchWorkoutId: 3, huaweiSportType: 1, activity: .running, start: Self.at(0),
                                    end: Self.at(600_000), activeDuration: 540, distanceMeters: 1500.25,
                                    averageHeartRate: 130, origin: "p2p.workout", device: Self.device)
        let csv = try CSVExporter.workouts(ExportBundle(device: Self.device, workouts: [workout]))
        let expected = "sync_id,start,end,activity,huawei_sport_type,watch_workout_id,active_duration_s,distance_m,"
            + "active_energy_kcal,steps,average_heart_rate,max_heart_rate,vo2_max,total_ascent_m,total_descent_m,origin\r\n"
            + "\(workout.syncID),\(Self.T0),2023-11-14T22:23:20.000Z,running,1,3,540,1500.25,,,130,,,,,p2p.workout\r\n"
        XCTAssertEqual(csv, expected)
    }

    func testRFC4180FieldQuoting() {
        XCTAssertEqual(CSVExporter.field("plain"), "plain")
        XCTAssertEqual(CSVExporter.field("a,b"), "\"a,b\"")
        XCTAssertEqual(CSVExporter.field("say \"x\""), "\"say \"\"x\"\"\"")
        XCTAssertEqual(CSVExporter.field("line\nbreak"), "\"line\nbreak\"")
        XCTAssertEqual(CSVExporter.field("cr\rlf"), "\"cr\rlf\"")
        XCTAssertEqual(CSVExporter.field(""), "")
    }

    // MARK: GPX

    func testGPXGoldenWithHeartRateMatchingRule() throws {
        let hr0 = HealthSample(kind: .heartRate, start: Self.at(0), value: 120, origin: "fitness.motion", device: Self.device)
        let hr1 = HealthSample(kind: .heartRate, start: Self.at(3500), value: 150, origin: "fitness.motion", device: Self.device)
        let route = [
            RoutePoint(time: Self.at(0), latitude: 37.7749, longitude: -122.4194, altitude: 16),
            RoutePoint(time: Self.at(1000), latitude: 37.77505, longitude: -122.41905),
            RoutePoint(time: Self.at(2000), latitude: 37.7752, longitude: -122.4185, altitude: 18.5),
            RoutePoint(time: Self.at(3000), latitude: 37.7755, longitude: -122.418),
            RoutePoint(time: Self.at(10_000), latitude: 37.7758, longitude: -122.4175),
            RoutePoint(time: nil, latitude: 37.776, longitude: -122.418),
        ]
        let workout = WorkoutRecord(watchWorkoutId: 1, huaweiSportType: 1, activity: .running, start: Self.at(0),
                                    end: Self.at(10_000), samples: [hr0, hr1], route: route, origin: "p2p.workout",
                                    device: Self.device)
        let gpx = try XCTUnwrap(try GPXExporter.export(workout))
        let expected = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="WatchCore" xmlns="http://www.topografix.com/GPX/1/1" \
        xmlns:gpxtpx="http://www.garmin.com/xmlschemas/TrackPointExtension/v1" \
        xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" \
        xsi:schemaLocation="http://www.topografix.com/GPX/1/1 http://www.topografix.com/GPX/1/1/gpx.xsd \
        http://www.garmin.com/xmlschemas/TrackPointExtension/v1 \
        http://www.garmin.com/xmlschemas/TrackPointExtensionv1.xsd">
          <metadata><time>\(Self.T0)</time></metadata>
          <trk>
            <name>running \(Self.T0)</name>
            <trkseg>
              <trkpt lat="37.7749" lon="-122.4194"><ele>16.0</ele><time>\(Self.T0)</time><extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>120</gpxtpx:hr></gpxtpx:TrackPointExtension></extensions></trkpt>
              <trkpt lat="37.77505" lon="-122.41905"><time>\(Self.T1)</time><extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>120</gpxtpx:hr></gpxtpx:TrackPointExtension></extensions></trkpt>
              <trkpt lat="37.7752" lon="-122.4185"><ele>18.5</ele><time>\(Self.T2)</time><extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>150</gpxtpx:hr></gpxtpx:TrackPointExtension></extensions></trkpt>
              <trkpt lat="37.7755" lon="-122.418"><time>\(Self.T3)</time><extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>150</gpxtpx:hr></gpxtpx:TrackPointExtension></extensions></trkpt>
              <trkpt lat="37.7758" lon="-122.4175"><time>\(Self.T4)</time></trkpt>
              <trkpt lat="37.776" lon="-122.418"></trkpt>
            </trkseg>
          </trk>
        </gpx>

        """
        XCTAssertEqual(gpx, expected)
    }

    func testGPXHeartRateMatchingIsNearestWithinToleranceOnly() {
        let hr = [HealthSample(kind: .heartRate, start: Self.at(0), value: 100, origin: "o", device: Self.device),
                  HealthSample(kind: .heartRate, start: Self.at(5000), value: 130, origin: "o", device: Self.device)]
        let sorted = hr.sorted { $0.start < $1.start }
        XCTAssertEqual(GPXExporter.matchedHeartRate(at: Self.base + 2000, in: sorted), 100, "exactly 2 s is inside the tolerance")
        XCTAssertNil(GPXExporter.matchedHeartRate(at: Self.base + 2001, in: sorted), "2.001 s from both samples is outside")
        XCTAssertNil(GPXExporter.matchedHeartRate(at: Self.base + 2800, in: sorted), "no sample within 2 s")
        XCTAssertEqual(GPXExporter.matchedHeartRate(at: Self.base + 3000, in: sorted), 130, "2 s before the 5 s sample")
        XCTAssertEqual(GPXExporter.matchedHeartRate(at: Self.base + 4500, in: sorted), 130)
    }

    func testGPXWithoutRouteIsNil() throws {
        let workout = WorkoutRecord(watchWorkoutId: 2, huaweiSportType: 1, activity: .treadmill, start: Self.at(0),
                                    end: Self.at(1000), origin: "o", device: Self.device)
        XCTAssertNil(try GPXExporter.export(workout))
    }

    func testGPXRejectsOutOfRangeCoordinates() {
        let workout = WorkoutRecord(watchWorkoutId: 2, huaweiSportType: 1, activity: .running, start: Self.at(0),
                                    end: Self.at(1000), route: [RoutePoint(time: Self.at(0), latitude: 91, longitude: 0)],
                                    origin: "o", device: Self.device)
        XCTAssertThrowsError(try GPXExporter.export(workout))
    }
}
