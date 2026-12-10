import Foundation

/// FIT activity file (Garmin FIT protocol 2.0) for one workout: file_id, optional device_info, record, lap, session and
/// activity messages. Only fields the watch actually reported are written; a field is never zero-filled.
///
/// Layout: 14-byte header (with header CRC) | data records | 2-byte file CRC. Timestamps are FIT seconds (since
/// 1989-12-31T00:00:00Z, sub-second part truncated). Positions are semicircles.
///
/// Record rule (same as GPX): record messages are built from route points that have a time. Heart-rate and distance
/// readings attach to the nearest such point within ±2 s (no interpolation); readings that match no point become their
/// own record. Route points without a time cannot be placed and are not written.
public enum FITEncoder {
    public struct Options: Sendable, Equatable {
        /// Write a device_info message (device index 0, manufacturer "development"). On by default.
        public var includeDeviceInfo: Bool
        public init(includeDeviceInfo: Bool = true) { self.includeDeviceInfo = includeDeviceInfo }
    }

    /// 1989-12-31T00:00:00Z as Unix seconds.
    public static let fitEpochUnixSeconds: Int64 = 631_065_600
    public static let protocolVersion: UInt8 = 0x20   // 2.0
    public static let profileVersion: UInt16 = 2132    // 21.32
    public static let matchToleranceMilliseconds: Int64 = 2_000

    public static func encodeActivity(_ workout: WorkoutRecord, options: Options = Options()) throws -> Data {
        var writer = FITMessageWriter()
        let startFit = try fitSeconds(ms: workout.start.utcMilliseconds)
        let endFit = try fitSeconds(ms: workout.end.utcMilliseconds)
        let elapsedMs = workout.end.utcMilliseconds - workout.start.utcMilliseconds
        guard elapsedMs >= 0, elapsedMs <= Int64(UInt32.max) else {
            throw ExportError.outOfRange("workout duration")
        }
        let sport = sportCodes(for: workout.activity)

        // file_id: type 4 = activity; manufacturer 255 = development (no vendor claimed, no serial number)
        writer.write(local: LocalType.fileId, global: FITMesg.fileId, fields: [
            .enumeration(0, 4),
            .uint16(1, 255),
            .uint16(2, 0),
            .uint32(4, startFit),
        ])
        if options.includeDeviceInfo {
            writer.write(local: LocalType.deviceInfo, global: FITMesg.deviceInfo, fields: [
                .uint8(0, 0),
                .uint16(2, 255),
                .uint16(4, 0),
            ])
        }

        for point in try timedPoints(for: workout) {
            var fields: [FITField] = [.uint32(253, try fitSeconds(ms: point.ms))]
            if let lat = point.latitude, let lon = point.longitude {
                fields.append(.sint32(0, try semicircles(lat, limit: 90)))
                fields.append(.sint32(1, try semicircles(lon, limit: 180)))
            }
            if let alt = point.altitude {
                fields.append(.uint16(2, try encodedAltitude(alt)))
            }
            if let hr = point.heartRate {
                fields.append(.uint8(3, hr))
            }
            if let distance = point.distanceCentimeters {
                fields.append(.uint32(5, distance))
            }
            writer.write(local: LocalType.record, global: FITMesg.record, fields: fields)
        }

        let timerMs = workout.activeDuration.map { Int64(($0 * 1000).rounded()) } ?? elapsedMs
        guard timerMs >= 0, timerMs <= Int64(UInt32.max) else { throw ExportError.outOfRange("workout active duration") }

        var lap: [FITField] = [
            .uint32(253, endFit),
            .enumeration(0, 9),                 // event: lap
            .enumeration(1, 1),                 // event_type: stop
            .uint32(2, startFit),               // start_time
            .uint32(7, UInt32(elapsedMs)),      // total_elapsed_time, scale 1000 (ms)
            .uint32(8, UInt32(timerMs)),        // total_timer_time, scale 1000 (ms)
            .uint16(254, 0),                    // message_index
            .enumeration(25, sport.sport),
        ]
        var session: [FITField] = [
            .uint32(253, endFit),
            .enumeration(0, 8),                 // event: session
            .enumeration(1, 1),                 // event_type: stop
            .uint32(2, startFit),
            .enumeration(5, sport.sport),
            .enumeration(6, sport.subSport),
            .uint32(7, UInt32(elapsedMs)),
            .uint32(8, UInt32(timerMs)),
            .uint16(254, 0),
            .uint16(25, 0),                     // first_lap_index
            .uint16(26, 1),                     // num_laps
        ]
        if let distance = workout.distanceMeters {
            let cm = try centimeters(distance, "workout distance")
            lap.append(.uint32(9, cm))
            session.append(.uint32(9, cm))
        }
        if let kcal = workout.activeEnergyKcal {
            session.append(.uint16(11, try uint16(kcal.rounded(), "workout energy")))
        }
        if let avg = validBPM(workout.averageHeartRate) {
            session.append(.uint8(16, avg))
        }
        if let max = validBPM(workout.maxHeartRate) {
            session.append(.uint8(17, max))
        }
        if let ascent = workout.totalAscentMeters {
            session.append(.uint16(22, try uint16(ascent.rounded(), "workout ascent")))
        }
        if let descent = workout.totalDescentMeters {
            session.append(.uint16(23, try uint16(descent.rounded(), "workout descent")))
        }
        writer.write(local: LocalType.lap, global: FITMesg.lap, fields: lap)
        writer.write(local: LocalType.session, global: FITMesg.session, fields: session)

        // activity: type 0 = manual, event 26 = activity, event_type 1 = stop
        writer.write(local: LocalType.activity, global: FITMesg.activity, fields: [
            .uint32(253, endFit),
            .uint16(0, 1),                      // num_sessions
            .enumeration(1, 0),
            .enumeration(2, 26),
            .enumeration(3, 1),
        ])

        return frame(body: writer.body)
    }

