import SwiftUI
import XRepMacCore

@main
struct XRepMacApp: App {
    @StateObject private var store: AppStateStore
    private let bridge: LocalBridgeServer
    @Environment(\.openWindow) private var openWindow

    init() {
        let s = AppStateStore()
        s.notifyWarning = { title, body in WarningNotifier.post(title: title, body: body) }
        WarningNotifier.requestPermission()
        _store = StateObject(wrappedValue: s)
        let b = LocalBridgeServer(port: s.config.bridgePort, store: s)
        self.bridge = b
        b.start()
        s.startScheduler()
    }

    var body: some Scene {
        Window("XRep Studio", id: "studio") {
            MainContentView(store: store)
                .frame(minWidth: 920, minHeight: 650)
        }

        MenuBarExtra("XRep", systemImage: "bolt.horizontal.circle.fill") {
            Text(store.bridgeRunning ? "Bridge: 127.0.0.1:\(store.config.bridgePort) (Live)" : "Bridge: Starting...")
            Divider()
            ForEach(store.accounts) { acc in
                Text("\(acc.label): \(acc.postsSentToday)/\(acc.dailyPostCap) posts · Next: \(nextDraftTime(for: acc))")
            }
            Divider()
            Text(String(format: "Drafts: %d · Jobs: %d · Cost: $%.2f", store.drafts.count, store.pendingJobs().count, store.usage.totalUsdToday))
            Divider()
            Button("Open XRep Studio") {
                openWindow(id: "studio")
                NSApp.activate(ignoringOtherApps: true)
            }
            Divider()
            Button("Quit XRep") {
                NSApp.terminate(nil)
            }
        }
    }

    private func nextDraftTime(for acc: SocialAccountProfile) -> String {
        let next = store.drafts
            .filter { $0.accountId == acc.id && $0.scheduledFor != nil }
            .compactMap { $0.scheduledFor }
            .sorted()
            .first
        return next?.formatted(date: .omitted, time: .shortened) ?? "—"
    }
}

struct MainContentView: View {
    @ObservedObject var store: AppStateStore
    @State private var selectedTab: String = "studio"

    var body: some View {
        NavigationSplitView {
            List(selection: $selectedTab) {
                Label("Studio (6 Agents)", systemImage: "sparkles").tag("studio")
                Label("Growth & Schedules", systemImage: "chart.line.uptrend.xyaxis").tag("growth")
                Label("Approval Queue (\(store.drafts.count))", systemImage: "tray.and.arrow.up").tag("queue")
                Label("Accounts & Personas (\(store.accounts.count))", systemImage: "person.2").tag("accounts")
                Label("Extension & Settings", systemImage: "gearshape").tag("settings")
                Label("Debug & Logs (\(store.debugLogs.count))", systemImage: "ladybug").tag("debug")
                Label("How to Use", systemImage: "book").tag("guide")
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 205, ideal: 225)
        } detail: {
            VStack(spacing: 0) {
                HStack {
                    Circle()
                        .fill(store.bridgeRunning ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    Text(store.bridgeRunning ? "Bridge Live · 127.0.0.1:\(store.config.bridgePort)" : "Bridge Offline")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if store.extensionConnected {
                        Text("· Chrome Connected")
                            .font(.caption)
                            .foregroundStyle(Color.green)
                    }
                    Spacer()
                    Text(store.statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.bar)

                Divider()

                switch selectedTab {
                case "growth":
                    GrowthView(store: store)
                case "queue":
                    QueueView(store: store)
                case "accounts":
                    AccountsView(store: store)
                case "settings":
                    SettingsView(store: store)
                case "debug":
                    DebugLogsView(store: store)
                case "guide":
                    GuideView()
                default:
                    StudioView(store: store)
                }
            }
        }
    }
}
