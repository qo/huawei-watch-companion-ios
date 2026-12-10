import XCTest
@testable import WatchCore

/// Expected bytes are written out by hand from Gadgetbridge's Workout.java put() calls (int 4 bytes, short 2, byte 1).
final class WorkoutRequestTests: XCTestCase {

    func testCommandIdsMatchGadgetbridge() {
        XCTAssertEqual(HuaweiWorkout.serviceId, 0x17)
        XCTAssertEqual(HuaweiWorkout.Command.count, 0x07)
        XCTAssertEqual(HuaweiWorkout.Command.totals, 0x08)
        XCTAssertEqual(HuaweiWorkout.Command.data, 0x0a)
        XCTAssertEqual(HuaweiWorkout.Command.pace, 0x0c)
        XCTAssertEqual(HuaweiWorkout.Command.swimSegments, 0x0e)
        XCTAssertEqual(HuaweiWorkout.Command.spO2, 0x14)
        XCTAssertEqual(HuaweiWorkout.Command.capability, 0x15)
        XCTAssertEqual(HuaweiWorkout.Command.sections, 0x16)
        XCTAssertEqual(HuaweiWorkout.Command.notifyHeartRate, 0x17)
    }

    func testCountRequestWritesTwoIntsInsideContainer() {
        // 81 0C { 03 04 01020304 , 04 04 0A0B0C0D }
        let req = HuaweiWorkout.countRequest(start: 0x01020304, end: 0x0A0B0C0D)
        XCTAssertEqual(req.commandId, 0x07)
        XCTAssertEqual(req.serialized(), [0x81, 0x0C, 0x03, 0x04, 0x01, 0x02, 0x03, 0x04, 0x04, 0x04, 0x0A, 0x0B, 0x0C, 0x0D])
    }

    func testTotalsRequestUsesShortWorkoutNumber() {
        // 81 04 { 02 02 0007 }
        let req = HuaweiWorkout.totalsRequest(workoutNumber: 7)
        XCTAssertEqual(req.commandId, 0x08)
        XCTAssertEqual(req.serialized(), [0x81, 0x04, 0x02, 0x02, 0x00, 0x07])
    }

    func testDataRequestWithoutNewSteps() {
        // 81 0A { 02 02 0007, 03 02 0003, 07 00 }
        let req = HuaweiWorkout.dataRequest(workoutNumber: 7, dataNumber: 3, newSteps: false)
        XCTAssertEqual(req.commandId, 0x0a)
        XCTAssertEqual(req.serialized(), [0x81, 0x0A, 0x02, 0x02, 0x00, 0x07, 0x03, 0x02, 0x00, 0x03, 0x07, 0x00])
    }

    func testDataRequestWithNewStepsAddsOneByteFlag() {
        // 81 0D { 02 02 0007, 03 02 0003, 06 01 01, 07 00 }
        let req = HuaweiWorkout.dataRequest(workoutNumber: 7, dataNumber: 3, newSteps: true)
        XCTAssertEqual(req.serialized(), [0x81, 0x0D, 0x02, 0x02, 0x00, 0x07, 0x03, 0x02, 0x00, 0x03,
                                          0x06, 0x01, 0x01, 0x07, 0x00])
    }

    func testPaceAndSwimRequestsShareTheShape() {
        // 81 08 { 02 02 0007, 08 02 0002 }
        let pace = HuaweiWorkout.paceRequest(workoutNumber: 7, paceNumber: 2)
        XCTAssertEqual(pace.commandId, 0x0c)
        XCTAssertEqual(pace.serialized(), [0x81, 0x08, 0x02, 0x02, 0x00, 0x07, 0x08, 0x02, 0x00, 0x02])

        let swim = HuaweiWorkout.swimSegmentsRequest(workoutNumber: 7, segmentNumber: 2)
        XCTAssertEqual(swim.commandId, 0x0e)
        XCTAssertEqual(swim.serialized(), pace.serialized())
    }

    func testSpO2AndSectionsAreNotWrapped() {
        // no 0x81 container: 01 02 0007, 02 02 0002, 03 00
        let expected: [UInt8] = [0x01, 0x02, 0x00, 0x07, 0x02, 0x02, 0x00, 0x02, 0x03, 0x00]
        let spo2 = HuaweiWorkout.spO2Request(workoutNumber: 7, spO2Number: 2)
        XCTAssertEqual(spo2.commandId, 0x14)
        XCTAssertEqual(spo2.serialized(), expected)

        let sections = HuaweiWorkout.sectionsRequest(workoutNumber: 7, additionalDataNumber: 2)
        XCTAssertEqual(sections.commandId, 0x16)
        XCTAssertEqual(sections.serialized(), expected)
    }

    func testCapabilityAndNotifyRequests() {
        let capability = HuaweiWorkout.capabilityRequest()
        XCTAssertEqual(capability.commandId, 0x15)
        XCTAssertEqual(capability.serialized(), [0x01, 0x00])

        let notify = HuaweiWorkout.notifyHeartRateRequest()
        XCTAssertEqual(notify.commandId, 0x17)
        XCTAssertEqual(notify.serialized(), [0x01, 0x04, 0x00, 0x00, 0x00, 0x03])
    }
}
