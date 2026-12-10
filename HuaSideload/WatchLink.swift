import AVFoundation
import CoreBluetooth
import Foundation
import UIKit
import WatchCore

struct FoundDevice: Identifiable {
    let id: UUID
    let peripheral: CBPeripheral
    var name: String
    var rssi: Int?
    var systemConnected: Bool
    var looksHuawei: Bool
}

struct LogEntry: Identifiable {
    let id = UUID()
    let time = Date()
    let kind: LogKind
    let text: String
    var isDump = false  // raw packet dump: may hold identity details, hidden whole unless identity is shown
}

@MainActor
final class WatchLink: NSObject, ObservableObject {
    // Kept as the raw state and turned into text when shown, so it follows a language change
    @Published private(set) var bluetoothManagerState: CBManagerState?
    var bluetoothState: String {
        switch bluetoothManagerState {
        case nil: return L("Starting…", "Başlatılıyor…")
        case .poweredOn: return L("On", "Açık")
        case .poweredOff: return L("Off", "Kapalı")
        case .unauthorized: return L("Not allowed (Settings > this app > Bluetooth)", "İzin verilmedi (Ayarlar > bu uygulama > Bluetooth)")
        case .unsupported: return L("Not supported", "Desteklenmiyor")
        case .resetting: return L("Restarting", "Yeniden başlatılıyor")
        default: return L("Unknown", "Bilinmiyor")
        }
    }
    @Published private(set) var devices: [FoundDevice] = []
    @Published private(set) var isScanning = false
    @Published private(set) var isConnecting = false
    @Published private(set) var connectedName: String?
    @Published private(set) var huaweiChannelReady = false
    // isPaired: the connection is encrypted, so commands work. pairingStage says whether pairing is really finished.
    @Published private(set) var isPaired = false
    @Published private(set) var pairingStage: PairingStage = .none
    // The pairing method the connected watch asked for (shown on the Watch tab)
    @Published private(set) var detectedPairingMethod: PairingMethod?
    // Set when pairing stopped because the legacy method needs the watch's MAC; the Watch tab asks for it
    @Published var needsWatchMAC = false
    // A MAC found in the watch's Bluetooth advertisement, for the legacy method
    @Published private(set) var advertisedMAC: [UUID: String] = [:]
    @Published private(set) var busy: String?
    @Published private(set) var battery: Int?
    @Published private(set) var watchInfo: [WatchInfoLine] = []
    // From the device info: picks the watch face install mode and upload method (WatchFaceAdvice)
    @Published private(set) var deviceName: String?
    @Published private(set) var firmware: String?
    var prefersReplace: Bool { WatchFaceAdvice.prefersReplace(deviceName: deviceName, firmware: firmware) }
    static let replaceModeKey = "HuaSideloadFaceReplaceMode"
    private static let replaceModeWatchKey = "HuaSideloadFaceModeWatch"
    @Published private(set) var log: [LogEntry] = []
    @Published private(set) var watchAppProgress: Double?
    @Published private(set) var installedApps: [WatchApps.Installed] = []
    // The list above was read from the watch on this connection (empty then means: no apps)
    @Published private(set) var installedAppsLoaded = false
    // Asked once per connection when the Install tab opens; a watch that can't list apps is not asked again
    private var installedAppsRequested = false
    // The app being installed or removed right now, for its row on the Install tab
    @Published private(set) var installingPackage: String?
    @Published private(set) var removingPackage: String?
    // Watch apps added from Files (ImportedWatchApps)
    @Published private(set) var importedApps: [BundledWatchApp] = ImportedWatchApps.load()
    @Published private(set) var watchUDID: String?
    // Newer watches check this one when installing apps (ProductInfo.developerUDID)
    @Published private(set) var developerUDID: String?
    // The watch's app API level (6 on a GT 3 SE); newer watches may check a different UDID than the one above
    @Published private(set) var watchAPILevel: Int?
    // Identity details (UDID, serial number, MAC) stay hidden on screen and in the log, e.g. while filming
    @Published var revealIdentity = false
    private var secrets: [String] = []
    @Published private(set) var musicStorage: MusicControl.Storage?
    @Published private(set) var musicUploadStatus: String?
    @Published private(set) var watchFaceStatus: String?
    @Published private(set) var watchFaceStage: WatchFaceInstallStage = .idle
    @Published private(set) var watchFaceCompatibility: WatchFaceCompatibility?
    // The watch's watch face screen and engine (0x27/0x01), asked once per connection
    @Published private(set) var watchFaceParams: WatchFaceService.DeviceParams?
    // Photo watch face (PhotoWatchFace): status line and files the watch will ask for
    @Published private(set) var photoFaceStatus: String?
    @Published private(set) var photoFaceDone = false
    private var pendingPhotoFiles: [String: [UInt8]] = [:]
    private var pendingPhotoPNG: [String: [UInt8]] = [:]
    private var photoWantsPNG = false
    @Published private(set) var photoFaceSettings: PhotoWatchFace.Settings?

    // Live heart rate (HeartRateStream)
    @Published private(set) var heartStreaming = false
    @Published private(set) var heartRate: Int?
    @Published private(set) var heartBeatCount = 0
    @Published private(set) var lastRR: Int?
    private var recentBPM: [Int] = []
    // Health data read from the watch (HealthData)
    @Published private(set) var healthTotals: HealthData.Totals?
    @Published private(set) var healthSamples: [HealthData.Sample] = []
    @Published private(set) var healthUpdated: Date?
    @Published private(set) var healthLoading = false
    @Published private(set) var healthError: String?
    private var faceConfirms: [String: WatchFaceService.ConfirmReport] = [:]
    // The latest WatchfaceConfirm, whatever name the watch used for the face
    private var lastFaceConfirm: WatchFaceService.ConfirmReport?
    // The watch asks for song info by file name: file name -> (title, artist)
    private var musicMetadata: [String: (title: String, artist: String)] = [:]
    private var lastInstallStatus: Int?
    // Highest install percent (0-100) the watch reported for the current install; tells which check a 103 came from
    private var lastInstallPercent: Int?

    private let huaweiService = CBUUID(string: HuaweiUUID.service)
    private let writeUUID = CBUUID(string: HuaweiUUID.write)
    private let notifyUUID = CBUUID(string: HuaweiUUID.notify)

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var writeCharacteristic: CBCharacteristic?
    private var servicesAwaitingCharacteristics = 0
    private let parser = HuaweiPacketParser()
    private var session: HuaweiSession!
    let features: [WatchFeature]
    let speaker = WatchSpeaker()
    private var bridges: [String: WatchAppBridge] = [:]
    // Health sync (SQLite, Apple Health, exports) and the optional local-network export
    let companion = CompanionSync()
    private(set) lazy var lanSync = LocalNetworkSync(companion: companion)

    // Reconnect and pair again automatically when the connection drops
    private var wantsConnection = false
    private static let lastWatchKey = "lastWatch"
    // Send the setup messages after pairing (PairingSetup). Off by default, see pair()
    static let pairingSetupKey = "HuaSideloadPairingSetup"

    // Optional: the Huawei account ID the watch was set up with (Watch tab), kept in the Keychain. Sent in the setup
    // after HiChain; without it the watch is told "no account", as Gadgetbridge does.
    static var huaweiAccountId: String {
        PairingSetup.normalizedAccountId(CredentialStore.shared.string(CredentialStore.huaweiAccountKey) ?? "") ?? ""
    }

