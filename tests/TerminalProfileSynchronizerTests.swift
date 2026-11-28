import AppKit
import Foundation

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fatalError(message) }
}

func waitUntil(_ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(5)
    while !condition() && Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
    expect(condition(), "Timed out waiting for synchronization")
}

final class Fixture {
    let directory: URL
    var style = "Light"

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("terminal-appearance-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try """
        cd "$(dirname "$0")" || exit 1
        printf '%s\\n' "$1" >> calls
        while [ -f blocked ]; do sleep 0.01; done
        exit "$(cat status)"
        """.write(to: directory.appendingPathComponent("sync.sh"), atomically: true, encoding: .utf8)
        try setStatus(0)
    }

    func setStatus(_ status: Int) throws {
        try "\(status)\n".write(to: directory.appendingPathComponent("status"), atomically: true, encoding: .utf8)
    }

    func block() throws {
        try "".write(to: directory.appendingPathComponent("blocked"), atomically: true, encoding: .utf8)
    }

    func unblock() throws {
        try FileManager.default.removeItem(at: directory.appendingPathComponent("blocked"))
    }

    var calls: [String] {
        let path = directory.appendingPathComponent("calls")
        guard FileManager.default.fileExists(atPath: path.path) else { return [] }
        do {
            return try String(contentsOf: path, encoding: .utf8).split(separator: "\n").map(String.init)
        } catch {
            fatalError("Could not read sync calls: \(error)")
        }
    }

    func synchronizer() -> TerminalProfileSynchronizer {
        TerminalProfileSynchronizer(scriptURL: directory.appendingPathComponent("sync.sh")) {
            self.style
        }
    }

    func cleanUp() throws {
        try FileManager.default.removeItem(at: directory)
    }
}

@main
struct TerminalProfileSynchronizerTests {
    static func main() throws {
        try preservesInFlightChanges()
        try coalescesForcedRequests()
        try retriesUnappliedSyncs()
        try followsLiveAppearance()
        try reportsScriptOutcomes()
        print("All appearance synchronization tests passed")
    }

    static func preservesInFlightChanges() throws {
        let fixture = try Fixture()
        let synchronizer = fixture.synchronizer()
        try fixture.block()
        synchronizer.sync()
        waitUntil { fixture.calls == ["Light"] }
        fixture.style = "Dark"
        synchronizer.sync()
        synchronizer.sync()
        try fixture.unblock()
        waitUntil { synchronizer.activeSync == nil }
        expect(fixture.calls == ["Light", "Dark"], "An in-flight change must be applied immediately")
        synchronizer.sync()
        expect(synchronizer.activeSync == nil, "Unchanged appearance must not run another script")
        try fixture.cleanUp()
    }

    static func coalescesForcedRequests() throws {
        let fixture = try Fixture()
        let synchronizer = fixture.synchronizer()
        try fixture.block()
        synchronizer.sync()
        waitUntil { fixture.calls.count == 1 }
        synchronizer.sync(force: true)
        synchronizer.sync()
        synchronizer.sync(force: true)
        try fixture.unblock()
        waitUntil { synchronizer.activeSync == nil }
        expect(fixture.calls == ["Light", "Light"], "Queued launch/wake requests must force one re-sync")
        try fixture.cleanUp()
    }

    static func retriesUnappliedSyncs() throws {
        for status in [3, 1] {
            let fixture = try Fixture()
            let synchronizer = fixture.synchronizer()
            try fixture.setStatus(status)
            synchronizer.sync()
            waitUntil { synchronizer.activeSync == nil }
            try fixture.setStatus(0)
            synchronizer.sync()
            waitUntil { synchronizer.activeSync == nil }
            expect(fixture.calls == ["Light", "Light"], "Deferred or failed syncs must not be cached")
            synchronizer.sync()
            expect(synchronizer.activeSync == nil, "A successful retry must be cached")
            synchronizer.sync(force: true)
            waitUntil { synchronizer.activeSync == nil }
            expect(fixture.calls.count == 3, "Terminal launch must re-sync even with unchanged appearance")
            try fixture.cleanUp()
        }
    }

    static func followsLiveAppearance() throws {
        let fixture = try Fixture()
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        application.finishLaunching()
        application.appearance = NSAppearance(named: .aqua)
        let synchronizer = TerminalProfileSynchronizer(
            scriptURL: fixture.directory.appendingPathComponent("sync.sh")
        ) {
            application.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? "Dark" : "Light"
        }
        let observation = application.observe(\.effectiveAppearance) { _, _ in
            DispatchQueue.main.async { synchronizer.sync() }
        }
        synchronizer.sync()
        waitUntil { synchronizer.activeSync == nil }
        // Change only this test process's appearance, not the shared system preference.
        application.appearance = NSAppearance(named: .darkAqua)
        waitUntil { fixture.calls == ["Light", "Dark"] && synchronizer.activeSync == nil }
        application.appearance = NSAppearance(named: .aqua)
        waitUntil { fixture.calls == ["Light", "Dark", "Light"] && synchronizer.activeSync == nil }
        observation.invalidate()
        application.appearance = nil
        try fixture.cleanUp()
    }

    static func reportsScriptOutcomes() throws {
        let fixture = try Fixture()
        let configDirectory = fixture.directory.appendingPathComponent(
            "Library/Application Support/macos-terminal-appearance-auto"
        )
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        try """
        DARK_PROFILE="Test Dark"
        LIGHT_PROFILE="Test Light"
        """.write(to: configDirectory.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        let scriptPath = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("src/sync-terminal-profile.sh").path
        let appleScriptPath = fixture.directory.appendingPathComponent("captured.applescript").path

        for (output, status, expectedStatus) in [("synced", 0, 0), ("deferred", 0, 3), ("error", 1, 1)] {
            for style in ["Dark", "Light"] {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/bin/bash")
                // Intercept only the AppleScript command; execute the actual production shell script.
                process.arguments = ["-c", """
                /usr/bin/osascript() {
                    cat > "$CAPTURE"
                    printf '%s\\n' "$STUB_OUTPUT"
                    return "$STUB_STATUS"
                }
                source "$1" "$2"
                """, "script-test", scriptPath, style]
                var environment = ProcessInfo.processInfo.environment
                environment["HOME"] = fixture.directory.path
                environment["CAPTURE"] = appleScriptPath
                environment["STUB_OUTPUT"] = output
                environment["STUB_STATUS"] = String(status)
                process.environment = environment
                let log = Pipe()
                process.standardOutput = log
                process.standardError = log
                try process.run()
                process.waitUntilExit()
                let messages = String(decoding: log.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                expect(process.terminationStatus == expectedStatus, "Unexpected script exit: \(messages)")
                let appleScript = try String(contentsOfFile: appleScriptPath, encoding: .utf8)
                expect(appleScript.contains("settings set \"Test \(style)\""), "Wrong profile selected")
            }
        }

        let compiler = Process()
        compiler.executableURL = URL(fileURLWithPath: "/usr/bin/osacompile")
        compiler.arguments = ["-o", fixture.directory.appendingPathComponent("sync.scpt").path, appleScriptPath]
        try compiler.run()
        compiler.waitUntilExit()
        expect(compiler.terminationStatus == 0, "Production AppleScript must compile")
        try fixture.cleanUp()
    }
}
