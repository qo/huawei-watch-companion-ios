import Foundation

// Workout service 0x17 response parsers (Gadgetbridge devices/huawei/packets/Workout.java, AGPL-3.0).
// Every response is built from the decrypted packet body (TLV). A root tag 0x7F carries a watch error code: the
// parser then returns `error` set and no payload. Required tags throw when absent, as in Java. Raw sentinel
// values (-1, 0xFF) are kept here exactly as the watch sent them; WorkoutRecord building drops them.

// MARK: - Workout count (0x07)

public struct HuaweiWorkoutCountResponse: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public var workoutNumber: Int
        public var dataCount: Int
        public var paceCount: Int
        public var segmentsCount: Int
        public var spO2Count: Int
        public var sectionsCount: Int
        /// 1 when trajectory files (<n>_gps.bin and/or <n>_pdr.bin) exist for this workout
        public var trajectoriesData: Int
        public var divingData: Int
    }

    public var error: Int?
    public var count: Int
    public var workouts: [Entry]

    public init(body: [UInt8]) throws {
        let tlv = try WireTLV(parsing: body)
        if let code = try tlv.jAsInteger(0x7F) {
            error = code
            count = 0
            workouts = []
            return
        }
        error = nil
        let container = try tlv.jRequiredObject(0x81)
        count = Int(try needTag(container.jShort(0x02), 0x02))
        var entries: [Entry] = []
        if count != 0 {
            for sub in try container.allNested(0x85) {
                let number = Int(try needTag(sub.jShort(0x06), 0x06))
                let dataCount = Int(try needTag(sub.jShort(0x07), 0x07))
                // Gadgetbridge #7305: some devices send an empty entry after the last workout
                if number == 0 && dataCount == 0 { continue }
                let paceCount = Int(try needTag(sub.jShort(0x08), 0x08))
                entries.append(Entry(
                    workoutNumber: number,
                    dataCount: dataCount,
                    paceCount: paceCount,
                    segmentsCount: Int(try sub.jShort(0x09) ?? 0),
                    spO2Count: Int(try sub.jShort(0x0c) ?? 0),
                    sectionsCount: Int(try sub.jShort(0x0d) ?? 0),
                    trajectoriesData: Int(try sub.jByte(0x0e) ?? 0),
                    divingData: Int(try sub.jByte(0x0f) ?? 0)
                ))
            }
        }
        workouts = entries
    }
}

// MARK: - Workout totals (0x08)

public struct HuaweiWorkoutTotals: Equatable, Sendable {
    public var error: Int?
    public var number: Int = 0
    /// Java status byte, nil when absent (stored unsigned)
    public var status: Int?
    /// Epoch seconds as the watch reports them (UTC)
    public var startTime: Int = 0
    public var endTime: Int = 0
    /// Kilocalories
    public var calories: Int?
    /// Meters
    public var distance: Int?
    public var stepCount: Int?
    public var totalTime: Int?
    /// Active seconds (tag 0x12); Gadgetbridge calls this ACTIVE_SECONDS
    public var duration: Int?
    /// Raw Huawei sport type (unsigned byte)
    public var sportType: Int?
    /// Decimeters (divide by 10 for meters)
    public var elevationGain: Int?
    public var elevationLoss: Int?
    public var maxAltitude: Int?
    public var minAltitude: Int?
    /// Heart rate peaks the watch reports (0 means none)
    public var minHeartRatePeak: Int?
    public var maxHeartRatePeak: Int?
    public var workoutLoad: Int?
    public var aerobicEffect: Int?
    public var anaerobicEffect: Int?
    public var recoveryTimeSeconds: Int?
    /// Raw MET value in the watch's fixed-point encoding (see HuaweiWorkoutRecordBuilder.vo2Max)
    public var maxMET: Int?
    public var swimType: Int?
    public var strokes: Int?
    public var avgStrokeRate: Int?
    public var poolLength: Int?
    public var laps: Int?
    public var avgSwolf: Int?
    public var runPaceZoneMin: [Int?] = []
    public var runPaceZoneMax: Int?
    public var runPaceZoneTime: [Int?] = []
    public var longestStreak: Int?
    public var tripped: Int?
    public var algType: Int?
    public var trainingPoints: Int?
    public var hrZoneType: Int?
    public var recoveryHeartRates: [UInt8]?
    /// Additional values by name: waterType, postureType (other tags are not decoded; avgDepth is a double string)
    public var additionalValues: [String: Int] = [:]

