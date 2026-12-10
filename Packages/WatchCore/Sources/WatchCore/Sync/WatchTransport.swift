import Foundation

/// The link to the watch as the sync engine sees it: decrypted TLV bodies in and out. Framing, slicing and AES are
/// the transport's job. Implemented by the iOS app (HuaweiSession over CoreBluetooth) and by the PC bridge
/// (tools/pc over bleak, via WatchCoreBridge), so the same engine runs against a real watch on both.
public protocol WatchTransport: AnyObject {
    /// Sends a request and returns the decrypted body of the watch's reply with the same service and command.
    func request(service: UInt8, command: UInt8, body: [UInt8], timeout: TimeInterval) async throws -> [UInt8]
    /// Sends without waiting for a reply (acknowledgements, watch-driven flows like file download). ncrypt is false only
    /// where the watch asked for plaintext (file blocks with noEncrypt).
    func send(service: UInt8, command: UInt8, body: [UInt8], encrypt: Bool) async throws
    /// Routes every incoming packet of `service` that is not the reply to a pending `request` to `handler`
    /// (return true when consumed). Pass nil to stop. At most one handler per service.
    func setPacketHandler(service: UInt8, _ handler: ((IncomingPacket) -> Bool)?)
}

public enum SyncError: Error, Equatable, CustomStringConvertible {
    case timeout(String)
    case watchError(String)
    case cancelled

    public var description: String {
        switch self {
        case .timeout(let s): return "timeout: \(s)"
        case .watchError(let s): return "watch error: \(s)"
        case .cancelled: return "cancelled"
        }
    }
}

/// Thread-safe queue of packets pushed by a transport callback and awaited, with a timeout, by the engine.
final class PacketQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer: [IncomingPacket] = []
    private var waiter: CheckedContinuation<IncomingPacket, Error>?
    private var waiterID = 0

    func push(_ packet: IncomingPacket) {
        lock.lock()
        if let w = waiter {
            waiter = nil
            lock.unlock()
            w.resume(returning: packet)
        } else {
            buffer.append(packet)
            lock.unlock()
        }
    }

    func next(timeout: TimeInterval, label: String) async throws -> IncomingPacket {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<IncomingPacket, Error>) in
            lock.lock()
            if !buffer.isEmpty {
                let p = buffer.removeFirst()
                lock.unlock()
                c.resume(returning: p)
                return
            }
            waiterID += 1
            let id = waiterID
            waiter = c
            lock.unlock()
            Task {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                self.expire(id, label: label)
            }
        }
    }

    private func expire(_ id: Int, label: String) {
        lock.lock()
        guard waiterID == id, let w = waiter else {
            lock.unlock()
            return
        }
        waiter = nil
        lock.unlock()
        w.resume(throwing: SyncError.timeout(label))
    }
}