    /// Activity kind to FIT (sport, sub_sport). Unlisted sub-sports use 0 (generic).
    public static func sportCodes(for activity: ActivityKind) -> (sport: UInt8, subSport: UInt8) {
        switch activity {
        case .running: return (1, 0)
        case .treadmill: return (1, 1)
        case .walking: return (11, 0)
        case .cycling: return (2, 0)
        case .indoorCycling: return (2, 6)
        case .hiking: return (17, 0)
        case .swimmingPool: return (5, 17)
        case .swimmingOpenWater: return (5, 18)
        case .rowing: return (15, 0)
        case .indoorRowing: return (15, 14)
        case .elliptical: return (4, 15)
        case .strength: return (10, 20)
        case .yoga, .crossTraining: return (10, 0)
        case .climbing: return (31, 0)
        case .skiing: return (13, 0)
        case .other: return (0, 0)
        }
    }

    // MARK: - Header and framing

    private static func frame(body: [UInt8]) -> Data {
        var header: [UInt8] = [14, protocolVersion]
        header += littleEndian(profileVersion)
        header += littleEndian(UInt32(body.count))
        header += Array(".FIT".utf8)
        header += littleEndian(FITCRC.checksum(header))   // header CRC over the first 12 bytes
        var file = header + body
        file += littleEndian(FITCRC.checksum(file))        // file CRC over everything before it
        return Data(file)
    }

    // MARK: - Points

    private struct TimedPoint {
        var ms: Int64
        var latitude: Double?
        var longitude: Double?
        var altitude: Double?
        var heartRate: UInt8?
        var distanceCentimeters: UInt32?
    }

