import Foundation

/// What the watch said it supports (DeviceConfig SupportedCommands 0x01/0x03, ExpandCapability 0x01/0x37,
/// SettingRelated 0x01/0x31). The engine only runs a stream the watch advertises, like Gadgetbridge's HuaweiState.
public struct WatchCapabilities: Codable, Hashable, Sendable {
    /// service -> supported command IDs
    public var commands: [Int: [Int]]
    /// Set bit numbers of the expand-capability bitmap (bit n = byte n/8, bit n%8)
    public var expandBits: Set<Int>
    /// SettingRelated tag 0x02 bits: TruSleep, RRI and GPS files use the 0x2C download service
    public var truSleepNewSync: Bool
    public var rriNewSync: Bool
    public var gpsNewSync: Bool

    public init(commands: [Int: [Int]] = [:], expandBits: Set<Int> = [], truSleepNewSync: Bool = false,
                rriNewSync: Bool = false, gpsNewSync: Bool = false) {
        self.commands = commands
        self.expandBits = expandBits
        self.truSleepNewSync = truSleepNewSync
        self.rriNewSync = rriNewSync
        self.gpsNewSync = gpsNewSync
    }

    public func has(_ service: Int, _ command: Int) -> Bool { commands[service]?.contains(command) == true }
    public func bit(_ n: Int) -> Bool { expandBits.contains(n) }

    public static func bits(fromExpandBitmap bytes: [UInt8]) -> Set<Int> {
        var out = Set<Int>()
        for (i, b) in bytes.enumerated() {
            for j in 0..<8 where b & (1 << j) != 0 { out.insert(i * 8 + j) }
        }
        return out
    }

    // Gadgetbridge HuaweiState names for the bits the engine uses
    public enum Bit {
        public static let temperature = 0x1D
        public static let altitude = 72
        public static let sleepApnea = 107
        public static let dictSleepSync = 143
        public static let bedTime = 199
        public static let hrv = 235
    }

    public var supportsMotion: Bool { has(0x07, 0x0A) && has(0x07, 0x0B) }
    public var supportsLegacySleep: Bool { has(0x07, 0x0C) && has(0x07, 0x0D) }
    public var supportsWorkouts: Bool { has(0x17, 0x07) && has(0x17, 0x08) }
    public var supportsDictionary: Bool { has(0x34, 0x01) && (bit(Bit.hrv) || bit(Bit.temperature)) }
}
