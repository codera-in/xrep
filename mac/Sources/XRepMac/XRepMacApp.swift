import SwiftUI
import XRepMacCore

extension Notification.Name {
    /// Posted when the app is opened with an xrep://settings link.
    static let xrepOpenSettings = Notification.Name("xrep.openSettings")
    /// Posted by the ideas workflow after a draft is added, to show Review & Send.
    static let xrepOpenReview = Notification.Name("xrep.openReview")
    /// Opens Review & Send on its Scheduled tab.
    static let xrepOpenScheduled = Notification.Name("xrep.openScheduled")
    /// Opens Write (StudioView) after sending a bookmark idea.
    static let xrepOpenWrite = Notification.Name("xrep.openWrite")
}

@main
struct XRepMacApp: App {
    @StateObject private var store: AppStateStore
    private let bridge: LocalBridgeServer
    @Environment(\.openWindow) private var openWindow

    init() {
        let s = AppStateStore()
        s.unifySettings()
        s.repairJSONDrafts()
        s.notifyWarning = { title, body in WarningNotifier.post(title: title, body: body) }
        s.notifyInfo = { title, body in WarningNotifier.post(title: title, body: body) }
        WarningNotifier.requestPermission()
        _store = StateObject(wrappedValue: s)
        let b = LocalBridgeServer(port: s.config.bridgePort, store: s)
        self.bridge = b
        b.start()
        s.watchServices()
        s.startScheduler()
    }

    var body: some Scene {
        Window("XRep Studio", id: "studio") {
            MainContentView(store: store)
                .frame(minWidth: 920, minHeight: 650)
                .onOpenURL { url in
                    // xrep://settings (from the Chrome extension's options page) opens Extension & Settings.
                    if url.scheme == "xrep", url.host == "settings" {
                        NotificationCenter.default.post(name: .xrepOpenSettings, object: nil)
                        NSApp.activate(ignoringOtherApps: true)
                    }
                }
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
    @State private var selectedTab: String = "dashboard"
    @State private var settingsSection: Int = 0

    var body: some View {
        NavigationSplitView {
            List(selection: $selectedTab) {
                // Six primary screens: dashboard, write, review and send, bookmarks, settings, logs.
                Label("Dashboard", systemImage: "square.grid.2x2").tag("dashboard")
                Label("Write", systemImage: "square.and.pencil").tag("studio")
                Label("Review & Send (\(store.draftsToReview.count))", systemImage: "tray.and.arrow.up").tag("queue")
                Label("Bookmarks (\(store.bookmarks.count))", systemImage: "bookmark").tag("bookmarks")
                Label("Settings", systemImage: "gearshape").tag("settings")
                Label("Logs (\(store.debugLogs.count))", systemImage: "ladybug").tag("debug")
            }
            .listStyle(.sidebar)
            .onReceive(NotificationCenter.default.publisher(for: .xrepOpenSettings)) { note in
                if let section = note.object as? Int {
                    settingsSection = section
                }
                selectedTab = "settings"
            }
            .onReceive(NotificationCenter.default.publisher(for: .xrepOpenReview)) { _ in
                selectedTab = "queue"
            }
            .onReceive(NotificationCenter.default.publisher(for: .xrepOpenScheduled)) { _ in
                store.reviewTab = .scheduled
                selectedTab = "queue"
            }
            .onReceive(NotificationCenter.default.publisher(for: .xrepOpenWrite)) { _ in
                selectedTab = "studio"
            }
            .navigationSplitViewColumnWidth(min: 205, ideal: 225)
        } detail: {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Circle()
                        .fill(store.bridgeRunning ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    Text(store.bridgeRunning ? "Bridge Live · 127.0.0.1:\(store.config.bridgePort)" : "Bridge Offline")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        StatusDot(on: store.extensionConnected, label: "Chrome")
                        StatusDot(on: store.hasSecret(AppStateStore.zernioKeyName), label: "Zernio X")
                        StatusDot(on: store.hasSecret(AppStateStore.zernioLinkedInKeyName), label: "Zernio LI")
                        StatusDot(on: store.hasSecret("anthropicApiKey"), label: "Claude")
                    }
                    .font(.caption2)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.08), in: Capsule())
                    .overlay(Capsule().stroke(Color.secondary.opacity(0.16)))
                    Spacer()
                    Text(store.statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.bar)

                Divider()

                if !store.serviceIssues.isEmpty {
                    ServiceIssuesBanner(store: store)
                        .padding(.horizontal, 20)
                        .padding(.top, 12)
                }

                switch selectedTab {
                case "dashboard":
                    DashboardView(store: store)
                case "queue":
                    QueueView(store: store)
                case "bookmarks":
                    BookmarksView(store: store)
                case "settings":
                    SettingsTabs(store: store, part: $settingsSection)
                case "debug":
                    DebugLogsView(store: store)
                default:
                    StudioView(store: store)
                }
            }
            // macOS 26 Liquid Glass for every button in the app. Buttons with their own style keep it.
            .buttonStyle(.glass)
            .background {
                Group {
                    Button("") { selectedTab = "dashboard" }.keyboardShortcut("1", modifiers: .command)
                    Button("") { selectedTab = "studio" }.keyboardShortcut("2", modifiers: .command)
                    Button("") { selectedTab = "queue" }.keyboardShortcut("3", modifiers: .command)
                    Button("") { selectedTab = "bookmarks" }.keyboardShortcut("4", modifiers: .command)
                    Button("") { selectedTab = "settings" }.keyboardShortcut("5", modifiers: .command)
                    Button("") { selectedTab = "debug" }.keyboardShortcut("6", modifiers: .command)
                    Button("") { selectedTab = "settings" }.keyboardShortcut(",", modifiers: .command)
                }
                .opacity(0)
                .frame(width: 0, height: 0)
            }
        }
    }
}
