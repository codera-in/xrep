import Foundation

public enum GitAndClaudeReader {
    public static func redactSecrets(_ input: String) -> String {
        guard !input.isEmpty else { return "" }
        var out = input
        let patterns: [(String, String)] = [
            (#"sk-ant-[A-Za-z0-9_-]{8,}"#, "[REDACTED_ANTHROPIC_KEY]"),
            (#"\bsk-[A-Za-z0-9_-]{16,}\b"#, "[REDACTED_KEY]"),
            (#"\bghp_[A-Za-z0-9]{16,}\b"#, "[REDACTED_GITHUB_TOKEN]"),
            (#"\bAIza[0-9A-Za-z_-]{20,}\b"#, "[REDACTED_GOOGLE_KEY]"),
            (#"(?i)Bearer\s+[A-Za-z0-9._-]{12,}"#, "Bearer [REDACTED]"),
            (#"(?m)^([A-Z0-9_]{3,}\s*=\s*)(?!\[REDACTED)(\S+)$"#, "$1[REDACTED]"),
        ]
        for (pattern, replacement) in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(out.startIndex..., in: out)
                out = regex.stringByReplacingMatches(in: out, range: range, withTemplate: replacement)
            }
        }
        return out
    }

    /// Reads `.git/logs/HEAD` directly via FileManager (no `/usr/bin/git` subprocess needed, MAS Sandbox safe).
    public static func parseGitReflog(contents: String, sinceTimestamp: TimeInterval) -> [String] {
        var commits: [String] = []
        let lines = contents.split(separator: "\n", omittingEmptySubsequences: true)
        for line in lines.reversed() {
            let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            let metaTokens = parts[0].split(separator: " ")
            // Format: <old> <new> <name> <email> <unix_ts> <tz>
            if metaTokens.count >= 2,
               let tzIdx = metaTokens.indices.last,
               tzIdx >= 1,
               let ts = TimeInterval(metaTokens[tzIdx - 1]),
               ts < sinceTimestamp {
                continue
            }
            let message = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            if message.hasPrefix("commit: ") {
                commits.append(redactSecrets(String(message.dropFirst("commit: ".count))))
            } else if message.hasPrefix("commit (initial): ") {
                commits.append(redactSecrets(String(message.dropFirst("commit (initial): ".count))))
            }
            if commits.count >= 10 { break }
        }
        return commits
    }

    public static func detectTechStack(in repoURL: URL) -> [String] {
        var stack: [String] = []
        let fm = FileManager.default
        let pkgURL = repoURL.appendingPathComponent("package.json")
        if let data = try? Data(contentsOf: pkgURL),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let deps = (obj["dependencies"] as? [String: Any] ?? [:])
                .merging(obj["devDependencies"] as? [String: Any] ?? [:]) { a, _ in a }
            for key in ["typescript", "vite", "react", "next", "vue", "svelte", "tailwindcss", "vitest"] where deps[key] != nil {
                stack.append(key)
            }
        }
        if fm.fileExists(atPath: repoURL.appendingPathComponent("Package.swift").path) { stack.append("swift") }
        if fm.fileExists(atPath: repoURL.appendingPathComponent("Cargo.toml").path) { stack.append("rust") }
        if fm.fileExists(atPath: repoURL.appendingPathComponent("pyproject.toml").path) { stack.append("python") }
        return Array(stack.prefix(6))
    }

    public static func collectRepos(in workURL: URL, days: Int = 3) -> [RepoSummary] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: workURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let cutoff = Date().timeIntervalSince1970 - Double(days) * 86400
        var repos: [RepoSummary] = []

        for dir in entries {
            let isDir = (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDir else { continue }
            let headLog = dir.appendingPathComponent(".git/logs/HEAD")
            guard let raw = try? String(contentsOf: headLog, encoding: .utf8) else { continue }
            let commits = parseGitReflog(contents: raw, sinceTimestamp: cutoff)
            guard !commits.isEmpty else { continue }
            repos.append(
                RepoSummary(
                    name: dir.lastPathComponent,
                    recentCommits: commits,
                    techStack: detectTechStack(in: dir)
                )
            )
            if repos.count >= 8 { break }
        }
        return repos
    }

    public static func collectClaudeHighlights(in claudeURL: URL, days: Int = 3) -> [String] {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-Double(days) * 86400)
        guard let enumerator = fm.enumerator(
            at: claudeURL,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var files: [(URL, Date)] = []
        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension == "jsonl" else { continue }
            let vals = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard vals?.isRegularFile == true, let mtime = vals?.contentModificationDate, mtime >= cutoff else {
                continue
            }
            files.append((fileURL, mtime))
        }
        files.sort { $0.1 > $1.1 }

        var highlights: [String] = []
        for (fileURL, _) in files.prefix(12) {
            guard let raw = try? String(contentsOf: fileURL, encoding: .utf8) else { continue }
            for line in raw.split(separator: "\n", omittingEmptySubsequences: true) {
                if highlights.count >= 15 { break }
                guard let data = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                let msg = obj["message"] as? [String: Any]
                let role = (obj["type"] as? String) ?? (obj["role"] as? String) ?? (msg?["role"] as? String)
                guard role == "user" else { continue }
                let content = msg?["content"] ?? obj["content"]
                var text = ""
                if let s = content as? String {
                    text = s
                } else if let arr = content as? [[String: Any]] {
                    text = arr
                        .filter { ($0["type"] as? String) == "text" }
                        .compactMap { $0["text"] as? String }
                        .joined(separator: " ")
                }
                let cleaned = redactSecrets(
                    text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                )
                if cleaned.count >= 18 && !cleaned.hasPrefix("<") {
                    highlights.append(String(cleaned.prefix(180)))
                }
            }
        }
        return Array(highlights.prefix(15))
    }

    /// Reads recent Antigravity brain artifacts (plans/walkthroughs) and transcript user requests.
    public static func collectAntigravityHighlights(in brainURL: URL, days: Int = 3) -> [String] {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-Double(days) * 86400)
        guard let convDirs = try? fm.contentsOfDirectory(
            at: brainURL,
            includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let sortedDirs = convDirs
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted {
                let d0 = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let d1 = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return d0 > d1
            }

        var highlights: [String] = []
        for dir in sortedDirs.prefix(10) {
            if highlights.count >= 15 { break }
            let transcript = dir.appendingPathComponent(".system_generated/logs/transcript.jsonl")
            if let raw = try? String(contentsOf: transcript, encoding: .utf8) {
                for line in raw.split(separator: "\n", omittingEmptySubsequences: true) {
                    if highlights.count >= 15 { break }
                    guard let data = line.data(using: .utf8),
                          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                    let role = (obj["role"] as? String) ?? (obj["type"] as? String) ?? ""
                    guard role == "user" || role == "user_request" else { continue }
                    if let text = (obj["text"] as? String) ?? (obj["content"] as? String) {
                        let cleaned = redactSecrets(
                            text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                        )
                        if cleaned.count >= 12 && !cleaned.hasPrefix("<") {
                            highlights.append("[Antigravity] " + String(cleaned.prefix(160)))
                        }
                    }
                }
            }

            if let mdFiles = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) {
                for file in mdFiles where file.pathExtension == "md" {
                    if highlights.count >= 15 { break }
                    let mtime = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    guard mtime >= cutoff, let md = try? String(contentsOf: file, encoding: .utf8) else { continue }
                    let firstHeading = md
                        .split(separator: "\n")
                        .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                        .map(String.init) ?? file.deletingPathExtension().lastPathComponent
                    let cleaned = redactSecrets(firstHeading.trimmingCharacters(in: .whitespacesAndNewlines))
                    if cleaned.count >= 6 {
                        highlights.append("[Antigravity Doc] " + String(cleaned.prefix(150)))
                    }
                }
            }
        }
        return Array(highlights.prefix(15))
    }

    public static func withBookmark<T>(data: Data?, fallbackPath: String? = nil, _ work: (URL) -> T) -> T? {
        if let data {
            var stale = false
            if let url = try? URL(
                resolvingBookmarkData: data,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            ) {
                let accessed = url.startAccessingSecurityScopedResource()
                defer {
                    if accessed { url.stopAccessingSecurityScopedResource() }
                }
                return work(url)
            }
        }
        if let fallbackPath {
            let url = URL(fileURLWithPath: fallbackPath)
            if FileManager.default.fileExists(atPath: url.path) {
                return work(url)
            }
        }
        return nil
    }
}
