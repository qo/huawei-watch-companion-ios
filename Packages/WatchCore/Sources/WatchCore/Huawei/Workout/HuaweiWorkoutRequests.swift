import Foundation

// Workout service 0x17 request bodies (Gadgetbridge devices/huawei/packets/Workout.java, AGPL-3.0).
// Each builder returns the command id and the TLV body the packet layer wraps. Integer widths follow the Java
// HuaweiTLV.put overloads: int -> 4 bytes, short -> 2 bytes, byte -> 1 byte, no value -> empty tag.

public enum HuaweiWorkout {
    public static let serviceId: UInt8 = 0x17

    public enum Command {
        public static let count: UInt8 = 0x07          // WorkoutCount
        public static let totals: UInt8 = 0x08         // WorkoutTotals
        public static let data: UInt8 = 0x0a           // WorkoutData (heart rate, altitude, inner sensor data)
        public static let pace: UInt8 = 0x0c           // WorkoutPace (per-km or per-mile blocks)
        public static let swimSegments: UInt8 = 0x0e   // WorkoutSwimSegments
        public static let spO2: UInt8 = 0x14           // WorkoutSpO2
        public static let capability: UInt8 = 0x15     // WorkoutCapability (new-steps flag)
        public static let sections: UInt8 = 0x16       // WorkoutSections
        public static let notifyHeartRate: UInt8 = 0x17 // NotifyHeartRate (start live HR notifications)
    }

    /// A request as the packet layer needs it: service 0x17, the command and the serialized TLV body.
    public struct Request: Equatable, Sendable {
        public let commandId: UInt8
        public let body: WireTLV

        public var serviceId: UInt8 { HuaweiWorkout.serviceId }
        public func serialized() -> [UInt8] { body.serialize() }
    }

    // MARK: Requests

    /// Workouts whose start time falls in [start, end] (epoch seconds, watch clock). Java: 0x81 { 0x03 int, 0x04 int }.
    public static func countRequest(start: Int32, end: Int32) -> Request {
        let inner = WireTLV().with(0x03, u32: UInt32(bitPattern: start)).with(0x04, u32: UInt32(bitPattern: end))
        return Request(commandId: Command.count, body: WireTLV().with(0x81, nested: inner))
    }

    /// Totals of one workout. Java: 0x81 { 0x02 short }.
    public static func totalsRequest(workoutNumber: Int16) -> Request {
        let inner = WireTLV().with(0x02, u16: UInt16(bitPattern: workoutNumber))
        return Request(commandId: Command.totals, body: WireTLV().with(0x81, nested: inner))
    }

    /// One data page of a workout. Java: 0x81 { 0x02 short, 0x03 short, [0x06 byte 1 if new steps], 0x07 empty }.
    public static func dataRequest(workoutNumber: Int16, dataNumber: Int16, newSteps: Bool) -> Request {
        var inner = WireTLV()
            .with(0x02, u16: UInt16(bitPattern: workoutNumber))
            .with(0x03, u16: UInt16(bitPattern: dataNumber))
        if newSteps {
            inner = inner.with(0x06, byte: 1)
        }
        inner = inner.with(0x07)
        return Request(commandId: Command.data, body: WireTLV().with(0x81, nested: inner))
    }

    /// One pace block. Java: 0x81 { 0x02 short, 0x08 short }.
    public static func paceRequest(workoutNumber: Int16, paceNumber: Int16) -> Request {
        let inner = WireTLV()
            .with(0x02, u16: UInt16(bitPattern: workoutNumber))
            .with(0x08, u16: UInt16(bitPattern: paceNumber))
        return Request(commandId: Command.pace, body: WireTLV().with(0x81, nested: inner))
    }

    /// One swim segment. Java: 0x81 { 0x02 short, 0x08 short }.
    public static func swimSegmentsRequest(workoutNumber: Int16, segmentNumber: Int16) -> Request {
        let inner = WireTLV()
            .with(0x02, u16: UInt16(bitPattern: workoutNumber))
            .with(0x08, u16: UInt16(bitPattern: segmentNumber))
        return Request(commandId: Command.swimSegments, body: WireTLV().with(0x81, nested: inner))
    }

    /// One SpO2 page. Java (not wrapped in 0x81): 0x01 short, 0x02 short, 0x03 empty.
    public static func spO2Request(workoutNumber: Int16, spO2Number: Int16) -> Request {
        let body = WireTLV()
            .with(0x01, u16: UInt16(bitPattern: workoutNumber))
            .with(0x02, u16: UInt16(bitPattern: spO2Number))
            .with(0x03)
        return Request(commandId: Command.spO2, body: body)
    }

    /// One sections page. Java (not wrapped in 0x81): 0x01 short, 0x02 short, 0x03 empty.
    public static func sectionsRequest(workoutNumber: Int16, additionalDataNumber: Int16) -> Request {
        let body = WireTLV()
            .with(0x01, u16: UInt16(bitPattern: workoutNumber))
            .with(0x02, u16: UInt16(bitPattern: additionalDataNumber))
            .with(0x03)
        return Request(commandId: Command.sections, body: body)
    }

    /// Asks whether the watch supports the new steps data. Java: 0x01 empty.
    public static func capabilityRequest() -> Request {
        Request(commandId: Command.capability, body: WireTLV().with(0x01))
    }

    /// Java NotifyHeartRate: 0x01 with the int value 3 (4 bytes).
    public static func notifyHeartRateRequest() -> Request {
        Request(commandId: Command.notifyHeartRate, body: WireTLV().with(0x01, u32: 3))
    }
}
