import XCTest
@testable import WatchCore

/// Synthetic "_gps.bin" and "_pdr.bin" files built to the layout in HuaweiGpsParser.java and HuaweiPdrParser.java
/// (little-endian, 32-byte header skipped). No real capture is used.
final class GPSTrackTests: XCTestCase {

    private let degToRad = 0.017453292519943
    private let earthRadius = 6378245.0

    private func le(_ v: Int32) -> [UInt8] { Bytes.littleEndian(v) }
    private func le(_ v: Int16) -> [UInt8] { Bytes.littleEndian(v) }
    private func le(_ v: UInt16) -> [UInt8] { Bytes.littleEndian(v) }
    private func le(_ v: Double) -> [UInt8] { Bytes.littleEndian(v.bitPattern) }
    private func le(_ v: Float) -> [UInt8] { Bytes.littleEndian(v.bitPattern) }

    /// Header (32 zero bytes), file type, timestamp, start longitude and latitude (degrees), padding to `pad`.
    private func gpsHeader(fileType: UInt8, timestamp: Int32, lon: Double, lat: Double, altitude: Double? = nil,
                           padTo: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 0x20)
        out.append(fileType)
        out += le(timestamp)
        out += le(lon)
        out += le(lat)
        if let altitude { out += le(altitude) }
        out += [UInt8](repeating: 0, count: padTo - out.count)
        return out
    }

    /// 15-byte record (19 with altitude): time delta, unknown, lon delta (m), lat delta (m), 2 unknown, pause.
    private func gpsRecord(delta: Int16, lonDelta: Float, latDelta: Float, pause: UInt8, altitude: Int16? = nil) -> [UInt8] {
        var out = le(delta) + [0, 0] + le(lonDelta) + le(latDelta) + [0, 0, pause]
        if let altitude { out += le(altitude) + [0, 0] }
        return out
    }

    // MARK: GPS

    func testGpsDecodesDeltasAndPauseFlag() throws {
        // Non-altitude file: 62-byte fixed header. Three records plus one padding byte, so the record loop decodes all.
        var file = gpsHeader(fileType: 0x00, timestamp: 1_800_000_000, lon: 8.5, lat: 47.0, padTo: 62)
        file += gpsRecord(delta: 5, lonDelta: 0, latDelta: 0, pause: 0)
        file += gpsRecord(delta: 5, lonDelta: 10, latDelta: 5, pause: 1)
        file += gpsRecord(delta: 7, lonDelta: 20, latDelta: 10, pause: 0)
        file += [0x00]

        let points = try HuaweiGpsTrack.parse(file)
        XCTAssertEqual(points.map(\.timestamp), [1_800_000_005, 1_800_000_010, 1_800_000_017])
        XCTAssertEqual(points.map(\.pause), [false, true, false])
        XCTAssertTrue(points.allSatisfy { $0.altitude == nil })

        // Start latitude is about 47 degrees. Cumulative latitude deltas are 0, 5 and 15 m (lat deltas 0, 5, 10),
        // so consecutive points differ by 5 m and then 10 m, each about 4.486e-5 degrees per metre-group.
        XCTAssertEqual(points[0].latitude, 47.0, accuracy: 1e-3)
        let metersPerDegreeLat = earthRadius * degToRad            // m per degree, same R as Gadgetbridge
        XCTAssertEqual(points[1].latitude - points[0].latitude, 5 / metersPerDegreeLat, accuracy: 1e-9)
        XCTAssertEqual(points[2].latitude - points[1].latitude, 10 / metersPerDegreeLat, accuracy: 1e-9)
    }

    func testGpsLastRecordIsDroppedWithoutTrailingBytesAsInGadgetbridge() throws {
        // Gadgetbridge loops while remaining > recordSize: exactly three records decode only two. Kept on purpose.
        var file = gpsHeader(fileType: 0x00, timestamp: 1_800_000_000, lon: 8.5, lat: 47.0, padTo: 62)
        for i in 0..<3 { file += gpsRecord(delta: 5, lonDelta: Float(i), latDelta: 0, pause: 0) }
        XCTAssertEqual(try HuaweiGpsTrack.parse(file).count, 2)
    }

    func testGpsAltitudeFileUsesNineteenByteRecords() throws {
        var file = gpsHeader(fileType: 0x03, timestamp: 1_800_000_000, lon: 8.5, lat: 47.0, altitude: 420.0, padTo: 70)
        file += gpsRecord(delta: 1, lonDelta: 0, latDelta: 0, pause: 0, altitude: 412)
        file += gpsRecord(delta: 1, lonDelta: 1, latDelta: 1, pause: 0, altitude: -3)
        file += gpsRecord(delta: 1, lonDelta: 2, latDelta: 2, pause: 0, altitude: 99)
        file += [0x00]

        let points = try HuaweiGpsTrack.parse(file)
        XCTAssertEqual(points.count, 3)
        XCTAssertEqual(points.map { $0.altitude }, [412, -3, 99])
    }

    func testGpsEmptyFileYieldsNoPoints() throws {
        XCTAssertEqual(try HuaweiGpsTrack.parse([]), [])
    }

    func testGpsTruncatedHeaderThrows() {
        XCTAssertThrowsError(try HuaweiGpsTrack.parse([UInt8](repeating: 0, count: 20)))
    }

    func testGpsRoutePointsKeepSecondsAndAltitudeAsOptional() throws {
        var file = gpsHeader(fileType: 0x00, timestamp: 1_800_000_000, lon: 8.5, lat: 47.0, padTo: 62)
        for _ in 0..<2 { file += gpsRecord(delta: 60, lonDelta: 0, latDelta: 0, pause: 0) }
        file += [0x00]
        let route = HuaweiGpsTrack.routePoints(try HuaweiGpsTrack.parse(file))
        XCTAssertEqual(route.count, 2)
        XCTAssertEqual(route[0].time, Date(timeIntervalSince1970: 1_800_000_060))
        XCTAssertEqual(route[1].time, Date(timeIntervalSince1970: 1_800_000_120))
        XCTAssertNil(route[0].altitude)
    }

    func testTrajectoryFileNames() {
        XCTAssertEqual(HuaweiWorkoutFiles.gpsFileName(workoutNumber: 7), "7_gps.bin")
        XCTAssertEqual(HuaweiWorkoutFiles.pdrFileName(workoutNumber: 7), "7_pdr.bin")
    }

    // MARK: PDR

    private func pdrRecord(delta: Int16, yaw: UInt16, distance: UInt8, quality: UInt8) -> [UInt8] {
        le(delta) + le(yaw) + [distance, quality]
    }

    func testPdrAccumulatesRelativePositions() throws {
        // Yaw 9000 = 90 degrees, 10 dm = 1 m east-north step; then yaw 0 with 20 dm; then a padding byte.
        var file = [UInt8](repeating: 0, count: 0x20) + le(Int32(1_800_000_000)) + [0x00, 0x00]
        file += pdrRecord(delta: 2, yaw: 9000, distance: 10, quality: 3)
        file += pdrRecord(delta: 2, yaw: 0, distance: 20, quality: 4)
        file += pdrRecord(delta: 2, yaw: 0, distance: 0, quality: 4)
        file += [0x00]

        let points = try HuaweiPdrTrack.parse(file)
        XCTAssertEqual(points.map(\.timestamp), [1_800_000_002, 1_800_000_004, 1_800_000_006])
        XCTAssertEqual(points[0].x, 0, accuracy: 1e-9)
        XCTAssertEqual(points[0].y, 1, accuracy: 1e-9)
        XCTAssertEqual(points[1].x, 2, accuracy: 1e-9)
        XCTAssertEqual(points[1].y, 1, accuracy: 1e-9)
        XCTAssertEqual(points[1].distance, 2, accuracy: 1e-12)
        XCTAssertEqual(points[1].quality, 4)
    }
}
