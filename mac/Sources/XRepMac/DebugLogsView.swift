import AppKit
import SwiftUI
import XRepMacCore

struct DebugLogsView: View {
    @ObservedObject var store: AppStateStore
    @State private var levelFilter: String = "ALL"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PageHeader("Logs", subtitle: "Diagnostics and failure history") {
                HStack(spacing: 8) {
                    Picker("Level", selection: $levelFilter) {
                        Text("All").tag("ALL")
                        Text("Errors").tag("ERROR")
                        Text("Warnings").tag("WARN")
                        Text("Info").tag("INFO")
                        Text("Debug").tag("DEBUG")
                    }
                    .frame(width: 120)

                    Button("Copy Diagnostics") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(store.diagnosticBundle(), forType: .string)
                        store.statusMessage = "Copied diagnostic logs"
                    }
                    Button("Reveal Log File") {
                        NSWorkspace.shared.activateFileViewerSelecting([store.debugLogFileURL])
                    }
                    .help(store.debugLogFileURL.path)
                    Button("Clear", role: .destructive) {
                        store.clearDebugLogs()
                    }
                }
            }

            List(filteredLogs) { entry in
                HStack(alignment: .top, spacing: 8) {
                    Text(entry.timestamp.formatted(date: .omitted, time: .standard))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                    Text(entry.level.rawValue)
                        .font(.caption.bold().monospaced())
                        .foregroundStyle(colorFor(entry.level))
                        .frame(width: 48, alignment: .leading)
                    Text("[\(entry.source)]")
                        .font(.caption.bold())
                    Text(entry.message)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
            }
            .listStyle(.inset)
        }
        .padding(16)
    }

    private var filteredLogs: [DebugLogEntry] {
        if levelFilter == "ALL" { return store.debugLogs }
        return store.debugLogs.filter { $0.level.rawValue == levelFilter }
    }

    private func colorFor(_ level: DebugLogLevel) -> Color {
        switch level {
        case .error: return .red
        case .warn: return .orange
        case .info: return .green
        case .debug: return .blue
        }
    }
}