    /// Route anchors (points with a time) with heart-rate and distance readings attached, plus unmatched readings.
    private static func timedPoints(for workout: WorkoutRecord) throws -> [TimedPoint] {
        var anchors: [TimedPoint] = []
        for point in workout.route {
            guard let time = point.time else { continue }
            guard point.latitude.isFinite, point.longitude.isFinite,
                  (-90...90).contains(point.latitude), (-180...180).contains(point.longitude) else {
                throw ExportError.outOfRange("route coordinate")
            }
            if let alt = point.altitude, !alt.isFinite { throw ExportError.nonFiniteValue("route altitude") }
            anchors.append(TimedPoint(ms: time.utcMilliseconds, latitude: point.latitude, longitude: point.longitude,
                                      altitude: point.altitude, heartRate: nil, distanceCentimeters: nil))
        }
        anchors = anchors.enumerated().sorted { ($0.element.ms, $0.offset) < ($1.element.ms, $1.offset) }.map(\.element)

        let readings = workout.samples.sorted { ($0.start.utcMilliseconds, $0.syncID) < ($1.start.utcMilliseconds, $1.syncID) }
        var standalone: [TimedPoint] = []
        for sample in readings where sample.kind == .heartRate || sample.kind == .distance {
            let ms = sample.start.utcMilliseconds
            var hr: UInt8?
            var distance: UInt32?
            if sample.kind == .heartRate {
                guard let bpm = validBPM(sample.value) else { continue }   // protocol-invalid reading: no record
                hr = bpm
            } else {
                guard sample.value.isFinite, sample.value >= 0 else { continue }
                distance = try centimeters(sample.value, "distance sample")
            }
            if let index = nearestAnchor(ms: ms, in: anchors),
               (hr == nil || anchors[index].heartRate == nil),
               (distance == nil || anchors[index].distanceCentimeters == nil) {
                if let hr { anchors[index].heartRate = hr }
                if let distance { anchors[index].distanceCentimeters = distance }
            } else {
                standalone.append(TimedPoint(ms: ms, latitude: nil, longitude: nil, altitude: nil,
                                             heartRate: hr, distanceCentimeters: distance))
            }
        }
        return (anchors + standalone).enumerated().sorted { ($0.element.ms, $0.offset) < ($1.element.ms, $1.offset) }
            .map(\.element)
    }

    /// Index of the anchor nearest in time within the tolerance (ties go to the earlier anchor), or nil.
    private static func nearestAnchor(ms: Int64, in sorted: [TimedPoint]) -> Int? {
        var lo = 0
        var hi = sorted.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if sorted[mid].ms < ms { lo = mid + 1 } else { hi = mid }
        }
        var best: Int?
        var bestDelta = Int64.max
        for index in [lo - 1, lo] where sorted.indices.contains(index) {
            let delta = abs(sorted[index].ms - ms)
            if delta < bestDelta { best = index; bestDelta = delta }
        }
        guard let best, bestDelta <= matchToleranceMilliseconds else { return nil }
        return best
    }

    // MARK: - Value conversion

    /// Heart rate in bpm, or nil for values the protocol uses as "no reading" (0, 255) or that are out of range.
    private static func validBPM(_ value: Double?) -> UInt8? {
        guard let value, value.isFinite else { return nil }
        let rounded = value.rounded()
        guard (1...254).contains(Int(exactly: rounded) ?? 0) else { return nil }
        return UInt8(rounded)
    }

    static func fitSeconds(ms: Int64) throws -> UInt32 {
        let unix = Int64((Double(ms) / 1000).rounded(.down))
        let fit = unix - fitEpochUnixSeconds
        guard fit >= 0, fit < Int64(UInt32.max) else {
            throw ExportError.outOfRange("FIT timestamp \(UTCTimestamp.string(milliseconds: ms))")
        }
        return UInt32(fit)
    }

    /// Degrees to semicircles (2^31 per 180 degrees), rounded. Clamped to Int32.max - 1, because 0x7FFFFFFF is the
    /// invalid marker for sint32 fields.
    static func semicircles(_ degrees: Double, limit: Double) throws -> Int32 {
        guard degrees.isFinite, abs(degrees) <= limit else { throw ExportError.outOfRange("position") }
        let value = (degrees * 2_147_483_648.0 / 180.0).rounded()
        return Int32(max(min(value, Double(Int32.max - 1)), Double(Int32.min + 1)))
    }

    /// Altitude in meters to the FIT stored value: (m + 500) * 5, uint16.
    static func encodedAltitude(_ meters: Double) throws -> UInt16 {
        let stored = ((meters + 500) * 5).rounded()
        guard meters.isFinite, stored >= 0, stored <= Double(UInt16.max - 1) else {
            throw ExportError.outOfRange("altitude")
        }
        return UInt16(stored)
    }

    /// Meters to centimeters (distance scale 100), uint32.
    static func centimeters(_ meters: Double, _ name: String) throws -> UInt32 {
        let cm = (meters * 100).rounded()
        guard meters.isFinite, cm >= 0, cm <= Double(UInt32.max - 1) else { throw ExportError.outOfRange(name) }
        return UInt32(cm)
    }

    static func uint16(_ value: Double, _ name: String) throws -> UInt16 {
        guard value.isFinite, value >= 0, value <= Double(UInt16.max - 1) else { throw ExportError.outOfRange(name) }
        return UInt16(value)
    }

    static func littleEndian<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
        (0..<(T.bitWidth / 8)).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
    }
}

