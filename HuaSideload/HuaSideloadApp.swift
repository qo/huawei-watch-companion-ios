import SwiftUI

@main
struct HuaSideloadApp: App {
    @StateObject private var link: WatchLink

    init() {
        // Created at launch, not when the first view appears: iOS also launches the app in the background (Bluetooth
        // state restoration, background refresh) and the central manager and sync must exist then
        let link = WatchLink()
        _link = StateObject(wrappedValue: link)
        BackgroundSync.register(link)
    }

    var body: some Scene {
        WindowGroup {
            ContentView(link: link)
        }
    }
}