    public init(body: [UInt8]) throws {
        let tlv = try WireTLV(parsing: body)
        if let code = try tlv.jAsInteger(0x7F) {
            error = code
            return
        }
        error = nil
        let c = try tlv.jRequiredObject(0x81)
        number = Int(try needTag(c.jShort(0x02), 0x02))
        status = try c.jByte(0x03).map { Int(UInt8(bitPattern: $0)) }
        startTime = Int(try needTag(c.jInteger(0x04), 0x04))
        endTime = Int(try needTag(c.jInteger(0x05), 0x05))
        calories = try c.jInteger(0x06).map { Int($0) }
        distance = try c.jInteger(0x07).map { Int($0) }
        stepCount = try c.jInteger(0x08).map { Int($0) }
        totalTime = try c.jInteger(0x09).map { Int($0) }
        elevationGain = try c.jInteger(0x0b).map { Int($0) }
        if let hr = c.bytes(0x0c) {
            guard hr.count >= 2 else { throw WireError.truncated("heart rate peaks: \(hr.count) bytes") }
            minHeartRatePeak = Int(hr[0])
            maxHeartRatePeak = Int(hr[1])
        }
        workoutLoad = try c.jInteger(0x0d).map { Int($0) }
        aerobicEffect = try c.jInteger(0x0e).map { Int($0) }
        maxMET = try c.jInteger(0x10).map { Int($0) }
        recoveryTimeSeconds = try c.jShort(0x11).map { Int($0) }
        duration = try c.jInteger(0x12).map { Int($0) }
        sportType = try c.jByte(0x14).map { Int(UInt8(bitPattern: $0)) }
        swimType = try c.jByte(0x15).map { Int(UInt8(bitPattern: $0)) }
        strokes = try c.jShort(0x16).map { Int($0) }
        avgStrokeRate = try c.jShort(0x17).map { Int($0) }
        poolLength = try c.jShort(0x18).map { Int($0) }
        laps = try c.jShort(0x19).map { Int($0) }
        avgSwolf = try c.jShort(0x1a).map { Int($0) }
        elevationLoss = try c.jInteger(0x1b).map { Int($0) }
        maxAltitude = try c.jInteger(0x1c).map { Int($0) }
        minAltitude = try c.jInteger(0x1d).map { Int($0) }
        anaerobicEffect = try c.jByte(0x20).map { Int($0) }
        hrZoneType = try c.jByte(0x24).map { Int(UInt8(bitPattern: $0)) }
        var minZones: [Int?] = []
        for tag: UInt8 in [0x50, 0x51, 0x52, 0x53, 0x54] {
            minZones.append(try c.jShort(tag).map { Int($0) })
        }
        runPaceZoneMin = minZones
        runPaceZoneMax = try c.jShort(0x55).map { Int($0) }
        var timeZones: [Int?] = []
        for tag: UInt8 in [0x56, 0x57, 0x58, 0x59, 0x5a] {
            timeZones.append(try c.jShort(tag).map { Int($0) })
        }
        runPaceZoneTime = timeZones
        longestStreak = try c.jAsInteger(0x5b)
        tripped = try c.jAsInteger(0x5c)
        algType = try c.jByte(0x5d).map { Int(UInt8(bitPattern: $0)) }
        trainingPoints = try c.jShort(0x63).map { Int($0) }
        recoveryHeartRates = c.bytes(0x66)

        var values: [String: Int] = [:]
        for sub in try c.allNested(0xe7) {
            guard let tag = try sub.jInteger(0x68), let raw = sub.string(0x69) else { continue }
            // The watch sends these values as strings. Only the integer parameters are kept here.
            switch tag {
            case 300010027: if let v = Int(raw) { values["waterType"] = v }
            case 300010037: if let v = Int(raw) { values["postureType"] = v }
            default: break
            }
        }
        additionalValues = values
    }
}

