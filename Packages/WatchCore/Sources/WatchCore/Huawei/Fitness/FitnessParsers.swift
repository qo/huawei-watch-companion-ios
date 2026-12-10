import Foundation

// Ported from Gadgetbridge (AGPL-3.0, Copyright (C) 2024 Damien Gaignon, Martin.JM):
//   devices/huawei/packets/FitnessData.java: MessageCount.Response (240-252), MessageData.StepResponse
//     (315-504, incl. parseData), FitnessTotals.Response (524-553)
//   service/devices/huawei/requests/GetStepDataRequest.java (sample construction, lines 77-118)
//   devices/huawei/HuaweiSpo2SampleProvider.java (SpO2 conversion and -1 filter, lines 58-80)
//   devices/huawei/HuaweiSampleProvider.java (per-minute start/end rows, lines 216-250)
// This file is a derivative of AGPL-3.0 source and is distributed under the same license.
//
// Deviations from Gadgetbridge, by design (contract rule 1: never fabricate):
//   - Gadgetbridge zero-fills steps/calories/distance when they are -1 (GetStepDataRequest 89-94). Here an invalid
//     value produces NO record, never 0.
//   - Heart rate 0 and 0xFF, SpO2 outside 1...100, and negative counts are dropped.
//   - A sub-container with malformed or truncated feature data is skipped whole, as Gadgetbridge does
//     (parsedData = null), and a structure-only warning is recorded.

/// Result of one MotionData page (one request index).
public struct MotionDataPage: Equatable, Sendable {
    /// The 0x81/0x02 number echoed by the watch. Gadgetbridge re-points the next request at this value when it
    /// differs from what was asked (GetStepDataRequest 65-68). Callers should do the same or stop.
    public var number: Int
    public var samples: [HealthSample]
    /// Structure-only messages (no values), safe for logs.
    public var warnings: [String]

    public init(number: Int, samples: [HealthSample], warnings: [String]) {
        self.number = number
        self.samples = samples
        self.warnings = warnings
    }
}

/// Today's totals from FitnessTotals (0x03). Deliberately NOT HealthSamples: the per-minute MotionData already
/// carries the same activity, so emitting totals as samples would double count.
/// A field is nil when no container carried a valid value for it.
public struct FitnessTotals: Equatable, Sendable {
    public var steps: Int?
    /// Raw calories (see FitnessUnits.calorieKcalPerRawUnit).
    public var calories: Int?
    public var distanceMeters: Double?

    public init(steps: Int? = nil, calories: Int? = nil, distanceMeters: Double? = nil) {
        self.steps = steps
        self.calories = calories
        self.distanceMeters = distanceMeters
    }
}

public enum FitnessParser {
    /// Count response, used for both MotionCount (0x0A) and SleepCount (0x0C).
    /// Layout (MessageCount.Response.parseTlv, line 249): getObject(0x81).getShort(0x02), a signed 16-bit value.
    /// Callers page only when the result is > 0 (`FitnessRequest.pageIndices`).
    public static func count(body: [UInt8]) throws -> Int {
        let c = try container(body)
        return signedBE(try requireWidth(c, 0x02, 2))
    }

    /// MotionData (0x0B) page.
    ///
    /// Layout (MessageData.StepResponse.parseTlv, lines 400-413):
    ///   0x81 { 0x02: short number, 0x03: int base epoch, 0x84 x N sub-containers }
    ///   sub-container 0x84 { 0x05: signed byte minute offset, 0x06: feature data }
    /// Minute epoch = base + 60 * offset (line 409). The offset is a Java signed byte, so it can be negative.
    /// Timestamps are the watch's own epoch seconds, not re-aligned.
    public static func motionData(body: [UInt8], device: DeviceRef) throws -> MotionDataPage {
        let c = try container(body)
        let number = signedBE(try requireWidth(c, 0x02, 2))
        let base = signedBE(try requireWidth(c, 0x03, 4))

        var samples: [HealthSample] = []
        var warnings: [String] = []
        for (index, raw) in c.all(0x84).enumerated() {
            guard let sub = try? WireTLV(parsing: raw),
                  let offsetBytes = exact(sub, 0x05, 1),
                  let data = sub.bytes(0x06) else {
                warnings.append("motion sub-container \(index): malformed, skipped")
                continue
            }
            let epoch = base + 60 * signedBE(offsetBytes)
            guard let features = MotionFeatures.parse(data) else {
                warnings.append("motion sub-container \(index): feature data malformed, skipped")
                continue
            }
            samples += features.records(epoch: epoch, device: device)
        }
        return MotionDataPage(number: number, samples: samples, warnings: warnings)
    }

