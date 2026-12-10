import Foundation

// Ported from Gadgetbridge (AGPL-3.0, Copyright (C) 2024 Damien Gaignon, Martin.JM):
//   devices/huawei/packets/FitnessData.java (MessageCount, MessageData, FitnessTotals request layouts)
//   service/devices/huawei/requests/GetStepDataCountRequest.java, GetStepDataRequest.java,
//   GetSleepDataCountRequest.java, GetSleepDataRequest.java, GetFitnessTotalsRequest.java
// This file is a derivative of AGPL-3.0 source and is distributed under the same license.
//
// Request bodies only: the TLV payload that goes inside a HuaweiPacket with serviceId 0x07 and the command below.
// Packet framing and encryption are the transport layer's job.

/// Service 0x07 command identifiers (FitnessData.java).
public enum FitnessCommand: UInt8, Sendable, CaseIterable {
    case fitnessTotals = 0x03   // FitnessData.FitnessTotals.id
    case motionCount = 0x0A     // FitnessData.MessageCount.stepId
    case motionData = 0x0B      // FitnessData.MessageData.stepId
    case sleepCount = 0x0C      // FitnessData.MessageCount.sleepId
    case sleepData = 0x0D       // FitnessData.MessageData.sleepId
}

public enum FitnessService {
    /// FitnessData.id
    public static let id: UInt8 = 0x07
}

/// Unit scale factors from raw watch values to canonical units. Gadgetbridge does not convert these values anywhere
/// (it passes the raw numbers straight into its activity samples), so every factor is 1 until a device capture proves
/// otherwise. Change a factor here, in one place, if that changes.
public enum FitnessUnits {
    /// Per-minute distance (tag 0x08). Gadgetbridge stores it unconverted; its totals log says "m".
    public static let motionDistanceMetersPerRawUnit: Double = 1
    /// Fitness totals distance (tag 0x07). Gadgetbridge logs it as "m".
    public static let totalsDistanceMetersPerRawUnit: Double = 1
    /// Per-minute calories (tag 0x04) are stored as-is. Gadgetbridge's totals TODO says "may actually be kilocalories".
    public static let calorieKcalPerRawUnit: Double = 1
}

public enum FitnessRequest {
    /// 2000-01-01T00:00:00Z. Gadgetbridge substitutes this start when it has never synced (HuaweiSupportProvider
    /// fetchActivityData: "Some bands don't work with zero timestamp").
    public static let defaultStartEpoch: Int = 946_684_800

    /// Body for MotionCount (0x0A) or SleepCount (0x0C). Start and end are watch epoch seconds (UTC).
    ///
    /// Layout (FitnessData.MessageCount.Request, lines 231-234):
    ///   put(0x81)            -> tag 0x81, empty value (the 0x81 is NOT a container for what follows)
    ///   put(0x03, start)     -> tag 0x03, 4-byte big-endian int   (top level, not nested)
    ///   put(0x04, end)       -> tag 0x04, 4-byte big-endian int   (top level, not nested)
    /// Ints are big-endian (HuaweiTLV.put(int,int) -> ByteBuffer.putInt, lines 197-199).
    public static func countBody(start: Int, end: Int) -> [UInt8] {
        WireTLV()
            .with(0x81)
            .with(0x03, u32: UInt32(truncatingIfNeeded: start))
            .with(0x04, u32: UInt32(truncatingIfNeeded: end))
            .serialize()
    }

    /// Body for MotionData (0x0B) or SleepData (0x0D) page `index` (0-based).
    ///
    /// Layout (FitnessData.MessageData.Request, lines 266-269):
    ///   put(0x81, nested { put(0x02, short count) })
    /// The count is a Java short, so it is a 2-byte big-endian value under nested tag 0x02.
    /// Pages are requested for index 0..<maxCount, one at a time (see `pageIndices`).
    public static func dataBody(index: UInt16) -> [UInt8] {
        WireTLV()
            .with(0x81, nested: WireTLV().with(0x02, u16: index))
            .serialize()
    }

    /// Body for FitnessTotals (0x03). FitnessData.FitnessTotals.Request, lines 517-518: put(0x01) -> `01 00`.
    public static func totalsBody() -> [UInt8] {
        WireTLV().with(0x01).serialize()
    }

    /// The page indices to request after a count response, in order. Gadgetbridge only pages when count > 0
    /// (GetStepDataCountRequest / GetSleepDataCountRequest processResponse), requesting 0, 1, ..., count-1.
    public static func pageIndices(count: Int) -> [UInt16] {
        guard count > 0 else { return [] }
        return (0..<min(count, Int(Int16.max))).map { UInt16($0) }
    }
}
