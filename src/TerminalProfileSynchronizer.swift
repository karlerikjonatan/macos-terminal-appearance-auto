import Foundation

final class TerminalProfileSynchronizer {
    private let scriptURL: URL
    private let readStyle: () -> String
    private(set) var activeSync: Process?
    private var lastSyncedStyle: String?
    private var pendingSync = false
    private var pendingForcedSync = false

    init(scriptURL: URL, readStyle: @escaping () -> String) {
        self.scriptURL = scriptURL
        self.readStyle = readStyle
    }

    func sync(force: Bool = false) {
        guard activeSync == nil else {
            pendingSync = true
            pendingForcedSync = pendingForcedSync || force
            return
        }
        if force {
            lastSyncedStyle = nil
        }

        let style = readStyle()
        guard style != lastSyncedStyle else { return }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [scriptURL.path, style]
        process.terminationHandler = { process in
            DispatchQueue.main.async {
                if process.terminationStatus == 0 {
                    self.lastSyncedStyle = style
                } else {
                    self.lastSyncedStyle = nil
                    // The script reserves 3 for a sync deferred while Terminal is closed.
                    if process.terminationStatus != 3 {
                        print("\(Date()) profile sync failed with exit status \(process.terminationStatus)")
                    }
                }
                self.activeSync = nil
                if self.pendingSync {
                    let force = self.pendingForcedSync
                    self.pendingSync = false
                    self.pendingForcedSync = false
                    self.sync(force: force)
                }
            }
        }
        do {
            try process.run()
            activeSync = process
        } catch {
            print("\(Date()) could not start profile sync: \(error)")
        }
    }
}
