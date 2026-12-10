import SwiftUI
import WatchCore

// Health tab sections of the companion: sync, Apple Health, what the watch measured, exports, local network, privacy.
// Only stored readings are shown; a metric the watch never measured has no row.
struct CompanionSections: View {
    @ObservedObject var link: WatchLink
    @ObservedObject var companion: CompanionSync
    @ObservedObject var lan: LocalNetworkSync
    @State private var exportRange: CompanionSync.ExportRange = .month
    @State private var exportURLs: [URL] = []
    @State private var exporting = false
    @State private var exportError: String?
    @State private var confirmDelete = false

    var body: some View {
        syncSection
        healthKitSection
        latestSection
        if !companion.recentSleep.isEmpty { sleepSection }
        if !companion.recentWorkouts.isEmpty { workoutSection }
        exportSection
        lanSection
        privacySection
    }

    // MARK: Sync

    private var syncSection: some View {
        Section {
            if let watch = companion.watchDescription {
                LabeledContent(L("Watch", "Saat"), value: watch)
            }
            switch companion.phase {
            case .syncing(let what):
                HStack { ProgressView(); Text(what).foregroundStyle(.secondary) }
            case .idle:
                if let last = companion.lastSync {
                    LabeledContent(L("Last sync", "Son eşitleme"), value: last.formatted(.relative(presentation: .named)))
                } else {
                    Text(L("Not synced yet", "Henüz eşitlenmedi")).foregroundStyle(.secondary)
                }
            }
            if let summary = companion.lastSummary {
                Text(summary).font(.caption).foregroundStyle(.secondary)
            }
            if let error = companion.lastError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            Button {
                Task { _ = await link.syncHealth(reason: "manual") }
            } label: {
                Label(L("Sync now", "Şimdi eşitle"), systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(!link.isPaired || companion.isSyncing)
            Toggle(L("Sync automatically", "Otomatik eşitle"), isOn: $companion.autoSync)
        } header: {
            Text(L("Health sync", "Sağlık eşitleme"))
        } footer: {
            Text(L("Reads steps, heart rate, SpO2, sleep, stress, HRV and workouts from the watch on each connection (at most every 15 minutes) and in the background. The first sync reads everything the watch still holds.",
                   "Her bağlantıda (en sık 15 dakikada bir) ve arka planda saatten adım, nabız, SpO2, uyku, stres, HRV ve antrenmanları okur. İlk eşitleme saatteki tüm verileri okur."))
        }
        .task { await companion.refreshDisplay() }
    }

    // MARK: Apple Health

    private var healthKitSection: some View {
        Section {
            Toggle(L("Write to Apple Health", "Apple Sağlık'a yaz"), isOn: Binding(
                get: { companion.healthKitEnabled },
                set: { on in
                    if on { Task { await companion.enableHealthKit() } } else { companion.healthKitEnabled = false }
                }))
            .disabled(!HealthKitWriter.isAvailable)
        } header: {
            Text("Apple Health")
        } footer: {
            Text(L("Written: steps, active energy, distance, heart rate, resting heart rate, SpO2, VO2 max, sleep stages and workouts with routes, without duplicates. Kept only on this iPhone (no matching Apple Health type): stress, HRV (RMSSD), skin temperature, sleep score, altitude.",
                   "Yazılanlar: adım, aktif enerji, mesafe, nabız, dinlenme nabzı, SpO2, VO2 maks, uyku evreleri ve rotalı antrenmanlar; tekrar olmadan. Yalnızca bu iPhone'da kalanlar (Apple Sağlık'ta karşılığı yok): stres, HRV (RMSSD), cilt sıcaklığı, uyku puanı, rakım."))
        }
    }

    // MARK: Latest readings

    private var latestSection: some View {
        Section {
            let kinds = MetricKind.allCases.filter { companion.latest[$0] != nil }
            if kinds.isEmpty {
                Text(L("No readings stored yet", "Henüz kayıtlı ölçüm yok")).foregroundStyle(.secondary)
            }
            ForEach(kinds, id: \.self) { kind in
                if let sample = companion.latest[kind] {
                    HStack {
                        Text(Self.name(kind))
                        Spacer()
                        VStack(alignment: .trailing) {
                            Text(Self.format(sample)).monospacedDigit()
                            Text(sample.end.formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } header: {
            Text(L("Latest from the watch", "Saatten son ölçümler"))
        } footer: {
            let total = companion.counts.values.reduce(0, +)
            if total > 0 { Text(L("\(total) readings stored on this iPhone", "Bu iPhone'da \(total) ölçüm kayıtlı")) }
        }
    }

    // MARK: Sleep

    private var sleepSection: some View {
        Section(L("Sleep · 14 days", "Uyku · 14 gün")) {
            ForEach(companion.recentSleep, id: \.syncID) { night in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(night.start.formatted(date: .abbreviated, time: .shortened) + " – " + night.end.formatted(date: .omitted, time: .shortened))
                        Spacer()
                        Text(Self.duration(night.end.timeIntervalSince(night.start))).monospacedDigit()
                    }
                    Text(Self.stageSummary(night)).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: Workouts

    private var workoutSection: some View {
        Section(L("Workouts · 60 days", "Antrenmanlar · 60 gün")) {
            ForEach(companion.recentWorkouts, id: \.syncID) { w in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(w.activity.rawValue.capitalized)
                        Spacer()
                        Text(Self.duration(w.activeDuration ?? w.end.timeIntervalSince(w.start))).monospacedDigit()
                    }
                    Text([w.start.formatted(date: .abbreviated, time: .shortened),
                          w.distanceMeters.map { String(format: "%.2f km", $0 / 1000) },
                          w.activeEnergyKcal.map { String(format: "%.0f kcal", $0) },
                          w.route.isEmpty ? nil : L("GPS route", "GPS rotası")].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: Export

    private var exportSection: some View {
        Section {
            Picker(L("Range", "Aralık"), selection: $exportRange) {
                ForEach(CompanionSync.ExportRange.allCases) { Text($0.label).tag($0) }
            }
            Button {
                exporting = true
                exportError = nil
                Task {
                    do { exportURLs = try await companion.exportToFolder(range: exportRange) } catch { exportError = "\(error)" }
                    exporting = false
                }
            } label: {
                HStack { Label(L("Prepare export", "Dışa aktarımı hazırla"), systemImage: "doc.zipper"); if exporting { Spacer(); ProgressView() } }
            }
            .disabled(exporting)
            if !exportURLs.isEmpty {
                ShareLink(items: exportURLs) {
                    Label(L("Share \(exportURLs.count) files", "\(exportURLs.count) dosyayı paylaş"), systemImage: "square.and.arrow.up")
                }
            }
            if let exportError { Text(exportError).font(.caption).foregroundStyle(.red) }
        } header: {
            Text(L("Export", "Dışa aktar"))
        } footer: {
            Text(L("JSON (everything), CSV (readings, sleep, workouts), GPX and FIT per workout. Times are UTC with original timestamps.",
                   "JSON (her şey), CSV (ölçümler, uyku, antrenmanlar), antrenman başına GPX ve FIT. Zamanlar UTC, orijinal zaman damgalarıyla."))
        }
        .onChange(of: exportRange) { _, _ in exportURLs = [] }
    }

    // MARK: Local network

    private var lanSection: some View {
        Section {
            Toggle(L("Serve export on Wi-Fi", "Dışa aktarımı Wi-Fi'da sun"), isOn: Binding(
                get: { lan.isRunning },
                set: { on in on ? lan.start() : lan.stop() }))
            if lan.isRunning {
                Picker(L("Range", "Aralık"), selection: $lan.range) {
                    ForEach(CompanionSync.ExportRange.allCases) { Text($0.label).tag($0) }
                }
                if let address = lan.address { LabeledContent(L("Address", "Adres"), value: address).textSelection(.enabled) }
                if let code = lan.code { LabeledContent(L("Code", "Kod"), value: code).font(.body.monospaced()).textSelection(.enabled) }
                if let status = lan.status { Text(status).font(.caption).foregroundStyle(.secondary) }
            }
        } header: {
            Text(L("Local network sync", "Yerel ağ eşitleme"))
        } footer: {
            Text(L("Off by default. While on (10 minutes at most), a computer on the same Wi-Fi can fetch the export with tools/pc/lan_pull.py and the code above. The data is encrypted with that code, which never leaves this screen. No cloud.",
                   "Varsayılan olarak kapalı. Açıkken (en fazla 10 dakika) aynı Wi-Fi'daki bir bilgisayar, tools/pc/lan_pull.py ve yukarıdaki kodla dışa aktarımı alabilir. Veri bu kodla şifrelenir; kod bu ekrandan çıkmaz. Bulut yok."))
        }
    }

    // MARK: Privacy

    private var privacySection: some View {
        Section {
            Button(role: .destructive) { confirmDelete = true } label: {
                Label(L("Delete health data on this iPhone", "Bu iPhone'daki sağlık verilerini sil"), systemImage: "trash")
            }
            .disabled(companion.isSyncing)
            .confirmationDialog(L("Delete the local health database?", "Yerel sağlık veritabanı silinsin mi?"), isPresented: $confirmDelete, titleVisibility: .visible) {
                Button(L("Delete", "Sil"), role: .destructive) { companion.deleteLocalData() }
            } message: {
                Text(L("Readings already written to Apple Health stay there. The next sync reads again what the watch still holds.",
                       "Apple Sağlık'a yazılmış ölçümler orada kalır. Sonraki eşitleme saatte kalan verileri yeniden okur."))
            }
        } header: {
            Text(L("Privacy", "Gizlilik"))
        } footer: {
            Text(L("No account, no Huawei cloud, no analytics or telemetry. Health data stays on this iPhone (not in iCloud backups) and goes to Apple Health only if you turn it on.",
                   "Hesap yok, Huawei bulutu yok, analiz veya telemetri yok. Sağlık verileri bu iPhone'da kalır (iCloud yedeğine girmez) ve yalnızca açarsan Apple Sağlık'a gider."))
        }
    }

    // MARK: Formatting

    static func name(_ kind: MetricKind) -> String {
        switch kind {
        case .steps: return L("Steps", "Adım")
        case .activeEnergy: return L("Active energy", "Aktif enerji")
        case .distance: return L("Distance", "Mesafe")
        case .floorsClimbed: return L("Floors", "Kat")
        case .heartRate: return L("Heart rate", "Nabız")
        case .restingHeartRate: return L("Resting heart rate", "Dinlenme nabzı")
        case .oxygenSaturation: return L("Blood oxygen", "Kan oksijeni")
        case .hrvRMSSD: return "HRV (RMSSD)"
        case .hrvSDNN: return "HRV (SDNN)"
        case .stress: return L("Stress", "Stres")
        case .skinTemperature: return L("Skin temperature", "Cilt sıcaklığı")
        case .bodyTemperature: return L("Body temperature", "Vücut sıcaklığı")
        case .respiratoryRate: return L("Breathing rate", "Solunum hızı")
        case .vo2Max: return "VO2 max"
        case .sleepScore: return L("Sleep score", "Uyku puanı")
        case .altitude: return L("Altitude", "Rakım")
        }
    }

    static func format(_ s: HealthSample) -> String {
        switch s.kind {
        case .steps, .floorsClimbed: return String(format: "%.0f", s.value)
        case .activeEnergy: return String(format: "%.0f kcal", s.value)
        case .distance, .altitude: return String(format: "%.0f m", s.value)
        case .heartRate, .restingHeartRate: return String(format: "%.0f bpm", s.value)
        case .oxygenSaturation: return String(format: "%.0f %%", s.value)
        case .hrvRMSSD, .hrvSDNN: return String(format: "%.0f ms", s.value)
        case .stress, .sleepScore: return String(format: "%.0f", s.value)
        case .skinTemperature, .bodyTemperature: return String(format: "%.1f °C", s.value)
        case .respiratoryRate: return String(format: "%.0f /min", s.value)
        case .vo2Max: return String(format: "%.1f", s.value)
        }
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        return String(format: "%d:%02d h", minutes / 60, minutes % 60)
    }

    static func stageSummary(_ night: SleepSession) -> String {
        var minutes: [SleepStage: Int] = [:]
        for segment in night.segments { minutes[segment.stage, default: 0] += Int(segment.end.timeIntervalSince(segment.start) / 60) }
        let order: [(SleepStage, String)] = [(.deep, L("deep", "derin")), (.light, L("light", "hafif")), (.rem, "REM"),
                                            (.awake, L("awake", "uyanık")), (.asleepUnspecified, L("asleep", "uykuda"))]
        var parts = order.compactMap { stage, label in minutes[stage].map { "\(label) \($0 / 60):\(String(format: "%02d", $0 % 60))" } }
        if let score = night.score { parts.append(L("score \(score)", "puan \(score)")) }
        if night.isNap { parts.append(L("nap", "şekerleme")) }
        return parts.joined(separator: " · ")
    }
}