// MARK: - Workout data (0x0a)

public struct HuaweiWorkoutDataHeader: Equatable, Sendable {
    public var workoutNumber: Int
    public var dataNumber: Int
    /// Epoch seconds of the first sample of this page
    public var timestamp: Int
    /// Seconds between samples (signed byte in the Java code, kept signed)
    public var interval: Int
    public var dataCount: Int
    public var dataLength: Int
    public var bitmap: Int
}

/// One sample of a workout data page. Absent fields are nil; present fields keep the raw watch value.
public struct HuaweiWorkoutDataSample: Equatable, Sendable {
    public var timestamp: Int
    /// Unsigned heart rate byte (0xFF and 0 mean no reading)
    public var heartRate: Int?
    public var speed: Int?
    public var stepRate: Int?
    public var swolf: Int?
    public var strokeRate: Int?
    /// Decimeters (divide by 10 for meters)
    public var altitude: Int?
    public var calories: Int?
    public var frequency: Int?
    public var cyclingPower: Int?
    public var cadence: Int?
    public var stepLength: Int?
    public var groundContactTime: Int?
    public var impact: Int?
    public var swingAngle: Int?
    public var foreFootLanding: Int?
    public var midFootLanding: Int?
    public var backFootLanding: Int?
    public var eversionAngle: Int?
    public var hangTime: Int?
    public var impactHangRate: Int?
    public var rideCadence: Int?
    public var ap: Double?
    public var vo: Double?
    public var gtb: Double?
    public var vr: Double?
    public var ceiling: Int?
    public var temp: Int?
    /// Percent (0xFF means no reading)
    public var spo2: Int?
    public var cns: Int?
    /// The inner block carried bytes this parser does not decode (Java keeps them as unknownData)
    public var hasUndecodedInnerBytes: Bool = false

    public init(timestamp: Int) {
        self.timestamp = timestamp
    }
}

public struct HuaweiWorkoutDataPage: Equatable, Sendable {
    public var error: Int?
    public var workoutNumber: Int = 0
    public var dataNumber: Int = 0
    public var header: HuaweiWorkoutDataHeader?
    public var innerBitmap: Int = 0
    public var innerDataLength: Int = 0
    public var samples: [HuaweiWorkoutDataSample] = []

    /// Java bitmapLengths; bit 6 is the inner block, whose length comes from tag 0x08 (-1 placeholder)
    private static let bitmapLengths: [Int] = [1, 2, 1, 2, 2, 4, -1, 2, 2, 2]
    private static let innerBitmapLengths: [Int] = [2, 2, 2, 1, 2, 1, 1, 1, 1, 2, 2, 1, 2, 2, 2, 2, 1, 1, 1, 2, 2, 1, 2]

