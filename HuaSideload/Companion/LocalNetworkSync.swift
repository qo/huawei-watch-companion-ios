import CryptoKit
import Foundation
import Network

// Optional local-network sync, off by default and never automatic: while the user keeps it on (10 minutes at most,
// app in the foreground), the iPhone serves its export to a computer on the same Wi-Fi.
//
// Nothing readable crosses the network: the response is AES-256-GCM sealed with a key derived from a random code
// shown only on the phone's screen (it is never transmitted). The computer types the code in:
//   python tools/pc/lan_pull.py <address shown> <code shown>
// No cloud, no Bonjour advertising, no account; the listener stops when the time is up or the switch is turned off.
//
// Wire format v1: GET /export -> 200, body = nonce(12) || ciphertext || tag(16), key = SHA-256("watch-companion-lan-v1"
// || code bytes), plaintext = JSON {"format":"watch-companion-lan-v1","files":[{"name":..,"data":<base64>}]}.
@MainActor
final class LocalNetworkSync: ObservableObject {
    static let context = "watch-companion-lan-v1"
    static let maxDuration: TimeInterval = 10 * 60

    @Published private(set) var isRunning = false
    @Published private(set) var address: String?
    @Published private(set) var code: String?
    @Published private(set) var servedCount = 0
    @Published private(set) var status: String?
    @Published var range: CompanionSync.ExportRange = .month

    private let companion: CompanionSync
    private var listener: NWListener?
    private var key: SymmetricKey?
    private var stopTask: Task<Void, Never>?

    init(companion: CompanionSync) {
        self.companion = companion
    }

    static func deriveKey(code: [UInt8]) -> SymmetricKey {
        SymmetricKey(data: SHA256.hash(data: Array(context.utf8) + code))
    }

    func start() {
        guard listener == nil else { return }
        let secret = (0..<16).map { _ in UInt8.random(in: 0...255) }
        let display = stride(from: 0, to: secret.count, by: 2).map { String(format: "%02x%02x", secret[$0], secret[$0 + 1]) }
        do {
            let listener = try NWListener(using: .tcp, on: .any)
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in self?.listenerChanged(state) }
            }
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in self?.serve(connection) }
            }
            listener.start(queue: .main)
            self.listener = listener
            key = Self.deriveKey(code: secret)
            code = display.joined(separator: "-")
            servedCount = 0
            isRunning = true
            status = L("Starting…", "Başlıyor…")
            stopTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.maxDuration))
                self?.stop()
            }
        } catch {
            status = L("Could not start: \(error.localizedDescription)", "Başlatılamadı: \(error.localizedDescription)")
        }
    }

    func stop() {
        stopTask?.cancel()
        stopTask = nil
        listener?.cancel()
        listener = nil
        key = nil
        code = nil
        address = nil
        isRunning = false
        status = nil
    }

    private func listenerChanged(_ state: NWListener.State) {
        switch state {
        case .ready:
            if let port = listener?.port?.rawValue {
                address = (Self.wifiAddress() ?? "<iPhone IP>") + ":\(port)"
                status = L("Waiting for the computer", "Bilgisayar bekleniyor")
            }
        case .failed(let error):
            status = L("Stopped: \(error.localizedDescription)", "Durdu: \(error.localizedDescription)")
            stop()
        default:
            break
        }
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: .main)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            let request = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
            Task { @MainActor in await self?.respond(to: request, on: connection) }
        }
    }

    private func respond(to request: String, on connection: NWConnection) async {
        guard let key, request.hasPrefix("GET /export ") else {
            send(connection, status: "404 Not Found", body: Data())
            return
        }
        do {
            let files = try await companion.exportFiles(range: range)
            let payload: [String: Any] = [
                "format": Self.context,
                "files": files.map { ["name": $0.name, "data": $0.data.base64EncodedString()] },
            ]
            let plain = try JSONSerialization.data(withJSONObject: payload)
            guard let sealed = try AES.GCM.seal(plain, using: key).combined else { throw CocoaError(.coderInvalidValue) }
            send(connection, status: "200 OK", body: sealed)
            servedCount += 1
            status = L("Sent \(files.count) files (encrypted)", "\(files.count) dosya gönderildi (şifreli)")
        } catch {
            send(connection, status: "500 Internal Server Error", body: Data())
            status = "\(error)"
        }
    }

    private func send(_ connection: NWConnection, status: String, body: Data) {
        let head = "HTTP/1.1 \(status)\r\nContent-Type: application/octet-stream\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }

    /// The iPhone's IPv4 address on Wi-Fi (en0), shown so the computer knows where to connect
    static func wifiAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let addr = entry.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  String(cString: entry.ifa_name) == "en0" else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                return String(cString: host)
            }
        }
        return nil
    }
}