    override init() {
        features = WatchFeatures.load()
        super.init()
        speaker.log = { [weak self] kind, text in self?.append(kind, text) }
        companion.attach(log: { [weak self] kind, text in self?.append(kind, text) })
        session = HuaweiSession(
            writeFrame: { [weak self] frame in self?.write(frame) },
            maxWriteLength: { [weak self] in self?.maxWriteLength ?? 182 },
            log: { [weak self] kind, text in self?.append(kind, text()) }
        )
        session.onMusicScreenOpened = { [weak self] in
            self?.append(.success, L("⌚ Music screen opened on the watch", "⌚ Saatte müzik ekranı açıldı"))
            self?.musicScreenOwner?.musicScreenOpened()
        }
        session.onMusicButton = { [weak self] button, volume in
            let name = button?.name ?? volume.map { L("volume \($0)", "ses \($0)") } ?? L("unknown button", "bilinmeyen tuş")
            self?.append(.success, L("⌚ Button on the watch: \(name)", "⌚ Saatten tuş: \(name)"))
            self?.musicScreenOwner?.musicButton(button, volume: volume)
        }
        session.onFileRequest = { [weak self] name, type, request in
            self?.watchAskedForFile(name, type: type, request: request)
        }
        session.onHeartBeats = { [weak self] beats in
            self?.receiveBeats(beats)
        }
        session.onMusicFileInfo = { [weak self] index, fileName in
            guard let self else { return }
            let meta = self.musicMetadata[fileName] ?? ((fileName as NSString).deletingPathExtension, "")
            self.session.send(MusicControl.serviceId, MusicControl.uploadInfoCommand,
                              MusicControl.uploadInfoReply(index: index, title: meta.title, artist: meta.artist))
            self.append(.info, L("The watch asked for song info: \(fileName) → \(meta.title)", "Saat şarkı bilgisini sordu: \(fileName) → \(meta.title)"))
        }
        session.onPairingStage = { [weak self] stage in self?.pairingStage = stage }
        session.onPairingMethodDetected = { [weak self] method in self?.detectedPairingMethod = method }
        session.onWatchFaceConfirm = { [weak self] report in self?.watchFaceConfirmed(report) }
        session.onAppInstallStatus = { [weak self] status, package in
            let kind: LogKind = status == 102 ? .success : (status == 103 || status == 106 ? .error : .info)
            self?.append(kind, L("⌚ Watch: ", "⌚ Saat: ") + "\(WatchApps.describeStatus(status)) \(package)")
            self?.lastInstallStatus = status
            if (0...100).contains(status) { self?.lastInstallPercent = max(self?.lastInstallPercent ?? 0, status) }
        }
        session.onAppMessage = { [weak self] source, data in
            guard let self else { return }
            if source == NotificationIcon.watchPackage {
                self.notificationIconMessage(data)
                return
            }
            guard let bridge = self.bridge(for: source) else {
                self.append(.info, L("P2P data from \(source) (\(data.count) bytes), this package is not bundled in the app", "Saatten P2P veri: \(source) (\(data.count) bayt), bu paket uygulamanın içinde yok"))
                return
            }
            bridge.receive(from: source, data: data)
        }
        for feature in features { feature.attach(to: self) }
        append(.info, L("Features: ", "Özellikler: ") + features.map { String(describing: type(of: $0)) }.joined(separator: ", ")
               + L(" · bundled watch apps: ", " · paketli saat uygulamaları: ")
               + (WatchAppCatalog.all.isEmpty ? L("none", "yok") : WatchAppCatalog.all.map(\.name).joined(separator: ", ")))
        // State restoration: if iOS terminates the app in the background, it keeps the (pending) connection to the
        // watch and relaunches the app for its Bluetooth events, so notifications and the watch's buttons keep working
        central = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionRestoreIdentifierKey: "HuaSideloadCentral"])
    }

    private var musicScreenOwner: WatchFeature? { features.first { $0.ownsMusicScreen } }

    // A message goes first to the features that know its package, then to the generic ones (e.g. HelloFeature)
    private func route(_ message: [String: Any], from package: String) {
        let ordered = features.filter { $0.watchPackages.contains(package) } + features.filter { $0.watchPackages.isEmpty }
        inBackground("Watch app") {
            for feature in ordered where await feature.handle(message, from: package) { return }
            self.append(.info, L("Unhandled message from \(package): \(message["t"] ?? "?")", "\(package) uygulamasından işlenmeyen mesaj: \(message["t"] ?? "?")"))
        }
    }

    var logText: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return log.map { entry in
            let mark: String
            switch entry.kind {
            case .info: mark = "  "
            case .sent: mark = "→ "
            case .received: mark = "← "
            case .success: mark = "✓ "
            case .error: mark = "✗ "
            }
            return "[\(formatter.string(from: entry.time))] \(mark)\(display(entry))"
        }.joined(separator: "\n")
    }

    private var watchKey: String? { peripheral?.identifier.uuidString }

    // Typed in on the Watch tab, else found in the advertisement
    var legacyWatchMAC: String? {
        if let typed = UserDefaults.standard.string(forKey: PairingMethod.watchMACKey).flatMap(LegacyPairing.normalizedMAC) { return typed }
        return peripheral.flatMap { advertisedMAC[$0.identifier] }
    }

    var advertisedMACForConnectedWatch: String? { peripheral.flatMap { advertisedMAC[$0.identifier] } }

    var hasSavedPairing: Bool {
        guard let watchKey else { return false }
        return session.hasAuthToken(for: watchKey)
    }

    // MARK: - Scanning

    func startScan() {
        guard central.state == .poweredOn else {
            append(.error, L("Bluetooth is not ready: \(bluetoothState)", "Bluetooth hazır değil: \(bluetoothState)"))
            return
        }
        devices.removeAll()
        findSystemConnected()
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        isScanning = true
        append(.info, L("Scanning for nearby devices (15 s)…", "Çevredeki cihazlar taranıyor (15 sn)…"))
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            self?.stopScan()
        }
    }

    func stopScan() {
        guard isScanning else { return }
        central.stopScan()
        isScanning = false
        append(.info, L("Scan finished: \(devices.count) devices, \(devices.filter(\.looksHuawei).count) look like Huawei", "Tarama bitti: \(devices.count) cihaz, \(devices.filter(\.looksHuawei).count) tanesi Huawei gibi görünüyor"))
    }

    // A watch connected to Huawei Health may not advertise; also ask for devices already connected to the system
    private func findSystemConnected() {
        let services = [huaweiService, CBUUID(string: "180A"), CBUUID(string: "180F"), CBUUID(string: "1812"), CBUUID(string: "1805")]
        let peripherals = central.retrieveConnectedPeripherals(withServices: services)
        for p in peripherals {
            upsert(p, name: p.name, rssi: nil, systemConnected: true, advertisesHuawei: false)
        }
        append(.info, L("Found \(peripherals.count) devices already connected to the phone", "Telefona zaten bağlı \(peripherals.count) cihaz bulundu"))
    }

    private func upsert(_ p: CBPeripheral, name: String?, rssi: Int?, systemConnected: Bool, advertisesHuawei: Bool) {
        let resolvedName = name ?? p.name
        let looksHuawei = advertisesHuawei || (resolvedName?.lowercased().contains("huawei") ?? false)

        if let i = devices.firstIndex(where: { $0.id == p.identifier }) {
            if let resolvedName { devices[i].name = resolvedName }
            if let rssi { devices[i].rssi = rssi }
            devices[i].systemConnected = devices[i].systemConnected || systemConnected
            devices[i].looksHuawei = devices[i].looksHuawei || looksHuawei
        } else {
            // Nameless devices clutter the list; keep only connected ones
            guard resolvedName != nil || systemConnected || looksHuawei else { return }
            devices.append(FoundDevice(id: p.identifier, peripheral: p, name: resolvedName ?? L("Unnamed device", "İsimsiz cihaz"),
                                       rssi: rssi, systemConnected: systemConnected, looksHuawei: looksHuawei))
            if looksHuawei {
                append(.success, L("Found a Huawei device: ", "Huawei cihaz bulundu: ") + (resolvedName ?? p.identifier.uuidString))
            }
        }
        devices.sort { ($0.looksHuawei ? 0 : 1, -($0.rssi ?? -200)) < ($1.looksHuawei ? 0 : 1, -($1.rssi ?? -200)) }
    }

    // MARK: - Connection

    func connect(_ device: FoundDevice) {
        stopScan()
        if let peripheral { central.cancelPeripheralConnection(peripheral) }
        resetConnectionState()

        peripheral = device.peripheral
        device.peripheral.delegate = self
        isConnecting = true
        wantsConnection = true
        UserDefaults.standard.set(device.id.uuidString, forKey: Self.lastWatchKey)
        append(.info, L("Connecting to \(device.name)…", "\(device.name) cihazına bağlanılıyor…"))
        central.connect(device.peripheral)

        Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard let self, self.isConnecting, self.peripheral === device.peripheral else { return }
            self.wantsConnection = false
            self.central.cancelPeripheralConnection(device.peripheral)
            self.isConnecting = false
            self.append(.error, L("Could not connect within 15 s. Is the watch nearby and awake?", "15 saniyede bağlanamadı. Saat yakında ve açık mı?"))
        }
    }

    // Also "release the watch for Huawei Health": stops scanning and notifications, closes this app's connection and
    // does not reconnect on the next launch. The saved pairing key stays (Forget pairing is a separate action), and
    // nothing is sent to the watch, so its pairing with Huawei Health is not touched.
    func disconnect() {
        wantsConnection = false
        stopScan()
        // Disconnecting by hand means "start clean": don't reconnect on the next launch until a watch is picked again
        UserDefaults.standard.removeObject(forKey: Self.lastWatchKey)
        guard let peripheral else { return }
        for service in peripheral.services ?? [] where service.uuid == huaweiService {
            for c in service.characteristics ?? [] where c.uuid == notifyUUID && c.isNotifying {
                peripheral.setNotifyValue(false, for: c)
            }
        }
        central.cancelPeripheralConnection(peripheral)
        if isConnecting {
            isConnecting = false
            self.peripheral = nil
            append(.info, L("Connecting cancelled", "Bağlanma iptal edildi"))
        }
    }

    // On launch, connect to the last used watch automatically
    private func reconnectLastWatch() {
        // Relaunched by iOS with the watch restored (centralManager(_:willRestoreState:)): pick the connection up again
        if let restored = peripheral, wantsConnection, !huaweiChannelReady, !isConnecting {
            if restored.state == .connected {
                connectedName = restored.name
                append(.info, L("Still connected to \(restored.name ?? "the watch"), setting up the channel again…", "\(restored.name ?? "Saat") ile bağlantı sürüyor, kanal yeniden kuruluyor…"))
                // The watch may still hold the encrypted session of the previous app instance and then ignores a new
                // handshake on this link (1/4 Link parameters times out forever). Drop the link and connect fresh,
                // the same as Find watch -> Pair by hand. didDisconnectPeripheral does the reconnect (wantsConnection
                // is true), so no second connect here.
                append(.info, L("Reconnecting to the watch with a fresh link…", "Saate yeni bir bağlantıyla yeniden bağlanılıyor…"))
                central.cancelPeripheralConnection(restored)
            } else {
                isConnecting = true
                central.connect(restored)
            }
            return
        }
        guard peripheral == nil,
              let id = UserDefaults.standard.string(forKey: Self.lastWatchKey).flatMap(UUID.init(uuidString:)),
              let known = central.retrievePeripherals(withIdentifiers: [id]).first else { return }
        peripheral = known
        known.delegate = self
        wantsConnection = true
        isConnecting = true
        append(.info, L("Reconnecting to the last watch: ", "Son saate otomatik bağlanılıyor: ") + (known.name ?? "watch"))
        // No timeout: iOS connects as soon as the watch is in range
        central.connect(known)
    }

    private func resetConnectionState() {
        bridges.values.forEach { $0.reset() }
        features.forEach { $0.connectionLost() }
        writeCharacteristic = nil
        huaweiChannelReady = false
        isPaired = false
        pairingStage = .none
        detectedPairingMethod = nil
        watchAPILevel = nil
        watchFacesOnWatch = []
        watchFaceTitles = [:]
        watchFacesLoaded = false
        watchFaceParams = nil
        faceConfirms.removeAll()
        connectedName = nil
        battery = nil
        watchInfo = []
        deviceName = nil
        firmware = nil
        installedApps = []
        installedAppsLoaded = false
        installedAppsRequested = false
        appInstallStatus = nil
        musicStorage = nil
        servicesAwaitingCharacteristics = 0
        parser.reset()
        session.reset()
    }

    // MARK: - Watch commands

    func pair() {
        guard let watchKey else { return }
        session.pairingMethod = PairingMethod.selected
        session.legacyWatchMAC = legacyWatchMAC
        run(L("Pairing…", "Eşleşiyor…")) { session in
            do {
                try await session.pair(watch: watchKey)
            } catch HuaweiSessionError.needsWatchMAC {
                self.pairingStage = .channelReady
                self.needsWatchMAC = true
                throw HuaweiSessionError.needsWatchMAC
            } catch {
                if case HuaweiAuthError.pairingReplaced = error {
                    self.pairingStage = .failed(String(describing: error))
                } else {
                    self.pairingStage = .failed(String(String(describing: error).prefix(120)))
                }
                throw error
            }
            self.isPaired = true

            // Off by default: on a GT 3 SE set up with Huawei Health, the account message made the watch ask for a
            // factory reset ("phone and watch accounts don't match"). Newer watches (Watch Fit 4 Pro) need it.
            if !session.isLitePairing && UserDefaults.standard.bool(forKey: Self.pairingSetupKey) {
                // Like Gadgetbridge: the watch waits for these after HiChain (PairingSetup)
                self.pairingStage = .finishingSetup
                let setup = await session.completeSetup(watchName: self.connectedName ?? "", accountId: Self.huaweiAccountId)
                if !setup.sent.isEmpty { self.append(.success, L("Setup sent: ", "Kurulum gönderildi: ") + setup.sent.joined(separator: ", ")) }
                if !setup.skipped.isEmpty { self.append(.info, L("Not asked for by the watch: ", "Saatin istemediği: ") + setup.skipped.joined(separator: ", ")) }
                if setup.failed.isEmpty {
                    self.pairingStage = .paired
                    self.append(.success, L("PAIRED: HiChain finished and the watch accepted the setup. Check that the watch shows no error.",
                                            "EŞLEŞTİ: HiChain bitti ve saat kurulumu kabul etti. Saatte hata çıkmadığını kontrol et."))
                } else {
                    let why = setup.failed.joined(separator: ", ")
                    self.pairingStage = .setupIncomplete(why)
                    self.append(.error, L("Setup not accepted by the watch: ", "Saat kurulumu kabul etmedi: ") + why)
                }
            } else {
                self.pairingStage = .paired
                self.append(.success, L("PAIRED! The connection to the watch is now encrypted.", "EŞLEŞME TAMAM! Artık saatle şifreli konuşuyoruz."))
            }
            self.watchUDID = session.watchUDID
            if let udid = session.watchUDID { self.addSecret(udid) }
            let environment = ProcessInfo.processInfo.environment
            if environment["HUASIDELOAD_DIAG"] == "1" {
                Task { await self.runDiagnostics(session) }
            }
            // Testing from a Mac: upload a file from the app's Documents folder to the watch's music player
            if let file = environment["HUASIDELOAD_UPLOAD"] {
                Task {
                    try? await Task.sleep(for: .seconds(6))
                    self.uploadMusic([URL.documentsDirectory.appending(path: file)])
                }
            }
            self.features.forEach { $0.watchPaired() }
            // Health sync once the info below is read (or failed): throttled to one per 15 minutes
            defer { self.companion.watchConnected(session, inBackground: self.inBackground) }
            try await self.refreshInfo(session)
            if !session.isLitePairing { Task { await self.offerNotificationIcon(session) } }
        }
    }

    // MARK: Notification icon (see NotificationIcon)

    // After pairing: offer this app to the watch's notification icon service (it answers if it needs the icon)
    private func offerNotificationIcon(_ session: HuaweiSession) async {
        do {
            let reply = try await sendToIconService(NotificationIcon.offer())
            if let code = reply.code, code != P2P.Code.ok {
                append(.info, String(format: L("Notification icon: the watch did not take the offer (0x%X)", "Bildirim ikonu: saat teklifi almadı (0x%X)"), code))
            }
        } catch {
            append(.info, L("Notification icon: the watch has no icon service (\(error))", "Bildirim ikonu: saatte ikon servisi yok (\(error))"))
        }
    }

    private func sendToIconService(_ data: [UInt8]) async throws -> P2P.Message {
        try await session.p2p(kind: P2P.Kind.data, source: NotificationIcon.phoneModule, destination: NotificationIcon.watchPackage,
                              sourceFingerprint: NotificationIcon.phoneFingerprint, destinationFingerprint: NotificationIcon.watchFingerprint,
                              data: data)
    }

    private func notificationIconMessage(_ data: [UInt8]) {
        guard let json = try? JSONSerialization.jsonObject(with: Data(data)) as? [String: Any],
              let type = json["msgType"] as? Int, let body = json["msgBody"] as? [String: Any] else { return }
        let retCode = body["retCode"] as? Int ?? 0
        switch (type, retCode) {
        case (6001, 10001...10003):
            let width = body["iconWidth"] as? Int ?? 0, height = body["iconHeight"] as? Int ?? 0
            guard width > 0, height > 0, width <= 512, height <= 512, let icon = NotificationIcon.iconData(width: width, height: height) else {
                append(.error, L("Notification icon: could not prepare the app icon", "Bildirim ikonu: uygulama ikonu hazırlanamadı"))
                return
            }
            append(.info, L("Notification icon: the watch wants a \(width)×\(height) icon, sending…", "Bildirim ikonu: saat \(width)×\(height) ikon istiyor, gönderiliyor…"))
            inBackground("Notification icon") {
                do {
                    let addressee = FileUpload.Addressee(source: NotificationIcon.phoneModule, destination: NotificationIcon.watchPackage,
                                                         sourceFingerprint: NotificationIcon.phoneFingerprint,
                                                         destinationFingerprint: NotificationIcon.watchFingerprint)
                    try await self.session.uploadFile(icon, name: NotificationIcon.fileName(for: retCode), type: NotificationIcon.fileType,
                                                      to: addressee) { _ in }
                    _ = try await self.sendToIconService(NotificationIcon.uploaded(for: retCode))
                    self.append(.success, L("Notification icon sent: this app's notifications show its icon now", "Bildirim ikonu gönderildi: bu uygulamanın bildirimleri artık kendi ikonuyla görünür"))
                } catch {
                    self.append(.error, L("Notification icon could not be sent: \(error)", "Bildirim ikonu gönderilemedi: \(error)"))
                }
            }
        case (6001, 10004), (6001, 10005):
            append(.info, L("Notification icon: the watch already has it", "Bildirim ikonu: saatte zaten var"))
        case (6002, _):
            append(.info, L("Notification icon: the watch closed the exchange (\(retCode))", "Bildirim ikonu: saat alışverişi kapattı (\(retCode))"))
        default:
            append(.info, L("Notification icon service: ", "Bildirim ikonu servisi: ") + String(decoding: data.prefix(300), as: UTF8.self))
        }
    }

    func refresh() {
        run(L("Reading…", "Okunuyor…")) { session in try await self.refreshInfo(session) }
    }

    func sendMessage(_ text: String, title: String = "") {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        run(L("Sending…", "Gönderiliyor…")) { session in
            try await session.sendNotification(title: title.isEmpty ? AppInfo.displayName : title, text: text)
            self.append(.success, L("Sent to the watch: \"\(text)\"", "Mesaj saate gönderildi: \"\(text)\""))
        }
    }

    func forgetPairing() {
        guard let watchKey else { return }
        session.forget(watch: watchKey)
        isPaired = false
        pairingStage = huaweiChannelReady ? .channelReady : .none
        append(.info, L("Saved pairing removed. The next pairing starts from the PIN step.", "Kayıtlı eşleşme silindi. Tekrar eşleşince PIN adımından başlanacak."))
        objectWillChange.send()
        // Without the key the open connection is of no use: release the watch (e.g. for Huawei Health) and go back
        // to the device list instead of leaving a connected, unpaired screen
        disconnect()
    }

    // Events from the watch wake the app in the background; ask iOS for time until the work is done
    func inBackground(_ name: String, _ work: @escaping () async -> Void) {
        var id: UIBackgroundTaskIdentifier = .invalid
        var task: Task<Void, Never>?
        id = UIApplication.shared.beginBackgroundTask(withName: name) {
            task?.cancel()
            if id != .invalid {
                UIApplication.shared.endBackgroundTask(id)
                id = .invalid
            }
        }
        task = Task {
            await work()
            if id != .invalid {
                UIApplication.shared.endBackgroundTask(id)
                id = .invalid
            }
        }
    }

    // Vibrating notification
    func notify(title: String, text: String) {
        append(.info, L("⌚ Alert: \(title) · \(text)", "⌚ Uyarı: \(title) · \(text)"))
        guard isPaired else { return }
        Task {
            do {
                try await session.sendNotification(title: title, text: text)
            } catch {
                append(.error, L("Could not send the alert: \(error)", "Uyarı gönderilemedi: \(error)"))
            }
        }
    }

    // When launched from a Mac with HUASIDELOAD_DIAG=1: asks the watch about its audio and music capabilities
    private func runDiagnostics(_ session: HuaweiSession) async {
        try? await Task.sleep(for: .seconds(4))
        append(.info, "=== DIAGNOSTICS ===")
        let audio = AVAudioSession.sharedInstance()
        try? audio.setCategory(.playback)
        try? audio.setActive(true)
        for output in audio.currentRoute.outputs {
            append(.info, "Audio output: \(output.portName) [\(output.portType.rawValue)]")
        }
        for input in audio.availableInputs ?? [] {
            append(.info, "Audio input: \(input.portName) [\(input.portType.rawValue)]")
        }
        try? audio.setActive(false, options: .notifyOthersOnDeactivation)

        let asked: [(service: UInt8, commands: [UInt8])] = [
            (0x01, [0x35, 0x37, 0x10, 0x3E, 0x3F]),
            (0x25, [0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0D, 0x0E]),
            (0x2A, [0x01, 0x02, 0x03, 0x06]),
            (0x34, [0x01]),
        ]
        do {
            let supported = try await session.supportedCommands(asked)
            for (service, commands) in supported.sorted(by: { $0.key < $1.key }) {
                append(.info, String(format: "Servis 0x%02X destekli komutlar: ", service) + commands.map { String(format: "%02X", $0) }.joined(separator: " "))
            }
        } catch {
            append(.error, "Supported commands: \(error)")
        }
        do {
            let caps = try await session.expandCapabilities()
            let bits = caps.enumerated().flatMap { byte in (0..<8).compactMap { byte.element & (1 << $0) != 0 ? byte.offset * 8 + $0 : nil } }
            append(.info, "Extended capabilities (\(caps.count) bytes): \(caps.hexCompact)")
            append(.info, "Capability bits set: \(bits.map(String.init).joined(separator: " "))")
        } catch {
            append(.error, "Extended capabilities: \(error)")
        }
        for (service, command, tlv, label) in [
            (UInt8(0x25), UInt8(0x04), HuaweiTLV().with(0x01).with(0x02).with(0x03).with(0x04).with(0x05), "Music storage"),
            (UInt8(0x25), UInt8(0x0D), HuaweiTLV().with(0x01).with(0x02).with(0x03).with(0x04).with(0x05), "Extended music info"),
            (UInt8(0x01), UInt8(0x35), HuaweiTLV().with(0x01, [0x01]), "Connection status"),
        ] {
            do {
                let reply = try await session.rawRequest(service, command, tlv, label: label)
                append(.info, "\(label): \(reply?.description ?? "empty")")
            } catch {
                append(.error, "\(label): \(error)")
            }
        }
        append(.info, "=== DIAGNOSTICS DONE ===")
    }

    // MARK: - The watch's music player

    func loadMusicStorage() {
        run(L("Reading the watch's music storage…", "Saatin müzik hafızası okunuyor…")) { session in
            self.musicStorage = try await session.musicStorage()
        }
    }

    // Uploads the chosen audio files one by one to the watch's storage
    func uploadMusic(_ urls: [URL]) {
        let files = urls.filter { MusicControl.formats.contains($0.pathExtension.lowercased()) }
        if files.count < urls.count {
            append(.error, L("The watch only plays: ", "Saat sadece şunları çalıyor: ") + MusicControl.formats.joined(separator: ", ") + L(". Other files were skipped.", ". Diğerleri atlandı."))
        }
        guard !files.isEmpty else { return }
        watchAppProgress = 0
        run(L("Uploading music to the watch…", "Saate müzik yükleniyor…")) { session in
            defer {
                self.watchAppProgress = nil
                self.musicUploadStatus = nil
            }
            for (i, url) in files.enumerated() {
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                let data = try Data(contentsOf: url)
                let name = url.lastPathComponent
                let meta = await Self.audioMetadata(url)
                self.musicMetadata[name] = meta
                self.musicUploadStatus = "\(i + 1)/\(files.count): \(meta.title)"
                self.append(.info, L("Uploading music (\(i + 1)/\(files.count)): \(name), \(data.count / 1024) KB", "Müzik yükleniyor (\(i + 1)/\(files.count)): \(name), \(data.count / 1024) KB"))
                try await session.uploadFile([UInt8](data), name: name, type: MusicControl.fileType) { fraction in
                    self.watchAppProgress = (Double(i) + fraction) / Double(files.count)
                }
                self.append(.success, L("Uploaded to the watch: \(meta.title)", "Saate yüklendi: \(meta.title)"))
                // Give the watch a moment to add the song to its library
                try? await Task.sleep(for: .seconds(2))
            }
            self.musicStorage = try? await session.musicStorage()
        }
    }

    private static func audioMetadata(_ url: URL) async -> (title: String, artist: String) {
        let asset = AVURLAsset(url: url)
        var title = url.deletingPathExtension().lastPathComponent
        var artist = ""
        if let items = try? await asset.load(.commonMetadata) {
            for item in items {
                guard let key = item.commonKey, let value = try? await item.load(.stringValue), !value.isEmpty else { continue }
                if key == .commonKeyTitle { title = value }
                if key == .commonKeyArtist { artist = value }
            }
        }
        return (title, artist)
    }

    // Watch faces on the watch (service 0x27 list), with display names when the watch gives them
    @Published private(set) var watchFacesOnWatch: [WatchFaceService.Installed] = []
    @Published private(set) var watchFaceTitles: [String: String] = [:]
    @Published private(set) var watchFacesLoaded = false
    @Published private(set) var deletingFace: String?
    @Published private(set) var faceListStatus: AppInstallStatus?

    func loadWatchFacesOnWatch() {
        guard isPaired, busy == nil else { return }
        run(L("Reading the watch faces on the watch…", "Saatteki kadranlar okunuyor…")) { session in
            let faces = try await session.installedWatchFaces()
            self.watchFacesOnWatch = faces
            self.watchFacesLoaded = true
            let titles = await session.watchFaceNames(faces)
            self.watchFaceTitles = titles
            self.append(.info, L("Watch faces on the watch: ", "Saatteki kadranlar: ") + WatchFaceInstallCheck.describe(faces))
        }
    }

    func watchFaceTitle(_ face: WatchFaceService.Installed) -> String {
        watchFaceTitles[face.name] ?? face.name
    }

    func deleteWatchFace(_ face: WatchFaceService.Installed) {
        guard busy == nil, !face.isCurrent else { return }
        let title = watchFaceTitle(face)
        deletingFace = face.fileName
        faceListStatus = nil
        run(L("Deleting \(title)…", "\(title) siliniyor…")) { session in
            defer { self.deletingFace = nil }
            let code = try await session.deleteWatchFace(fileName: face.fileName)
            let faces = (try? await session.installedWatchFaces()) ?? self.watchFacesOnWatch
            self.watchFacesOnWatch = faces
            let gone = !faces.contains { $0.name == face.name }
            if gone {
                self.append(.success, L("Watch face deleted: \(title)", "Kadran silindi: \(title)"))
                self.faceListStatus = AppInstallStatus(text: L("\(title) deleted from the watch", "\(title) saatten silindi"), ok: true)
            } else {
                let detail = code.map { String(format: " (0x%X)", $0) } ?? ""
                self.append(.error, L("The watch did not delete \(title)", "Saat \(title) kadranını silmedi") + detail)
                self.faceListStatus = AppInstallStatus(text: L("The watch did not delete \(title)", "Saat \(title) kadranını silmedi") + detail, ok: false,
                                                       hint: face.isFactory ? L("Built-in faces may not be deletable.", "Yerleşik kadranlar silinemeyebilir.") : nil)
            }
        }
    }

    func loadInstalledAppsOnce() {
        guard isPaired, !installedAppsRequested, busy == nil else { return }
        loadInstalledApps()
    }

    func loadInstalledApps() {
        installedAppsRequested = true
        run(L("Reading the apps on the watch…", "Saatteki uygulamalar okunuyor…")) { session in
            self.installedApps = try await session.installedApps()
            self.installedAppsLoaded = true
        }
    }

    // Removes an app by its package name. Works for apps the watch's list doesn't show too: the watch answers
    // with 0x2A/0x02 status 105 (removed) or 106 (failed), and the list is read again afterwards.
    func deleteWatchApp(package: String, name: String? = nil) {
        let package = package.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !package.isEmpty, busy == nil else { return }
        let title = (name?.isEmpty == false ? name : nil) ?? package
        removingPackage = package
        appInstallStatus = AppInstallStatus(text: L("Removing \(title)…", "\(title) kaldırılıyor…"), ok: nil)
        run(L("Removing \(title)…", "\(title) kaldırılıyor…")) { session in
            defer {
                self.removingPackage = nil
                if self.appInstallStatus?.ok == nil {
                    self.appInstallStatus = AppInstallStatus(text: L("\(title) could not be removed", "\(title) kaldırılamadı"), ok: false)
                }
            }
            self.lastInstallStatus = nil
            try await session.deleteApp(package)
            for _ in 0..<10 where self.lastInstallStatus != 105 && self.lastInstallStatus != 106 {
                try? await Task.sleep(for: .milliseconds(500))
            }
            let apps = try? await session.installedApps()
            if let apps {
                self.installedApps = apps
                self.installedAppsLoaded = true
            }
            let stillThere = apps?.contains { $0.package == package } ?? false
            if self.lastInstallStatus == 106 || stillThere {
                self.append(.error, L("The watch did not remove \(title)", "Saat \(title) uygulamasını kaldırmadı"))
                self.appInstallStatus = AppInstallStatus(text: L("The watch did not remove \(title)", "Saat \(title) uygulamasını kaldırmadı"), ok: false,
                                                         hint: L("Check the package name (bundleName in config.json).",
                                                                 "Paket adını kontrol et (config.json'daki bundleName)."))
            } else {
                self.append(.success, L("Removed from the watch: \(title)", "Saatten kaldırıldı: \(title)"))
                self.appInstallStatus = AppInstallStatus(text: L("\(title) removed from the watch", "\(title) saatten kaldırıldı"), ok: true)
            }
        }
    }

    // A signed .bin picked in Files: kept in the app's list and installed right away
    func importWatchApp(_ url: URL) {
        guard busy == nil else { return }
        do {
            let app = try ImportedWatchApps.add(url)
            importedApps = ImportedWatchApps.load()
            append(.info, L("Added from Files: \(app.name) (\(app.package) \(app.version))", "Dosyalardan eklendi: \(app.name) (\(app.package) \(app.version))"))
            installWatchApp(importedApps.first { $0.package == app.package } ?? app)
        } catch {
            append(.error, error.localizedDescription)
            appInstallStatus = AppInstallStatus(text: error.localizedDescription, ok: false)
        }
    }

    // Files dropped into the app's Documents folder (Finder/iTunes file sharing or the Files app): .bin apps join the
    // list, .hwt faces show under Watch faces
    struct DocumentFace { let url: URL; let cover: UIImage?; let screen: String?; let title: String? }
    @Published private(set) var documentFaces: [DocumentFace] = []

    func scanDocuments() {
        let urls = (try? FileManager.default.contentsOfDirectory(at: URL.documentsDirectory, includingPropertiesForKeys: nil)) ?? []
        var added = 0
        for url in urls where url.pathExtension.lowercased() == "bin" {
            if (try? ImportedWatchApps.add(url)) != nil { added += 1 }
        }
        if added > 0 {
            importedApps = ImportedWatchApps.load()
            append(.info, L("Added \(added) app(s) from the HuaSideload folder", "HuaSideload klasöründen \(added) uygulama eklendi"))
        }
        documentFaces = urls.filter { $0.pathExtension.lowercased() == "hwt" }
            .sorted { $0.lastPathComponent.localizedCompare($1.lastPathComponent) == .orderedAscending }
            .map { url in
                let details = WatchFaceCatalog.details(url)
                return DocumentFace(url: url, cover: details.cover, screen: details.screen, title: details.title)
            }
    }

    // Takes an imported app off the phone's list (the watch keeps it if it is installed)
    func forgetImportedApp(_ app: BundledWatchApp) {
        ImportedWatchApps.remove(app)
        importedApps = ImportedWatchApps.load()
    }

    // Short result line for the screen: ok nil = in progress
    struct AppInstallStatus {
        let text: String
        let ok: Bool?
        var hint: String? = nil
    }
    @Published private(set) var appInstallStatus: AppInstallStatus?

    // Installs a signed watch app bundled in the iPhone app (WatchApps/*.bin) on the watch
    func installWatchApp(_ app: BundledWatchApp) {
        guard busy == nil else { return }
        watchAppProgress = 0
        installingPackage = app.package
        appInstallStatus = AppInstallStatus(text: L("Sending \(app.name) to the watch…", "\(app.name) saate gönderiliyor…"), ok: nil)
        run(L("Installing \(app.name) on the watch…", "\(app.name) saate yükleniyor…")) { session in
            defer {
                self.watchAppProgress = nil
                self.installingPackage = nil
                if self.appInstallStatus?.ok == nil {
                    self.appInstallStatus = AppInstallStatus(text: L("\(app.name) could not be installed", "\(app.name) kurulamadı"), ok: false)
                }
            }
            self.append(.info, "\(app.name): \(app.package) \(app.version), \(app.data.count) \(L("bytes", "bayt"))")
            if let platform = try? await session.appPlatform() {
                self.append(.info, L("Watch app platform: ", "Saatin uygulama platformu: ") + WatchApps.describeParams(platform))
            }
            self.lastInstallStatus = nil
            self.lastInstallPercent = nil
            try await session.uploadFile(app.data, name: app.package + "_INSTALL", type: FileUpload.FileType.app) { fraction in
                self.watchAppProgress = fraction
            }
            self.append(.success, L("Transfer finished, waiting for the watch to install…", "Dosya aktarımı bitti, saatin kurulumu bekleniyor…"))
            self.appInstallStatus = AppInstallStatus(text: L("The watch is installing \(app.name)…", "Saat \(app.name) uygulamasını kuruyor…"), ok: nil)
            // Wait up to 90 s for the watch to report 102 (installed) or 103 (failed)
            for _ in 0..<90 where self.lastInstallStatus != 102 && self.lastInstallStatus != 103 {
                try? await Task.sleep(for: .seconds(1))
            }
            if let apps = try? await session.installedApps() {
                self.installedApps = apps
                self.installedAppsLoaded = true
                let mine = apps.contains { $0.package == app.package }
                self.append(mine ? .success : .error, mine ? L("\(app.name) is installed on the watch 🎉", "\(app.name) saatte kurulu 🎉")
                            : L("\(app.name) is not on the watch. For error 103 see README > Troubleshooting",
                                "\(app.name) saatin listesinde yok. 103 hatası için README > Troubleshooting"))
                // 103 wins: an older build of the same package may still be on the watch
                let why103 = Self.installFailureHint(percent: self.lastInstallPercent)
                if self.lastInstallStatus == 103 {
                    self.appInstallStatus = AppInstallStatus(text: L("The watch rejected \(app.name) (103)", "Saat \(app.name) uygulamasını reddetti (103)"), ok: false, hint: why103)
                } else {
                    self.appInstallStatus = mine ? AppInstallStatus(text: L("\(app.name) installed", "\(app.name) kuruldu"), ok: true)
                        : AppInstallStatus(text: L("\(app.name) could not be installed", "\(app.name) kurulamadı"), ok: false, hint: why103)
                }
            } else if self.lastInstallStatus == 102 {
                // The list could not be read, but the watch reported the install itself
                self.appInstallStatus = AppInstallStatus(text: L("\(app.name) installed", "\(app.name) kuruldu"), ok: true)
            }
        }
    }

    // The OpenHarmony lite installer (gt_bundle_installer.cpp) reports 10% before the signature and profile check and 50%
    // after it; the package content (config.json, icons, version) is checked after 50%.
    static func installFailureHint(percent: Int?) -> String {
        switch percent {
        case .some(let p) where p < 50:
            return L("It stopped at the signature check: most likely the profile doesn't contain this watch's UDID, the package name doesn't match the profile, or the certificate isn't accepted.",
                     "İmza kontrolünde durdu: büyük ihtimalle profilde bu saatin UDID'si yok, paket adı profille uyuşmuyor ya da sertifika kabul edilmiyor.")
        case .some:
            return L("The signature was accepted; the watch rejected the package itself: config.json, the icons (icon_small too), a version.code that isn't higher than the installed one, or a different certificate than the installed build.",
                     "İmza kabul edildi, saat paketin kendisini reddetti: config.json, simgeler (icon_small dahil), kurulu sürümden büyük olmayan bir version.code ya da kurulu sürümden farklı bir sertifika.")
        case nil:
            return L("Usually the signing profile doesn't contain this watch's UDID, or version.code is not higher than the installed one.",
                     "Genelde imza profilinde bu saatin UDID'si yoktur ya da version.code kurulu sürümden büyük değildir.")
        }
    }

    // Uploads a watch face package (.hwt from Huawei Theme Studio), then follows it until the watch lists it
    // (WatchFaceService). Stages: checked → transferred → confirmed by the watch → installed (listed) → active.
    func installWatchFace(_ url: URL, title displayTitle: String? = nil, replacing target: WatchFaceService.Installed? = nil) {
        guard busy == nil else { return }
        watchAppProgress = nil
        setFaceStage(.validating)
        run(L("Installing the watch face…", "Kadran saate yükleniyor…")) { session in
            defer { self.watchAppProgress = nil }
            do {
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                let face = try WatchFacePackage(hwt: Data(contentsOf: url))
                let title = displayTitle ?? face.title
                self.append(.info, L("Watch face: \(title), screen \(face.screen), version \(face.version), \(face.bin.count / 1024) KB, files: \(face.files.count)",
                                     "Kadran: \(title), ekran \(face.screen), sürüm \(face.version), \(face.bin.count / 1024) KB, dosya: \(face.files.count)"))
                face.warnings.forEach { self.append(.info, L("Package: ", "Paket: ") + $0) }

                if self.watchFaceParams == nil { self.watchFaceParams = try? await session.watchFaceParams() }
                let compatibility = WatchFaceCompatibility.evaluate(screenCode: face.screen, device: self.watchFaceParams)
                self.watchFaceCompatibility = compatibility
                self.append(compatibility.blocksInstall ? .error : .info, compatibility.label)
                guard !compatibility.blocksInstall else {
                    self.setFaceStage(.failed(compatibility.label))
                    return
                }

                // The list before the upload, to recognise the new face even if the watch lists it under another name
                let before = try? await session.installedWatchFaces()
                self.append(.info, L("Watch faces before the upload: ", "Yüklemeden önceki kadranlar: ") + WatchFaceInstallCheck.describe(before))

                // Replace method (WristMirror): overwrite an existing face. Bump its version, ask the watch to accept
                // the new version (0x27/0x03), and only upload when it answers need=1. Always the watchface.bin.
                // Otherwise the normal path: a random numeric name with a version suffix and the chosen upload method.
                let name: String
                let payload: [UInt8]
                var replacedVersion: String?
                if let target {
                    guard let newVersion = WatchFaceService.nextVersion(target.version) else {
                        self.setFaceStage(.failed(L("the face on the watch has no numeric version to bump (\(target.version))",
                                                    "saatteki kadranın artırılacak sayısal bir sürümü yok (\(target.version))")))
                        self.append(.error, self.watchFaceStage.label)
                        return
                    }
                    name = target.name + "_" + newVersion
                    replacedVersion = newVersion
                    payload = face.bin
                    self.append(.info, L("Replace method: overwriting \(self.watchFaceTitle(target)) (\(target.name) \(target.version) → \(newVersion)), \(payload.count) bytes",
                                         "Değiştirme yöntemi: \(self.watchFaceTitle(target)) üstüne yazılıyor (\(target.name) \(target.version) → \(newVersion)), \(payload.count) bayt"))
                    let (error, need) = try await session.beginFaceReplacement(name: target.name, version: newVersion)
                    self.append(.info, L("Watch replace answer: result \(error.map(String.init) ?? "none"), need \(need.map(String.init) ?? "none")",
                                         "Saatin değiştirme cevabı: sonuç \(error.map(String.init) ?? "yok"), need \(need.map(String.init) ?? "yok")"))
                    if !WatchFaceService.operationSucceeded(error), let error {
                        self.setFaceStage(.failed(String(format: L("the watch refused the replacement (0x%X)", "saat değiştirmeyi reddetti (0x%X)"), error)))
                        self.append(.error, self.watchFaceStage.label)
                        return
                    }
                    guard need == 1 else {
                        self.setFaceStage(.failed(L("the watch did not ask for the file (need=\(need.map(String.init) ?? "none")); this firmware may not allow the replace method",
                                                    "saat dosyayı istemedi (need=\(need.map(String.init) ?? "yok")); bu yazılım değiştirme yöntemine izin vermiyor olabilir")))
                        self.append(.error, self.watchFaceStage.label)
                        return
                    }
                } else {
                let method = WatchFaceUploadMethod.current.resolved(deviceName: self.deviceName)
                name = method.uploadName(number: WatchFaceUploadMethod.freeNumber(avoiding: before), faceVersion: face.version)
                payload = method.payload(bin: face.bin, package: face.package)
                let engine = self.watchFaceParams.map { L(", watch engine \($0.maxVersion.isEmpty ? "?" : $0.maxVersion)", ", saat motoru \($0.maxVersion.isEmpty ? "?" : $0.maxVersion)") } ?? ""
                self.append(.info, L("Upload method \(method.label): \(payload.count) bytes as \(name) (face version \(face.version)\(engine), watchface.bin \(face.binWasZipped ? "inside a zip" : "is the file itself"))",
                                     "Yükleme yöntemi \(method.label): \(payload.count) bayt, ad \(name) (kadran sürümü \(face.version)\(engine), watchface.bin \(face.binWasZipped ? "zip içinde" : "dosyanın kendisi"))"))
                }
                let faceName = WatchFaceService.split(name).name
                self.faceConfirms[faceName] = nil
                self.lastFaceConfirm = nil
                self.setFaceStage(.transferring(0))
                try await session.uploadFile(payload, name: name, type: FileUpload.FileType.watchface) { fraction in
                    self.watchAppProgress = fraction
                    self.setFaceStage(.transferring(fraction))
                }
                self.watchAppProgress = nil
                self.setFaceStage(.transferred)
                self.append(.success, L("Transfer finished (the watch accepted the file as \(faceName)). Waiting for it to confirm and list the face…",
                                        "Aktarım bitti (saat dosyayı \(faceName) olarak aldı). Saatin kadranı onaylayıp listelemesi bekleniyor…"))

                // A watch that does not answer the face list (0x27/0x02) cannot be followed: report it as before
                guard before != nil else {
                    session.stopTrace()
                    let done = L("Watch face sent. On the watch, touch and hold the watch face and pick \(title).",
                                 "Kadran gönderildi. Saatte kadrana basılı tut ve listeden \(title) kadranını seç.")
                    self.setFaceStage(.transferred)
                    self.watchFaceStatus = done
                    self.append(.success, done)
                    return
                }

                // The watch sends WatchfaceConfirm (0x27/0x05) once it has stored the face; HuaweiSession answers it at
                // any time. Gadgetbridge has no deadline for it, and storing a face can take a while, so the list is
                // checked every few seconds for up to 90 s instead of once after 20 s.
                let started = Date()
                var after: [WatchFaceService.Installed] = []
                var listChecks = 0
                var outcome = WatchFaceInstallCheck.Outcome.notFound
                var nextListCheck = started.addingTimeInterval(4)
                while Date().timeIntervalSince(started) < 90 {
                    try? await Task.sleep(for: .milliseconds(500))
                    let confirm = self.faceConfirms[faceName] ?? self.lastFaceConfirm
                    if confirm != nil, self.watchFaceStage == .transferred { self.setFaceStage(.confirmedByWatch) }
                    guard Date() >= nextListCheck || (confirm != nil && listChecks == 0) else { continue }
                    nextListCheck = Date().addingTimeInterval(6)
                    listChecks += 1
                    guard let list = try? await session.installedWatchFaces() else { continue }
                    after = list
                    outcome = WatchFaceInstallCheck.evaluate(uploadName: faceName, before: before, after: list, confirm: confirm,
                                                             replacedVersion: replacedVersion)
                    if case .listed = outcome { break }
                }
                session.stopTrace()
                let confirm = self.faceConfirms[faceName] ?? self.lastFaceConfirm
                let waited = Int(Date().timeIntervalSince(started))
                self.append(.info, L("Watch faces after the upload: ", "Yüklemeden sonraki kadranlar: ") + WatchFaceInstallCheck.describe(after)
                            + L(" (\(listChecks) checks in \(waited) s)", " (\(waited) sn içinde \(listChecks) kontrol)"))
                if !after.isEmpty {
                    self.watchFacesOnWatch = after
                    self.watchFacesLoaded = true
                    self.watchFaceTitles = await session.watchFaceNames(after)
                }
                if let confirm, confirm.name != faceName {
                    self.append(.info, L("The watch confirmed the face as \(confirm.fileName), not \(name)", "Saat kadranı \(name) değil \(confirm.fileName) olarak onayladı"))
                }

                switch outcome {
                case .listed(let listed, let match):
                    if match != .uploadName {
                        self.append(.info, L("Found as \(listed.name) (", "\(listed.name) olarak bulundu (")
                                    + (match == .confirmedName ? L("the confirmed name)", "onaylanan ad)") : L("the one new face in the list)", "listedeki tek yeni kadran)")))
                    }
                    self.setFaceStage(listed.isCurrent ? .active : .installed)
                    self.append(.success, self.watchFaceStage.label)
                case .confirmedOnly:
                    self.append(.info, L("The watch confirmed the face but did not list it within \(waited) s. Check the watch face list on the watch.",
                                         "Saat kadranı onayladı ama \(waited) sn içinde listelemedi. Saatteki kadran listesine bak."))
                case .confirmedOther(let other):
                    self.setFaceStage(.failed(L("the watch confirmed a face that was already on it (\(other.name)) and added no new one. Fine if you reinstalled that face; otherwise, on HarmonyOS 6.1 watch faces need Huawei's signature (the Photo watch face doesn't)",
                                                "saat zaten yüklü bir kadranı (\(other.name)) onayladı, yeni kadran eklemedi. O kadranı yeniden kurduysan sorun yok; değilse HarmonyOS 6.1'de kadranlar Huawei imzası istiyor (Fotoğraftan kadran istemiyor)")))
                    self.append(.error, self.watchFaceStage.label)
                case .notFound:
                    // Where it stopped: the last thing the watch did, for the report
                    let status = session.lastUploadResultStatus.map { L(", status \($0)", ", durum \($0)") } ?? ""
                    self.setFaceStage(.failed(L("the watch took the whole file (0x28/0x07\(status), acknowledged) but sent no confirmation (0x27/0x05) and did not list the face within \(waited) s",
                                                "saat dosyanın tamamını aldı (0x28/0x07\(status), onaylandı) ama \(waited) sn içinde onay (0x27/0x05) göndermedi ve kadranı listelemedi")))
                    self.append(.error, self.watchFaceStage.label)
                }
            } catch {
                self.setFaceStage(.failed("\(error)"))
                throw error
            }
        }
    }

    private func setFaceStage(_ stage: WatchFaceInstallStage) {
        watchFaceStage = stage
        watchFaceStatus = stage == .idle ? nil : stage.label
    }

    // A WatchfaceConfirm from the watch (already answered by the session). Report type 2: make the face active,
    // as Gadgetbridge does.
    private func watchFaceConfirmed(_ report: WatchFaceService.ConfirmReport) {
        faceConfirms[report.name] = report
        lastFaceConfirm = report
        guard report.reportType == 2 else { return }
        Task {
            let code = try? await session.activateWatchFace(fileName: report.fileName)
            if !WatchFaceService.operationSucceeded(code), let code {
                append(.error, String(format: L("The watch did not make the face active (0x%X)", "Saat kadranı etkinleştirmedi (0x%X)"), code))
            }
        }
    }

    // Diagnostics (read-only): newer watches (e.g. GT 7) check the debug profile against a different UDID than the one
    // in the security negotiation (#10). Ask for every device info field and report anything that looks like a UDID.
    private func searchInstallerUDID(_ session: HuaweiSession) async {
        guard let tlv = try? await session.productInfoAllTags() else {
            append(.info, L("UDID search: the watch did not answer", "UDID araması: saat cevap vermedi"))
            return
        }
        append(.info, L("UDID search, fields the watch sent: ", "UDID araması, saatin gönderdiği alanlar: ")
               + tlv.items.map { String(format: "%02X:%d", $0.tag, $0.value.count) }.joined(separator: " "))
        var found = 0
        for item in tlv.items {
            let text = String(decoding: item.value, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
            let candidates = [text.count == 64 && text.allSatisfy(\.isHexDigit) ? text.uppercased() : nil,
                              item.value.count == 32 ? item.value.map { String(format: "%02X", $0) }.joined() : nil].compactMap { $0 }
            for candidate in candidates {
                found += 1
                addSecret(candidate)
                let same = candidate.caseInsensitiveCompare(watchUDID ?? "") == .orderedSame
                append(.success, String(format: L("UDID candidate in field 0x%02X: ", "0x%02X alanında UDID adayı: "), item.tag) + candidate
                       + (same ? L(" (same as the Watch tab UDID)", " (Saat sekmesindeki UDID ile aynı)") : L(" (DIFFERENT from the Watch tab UDID)", " (Saat sekmesindeki UDID'den FARKLI)")))
            }
        }
        if found == 0 { append(.info, L("UDID search: no 64-digit UDID in the device info", "UDID araması: saat bilgisinde 64 haneli UDID yok")) }
    }

    private func refreshInfo(_ session: HuaweiSession) async throws {
        let level = try await session.batteryLevel()
        battery = level
        append(.success, L("Battery: \(level)%", "Pil: %\(level)"))
        let info = try await session.productInfo()
        let serial = info.lazy.compactMap { if case .serial(let s) = $0 { return s } else { return nil } }.first
        if let serial { addSecret(serial) }
        if let serial,
           let mac = session.negotiationMAC {
            addSecret(mac)
            let udid = ProductInfo.developerUDID(serial: serial, mac: mac)
            addSecret(udid)
            developerUDID = udid
            let same = udid.caseInsensitiveCompare(watchUDID ?? "") == .orderedSame
            append(.info, same ? L("Developer UDID: same as the UDID above", "Geliştirici UDID'si: yukarıdaki UDID ile aynı")
                               : L("Developer UDID calculated; it differs from the UDID above (see Status)", "Geliştirici UDID'si hesaplandı; yukarıdaki UDID'den farklı (Durum bölümünde)"))
        }
        watchInfo = info
        info.forEach { append(.info, $0.text) }
        deviceName = info.lazy.compactMap { if case .name(let s) = $0 { return s } else { return nil } }.first
        firmware = info.lazy.compactMap { if case .firmware(let s) = $0 { return s } else { return nil } }.first
        // A watch seen for the first time starts in the install mode that suits it; after that the user's choice stays
        let defaults = UserDefaults.standard
        if let deviceName, defaults.string(forKey: Self.replaceModeWatchKey) != deviceName {
            defaults.set(deviceName, forKey: Self.replaceModeWatchKey)
            defaults.set(prefersReplace, forKey: Self.replaceModeKey)
            if prefersReplace {
                append(.info, L("Firmware \(firmware ?? "?"): new faces are refused from 6.0.0.32 on, so watch faces start in \"Write over one\"",
                                "Yazılım \(firmware ?? "?"): 6.0.0.32 ve sonrası yeni kadranı reddediyor, kadranlar \"Yerine yaz\" ile başlıyor"))
            }
        }

        let services = try await session.supportedServices()
        append(.info, L("Services supported by the watch: ", "Saatin desteklediği servisler: ") + services.map { String(format: "%02X", $0) }.joined(separator: " "))
        func report(_ id: UInt8, _ name: String) {
            let has = services.contains(id)
            append(has ? .success : .error, "\(name) (0x\(String(format: "%02X", id))): \(has ? L("YES", "VAR") : L("NO", "YOK"))")
        }
        if services.contains(WatchApps.serviceId), let platform = try? await session.appPlatform() {
            append(.info, L("App platform: ", "Uygulama platformu: ") + WatchApps.describeParams(platform))
            watchAPILevel = WatchApps.apiLevel(platform)
        }
        if UserDefaults.standard.bool(forKey: HuaweiSession.diagnosticsKey) { await searchInstallerUDID(session) }
        report(MusicControl.serviceId, L("Music control", "Müzik kontrolü"))
        report(0x2A, L("App install", "Uygulama kurma"))
        report(0x27, L("Watch faces", "Kadran kurma"))
        if services.contains(WatchFaceService.serviceId), let params = try? await session.watchFaceParams() {
            watchFaceParams = params
            let code = WatchFaceScreen.resolutions.first { $0.value == params.resolution }?.key ?? "?"
            let line = WatchInfoLine.faceScreen(resolution: params.resolution, code: code, engine: params.maxVersion)
            watchInfo.append(line)
            append(.info, line.text)
        }
    }

    // MARK: - Photo watch face

    func sendPhotoFace(_ photo: UIImage) {
        photoFaceDone = false
        run(L("Photo watch face…", "Fotoğraf kadranı…")) { session in
            do {
                self.photoFaceStatus = L("Preparing the photo…", "Fotoğraf hazırlanıyor…")
                if self.watchFaceParams == nil { self.watchFaceParams = try? await session.watchFaceParams() }
                let width = self.watchFaceParams?.width ?? 0, height = self.watchFaceParams?.height ?? 0
                let size = (width > 0 && height > 0) ? (width, height) : (466, 466)
                let current = try await session.rawRequest(WatchFaceService.serviceId, PhotoWatchFace.readCommand,
                                                           PhotoWatchFace.readRequest(), label: L("Photo watch face settings", "Fotoğraf kadranı ayarları"))
                var settings = current.map(PhotoWatchFace.parse) ?? PhotoWatchFace.Settings()
                settings.photo.portrait = 0
                self.photoFaceSettings = settings
                let name = PhotoWatchFace.newPhotoName()
                let fitted = PhotoWatchFace.fit(photo, width: size.0, height: size.1)
                let bin = PhotoWatchFace.encode(fitted, option: settings.imageOption)
                let png = PhotoWatchFace.png(fitted)
                guard !bin.isEmpty, !png.isEmpty else { throw HuaweiAuthError.unexpected(L("could not read the photo", "fotoğraf okunamadı")) }
                self.append(.info, "Photo face: image type \(settings.imageType), option \(settings.imageOption), \(size.0)x\(size.1)")
                self.pendingPhotoFiles = [name: bin]
                self.pendingPhotoPNG = [name: png]
                self.photoWantsPNG = settings.imageType != 2
                self.photoFaceStatus = L("Telling the watch about the new photo…", "Saate yeni fotoğraf bildiriliyor…")
                let reply = try await session.rawRequest(WatchFaceService.serviceId, PhotoWatchFace.saveCommand,
                                                         PhotoWatchFace.saveRequest(photoName: name, settings: settings, photo: settings.photo),
                                                         label: L("Photo watch face", "Fotoğraf kadranı"))
                if let code = reply?.int(0x7F), code != HuaweiPacket.resultSuccess {
                    throw HuaweiAuthError.watchError(String(format: "0x%X", code))
                }
                // The watch now asks for the file itself (watchAskedForFile); wait until it has it
                self.photoFaceStatus = L("Waiting for the watch to ask for the photo…", "Saatin fotoğrafı istemesi bekleniyor…")
                let deadline = Date().addingTimeInterval(180)
                while !self.pendingPhotoFiles.isEmpty && Date() < deadline {
                    try await Task.sleep(for: .milliseconds(500))
                }
                if self.pendingPhotoFiles.isEmpty {
                    self.photoFaceDone = true
                    if let tlv = try? await session.rawRequest(WatchFaceService.serviceId, PhotoWatchFace.readCommand,
                                                               PhotoWatchFace.readRequest(), label: L("Photo watch face settings", "Fotoğraf kadranı ayarları")) {
                        self.photoFaceSettings = PhotoWatchFace.parse(tlv)
                    }
                    self.photoFaceStatus = L("Done: the photo is on the watch's Gallery face.", "Tamam: fotoğraf saatin Galeri kadranında.")
                    self.append(.success, L("Photo watch face set", "Fotoğraf kadranı ayarlandı"))
                } else {
                    self.pendingPhotoFiles = [:]
                    throw HuaweiAuthError.unexpected(L("the watch did not ask for the photo", "saat fotoğrafı istemedi"))
                }
            } catch {
                self.photoFaceStatus = L("Failed: \(error)", "Olmadı: \(error)")
                throw error
            }
        }
    }

    func loadPhotoFaceSettings() {
        run(L("Reading the photo face…", "Fotoğraf kadranı okunuyor…")) { session in
            let tlv = try await session.rawRequest(WatchFaceService.serviceId, PhotoWatchFace.readCommand,
                                                   PhotoWatchFace.readRequest(), label: L("Photo watch face settings", "Fotoğraf kadranı ayarları"))
            self.photoFaceSettings = tlv.map(PhotoWatchFace.parse)
        }
    }

    // Changes the layout of the photo already on the watch; no upload
    func applyPhotoFaceSettings(_ settings: PhotoWatchFace.Settings) {
        guard let name = settings.photoNames.first else { return }
        run(L("Saving…", "Kaydediliyor…")) { session in
            let reply = try await session.rawRequest(WatchFaceService.serviceId, PhotoWatchFace.saveCommand,
                                                     PhotoWatchFace.saveRequest(photoName: name, settings: settings, photo: settings.photo),
                                                     label: L("Photo watch face", "Fotoğraf kadranı"))
            if let code = reply?.int(0x7F), code != HuaweiPacket.resultSuccess {
                throw HuaweiAuthError.watchError(String(format: "0x%X", code))
            }
            let tlv = try await session.rawRequest(WatchFaceService.serviceId, PhotoWatchFace.readCommand,
                                                   PhotoWatchFace.readRequest(), label: L("Photo watch face settings", "Fotoğraf kadranı ayarları"))
            self.photoFaceSettings = tlv.map(PhotoWatchFace.parse)
            self.append(.success, L("Photo face layout saved", "Fotoğraf kadranı düzeni kaydedildi"))
        }
    }

    // 0x28/0x01: the watch asks for a file by name (HwCommonFileMgr.handleDeviceRequest)
    private func watchAskedForFile(_ name: String, type: Int, request: HuaweiTLV) {
        guard let bin = pendingPhotoFiles[name] else {
            append(.info, L("The watch asked for \(name), which this app doesn't have", "Saat \(name) dosyasını istedi; uygulamada yok"))
            var reply = HuaweiTLV().with(0x01, Array(name.utf8)).with(0x02, [UInt8(truncatingIfNeeded: type)])
            reply = reply.with(0x7F, .bigEndian(UInt32(140006)))
            session.send(FileUpload.serviceId, 0x01, reply)
            return
        }
        // HwCommonFileMgr: the PNG goes out when the watch asks for resource type 1 or doesn't use .bin images, else the .bin
        let resource = request.int(0x05) ?? -1
        let sendPNG = resource == 1 || photoWantsPNG
        let data = sendPNG ? (pendingPhotoPNG[name] ?? bin) : bin
        append(.info, "Photo face: the watch asks for \(name), type \(type), resource \(resource); sending \(sendPNG ? "PNG" : ".bin") (\(data.count) B)")
        session.send(FileUpload.serviceId, 0x01, PhotoWatchFace.fileRequestReply(name: name, type: UInt8(truncatingIfNeeded: type), request: request))
        photoFaceStatus = L("Sending the photo…", "Fotoğraf gönderiliyor…")
        Task {
            do {
                try await session.uploadFile(data, name: name, type: PhotoWatchFace.fileType) { [weak self] progress in
                    self?.watchAppProgress = progress
                }
                self.watchAppProgress = nil
                self.pendingPhotoFiles[name] = nil
                self.pendingPhotoPNG[name] = nil
            } catch {
                self.watchAppProgress = nil
                self.append(.error, L("Sending the photo failed: \(error)", "Fotoğraf gönderilemedi: \(error)"))
            }
        }
    }

    // MARK: - Health

    func loadHealth() {
        guard isPaired, !healthLoading else { return }
        healthLoading = true
        healthError = nil
        Task {
            do {
                healthTotals = try await session.healthTotals()
                let end = Date()
                healthSamples = try await session.healthSamples(from: end.addingTimeInterval(-24 * 3600), to: end)
                    .sorted { $0.time < $1.time }
                healthUpdated = end
            } catch {
                healthError = "\(error)"
                append(.error, L("Health data: \(error)", "Sağlık verisi: \(error)"))
            }
            healthLoading = false
        }
    }

    // MARK: - Health sync

    /// One health sync now (manual or background refresh); false when not paired or a stream failed
    func syncHealth(reason: String) async -> Bool {
        guard isPaired else { return false }
        return await companion.sync(session, reason: reason)
    }

    // MARK: - Live heart rate

    func setHeartStreaming(_ on: Bool) {
        guard isPaired || !on else { return }
        session.setHeartRateStream(on)
        heartStreaming = on
        if on {
            recentBPM = []
            heartRate = nil
            lastRR = nil
            append(.info, L("Live heart rate: asked the watch to start measuring", "Canlı nabız: saatten ölçüme başlamasını istedik"))
        } else {
            append(.info, L("Live heart rate stopped", "Canlı nabız durduruldu"))
        }
    }

    private func receiveBeats(_ beats: [HeartRateStream.Beat]) {
        for beat in beats {
            guard let bpm = beat.bpm else { continue }
            lastRR = beat.rrMs
            recentBPM.append(bpm)
            if recentBPM.count > 5 { recentBPM.removeFirst() }
            heartRate = recentBPM.reduce(0, +) / recentBPM.count
            heartBeatCount += 1
        }
    }

    private func run(_ label: String, _ work: @escaping (HuaweiSession) async throws -> Void) {
        guard busy == nil else { return }
        busy = label
        Task {
            do {
                try await work(session)
            } catch {
                append(.error, "\(error)")
            }
            busy = nil
        }
    }

    // MARK: - Writing

    private var maxWriteLength: Int {
        guard let peripheral, let writeCharacteristic else { return 182 }
        return peripheral.maximumWriteValueLength(for: writeType(writeCharacteristic))
    }

    private func writeType(_ characteristic: CBCharacteristic) -> CBCharacteristicWriteType {
        characteristic.properties.contains(.write) ? .withResponse : .withoutResponse
    }

    // One frame; split raw if it is larger than the BLE write limit
    private func write(_ frame: [UInt8]) {
        guard let peripheral, let characteristic = writeCharacteristic else {
            append(.error, L("The Huawei channel is not ready", "Huawei kanalı hazır değil"))
            return
        }
        let type = writeType(characteristic)
        let maxChunk = peripheral.maximumWriteValueLength(for: type)
        var offset = 0
        while offset < frame.count {
            let end = min(offset + maxChunk, frame.count)
            peripheral.writeValue(Data(frame[offset..<end]), for: characteristic, type: type)
            offset = end
        }
    }

    private func handle(_ packet: HuaweiPacket) {
        var header = String(format: L("Packet: service 0x%02X, command 0x%02X", "Paket: servis 0x%02X, komut 0x%02X"), packet.serviceId, packet.commandId)
        if packet.isEncrypted { header += L(" (encrypted, could not decrypt)", " (şifreli, çözülemedi)") }
        append(.received, header)

        if let tlv = packet.tlv {
            append(.info, "TLV: \(String(tlv.description.prefix(300)))", dump: true)
        } else {
            append(.info, L("Body: ", "Gövde: ") + Array(packet.body.prefix(100)).hex, dump: true)
        }

        if let code = packet.resultCode, code != HuaweiPacket.resultSuccess,
           !(packet.serviceId == WatchFaceService.serviceId && packet.commandId == WatchFaceService.operationCommand && code == 0) {
            append(.error, String(format: L("The watch returned error code 0x%X (%d)", "Saat hata kodu döndü: 0x%X (%d)"), code, code))
        }

        if packet.serviceId == 0x01, packet.commandId == 0x08, let level = packet.tlv?.int(0x01) {
            battery = level
        }
    }

    // MARK: - Privacy

    // A value is masked both as text and as it appears in raw packets (hex of its ASCII)
    private func addSecret(_ value: String) {
        guard value.count >= 6 else { return }
        _ = Redactor.registerSecret(value)
        let hexCompact = Array(value.utf8).map { String(format: "%02X", $0) }.joined()
        let hexSpaced = Array(value.utf8).map { String(format: "%02X", $0) }.joined(separator: " ")
        for form in [value, hexCompact, hexSpaced] where !secrets.contains(form) {
            secrets.append(form)
        }
        secrets.sort { $0.count > $1.count }
        objectWillChange.send()
    }

    // MAC addresses (AA:BB:CC:DD:EE:FF) are always masked
    private static let macPattern = try! NSRegularExpression(pattern: "([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}")

    func display(_ entry: LogEntry) -> String {
        if entry.isDump, !revealIdentity {
            // Raw packet dumps can contain pieces of identity details
            let head = entry.text.split(separator: ":", maxSplits: 1).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            return head + ": (hidden)"
        }
        return display(entry.text)
    }

    // Secrets, MAC addresses, long hex (keys, tokens) and long digit runs (serials, IMEI) are never printed
    private func consoleSafe(_ text: String) -> String {
        var result = text
        for secret in secrets { result = result.replacingOccurrences(of: secret, with: "••••") }
        let range = NSRange(result.startIndex..., in: result)
        result = Self.macPattern.stringByReplacingMatches(in: result, range: range, withTemplate: "••:••:••:••:••:••")
        return Redactor.redact(result)
    }

    func display(_ text: String) -> String {
        guard !revealIdentity else { return text }
        var result = text
        for secret in secrets { result = result.replacingOccurrences(of: secret, with: "••••") }
        let range = NSRange(result.startIndex..., in: result)
        return Self.macPattern.stringByReplacingMatches(in: result, range: range, withTemplate: "••:••:••:••:••:••")
    }

    func clearLog() { log.removeAll() }

    // The log is always English, whatever the app's language: logs pasted into issues read the same for everyone
    private func append(_ kind: LogKind, _ text: @autoclosure () -> String, dump: Bool = false) {
        let text = AppLanguage.inEnglish(text)
        // The console (Xcode, device logs) always gets the redacted form, whatever "show identity" is set to
        print("[HuaSideload] \(consoleSafe(text))")
        log.append(LogEntry(kind: kind, text: text, isDump: dump))
        if log.count > 1000 { log.removeFirst(log.count - 1000) }
    }

    private static func describe(_ properties: CBCharacteristicProperties) -> String {
        var parts: [String] = []
        if properties.contains(.read) { parts.append("read") }
        if properties.contains(.write) { parts.append("write") }
        if properties.contains(.writeWithoutResponse) { parts.append("writeNoResp") }
        if properties.contains(.notify) { parts.append("notify") }
        if properties.contains(.indicate) { parts.append("indicate") }
        return parts.joined(separator: ",")
    }
}

