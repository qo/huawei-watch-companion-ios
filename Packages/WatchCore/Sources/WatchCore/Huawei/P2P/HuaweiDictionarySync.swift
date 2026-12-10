import Foundation

// Data dictionary sync over P2P (Gadgetbridge HuaweiP2PDataDictionarySyncService.java, HuaweiBaseP2PService.java and
// HuaweiP2PManager.java, AGPL-3.0). Pure and I/O-free: the caller sends `Step.commands` in order, feeds every
// inbound P2P command of the service package back into `receive`, and consumes `Step.events`.
//
// Exchange (Gadgetbridge order):
//   1. begin(): ping (cmd 1, source "com.huawei.health", destination "hw.watch.health.filesync").
//      The reply code must be 0xCA (Gadgetbridge), otherwise the sync finishes with complete == false.
//   2. For each class in order: data command (cmd 2, source "hw.unitedevice.datadictionarysync", fingerprints
//      "UniteDeviceManagement" -> "SystemApp") whose payload is [0x01] + TLV:
//         0x01 byte 1 (operation), 0x02 class id (minimal big-endian bytes), 0x05 start millis (8 bytes),
//         0x06 now millis (8 bytes), 0x0D byte 1.
//      The start is the stored cursor for the class, plus 1000 ms when non-zero. After a page with entries the next
//      request starts at the largest end/modify of that page. An empty page moves on to the next class.
//   3. Every incoming data command from the service is acknowledged (cmd 3, code 0xCF) before its payload is used.
//      The payload is [0x01] + TLV: 0x01 operation (int, must be 1), 0x02 class (int), 0x83 blocks of 0x84 entries
//      (0x05 start long, 0x06 end long, 0x0C modify long, 0x87 -> 0x88 values: 0x09 type int, 0x0A/0x0B bytes).

public struct HuaweiDictionarySync: Sendable {
    public static let module = "hw.unitedevice.datadictionarysync"
    public static let servicePackage = "hw.watch.health.filesync"
    public static let serviceFingerprint = "SystemApp"
    public static let localFingerprint = "UniteDeviceManagement"
    public static let pingPackage = "com.huawei.health"
    /// Ping reply that marks the service as available
    public static let pingAvailableCode = 0xCA
    /// Ack code for received commands
    public static let receivedCode = 0xCF

    public enum Event: Equatable, Sendable {
        /// HealthSamples from the handled classes of one page
        case samples(dictClass: Int, [HealthSample])
        /// Every decoded entry of one page, for all classes (raw passthrough, including classes without samples)
        case entries(dictClass: Int, [HuaweiDictEntry])
        /// Structure-only message (never values)
        case warning(String)
        /// The sync ended. False means it stopped early (service unavailable, bad data or an unsupported reply).
        case finished(complete: Bool)
    }

    public struct Step: Equatable, Sendable {
        public var commands: [HuaweiP2PCommand] = []
        public var events: [Event] = []

        public init(commands: [HuaweiP2PCommand] = [], events: [Event] = []) {
            self.commands = commands
            self.events = events
        }
    }

    private let device: DeviceRef
    private var queue: [Int]
    private let lastSynced: [Int: Int64]
    private var sequence: UInt16
    private var pendingPing: UInt16?
    private var inFlightClass: Int?
    private var started = false
    private var finished = false

    /// - Parameters:
    ///   - classes: dictionary classes to sync, in order (the caller decides from the device capabilities)
    ///   - lastSynced: per class, the largest end/modify millis already stored (0 or missing means none)
    ///   - firstSequence: sequence of the first outbound command; each outbound command takes the next number
    public init(device: DeviceRef, classes: [Int], lastSynced: [Int: Int64] = [:], firstSequence: UInt16 = 1) {
        self.device = device
        self.queue = classes
        self.lastSynced = lastSynced
        self.sequence = firstSequence
    }

    /// Starts the exchange with the ping.
    public mutating func begin() -> Step {
        guard !started, !finished else { return Step() }
        started = true
        let seq = nextSequence()
        pendingPing = seq
        let ping = HuaweiP2PCommand(kind: HuaweiP2PKind.ping, sequence: seq,
                                    source: Self.pingPackage, destination: Self.servicePackage)
        return Step(commands: [ping])
    }

    /// Feeds one inbound P2P command. `nowMillis` is the phone clock (Java System.currentTimeMillis).
    public mutating func receive(_ command: HuaweiP2PCommand, nowMillis: Int64) -> Step {
        guard !finished, command.source == Self.servicePackage else { return Step() }

        // The reply to our ping is matched by sequence whatever its kind, as Gadgetbridge's HuaweiBaseP2PService
        // matches waitPackets. A real GT 7 (6.1.0.125) answers with kind 3 (ack) and code 0xCA.
        if let pending = pendingPing, pending == command.sequence, command.kind != HuaweiP2PKind.data {
            pendingPing = nil
            guard command.code & 0xFF == Self.pingAvailableCode else {
                return finish(complete: false, reason: "service not available (reply code \(command.code))")
            }
            return startSync(nowMillis: nowMillis)
        }

        if command.kind == HuaweiP2PKind.ping {
            // The watch's own ping is answered and nothing else happens
            return Step(commands: [ack(for: command)])
        }

        if command.kind == HuaweiP2PKind.data {
            var step = Step(commands: [ack(for: command)])
            step.merge(handleData(command.data ?? [], nowMillis: nowMillis))
            return step
        }
        return Step()
    }

    // MARK: Private

    private mutating func nextSequence() -> UInt16 {
        let current = sequence
        sequence = sequence &+ 1
        return current
    }

