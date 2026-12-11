import Foundation

/// "Use it or lose it" for limit resets: an alert a week before a pool's resets expire, and
/// another the day before, each once. Resets spent or expired meanwhile drop out of the count.
public struct LimitResetNudge: Codable, Sendable, Equatable {
    /// How long before expiry each alert goes out, longest first.
    static let leadTimes: [TimeInterval] = [7 * 24 * 60 * 60, 24 * 60 * 60]

    /// Each alert sent, by pool, grant, expiry and lead time; kept until that expiry passes.
    private var sent: [String: Date] = [:]

    public init() {}

    /// `resets` holds every login of the pool that has some.
    public mutating func alerts(
        pool: String, title: String, resets: [LimitResets], now: Date,
        timeZone: TimeZone = .current, locale: Locale = .autoupdatingCurrent
    ) -> [PoolAlert] {
        sent = sent.filter { $0.value > now }
        var expiring: [String: (endsAt: Date, count: Int)] = [:]
        for grant in resets.flatMap({ $0.available(at: now) }) {
            guard let endsAt = grant.endsAt, endsAt.timeIntervalSince(now) <= Self.leadTimes[0] else { continue }
            let key = "\(grant.id).\(Int(endsAt.timeIntervalSince1970))"
            expiring[key, default: (endsAt, 0)].count += grant.resetsLeft
        }
        return expiring.sorted { $0.value.endsAt < $1.value.endsAt }.compactMap { key, group in
            let remaining = group.endsAt.timeIntervalSince(now)
            guard let lead = Self.leadTimes.last(where: { remaining <= $0 }) else { return nil }
            let sentKey = "\(pool).\(key).\(Int(lead))"
            guard sent[sentKey] == nil else { return nil }
            sent[sentKey] = group.endsAt
            let moment = remaining <= Self.leadTimes[1]
                ? ExpiryNudge.moment(group.endsAt, now: now, timeZone: timeZone, locale: locale)
                : ClockText.day(group.endsAt, locale: locale, timeZone: timeZone)
            return PoolAlert(
                id: "limitResets.\(sentKey)",
                title: Localization.text("\(title): \(group.count) limit resets expire \(moment)", locale: locale),
                body: Localization.text("Use them on claude.ai, under Settings → Usage.", locale: locale)
            )
        }
    }
}