    /// FitnessTotals (0x03) response.
    /// Layout (FitnessTotals.Response.parseTlv, lines 539-549): 0x81 { 0x83 x N { 0x05 int steps, 0x06 short
    /// calories, 0x07 int distance } }. Gadgetbridge sums the containers; a value of -1 (not a count) is ignored
    /// here rather than summed.
    public static func fitnessTotals(body: [UInt8]) throws -> FitnessTotals {
        let c = try container(body)
        var steps: Int?
        var calories: Int?
        var distance: Int?
        for raw in c.all(0x83) {
            let sub = try WireTLV(parsing: raw)
            if let v = exact(sub, 0x05, 4).map(signedBE), v >= 0 { steps = (steps ?? 0) + v }
            if let v = exact(sub, 0x06, 2).map(signedBE), v >= 0 { calories = (calories ?? 0) + v }
            if let v = exact(sub, 0x07, 4).map(signedBE), v >= 0 { distance = (distance ?? 0) + v }
        }
        return FitnessTotals(
            steps: steps,
            calories: calories,
            distanceMeters: distance.map { Double($0) * FitnessUnits.totalsDistanceMetersPerRawUnit }
        )
    }

    // MARK: helpers (shared with FitnessSleep.swift)

    static func container(_ body: [UInt8]) throws -> WireTLV {
        guard let c = try WireTLV(parsing: body).nested(0x81) else { throw WireError.missingTag(0x81) }
        return c
    }

    /// The value of `tag` only when it has exactly `width` bytes (Gadgetbridge reads fixed widths; anything else is
    /// treated as malformed rather than guessed at).
    static func exact(_ tlv: WireTLV, _ tag: UInt8, _ width: Int) -> [UInt8]? {
        guard let v = tlv.bytes(tag), v.count == width else { return nil }
        return v
    }

    static func requireWidth(_ tlv: WireTLV, _ tag: UInt8, _ width: Int) throws -> [UInt8] {
        guard let v = tlv.bytes(tag) else { throw WireError.missingTag(tag) }
        guard v.count == width else { throw WireError.malformed("tag \(tag) width \(v.count), expected \(width)") }
        return v
    }

    /// Big-endian two's complement of the value's width (Java getShort/getInteger/getByte are signed).
    static func signedBE(_ bytes: [UInt8]) -> Int {
        let u = bytes.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let shift = UInt64(64 - 8 * bytes.count)
        return Int(Int64(bitPattern: u << shift) >> Int64(shift))
    }
}

/// The decoded feature bitmap of one MotionData minute (FitnessData.StepResponse.parseData).
/// Raw values, before validity rules. Fields are nil when the watch did not send the feature.
struct MotionFeatures: Equatable {
    /// Tag 0x02 (bitmap1 bit 0x02), 2-byte signed. Gadgetbridge: steps.
    var steps: Int?
    /// Tag 0x04 (bitmap1 bit 0x04), 2-byte signed. Gadgetbridge: calories.
    var calories: Int?
    /// Tag 0x08 (bitmap1 bit 0x08), 2-byte signed. Gadgetbridge: distance.
    var distance: Int?
    /// Tag 0x40 (bitmap1 bit 0x40), 1 byte. Gadgetbridge: heartrate. Stored unsigned, as the provider later masks it with 0xFF.
    var heartRate: UInt8?
    /// Bitmap2 bit 0x01, 1 byte. Gadgetbridge: spo.
    var spo2: UInt8?
    /// Bitmap2 bit 0x02, 1 byte. Gadgetbridge: restingHeartRate.
    var restingHeartRate: UInt8?

