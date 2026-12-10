import Foundation

// DeviceConfig (service 0x01) capability queries, as Gadgetbridge's HuaweiSupportProvider runs them on every
// connection: SupportedServices 0x02, SupportedCommands 0x03, ExpandCapability 0x37, SettingRelated 0x31, plus
// DeviceInfo 0x07 for the model, firmware and serial. Formats verified against a real GT 7 (firmware 6.1.0.125) with
// tools/pc/pair.py. Read-only: nothing here changes watch state.

public struct WatchIdentity: Equatable, Sendable {
    public var model: String
    public var firmware: String
    /// Kept in memory only: register it with the Redactor and store only DeviceRef.key(forSerial:)
    public var serial: String

    public var deviceRef: DeviceRef {
        DeviceRef(model: model, firmware: firmware, deviceKey: DeviceRef.key(forSerial: serial))
    }
}

public enum CapabilityNegotiation {
    /// Services Gadgetbridge asks about (DeviceConfig.SupportedServices.knownSupportedServices)
    public static let knownServices: [UInt8] = [
        0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F, 0x10, 0x11, 0x12, 0x13, 0x14,
        0x15, 0x16, 0x17, 0x18, 0x19, 0x1A, 0x1B, 0x1D, 0x20, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x2A, 0x2B, 0x2D, 0x2E,
        0x30, 0x32, 0x33, 0x34, 0x35,
    ]
    /// Not in SupportedServices but present on newer watches (file transfer 0x2C, data sync 0x37, ...)
    public static let extraServices: [UInt8] = [0x1C, 0x1E, 0x1F, 0x21, 0x28, 0x29, 0x2C, 0x2F, 0x31, 0x36, 0x37, 0x38,
                                                0x39, 0x3A, 0x3B, 0x3C]
    static let probedCommands: [UInt8] = Array(0x01...0x3F)

    // MARK: Bodies

    public static func deviceInfoBody() -> [UInt8] {
        var t = WireTLV()
        for tag: UInt8 in [0x01, 0x02, 0x03, 0x07, 0x09, 0x0A, 0x11] { t = t.with(tag) }
        return t.serialize()
    }

    public static func supportedServicesBody() -> [UInt8] {
        WireTLV().with(0x01, knownServices).serialize()
    }

    public static func supportedCommandsBody(services: [UInt8]) -> [UInt8] {
        var inner = WireTLV()
        for s in services { inner = inner.with(0x02, [s]).with(0x03, probedCommands) }
        return WireTLV().with(0x81, nested: inner).serialize()
    }

    public static func expandCapabilityBody() -> [UInt8] { WireTLV().with(0x01).serialize() }

    // MARK: Parsers

    public static func parseIdentity(_ body: [UInt8]) throws -> WatchIdentity {
        let t = try WireTLV(parsing: body)
        func text(_ tag: UInt8) -> String {
            guard let b = t.bytes(tag) else { return "" }
            return String(decoding: b, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\0 "))
        }
        return WatchIdentity(model: text(0x0A), firmware: text(0x07), serial: text(0x09))
    }

    public static func parseSupportedServices(_ body: [UInt8]) throws -> [UInt8] {
        let flags = try WireTLV(parsing: body).bytes(0x02) ?? []
        return [0x01] + zip(knownServices, flags).compactMap { $1 == 1 ? $0 : nil }
    }

    public static func parseSupportedCommands(_ body: [UInt8]) throws -> [Int: [Int]] {
        guard let container = try WireTLV(parsing: body).nested(0x81) else { return [:] }
        var out: [Int: [Int]] = [:]
        var current: Int?
        for item in container.items {
            let (tag, value) = (item.tag, item.value)
            if tag == 0x02, let s = value.first {
                current = Int(s)
            } else if tag == 0x04, let s = current {
                let cmds = value.enumerated().compactMap { i, flag in flag == 1 && i < probedCommands.count ? Int(probedCommands[i]) : nil }
                if !cmds.isEmpty { out[s] = cmds }
            }
        }
        return out
    }

    public static func parseExpandCapability(_ body: [UInt8]) throws -> Set<Int> {
        WatchCapabilities.bits(fromExpandBitmap: try WireTLV(parsing: body).bytes(0x01) ?? [])
    }

    // MARK: Run

    /// Queries everything over `transport`. A query the watch doesn't answer leaves that part empty, which only
    /// disables the streams that depend on it.
    public static func negotiate(_ transport: WatchTransport, timeout: TimeInterval = 10,
                                 log: (String) -> Void = { _ in }) async throws -> (WatchIdentity, WatchCapabilities) {
        let identity = try parseIdentity(try await transport.request(service: 0x01, command: 0x07, body: deviceInfoBody(), timeout: timeout))
        let services = try parseSupportedServices(try await transport.request(service: 0x01, command: 0x02, body: supportedServicesBody(), timeout: timeout))
        var caps = WatchCapabilities()
        let all = services + extraServices
        for start in stride(from: 0, to: all.count, by: 8) {
            let chunk = Array(all[start..<min(start + 8, all.count)])
            let body = try await transport.request(service: 0x01, command: 0x03, body: supportedCommandsBody(services: chunk), timeout: timeout)
            caps.commands.merge(try parseSupportedCommands(body)) { $1 }
        }
        do {
            caps.expandBits = try parseExpandCapability(try await transport.request(service: 0x01, command: 0x37, body: expandCapabilityBody(), timeout: timeout))
        } catch {
            log("expand capability: \(error)")
        }
        if caps.has(0x01, 0x31) {
            do {
                let r = HuaweiFileDownloadRequests.settingRelatedRequest()
                let s = try HuaweiFileDownloadResponses.settingRelated(try await transport.request(service: r.service, command: r.command, body: r.body, timeout: timeout))
                caps.truSleepNewSync = s.truSleepNewSync
                caps.rriNewSync = s.rriNewSync
                caps.gpsNewSync = s.gpsNewSync
            } catch {
                log("setting related: \(error)")
            }
        }
        log("capabilities: \(caps.commands.count) services with commands, \(caps.expandBits.count) expand bits")
        return (identity, caps)
    }
}
