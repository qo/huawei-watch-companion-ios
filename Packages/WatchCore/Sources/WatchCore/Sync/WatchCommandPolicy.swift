import Foundation

/// Commands the companion never sends, whatever code path asks for them. The app's packet writer
/// (HuaweiSession.frames) and the PC harness check this before anything goes out.
///
/// - DeviceConfig FactoryReset (0x01/0x0D): erasing the watch is only ever done by the user on the watch itself.
/// - OTA, the whole service 0x09: the app never installs or stages firmware (no firmware modification).
public enum WatchCommandPolicy {
    public struct Refusal: Error, Equatable, CustomStringConvertible {
        public let service: UInt8
        public let command: UInt8
        public let reason: String
        public var description: String {
            String(format: "refused to send 0x%02X/0x%02X: ", service, command) + reason
        }
    }

    public static func check(service: UInt8, command: UInt8) throws {
        if let reason = reason(service: service, command: command) {
            throw Refusal(service: service, command: command, reason: reason)
        }
    }

    public static func isForbidden(service: UInt8, command: UInt8) -> Bool {
        reason(service: service, command: command) != nil
    }

    static func reason(service: UInt8, command: UInt8) -> String? {
        switch (service, command) {
        case (0x01, 0x0D): return "factory reset is never sent by the app"
        case (0x09, _): return "firmware update (OTA) traffic is never sent by the app"
        default: return nil
        }
    }
}