    public init(body: [UInt8]) throws {
        let tlv = try WireTLV(parsing: body)
        if let code = try tlv.jAsInteger(0x7F) {
            error = code
            return
        }
        error = nil
        let c = try tlv.jRequiredObject(0x81)
        workoutNumber = Int(try needTag(c.jShort(0x02), 0x02))
        dataNumber = Int(try needTag(c.jShort(0x03), 0x03))
        let rawHeader = try c.require(0x04)
        let rawData = try c.require(0x05)
        // Inner block length and bitmap. Gadgetbridge substitutes 13 and 0x01FF for AW-series devices only; the GT 7
        // is assumed not to be one, so the values come from the tags alone (to verify on a capture).
        innerDataLength = try c.jAsInteger(0x08) ?? 0
        innerBitmap = try c.jAsInteger(0x09) ?? 0

        guard rawHeader.count == 14 else {
            throw WireError.malformed("workout data header is \(rawHeader.count) bytes, expected 14")
        }
        var hr = ByteReader(rawHeader)
        let hWorkout = Int(Int16(bitPattern: try hr.u16()))
        let hDataNumber = Int(Int16(bitPattern: try hr.u16()))
        let hTimestamp = Int(Int32(bitPattern: try hr.u32()))
        let hInterval = Int(Int8(bitPattern: try hr.u8()))
        let hDataCount = Int(Int16(bitPattern: try hr.u16()))
        let hDataLength = Int(Int8(bitPattern: try hr.u8()))
        let hBitmap = Int(Int16(bitPattern: try hr.u16()))
        let header = HuaweiWorkoutDataHeader(
            workoutNumber: hWorkout, dataNumber: hDataNumber, timestamp: hTimestamp,
            interval: hInterval, dataCount: hDataCount, dataLength: hDataLength, bitmap: hBitmap
        )
        self.header = header

        // Length checks in Java order: header count times length, then the inner block, then the bitmap
        guard header.dataCount * header.dataLength == rawData.count else {
            throw WireError.malformed("workout data length \(rawData.count) does not match header")
        }
        var calcInner = 0
        for (k, len) in Self.innerBitmapLengths.enumerated() where innerBitmap & (1 << k) != 0 {
            calcInner += len
        }
        guard calcInner <= innerDataLength else {
            throw WireError.malformed("workout inner data length incorrect")
        }
        var perSample = 0
        for (j, len) in Self.bitmapLengths.enumerated() where header.bitmap & (1 << j) != 0 {
            perSample += j == 6 ? innerDataLength : len
        }
        guard perSample * header.dataCount == rawData.count else {
            throw WireError.malformed("workout data length \(rawData.count) does not match bitmap")
        }

        var reader = ByteReader(rawData)
        var list: [HuaweiWorkoutDataSample] = []
        for i in 0..<max(0, header.dataCount) {
            var s = HuaweiWorkoutDataSample(timestamp: header.timestamp + header.interval * i)
            for j in 0..<Self.bitmapLengths.count where header.bitmap & (1 << j) != 0 {
                switch j {
                case 0: s.heartRate = Int(try reader.u8())
                case 1: s.speed = Int(try reader.i16())
                case 2: s.stepRate = Int(try reader.u8())
                case 3: s.swolf = Int(try reader.i16())
                case 4: s.strokeRate = Int(try reader.i16())
                case 5: s.altitude = Int(try reader.i32())
                case 6:
                    if innerDataLength > 0 {
                        let inner = try reader.read(innerDataLength)
                        try Self.parseInner(inner, bitmap: innerBitmap, into: &s)
                    }
                case 7: s.calories = Int(try reader.i16())
                case 8: s.frequency = Int(try reader.i16())
                default: s.cyclingPower = Int(try reader.i16())
                }
            }
            list.append(s)
        }
        samples = list
    }

    private static func parseInner(_ raw: [UInt8], bitmap: Int, into s: inout HuaweiWorkoutDataSample) throws {
        var r = ByteReader(raw)
        for k in 0..<innerBitmapLengths.count where bitmap & (1 << k) != 0 {
            switch k {
            case 0: s.cadence = Int(try r.i16())
            case 1: s.stepLength = Int(try r.i16())
            case 2: s.groundContactTime = Int(try r.i16())
            case 3: s.impact = Int(try r.i8())
            case 4: s.swingAngle = Int(try r.i16())
            case 5: s.foreFootLanding = Int(try r.i8())
            case 6: s.midFootLanding = Int(try r.i8())
            case 7: s.backFootLanding = Int(try r.i8())
            case 8: s.eversionAngle = Int(try r.i8())
            case 9: s.hangTime = Int(try r.i16())
            case 10: s.impactHangRate = Int(try r.i16())
            case 11: s.rideCadence = Int(try r.i8())
            case 12: s.ap = Double(try r.i16()) / 10.0
            case 13: s.vo = Double(try r.i16()) / 10.0
            case 14: s.gtb = Double(try r.i16()) / 100.0
            case 15: s.vr = Double(try r.i16()) / 10.0
            case 16: s.ceiling = Int(try r.i8())
            case 17: s.temp = Int(try r.i8())
            case 18: s.spo2 = Int(try r.u8())
            case 19: s.cns = Int(try r.i16())
            default: break // 20...22 are not decoded by Gadgetbridge either
            }
        }
        s.hasUndecodedInnerBytes = !r.isAtEnd
    }
}