    /// Parses the feature bytes exactly as parseData does: bitmap1 (and optional bitmap2 when bit 0x80 is set), then
    /// the values in ascending bit order. Bits 0x20 and 0x40 of bitmap1 are 1-byte; the other bitmap1 bits are
    /// 2-byte. Bitmap2 bits are 1-byte each. Unknown bits still consume their bytes. Returns nil when the data is
    /// too short for the bits it claims (Gadgetbridge sets parsedData = null in that case).
    static func parse(_ data: [UInt8]) -> MotionFeatures? {
        guard let bitmap1 = data.first else { return nil }
        var i = 1
        var bitmap2: UInt8 = 0
        if bitmap1 & 0x80 != 0 {
            guard data.count > i else { return nil }
            bitmap2 = data[i]
            i += 1
        }

        var f = MotionFeatures()
        let bitmap1Bits: [UInt8] = [0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40]
        for bit in bitmap1Bits where bitmap1 & bit != 0 {
            let width = (bit == 0x20 || bit == 0x40) ? 1 : 2
            guard data.count - i >= width else { return nil }
            let raw = Array(data[i..<(i + width)])
            i += width
            switch bit {
            case 0x02: f.steps = signedBE(raw)
            case 0x04: f.calories = signedBE(raw)
            case 0x08: f.distance = signedBE(raw)
            case 0x40: f.heartRate = raw[0]
            default: break
            }
        }

        if bitmap2 != 0 {
            let bitmap2Bits: [UInt8] = [0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80]
            for bit in bitmap2Bits where bitmap2 & bit != 0 {
                guard data.count - i >= 1 else { return nil }
                let value = data[i]
                i += 1
                switch bit {
                case 0x01: f.spo2 = value
                case 0x02: f.restingHeartRate = value
                default: break
                }
            }
        }
        return f
    }

    private static func signedBE(_ bytes: [UInt8]) -> Int { FitnessParser.signedBE(bytes) }

    /// Applies the validity rules and maps to canonical MetricKinds. Every record gets origin "fitness.motion".
    /// Cumulative metrics cover [epoch, epoch + 60). Heart rate, resting heart rate and SpO2 are instantaneous at epoch.
    func records(epoch: Int, device: DeviceRef) -> [HealthSample] {
        let origin = "fitness.motion"
        let start = Date(timeIntervalSince1970: TimeInterval(epoch))
        let end = Date(timeIntervalSince1970: TimeInterval(epoch + 60))
        var out: [HealthSample] = []

        // Steps: negative (includes -1, the "no reading" sentinel) is dropped; 0 is a real measured count.
        if let s = steps, s >= 0 {
            out.append(HealthSample(kind: .steps, start: start, end: end, value: Double(s), origin: origin, device: device))
        }
        if let c = calories, c >= 0 {
            out.append(HealthSample(kind: .activeEnergy, start: start, end: end,
                                    value: Double(c) * FitnessUnits.calorieKcalPerRawUnit, origin: origin, device: device))
        }
        if let d = distance, d >= 0 {
            out.append(HealthSample(kind: .distance, start: start, end: end,
                                    value: Double(d) * FitnessUnits.motionDistanceMetersPerRawUnit, origin: origin, device: device))
        }
        // Heart rate: 0xFF is the "no reading" byte (Gadgetbridge's -1 after signed decode); 0 is not a heart rate.
        if let hr = heartRate, Self.isValidHeartRate(hr) {
            out.append(HealthSample(kind: .heartRate, start: start, value: Double(hr), origin: origin, device: device))
        }
        if let r = restingHeartRate, Self.isValidHeartRate(r) {
            out.append(HealthSample(kind: .restingHeartRate, start: start, value: Double(r), origin: origin, device: device))
        }
        if let o = spo2, (1...100).contains(Int(o)) {
            out.append(HealthSample(kind: .oxygenSaturation, start: start, value: Double(o), origin: origin, device: device))
        }
        return out
    }

    private static func isValidHeartRate(_ v: UInt8) -> Bool { v != 0 && v != 0xFF }
}