    private func ack(for command: HuaweiP2PCommand) -> HuaweiP2PCommand {
        // Gadgetbridge sendAck: source and destination swapped, same sequence
        HuaweiP2PCommand(kind: HuaweiP2PKind.ack, sequence: command.sequence,
                         source: command.destination, destination: command.source,
                         code: Self.receivedCode)
    }

    private mutating func finish(complete: Bool, reason: String? = nil) -> Step {
        finished = true
        var step = Step(events: [])
        if let reason { step.events.append(.warning(reason)) }
        step.events.append(.finished(complete: complete))
        return step
    }

    private mutating func startSync(nowMillis: Int64) -> Step {
        guard !queue.isEmpty else { return finish(complete: false) }
        let first = queue.removeFirst()
        return requestClass(first, given: 0, nowMillis: nowMillis)
    }

    /// Gadgetbridge sendSyncRequest: a zero start falls back to the stored cursor; a non-zero start gets 1000 ms added.
    private mutating func requestClass(_ dictClass: Int, given: Int64, nowMillis: Int64) -> Step {
        var start = given
        if start == 0 { start = lastSynced[dictClass] ?? 0 }
        if start < 0 { return finish(complete: false, reason: "negative start for class \(dictClass)") }
        if start > 0 { start += 1000 }

        let tlv = WireTLV()
            .with(0x01, byte: 1)
            .with(0x02, HuaweiDictionaryDecoder.classBytes(dictClass))
            .with(0x05, Bytes.bigEndian(start))
            .with(0x06, Bytes.bigEndian(nowMillis))
            .with(0x0D, byte: 1)
        let payload: [UInt8] = [0x01] + tlv.serialize()

        inFlightClass = dictClass
        let seq = nextSequence()
        let command = HuaweiP2PCommand(kind: HuaweiP2PKind.data, sequence: seq,
                                       source: Self.module, destination: Self.servicePackage,
                                       sourceFingerprint: Self.localFingerprint,
                                       destinationFingerprint: Self.serviceFingerprint,
                                       data: payload)
        return Step(commands: [command])
    }

    private mutating func handleData(_ data: [UInt8], nowMillis: Int64) -> Step {
        guard data.first == 1 else {
            return Step(events: [.warning("unsupported dictionary payload type")])
        }
        let parsed: (operation: Int, dictClass: Int, entries: [HuaweiDictEntry], lastMillis: Int64)
        do {
            parsed = try Self.parsePage(Array(data.dropFirst()))
        } catch {
            return finish(complete: false, reason: "dictionary page did not parse")
        }

        // Only the class in flight is handled (Gadgetbridge drops other classes silently)
        guard inFlightClass == parsed.dictClass else { return Step() }
        inFlightClass = nil

        guard parsed.operation == 1 else {
            return finish(complete: false, reason: "unknown dictionary operation \(parsed.operation)")
        }

        var step = Step()
        step.events.append(.entries(dictClass: parsed.dictClass, parsed.entries))
        let typed = HuaweiDictionaryDecoder.samples(for: parsed.entries, device: device)
        if !typed.isEmpty {
            step.events.append(.samples(dictClass: parsed.dictClass, typed))
        }

        if !parsed.entries.isEmpty {
            step.merge(requestClass(parsed.dictClass, given: parsed.lastMillis, nowMillis: nowMillis))
        } else if queue.isEmpty {
            step.merge(finish(complete: true))
        } else {
            let next = queue.removeFirst()
            step.merge(requestClass(next, given: 0, nowMillis: nowMillis))
        }
        return step
    }

    /// Parses one page (the payload without its leading 0x01). Missing required tags throw, as in Gadgetbridge.
    static func parsePage(_ body: [UInt8]) throws -> (operation: Int, dictClass: Int, entries: [HuaweiDictEntry],
                                                      lastMillis: Int64) {
        let tlv = try WireTLV(parsing: body)
        let operation = Int(try needTag(tlv.jInteger(0x01), 0x01))
        let dictClass = Int(try needTag(tlv.jInteger(0x02), 0x02))

        var entries: [HuaweiDictEntry] = []
        var lastMillis: Int64 = 0
        for block in try tlv.allNested(0x83) {
            for item in try block.allNested(0x84) {
                let start = try needTag(item.jLong(0x05), 0x05)
                let end = try item.jLong(0x06) ?? 0
                let modify = try item.jLong(0x0c) ?? 0
                var values: [HuaweiDictValue] = []
                for container in try item.allNested(0x87) {
                    for value in try container.allNested(0x88) {
                        let type = Int(try needTag(value.jInteger(0x09), 0x09))
                        if value.contains(0x0a) {
                            values.append(HuaweiDictValue(dataType: type, tag: 0x0a, bytes: try needTag(value.bytes(0x0a), 0x0a)))
                        }
                        if value.contains(0x0b) {
                            values.append(HuaweiDictValue(dataType: type, tag: 0x0b, bytes: try needTag(value.bytes(0x0b), 0x0b)))
                        }
                    }
                }
                let entry = HuaweiDictEntry(dictClass: dictClass, startMillis: start, endMillis: end,
                                            modifyMillis: modify, values: values)
                entries.append(entry)
                lastMillis = max(lastMillis, entry.lastMillis)
            }
        }
        return (operation, dictClass, entries, lastMillis)
    }
}

extension HuaweiDictionarySync.Step {
    fileprivate mutating func merge(_ other: HuaweiDictionarySync.Step) {
        commands += other.commands
        events += other.events
    }
}