// MARK: - Pace (0x0c)

public struct HuaweiWorkoutPaceBlock: Equatable, Sendable {
    /// Distance in the block's unit
    public var distance: Int
    /// 0 metric, 1 imperial
    public var unitType: Int
    /// Seconds per unit
    public var pace: Int
    public var pointIndex: Int
    public var correction: Int?
}

public struct HuaweiWorkoutPaceResponse: Equatable, Sendable {
    public var error: Int?
    public var workoutNumber: Int = 0
    public var paceNumber: Int = 0
    public var blocks: [HuaweiWorkoutPaceBlock] = []

    public init(body: [UInt8]) throws {
        let tlv = try WireTLV(parsing: body)
        if let code = try tlv.jAsInteger(0x7F) {
            error = code
            return
        }
        error = nil
        let c = try tlv.jRequiredObject(0x81)
        workoutNumber = Int(try needTag(c.jShort(0x02), 0x02))
        paceNumber = Int(try needTag(c.jShort(0x08), 0x08))
        var list: [HuaweiWorkoutPaceBlock] = []
        for b in try c.allNested(0x83) {
            list.append(HuaweiWorkoutPaceBlock(
                distance: Int(try needTag(b.jShort(0x04), 0x04)),
                unitType: Int(UInt8(bitPattern: try needTag(b.jByte(0x05), 0x05))),
                pace: Int(try needTag(b.jInteger(0x06), 0x06)),
                pointIndex: Int(try b.jShort(0x07) ?? 0),
                correction: try b.jShort(0x09).map { Int($0) }
            ))
        }
        blocks = list
    }
}

// MARK: - Swim segments (0x0e)

public struct HuaweiWorkoutSwimBlock: Equatable, Sendable {
    public var distance: Int
    public var unitType: Int
    public var pace: Int
    public var pointIndex: Int
    public var segment: Int?
    public var swimType: Int?
    public var strokes: Int?
    public var avgSwolf: Int?
    public var timeSeconds: Int?
}

public struct HuaweiWorkoutSwimResponse: Equatable, Sendable {
    public var error: Int?
    public var workoutNumber: Int = 0
    public var segmentNumber: Int = 0
    public var blocks: [HuaweiWorkoutSwimBlock] = []

    public init(body: [UInt8]) throws {
        let tlv = try WireTLV(parsing: body)
        if let code = try tlv.jAsInteger(0x7F) {
            error = code
            return
        }
        error = nil
        let c = try tlv.jRequiredObject(0x81)
        workoutNumber = Int(try needTag(c.jShort(0x02), 0x02))
        segmentNumber = Int(try needTag(c.jShort(0x08), 0x08))
        var list: [HuaweiWorkoutSwimBlock] = []
        for b in try c.allNested(0x83) {
            list.append(HuaweiWorkoutSwimBlock(
                distance: Int(try needTag(b.jShort(0x04), 0x04)),
                unitType: Int(UInt8(bitPattern: try needTag(b.jByte(0x05), 0x05))),
                pace: Int(try needTag(b.jInteger(0x06), 0x06)),
                pointIndex: Int(try b.jShort(0x07) ?? 0),
                segment: try b.jShort(0x09).map { Int($0) },
                swimType: try b.jByte(0x0a).map { Int(UInt8(bitPattern: $0)) },
                strokes: try b.jShort(0x0b).map { Int($0) },
                avgSwolf: try b.jShort(0x0c).map { Int($0) },
                timeSeconds: try b.jInteger(0x0d).map { Int($0) }
            ))
        }
        blocks = list
    }
}

// MARK: - SpO2 (0x14)

public struct HuaweiWorkoutSpO2Block: Equatable, Sendable {
    /// Java interval value; the time base is not documented in Gadgetbridge
    public var interval: Int?
    /// Percent as the watch reports it
    public var value: Int?
}

