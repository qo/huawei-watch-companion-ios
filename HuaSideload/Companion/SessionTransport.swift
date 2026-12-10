import Foundation
import WatchCore

// The shared SyncEngine's view of the watch on iOS: requests and sends go through HuaweiSession (BLE, HiChain, AES),
// and the incoming packets of the services a sync drives are handed over while a handler is set. The same engine runs
// on the PC against a real watch (tools/pc/bridge.py), so what is tested there is what runs here.
final class SessionTransport: WatchTransport, @unchecked Sendable {
    private let session: HuaweiSession
    private let lock = NSLock()
    private var handlers: [UInt8: (IncomingPacket) -> Bool] = [:]

    /// Services whose watch-initiated packets a sync consumes: file download (new and legacy) and the P2P data dictionary
    static let routedServices: [UInt8] = [HuaweiFileService.newSync, HuaweiFileService.legacy, 0x34]

    @MainActor
    init(session: HuaweiSession) {
        self.session = session
        // Installed once and kept: a packet nobody waits for falls through to the app's usual handling
        for service in Self.routedServices {
            session.packetHandlers[service] = { [weak self] packet in self?.deliver(packet) ?? false }
        }
    }

    private func deliver(_ packet: HuaweiPacket) -> Bool {
        lock.lock()
        let handler = handlers[packet.serviceId]
        lock.unlock()
        guard let handler else { return false }
        return handler(IncomingPacket(service: packet.serviceId, command: packet.commandId, body: packet.body))
    }

    func request(service: UInt8, command: UInt8, body: [UInt8], timeout: TimeInterval) async throws -> [UInt8] {
        let tlv = try HuaweiTLV.parse(body)
        let label = String(format: "Sync 0x%02X/0x%02X", service, command)
        let reply = try await session.request(service, command, tlv, label: label, timeout: timeout, quiet: true)
        return reply.body
    }

    func send(service: UInt8, command: UInt8, body: [UInt8], encrypt: Bool) async throws {
        try WatchCommandPolicy.check(service: service, command: command)
        let tlv = try HuaweiTLV.parse(body)
        await session.send(service, command, tlv, encrypted: encrypt)
    }

    func setPacketHandler(service: UInt8, _ handler: ((IncomingPacket) -> Bool)?) {
        lock.lock()
        handlers[service] = handler
        lock.unlock()
    }
}
