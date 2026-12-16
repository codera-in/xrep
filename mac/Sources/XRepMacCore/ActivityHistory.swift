import Foundation

/// One day of XRep's own activity, as counted by the Chrome extension (replies, mention replies,
/// follow-backs, handshakes) plus posts that went out. Never read from X: these are XRep's own counts.
public struct DayActivity: Codable, Sendable, Equatable {
    public var date: String
    public var replies: Int = 0
    public var mentionReplies: Int = 0
    public var followBacks: Int = 0
    public var handshakes: Int = 0
    public var productPosts: Int = 0

    public init(date: String) { self.date = date }
}

/// What the dashboard can chart.
public enum ActivityMetric: String, CaseIterable, Sendable, Identifiable {
    case replies, mentionReplies, followBacks, handshakes, posts
    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .replies: return "Replies"
        case .mentionReplies: return "Mention replies"
        case .followBacks: return "Follow-backs"
        case .handshakes: return "Handshakes"
        case .posts: return "Posts"
        }
    }
}

extension AppStateStore {
    /// Keeps this many days.
    static let activityDays = 60

    /// Saves the extension's counts for a day. The extension sends running totals, so each field keeps
    /// the larger value: a late or repeated report can never lower a count.
    public func recordExtensionStats(_ obj: [String: Any]) {
        guard let date = obj["date"] as? String, date.count == 10 else { return }
        var day = activity.first { $0.date == date } ?? DayActivity(date: date)
        func take(_ key: String, _ path: WritableKeyPath<DayActivity, Int>) {
            if let v = obj[key] as? Int, v > day[keyPath: path] { day[keyPath: path] = v }
        }
        take("repliesSent", \.replies)
        take("mentionRepliesSent", \.mentionReplies)
        take("followBacksSent", \.followBacks)
        take("handshakesSent", \.handshakes)
        take("productPostsSent", \.productPosts)
        guard activity.first(where: { $0.date == date }) != day else { return }
        activity.removeAll { $0.date == date }
        activity.append(day)
        activity.sort { $0.date < $1.date }
        if activity.count > Self.activityDays { activity.removeFirst(activity.count - Self.activityDays) }
        saveJSON(activity, to: "activity.json")
    }

    /// Posts that went out on a day (X and LinkedIn), from XRep's own jobs.
    public func postsOn(_ date: String, platform: SocialPlatform? = nil) -> Int {
        jobs.filter { job in
            job.action == .publishPost && job.status == .completed && (platform == nil || job.platform == platform)
                && job.updatedAt.map { Self.todayString(date: $0) } == date
        }.count
    }

    /// One metric for each of the last `days` days, oldest first, with zero for days with no report.
    public func activitySeries(_ metric: ActivityMetric, days: Int = 10, now: Date = Date()) -> [(date: Date, value: Int)] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        return (0..<days).reversed().compactMap { back in
            guard let d = cal.date(byAdding: .day, value: -back, to: today) else { return nil }
            let key = Self.todayString(date: d)
            let day = activity.first { $0.date == key }
            let value: Int
            switch metric {
            case .replies: value = day?.replies ?? 0
            case .mentionReplies: value = day?.mentionReplies ?? 0
            case .followBacks: value = day?.followBacks ?? 0
            case .handshakes: value = day?.handshakes ?? 0
            case .posts: value = postsOn(key)
            }
            return (d, value)
        }
    }

    /// Today's value of a metric.
    public func activityToday(_ metric: ActivityMetric, now: Date = Date()) -> Int {
        activitySeries(metric, days: 1, now: now).first?.value ?? 0
    }
}
