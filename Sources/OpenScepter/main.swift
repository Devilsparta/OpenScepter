import Cocoa

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var coordinator: AppCoordinator?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Pure menu bar accessory app (no Dock icon, never steals focus).
        NSApp.setActivationPolicy(.accessory)

        Task { @MainActor in
            let coordinator = AppCoordinator()
            self.coordinator = coordinator
            coordinator.start()
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
