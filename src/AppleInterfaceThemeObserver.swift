import AppKit
import Foundation

@main
struct AppleInterfaceThemeObserver {
    static func main() {
        // launchd redirects stdout to a file; flush each log line promptly.
        setvbuf(stdout, nil, _IOLBF, 0)

        let scriptPath = ("~/Library/Application Support/macos-terminal-appearance-auto/sync-terminal-profile.sh" as NSString)
            .expandingTildeInPath
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        let synchronizer = TerminalProfileSynchronizer(scriptURL: URL(fileURLWithPath: scriptPath)) {
            application.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? "Dark" : "Light"
        }

        // Observe the resolved appearance, not a preference key that may lag an Auto change.
        let appearanceObservation = application.observe(\.effectiveAppearance) { _, _ in
            DispatchQueue.main.async { synchronizer.sync() }
        }

        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main
        ) { _ in
            print("\(Date()) AppleInterfaceThemeChangedNotification received")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { synchronizer.sync() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { synchronizer.sync() }
        }

        // Distributed notifications missed during sleep are not redelivered.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { _ in
            print("\(Date()) system woke from sleep")
            synchronizer.sync(force: true)
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey]
                as? NSRunningApplication, app.bundleIdentifier == "com.apple.Terminal" else { return }
            print("\(Date()) Terminal launched")
            synchronizer.sync(force: true)
        }

        application.finishLaunching()
        synchronizer.sync(force: true)

        let reconciliationTimer = Timer(timeInterval: 30, repeats: true) { _ in
            synchronizer.sync()
        }
        reconciliationTimer.tolerance = 3
        RunLoop.main.add(reconciliationTimer, forMode: .common)

        withExtendedLifetime(appearanceObservation) {
            application.run()
        }
    }
}
