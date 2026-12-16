import Foundation

/// The list of projects each account picks from. Scanned once a day in the background and saved,
/// so the picker is ready as soon as the app opens.
extension AppStateStore {
    public static let repoCatalogRefreshSeconds: TimeInterval = 24 * 3600

    public func isRepoCatalogStale(now: Date = Date()) -> Bool {
        guard let at = repoCatalog.scannedAt else { return true }
        return now.timeIntervalSince(at) >= Self.repoCatalogRefreshSeconds
    }

    /// Starts a scan when the last one is a day old or there has never been one. Never waits.
    public func refreshRepoCatalogIfStale(now: Date = Date()) {
        guard isRepoCatalogStale(now: now), !catalogScanning else { return }
        Task { await refreshRepoCatalog() }
    }

    /// Scans the work folder off the main thread and saves the project list.
    public func refreshRepoCatalog() async {
        guard !catalogScanning else { return }
        catalogScanning = true
        defer { catalogScanning = false }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let bookmark = config.workFolderBookmark
        let projects = await Task.detached(priority: .utility) {
            GitAndClaudeReader.withBookmark(data: bookmark, fallbackPath: "\(home)/Work") { url in
                GitAndClaudeReader.collectProjects(in: url)
            } ?? []
        }.value
        setRepoCatalog(RepoCatalog(scannedAt: Date(), projects: projects))
        log(level: .info, source: "context", message: "Project list scanned: \(projects.count) projects.")
    }

    public func setRepoCatalog(_ catalog: RepoCatalog) {
        repoCatalog = catalog
        saveJSON(catalog, to: "repo-catalog.json")
    }
}