// MARK: - What features use from the core

extension WatchLink: WatchFeatureHost {
    func bridge(for package: String) -> WatchAppBridge? {
        if let bridge = bridges[package] { return bridge }
        guard let fingerprint = (WatchAppCatalog.app(for: package) ?? importedApps.first { $0.package == package })?.fingerprint else { return nil }
        let bridge = WatchAppBridge(session: session, watchPackage: package, watchFingerprint: fingerprint,
                                    log: { [weak self] kind, text in self?.append(kind, text) })
        bridge.onMessage = { [weak self] message in self?.route(message, from: package) }
        bridges[package] = bridge
        return bridge
    }

    func showOnMusicScreen(top: String, main: String, playing: Bool, volumePercent: Int) {
        guard isPaired else { return }
        Task { await session.setMusicInfo(artist: top, title: main, playing: playing, volume: volumePercent * 15 / 100) }
    }

    func log(_ kind: LogKind, _ text: @autoclosure () -> String) {
        append(kind, text())
    }
}

// MARK: - CBCentralManagerDelegate

extension WatchLink: @preconcurrency CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        bluetoothManagerState = central.state
        append(.info, "Bluetooth: \(bluetoothState)")
        if central.state == .poweredOn { reconnectLastWatch() }
    }

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        guard let restored = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral])?.first else { return }
        peripheral = restored
        restored.delegate = self
        wantsConnection = true
        append(.info, L("iOS relaunched the app in the background for the watch", "iOS uygulamayı saat için arka planda yeniden açtı"))
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let rssi = RSSI.intValue == 127 ? nil : RSSI.intValue
        if advertisedMAC[peripheral.identifier] == nil,
           let data = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data,
           let mac = LegacyPairing.macFromAdvertisement([UInt8](data), name: name ?? peripheral.name) {
            advertisedMAC[peripheral.identifier] = mac
        }
        upsert(peripheral, name: name, rssi: rssi, systemConnected: false, advertisesHuawei: services.contains(huaweiService))
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        isConnecting = false
        let name = peripheral.name ?? L("Unnamed device", "İsimsiz cihaz")
        connectedName = name
        append(.success, L("Connected: \(name). Discovering services…", "Bağlandı: \(name). Servisler aranıyor…"))
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        isConnecting = false
        append(.error, L("Could not connect: ", "Bağlanamadı: ") + (error?.localizedDescription ?? L("unknown error", "bilinmeyen hata")))
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        isConnecting = false
        let wasPairing = ![PairingStage.none, .channelReady].contains(pairingStage)
        resetConnectionState()
        if wasPairing { pairingStage = .connectionLost }
        if let error {
            append(.error, L("Connection lost: ", "Bağlantı koptu: ") + error.localizedDescription)
        } else {
            append(.info, L("Disconnected", "Bağlantı kesildi"))
        }
        if wantsConnection {
            append(.info, L("Trying to reconnect…", "Yeniden bağlanmaya çalışılıyor…"))
            self.peripheral = peripheral
            isConnecting = true
            central.connect(peripheral)
        } else {
            self.peripheral = nil
        }
    }
}

