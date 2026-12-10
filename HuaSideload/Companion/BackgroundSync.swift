import BackgroundTasks
import Foundation

// Battery-efficient background sync. Nothing polls:
//  - CoreBluetooth keeps the pending connection to the watch (no timeout, no scanning) and relaunches the app when
//    the watch comes back (state restoration in WatchLink); pairing then triggers a throttled sync.
//  - A background app refresh (iOS decides when, typically every few hours, never more often than asked) syncs
//    an already connected watch, e.g. overnight sleep while the phone is locked.
@MainActor
enum BackgroundSync {
    static var identifier: String { (Bundle.main.bundleIdentifier ?? "HuaSideload") + ".sync" }
    static let interval: TimeInterval = 2 * 3600

    /// Call from App.init, before launch finishes (iOS requirement for BGTaskScheduler)
    static func register(_ link: WatchLink) {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            MainActor.assumeIsolated { handle(task, link: link) }
        }
        schedule()
    }

    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: interval)
        try? BGTaskScheduler.shared.submit(request)
    }

    private static func handle(_ task: BGTask, link: WatchLink) {
        schedule()
        guard link.isPaired, link.companion.autoSync else {
            // Not connected: the pending Bluetooth connection wakes the app when the watch is in range
            task.setTaskCompleted(success: true)
            return
        }
        let work = Task { @MainActor in
            let ok = await link.syncHealth(reason: "background refresh")
            task.setTaskCompleted(success: ok)
        }
        task.expirationHandler = {
            work.cancel()
            Task { @MainActor in link.companion.cancel() }
        }
    }
}