// MARK: - Profile numbers (FIT SDK profile: global message numbers as in Profile['mesg_num'])

enum FITMesg {
    static let fileId: UInt16 = 0
    static let deviceInfo: UInt16 = 23
    static let lap: UInt16 = 19
    static let record: UInt16 = 20
    static let session: UInt16 = 18
    static let activity: UInt16 = 34
}

/// Local message types (0...15) used in this file; each message kind has its own.
enum LocalType {
    static let fileId: UInt8 = 0
    static let deviceInfo: UInt8 = 1
    static let record: UInt8 = 2
    static let lap: UInt8 = 3
    static let session: UInt8 = 4
    static let activity: UInt8 = 5
}

/// One field of a data message. `bytes` is little-endian and exactly the size of `baseType`.
struct FITField: Equatable {
    let number: UInt8
    let baseType: UInt8
    let bytes: [UInt8]

    static func enumeration(_ number: UInt8, _ v: UInt8) -> FITField { FITField(number: number, baseType: 0x00, bytes: [v]) }
    static func uint8(_ number: UInt8, _ v: UInt8) -> FITField { FITField(number: number, baseType: 0x02, bytes: [v]) }
    static func uint16(_ number: UInt8, _ v: UInt16) -> FITField {
        FITField(number: number, baseType: 0x84, bytes: FITEncoder.littleEndian(v))
    }
    static func uint32(_ number: UInt8, _ v: UInt32) -> FITField {
        FITField(number: number, baseType: 0x86, bytes: FITEncoder.littleEndian(v))
    }
    static func sint32(_ number: UInt8, _ v: Int32) -> FITField {
        FITField(number: number, baseType: 0x85, bytes: FITEncoder.littleEndian(v))
    }
}

/// Writes definition and data messages. A definition is written before the first data message of a local type and
/// again whenever that local type's field list (or global message) changes.
struct FITMessageWriter {
    private(set) var body: [UInt8] = []
    private var defined: [UInt8: (global: UInt16, fields: [FITField])] = [:]

    mutating func write(local: UInt8, global: UInt16, fields: [FITField]) {
        precondition(local < 16)
        let signature = fields.map { FITField(number: $0.number, baseType: $0.baseType, bytes: []) }
        if let current = defined[local], current.global == global, current.fields == signature {
            // same layout, no definition needed
        } else {
            body.append(0x40 | local)            // definition record header
            body.append(0x00)                    // reserved
            body.append(0x00)                    // architecture: little-endian
            body += FITEncoder.littleEndian(global)
            body.append(UInt8(fields.count))
            for field in fields {
                body += [field.number, UInt8(field.bytes.count), field.baseType]
            }
            defined[local] = (global, signature)
        }
        body.append(local)                       // data record header (bit 6 clear)
        for field in fields {
            body += field.bytes
        }
    }
}

/// FIT CRC-16 (FIT SDK `FitCRC_Get16`): nibble-table form of the reflected CRC-16 with polynomial 0xA001.
enum FITCRC {
    private static let table: [UInt16] = [
        0x0000, 0xCC01, 0xD801, 0x1400, 0xF001, 0x3C00, 0x2800, 0xE401,
        0xA001, 0x6C00, 0x7800, 0xB401, 0x5000, 0x9C01, 0x8801, 0x4400,
    ]

    static func update(_ crc: UInt16, _ byte: UInt8) -> UInt16 {
        var c = crc
        var tmp = table[Int(c & 0xF)]
        c = (c >> 4) & 0x0FFF
        c = c ^ tmp ^ table[Int(byte & 0xF)]
        tmp = table[Int(c & 0xF)]
        c = (c >> 4) & 0x0FFF
        c = c ^ tmp ^ table[Int((byte >> 4) & 0xF)]
        return c
    }

    static func checksum<S: Sequence>(_ bytes: S, seed: UInt16 = 0) -> UInt16 where S.Element == UInt8 {
        bytes.reduce(seed) { update($0, $1) }
    }
}