public struct HuaweiWorkoutSpO2Response: Equatable, Sendable {
    public var error: Int?
    public var number1: Int = 0
    public var number2: Int = 0
    public var blocks: [HuaweiWorkoutSpO2Block] = []

    public init(body: [UInt8]) throws {
        let tlv = try WireTLV(parsing: body)
        if let code = try tlv.jAsInteger(0x7F) {
            error = code
            return
        }
        error = nil
        number1 = Int(try needTag(tlv.jShort(0x01), 0x01))
        number2 = Int(try needTag(tlv.jShort(0x02), 0x02))
        let c = try tlv.jRequiredObject(0x83)
        var list: [HuaweiWorkoutSpO2Block] = []
        for b in try c.allNested(0x84) {
            list.append(HuaweiWorkoutSpO2Block(interval: try b.jAsInteger(0x05), value: try b.jAsInteger(0x06)))
        }
        blocks = list
    }
}

// MARK: - Sections (0x16)

public struct HuaweiWorkoutSectionBlock: Equatable, Sendable {
    public var num: Int?
    public var timeSeconds: Int?
    public var distance: Int?
    public var pace: Int?
    public var heartRate: Int?
    public var cadence: Int?
    public var stepLength: Int?
    public var totalRise: Int?
    public var totalDescend: Int?
    public var groundContactTime: Int?
    public var groundImpact: Int?
    public var swingAngle: Int?
    public var eversion: Int?
    public var avgCadence: Int?
    public var intervalTrainingType: Int?
    public var divingMaxDepth: Int?
    public var divingUnderwaterTime: Int?
    public var divingBreakTime: Int?
}

public struct HuaweiWorkoutSectionsResponse: Equatable, Sendable {
    public var error: Int?
    public var workoutId: Int = 0
    public var number: Int = 0
    public var blocks: [HuaweiWorkoutSectionBlock] = []

    public init(body: [UInt8]) throws {
        let tlv = try WireTLV(parsing: body)
        if let code = try tlv.jAsInteger(0x7F) {
            error = code
            return
        }
        error = nil
        workoutId = Int(try needTag(tlv.jShort(0x01), 0x01))
        number = Int(try needTag(tlv.jShort(0x02), 0x02))
        let c = try tlv.jRequiredObject(0x83)
        var list: [HuaweiWorkoutSectionBlock] = []
        for b in try c.allNested(0x84) {
            list.append(HuaweiWorkoutSectionBlock(
                num: try b.jAsInteger(0x05),
                timeSeconds: try b.jAsLong(0x06).map { Int($0) },
                distance: try b.jAsLong(0x07).map { Int($0) },
                pace: try b.jAsInteger(0x08),
                heartRate: try b.jAsInteger(0x09),
                cadence: try b.jAsInteger(0x0a),
                stepLength: try b.jAsInteger(0x0b),
                totalRise: try b.jAsLong(0x0c).map { Int($0) },
                totalDescend: try b.jAsLong(0x0d).map { Int($0) },
                groundContactTime: try b.jAsInteger(0x0e),
                groundImpact: try b.jAsInteger(0x0f),
                swingAngle: try b.jAsInteger(0x10),
                eversion: try b.jAsInteger(0x11),
                avgCadence: try b.jAsInteger(0x22),
                intervalTrainingType: try b.jAsInteger(0x23),
                divingMaxDepth: try b.jAsInteger(0x28),
                divingUnderwaterTime: try b.jAsInteger(0x29),
                divingBreakTime: try b.jAsInteger(0x2a)
            ))
        }
        blocks = list
    }
}

// MARK: - Capability (0x15)

public struct HuaweiWorkoutCapabilityResponse: Equatable, Sendable {
    /// Bit 1 of the flags: the watch reports steps with the new (0x06) data flag
    public var supportsNewSteps: Bool

    public init(body: [UInt8]) throws {
        let tlv = try WireTLV(parsing: body)
        let flags = try tlv.jAsInteger(0x01) ?? 0
        supportsNewSteps = flags & 2 == 2
    }
}
