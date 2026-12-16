import Foundation
import Testing
@testable import XRepMacCore

@MainActor
@Suite("Debug log file")
struct DebugLogFileTests {
    private func makeStore() -> AppStateStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xrep-log-\(UUID().uuidString)")
        return AppStateStore(baseDir: dir, secrets: MemorySecretStore())
    }

    @Test("every entry is appended to xrep-debug.log as a plain line")
    func appendsLines() throws {
        let store = makeStore()
        store.log(level: .info, source: "proxy", message: "first")
        store.log(level: .error, source: "dom", message: "second")

        let text = try String(contentsOf: store.debugLogFileURL, encoding: .utf8)
        let lines = text.split(separator: "\n")
        #expect(lines.count == 2)
        #expect(lines[0].contains("[INFO] proxy: first"))
        #expect(lines[1].contains("[ERROR] dom: second"))
    }

    @Test("debug-level lines are dropped unless debug mode is on")
    func debugGated() throws {
        let store = makeStore()
        store.log(level: .debug, source: "dom", message: "hidden")
        #expect(!FileManager.default.fileExists(atPath: store.debugLogFileURL.path))

        store.config.debugMode = true
        store.log(level: .debug, source: "dom", message: "shown")
        let text = try String(contentsOf: store.debugLogFileURL, encoding: .utf8)
        #expect(text.contains("shown"))
    }
}