// MARK: - CBPeripheralDelegate

extension WatchLink: @preconcurrency CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            append(.error, L("Could not read services: ", "Servisler alınamadı: ") + error.localizedDescription)
            return
        }
        let services = peripheral.services ?? []
        append(.info, L("\(services.count) services: ", "\(services.count) servis bulundu: ") + services.map(\.uuid.uuidString).joined(separator: ", "))
        servicesAwaitingCharacteristics = services.count
        for service in services {
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        servicesAwaitingCharacteristics -= 1
        if let error {
            append(.error, L("Could not read characteristics of \(service.uuid.uuidString): ", "\(service.uuid.uuidString) karakteristikleri alınamadı: ") + error.localizedDescription)
        }
        for c in service.characteristics ?? [] {
            append(.info, "  \(service.uuid.uuidString) / \(c.uuid.uuidString) [\(Self.describe(c.properties))]")
            guard service.uuid == huaweiService else { continue }
            if c.uuid == writeUUID {
                writeCharacteristic = c
            } else if c.uuid == notifyUUID {
                peripheral.setNotifyValue(true, for: c)
            }
        }

        if servicesAwaitingCharacteristics == 0 && !(peripheral.services ?? []).contains(where: { $0.uuid == huaweiService }) {
            append(.error, L("This device has no Huawei service (FE86). Is it the right device? The watch may not expose it over BLE.", "Bu cihazda Huawei servisi (FE86) yok. Doğru cihaz mı? Saat BLE üzerinden bu servisi açmıyor olabilir."))
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == notifyUUID else { return }
        if let error {
            append(.error, L("Could not open the notify channel: ", "Bildirim kanalı açılamadı: ") + error.localizedDescription)
            return
        }
        huaweiChannelReady = characteristic.isNotifying && writeCharacteristic != nil
        if huaweiChannelReady {
            pairingStage = .channelReady
            append(.success, L("Huawei channel ready. BLE write limit: \(maxWriteLength) bytes", "Huawei kanalı hazır. BLE yazma sınırı: \(maxWriteLength) bayt"))
            if hasSavedPairing {
                append(.info, L("Saved pairing found, pairing automatically…", "Kayıtlı eşleşme var, otomatik eşleşiliyor…"))
                pair()
            } else {
                append(.info, L("Not paired yet. Start with 'Pair'.", "Henüz eşleşme yok. 'Eşleş' ile başla."))
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            append(.error, L("Write error: ", "Yazma hatası: ") + error.localizedDescription)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            append(.error, L("Read error: ", "Okuma hatası: ") + error.localizedDescription)
            return
        }
        guard let data = characteristic.value, characteristic.uuid == notifyUUID else { return }
        let bytes = [UInt8](data)
        append(.received, L("Raw data (\(bytes.count) bytes): ", "Ham veri (\(bytes.count) bayt): ") + Array(bytes.prefix(64)).hex + (bytes.count > 64 ? " …" : ""), dump: true)

        for result in parser.feed(bytes) {
            switch result {
            case .success(let packet): handle(session.receive(packet))
            case .failure(let error): append(.error, error.description)
            }
        }
    }
}
