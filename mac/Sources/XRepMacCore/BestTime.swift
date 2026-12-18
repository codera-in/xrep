import Foundation

/// One weekday-and-hour cell of Zernio's best-time data: `dayOfWeek` 0 = Monday … 6 = Sunday, `hour` in UTC.
public struct BestTimeSlot: Equatable, Sendable {
    public let dayOfWeek: Int
    public let hour: Int
    public let avgEngagement: Double
    public let postCount: Int
}

extension AppStateStore {
    /// A cell needs this many posts before its average is trusted.
    public static let bestTimeMinPosts = 2
    /// "Pick a time" looks this far ahead for the best cell.
    public static let bestTimeHorizonDays = 7
    /// Zernio's best-time data changes slowly: asked at most once an hour per account.
    static let bestTimeCacheSeconds: TimeInterval = 3600
    /// Never a time sooner than this, so there is room to finish the post.
    static let bestTimeLeadSeconds: TimeInterval = 30 * 60

    /// The best free time in the next week from Zernio's cells: highest average engagement, the
    /// sooner one on a tie. Nil when no cell has enough posts.
    public static func bestSlot(_ slots: [BestTimeSlot], after: Date, taken: Set<Int>) -> (at: Date, slot: BestTimeSlot)? {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let earliest = after.addingTimeInterval(bestTimeLeadSeconds)
        let start = utc.startOfDay(for: earliest)
        var best: (at: Date, slot: BestTimeSlot)?
        for slot in slots where slot.postCount >= bestTimeMinPosts {
            // Zernio counts Monday as 0; Calendar counts Sunday as 1.
            let weekday = (slot.dayOfWeek + 1) % 7 + 1
            for offset in 0...bestTimeHorizonDays {
                guard let day = utc.date(byAdding: .day, value: offset, to: start),
                      utc.component(.weekday, from: day) == weekday,
                      let at = utc.date(byAdding: .hour, value: slot.hour, to: day),
                      at > earliest, at.timeIntervalSince(after) <= Double(bestTimeHorizonDays) * 86400,
                      !taken.contains(Int(at.timeIntervalSince1970 / 60)) else { continue }
                if best == nil || slot.avgEngagement > best!.slot.avgEngagement
                    || (slot.avgEngagement == best!.slot.avgEngagement && at < best!.at) {
                    best = (at, slot)
                }
                break
            }
        }
        return best
    }

    /// Minutes already used by the account's other drafts and scheduled posts.
    func takenMinutes(accountId: String, excluding draftId: String? = nil) -> Set<Int> {
        Set(
            drafts.filter { $0.accountId == accountId && $0.id != draftId }.compactMap(\.scheduledFor).map { Int($0.timeIntervalSince1970 / 60) }
            + jobs.filter { $0.accountId == accountId && ($0.status == .scheduled || $0.status == .pending) }
                .compactMap(\.scheduledFor).map { Int($0.timeIntervalSince1970 / 60) }
        )
    }

    /// "Pick a time for me": Zernio's best time for a LinkedIn draft when it has enough data,
    /// else the account's next free post time. Says which on the card.
    public func pickTime(_ draftId: String, now: Date = Date()) async {
        guard let draft = drafts.first(where: { $0.id == draftId }) else { return }
        pickingTime.insert(draftId)
        defer { pickingTime.remove(draftId) }
        let pick = await suggestedTime(accountId: draft.accountId, platform: draft.platform, excluding: draftId, now: now)
        guard let i = drafts.firstIndex(where: { $0.id == draftId }) else { return }
        drafts[i].scheduledFor = pick.at
        pickTimeNotes[draftId] = pick.note
        saveDrafts()
    }

    /// The time "Pick a time for me" would choose, and where it came from, without saving it.
    public func suggestedTime(accountId: String, platform: SocialPlatform, excluding draftId: String? = nil,
                              now: Date = Date()) async -> (at: Date, note: String) {
        let taken = takenMinutes(accountId: accountId, excluding: draftId)
        var slots: [BestTimeSlot] = []
        var failure: String?
        if platform == .linkedin, let client = zernioClient(.linkedin) {
            if let cached = bestTimeCache[accountId], now.timeIntervalSince(cached.at) < Self.bestTimeCacheSeconds {
                slots = cached.slots
            } else {
                do {
                    let linked = accounts.first { $0.id == accountId }?.zernioAccountId
                    let id = try await zernioAccount(client, .linkedin, linked: linked)
                    slots = try await client.bestTimes(platform: .linkedin, accountId: id)
                    bestTimeCache[accountId] = (now, slots)
                } catch {
                    failure = error.localizedDescription
                }
            }
        }
        if let best = Self.bestSlot(slots, after: now, taken: taken) {
            return (best.at, "Zernio best time: avg \(Int(best.slot.avgEngagement.rounded())) engagement over \(best.slot.postCount) posts")
        }
        let after = now.addingTimeInterval(Self.bestTimeLeadSeconds)
        let at = planSlots(accountId: accountId, count: 1, from: after, excluding: draftId).first ?? after
        return (at, platform == .x ? "Your post time (X analytics are off to save cost)"
                : failure.map { "Your post time · Zernio: \($0)" } ?? "Your post time · Zernio has too little engagement data yet")
    }
}
