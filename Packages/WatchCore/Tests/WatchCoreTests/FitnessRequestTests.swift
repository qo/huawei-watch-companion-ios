import XCTest
@testable import WatchCore

// Expected bytes are hand-derived from Gadgetbridge's TLV layouts. Line numbers refer to the Gadgetbridge sources
// (app/src/main/java/nodomain/freeyourgadget/gadgetbridge/...). HuaweiTLV.put(int,int) and put(int,short) are
// big-endian (HuaweiTLV.java 197-203).
final class FitnessRequestTests: XCTestCase {

    func testServiceAndCommandIdentifiers() {
        // FitnessData.java: id = 0x07 (33); FitnessTotals.id 0x03 (507-508); MessageCount.stepId 0x0A /
        // sleepId 0x0C (215-217); MessageData.stepId 0x0B / sleepId 0x0D (255-257).
        XCTAssertEqual(FitnessService.id, 0x07)
        XCTAssertEqual(FitnessCommand.fitnessTotals.rawValue, 0x03)
        XCTAssertEqual(FitnessCommand.motionCount.rawValue, 0x0A)
        XCTAssertEqual(FitnessCommand.motionData.rawValue, 0x0B)
        XCTAssertEqual(FitnessCommand.sleepCount.rawValue, 0x0C)
        XCTAssertEqual(FitnessCommand.sleepData.rawValue, 0x0D)
    }

    func testCountBodyMatchesMessageCountLayout() {
        // FitnessData.java 231-234 (MessageCount.Request):
        //   put(0x81)          -> 81 00                       (empty, top level)
        //   put(0x03, start)   -> 03 04 <start, 4 bytes BE>   (top level, not nested in 0x81)
        //   put(0x04, end)     -> 04 04 <end, 4 bytes BE>
        // start = 0x01020304, end = 0x0A0B0C0D.
        XCTAssertEqual(
            FitnessRequest.countBody(start: 0x01020304, end: 0x0A0B0C0D),
            [0x81, 0x00, 0x03, 0x04, 0x01, 0x02, 0x03, 0x04, 0x04, 0x04, 0x0A, 0x0B, 0x0C, 0x0D]
        )
    }

    func testSleepCountUsesTheSameBodyLayout() {
        // GetSleepDataCountRequest.java 57-65 builds the same FitnessData.MessageCount.Request, only the command
        // (0x0C) differs, so the sleep count reuses countBody. Shape check: 81 (empty), 03 (4), 04 (4).
        let body = FitnessRequest.countBody(start: 0x01020304, end: 0x0A0B0C0D)
        XCTAssertEqual(try WireTLV(parsing: body).shape, "81:0 03:4 04:4")
    }

    func testCountBodyNegativeStartWrapsAsJavaInt() {
        // Java int -1 is 0xFFFFFFFF big-endian; the epoch values sent are positive, this only pins the encoding.
        XCTAssertEqual(
            FitnessRequest.countBody(start: -1, end: 0),
            [0x81, 0x00, 0x03, 0x04, 0xFF, 0xFF, 0xFF, 0xFF, 0x04, 0x04, 0x00, 0x00, 0x00, 0x00]
        )
    }

    func testDataBodyMatchesMessageDataLayout() throws {
        // FitnessData.java 266-269 (MessageData.Request): put(0x81, nested { put(0x02, short count) }).
        // count is a Java short, 2 bytes BE (HuaweiTLV.java 201-203). Index 3 -> nested 02 02 00 03, outer length 4.
        XCTAssertEqual(FitnessRequest.dataBody(index: 3), [0x81, 0x04, 0x02, 0x02, 0x00, 0x03])
        // Index 0x0102 pins the byte order.
        XCTAssertEqual(FitnessRequest.dataBody(index: 0x0102), [0x81, 0x04, 0x02, 0x02, 0x01, 0x02])
        // The nested value is readable back as the same index.
        let parsed = try WireTLV(parsing: FitnessRequest.dataBody(index: 3))
        XCTAssertEqual(try parsed.nested(0x81)?.uint(0x02), 3)
    }

    func testTotalsBody() {
        // FitnessData.java 510-521 (FitnessTotals.Request): put(0x01) with no value -> 01 00.
        XCTAssertEqual(FitnessRequest.totalsBody(), [0x01, 0x00])
    }

    func testPageIndicesCoverZeroToCountMinusOne() {
        // GetStepDataCountRequest.java 55-59 and GetSleepDataCountRequest.java 78-82 only page when count > 0,
        // then GetStepDataRequest.java 129 / GetSleepDataRequest.java 96 walk indices 0..<maxCount.
        XCTAssertEqual(FitnessRequest.pageIndices(count: 3), [0, 1, 2])
        XCTAssertEqual(FitnessRequest.pageIndices(count: 1), [0])
        XCTAssertEqual(FitnessRequest.pageIndices(count: 0), [])
        XCTAssertEqual(FitnessRequest.pageIndices(count: -1), [])
    }

    func testDefaultStartEpochIsYear2000() {
        // HuaweiSupportProvider.java 1699-1703: sleepStart/stepStart fall back to 946684800 (2000-01-01T00:00:00Z).
        XCTAssertEqual(FitnessRequest.defaultStartEpoch, 946_684_800)
    }
}
