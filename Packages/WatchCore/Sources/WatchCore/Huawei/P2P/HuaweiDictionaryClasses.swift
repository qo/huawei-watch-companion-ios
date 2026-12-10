import Foundation

// P2P data dictionary: class ids, value decoding and the per-class handlers (Gadgetbridge
// service/devices/huawei/p2p/dictionarysync/*.java, devices/huawei/HuaweiDictTypes.java, HuaweiUtil.convBytes2Double,
// AGPL-3.0). A dictionary entry carries a start time (epoch milliseconds), optional end and modify times, and
// typed values (data type id plus tag 0x0A or 0x0B). Only the classes below produce HealthSamples; every other class
// is passed through as raw entries.

public enum HuaweiDictionaryClass {
    public static let heartRateVariability = 500044        // HRV: RMSSD values
    public static let skinTemperature = 400012             // skin temperature (wrist)
    public static let altitude = 200003                    // altitude
    public static let sleepApnea = 500002                  // sleep apnea level (no MetricKind: raw only)
    public static let emotion = 500031                     // raw only
    public static let arterialStiffness = 400017           // disabled in Gadgetbridge (no capability check passes)
    public static let bloodPressure = 10002                // disabled in Gadgetbridge
    public static let lakeLouiseAMS = 500006              // disabled in Gadgetbridge
    public static let sleepDetails = 700013                // named in HuaweiDictTypes, no handler
    public static let arrhythmia = 700004                  // named in HuaweiDictTypes, no handler

    /// Data type ids inside the classes above
    public enum DataType {
        public static let hrvRMSSD = 500044831
        public static let skinTemperature = 400012430
        public static let altitude = 200003586
        public static let sleepApneaLevel = 500002847
    }

    /// The tag that carries the value a handler reads (Gadgetbridge checks 10 == 0x0A for all of them).
    static let valueTag: UInt8 = 0x0A
}

/// One typed value of a dictionary entry.
public struct HuaweiDictValue: Equatable, Sendable {
    public var dataType: Int
    /// 0x0A or 0x0B
    public var tag: UInt8
    public var bytes: [UInt8]

    public init(dataType: Int, tag: UInt8, bytes: [UInt8]) {
        self.dataType = dataType
        self.tag = tag
        self.bytes = bytes
    }
}

/// One dictionary entry. Times are epoch milliseconds as the watch reports them. 0 means absent for end and modify.
public struct HuaweiDictEntry: Equatable, Sendable {
    public var dictClass: Int
    public var startMillis: Int64
    public var endMillis: Int64
    public var modifyMillis: Int64
    public var values: [HuaweiDictValue]

    public init(dictClass: Int, startMillis: Int64, endMillis: Int64, modifyMillis: Int64, values: [HuaweiDictValue]) {
        self.dictClass = dictClass
        self.startMillis = startMillis
        self.endMillis = endMillis
        self.modifyMillis = modifyMillis
        self.values = values
    }

    /// Gadgetbridge's cursor for the next request: the later of end and modify.
    public var lastMillis: Int64 { max(endMillis, modifyMillis) }
}

public enum HuaweiDictionaryDecoder {

    /// Gadgetbridge convBytes2Double: 8 bytes big-endian double, 4 bytes big-endian float. Any other length is not a
    /// number: Gadgetbridge returns 0.0 there, which would be a fabricated reading, so this returns nil.
    public static func number(_ bytes: [UInt8]) -> Double? {
        switch bytes.count {
        case 8: return Double(bitPattern: bytes.reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
        case 4: return Double(Float(bitPattern: bytes.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }))
        default: return nil
        }
    }

    /// Gadgetbridge dictToBytes: one byte below 256, otherwise the minimal big-endian bytes of the class id.
    public static func classBytes(_ value: Int) -> [UInt8] {
        if value < 256 { return [UInt8(value)] }
        var bytes: [UInt8] = []
        var v = value
        while v > 0 {
            bytes.insert(UInt8(v & 0xFF), at: 0)
            v >>= 8
        }
        return bytes
    }

    /// HealthSamples for the known classes; other classes yield none. Within an entry the last valid value wins, as in
    /// the Java loops. Out-of-range or non-numeric values drop the reading (no record, not zero).
    public static func samples(for entries: [HuaweiDictEntry], device: DeviceRef) -> [HealthSample] {
        var out: [HealthSample] = []
        for entry in entries {
            switch entry.dictClass {
            case HuaweiDictionaryClass.heartRateVariability:
                guard let value = lastValid(entry, dataType: HuaweiDictionaryClass.DataType.hrvRMSSD, range: 0...200)
                else { continue }
                out.append(sample(.hrvRMSSD, entry, value, origin: "p2p.dict.hrv", device: device))
            case HuaweiDictionaryClass.skinTemperature:
                guard let value = lastValid(entry, dataType: HuaweiDictionaryClass.DataType.skinTemperature,
                                            range: 20...42)
                else { continue }
                out.append(sample(.skinTemperature, entry, value, origin: "p2p.dict.skin_temperature", device: device))
            case HuaweiDictionaryClass.altitude:
                guard let value = lastValid(entry, dataType: HuaweiDictionaryClass.DataType.altitude,
                                            range: -1000...10000)
                else { continue }
                out.append(sample(.altitude, entry, value, origin: "p2p.dict.altitude", device: device))
            default:
                continue
            }
        }
        return out
    }

    /// Sleep apnea level 1...4 (Gadgetbridge truncates the number to an int). No MetricKind exists for it, so the
    /// caller gets it through the raw entries.
    public static func sleepApneaLevel(_ entry: HuaweiDictEntry) -> Int? {
        guard entry.dictClass == HuaweiDictionaryClass.sleepApnea else { return nil }
        var level: Int?
        for v in entry.values where v.tag == HuaweiDictionaryClass.valueTag
            && v.dataType == HuaweiDictionaryClass.DataType.sleepApneaLevel {
            if let n = number(v.bytes) {
                let value = Int(n.rounded(.towardZero))
                if (1...4).contains(value) { level = value }
            }
        }
        return level
    }

    private static func lastValid(_ entry: HuaweiDictEntry, dataType: Int, range: ClosedRange<Double>) -> Double? {
        var result: Double?
        for v in entry.values where v.tag == HuaweiDictionaryClass.valueTag && v.dataType == dataType {
            if let n = number(v.bytes), range.contains(n) { result = n }
        }
        return result
    }

    private static func sample(_ kind: MetricKind, _ entry: HuaweiDictEntry, _ value: Double, origin: String,
                               device: DeviceRef) -> HealthSample {
        let start = Date(timeIntervalSince1970: Double(entry.startMillis) / 1000.0)
        let end = entry.endMillis > entry.startMillis ? Date(timeIntervalSince1970: Double(entry.endMillis) / 1000.0) : nil
        return HealthSample(kind: kind, start: start, end: end, value: value, origin: origin, device: device)
    }
}
