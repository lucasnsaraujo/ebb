import Foundation

/// The limit resets a Claude login holds: grants Anthropic hands out (a model launch, a promotion)
/// that refill the account's limits once each. Read from the `cedar_ember` block of
/// `GET /api/oauth/usage?cedar_ember=1`, which the server fills only for a Claude Code client.
/// Spending one is a claude.ai action; Anthropic refuses it to OAuth tokens.
public struct LimitResets: Codable, Sendable, Equatable {
    public struct Grant: Codable, Sendable, Equatable {
        public var id: String
        /// Anthropic's own description: "New model launch: one Fable reset for Max, …".
        public var label: String?
        public var resetsLeft: Int
        public var endsAt: Date?
        /// Anthropic holds the grant back for now; it can't be spent until it's lifted.
        public var isPaused: Bool

        public init(id: String, label: String?, resetsLeft: Int, endsAt: Date?, isPaused: Bool = false) {
            self.id = id
            self.label = label
            self.resetsLeft = resetsLeft
            self.endsAt = endsAt
            self.isPaused = isPaused
        }
    }

    public var grants: [Grant]

    public init(grants: [Grant]) {
        self.grants = grants
    }

    /// Grants with a reset left that hasn't expired or been paused, soonest expiry first. One that
    /// works only at a usage limit still counts: claude.ai lets it be spent once the login gets there.
    public func available(at now: Date) -> [Grant] {
        grants
            .filter { $0.resetsLeft > 0 && !$0.isPaused && ($0.endsAt.map { $0 > now } ?? true) }
            .sorted { ($0.endsAt ?? .distantFuture) < ($1.endsAt ?? .distantFuture) }
    }

    public func count(at now: Date) -> Int {
        available(at: now).reduce(0) { $0 + $1.resetsLeft }
    }

    /// Resets left across several logins.
    public static func count(_ resets: [LimitResets], at now: Date) -> Int {
        resets.reduce(0) { $0 + $1.count(at: now) }
    }

    /// `nil` when the usage answer has no reset block, or the server didn't open it to this client.
    public static func parse(usageBody data: Data) -> LimitResets? {
        guard let block = Signals.object(data)?["cedar_ember"] as? [String: Any], block["eligible"] as? Bool == true else { return nil }
        let grants = (block["grants"] as? [[String: Any]] ?? []).compactMap { grant -> Grant? in
            guard let id = grant["id"] as? String, let left = Signals.number(grant["resets_left"]) else { return nil }
            return Grant(
                id: id,
                label: grant["label"] as? String,
                resetsLeft: Int(left),
                endsAt: (grant["ends_at"] as? String).flatMap(UsageLimit.parseTimestamp),
                isPaused: grant["paused"] as? Bool ?? false
            )
        }
        return LimitResets(grants: grants)
    }
}

/// A login's resets and when they were read. A busy login's limits come from the proxy's headers,
/// which carry no resets, so its usage is read for them every few hours regardless.
public struct DatedLimitResets: Sendable, Equatable {
    static let readInterval: TimeInterval = 3 * 60 * 60
    /// Past this a reading is too old to show: the reset may have been spent on claude.ai since.
    static let lifetime: TimeInterval = 12 * 60 * 60

    /// `nil` when the answer had no open reset block.
    public var resets: LimitResets?
    public var readAt: Date

    public init(resets: LimitResets?, readAt: Date) {
        self.resets = resets
        self.readAt = readAt
    }

    public func current(at now: Date) -> LimitResets? {
        now.timeIntervalSince(readAt) < Self.lifetime ? resets : nil
    }

    public static func isReadDue(_ reading: DatedLimitResets?, now: Date) -> Bool {
        reading.map { now.timeIntervalSince($0.readAt) >= readInterval } ?? true
    }
}

/// How the panel names the resets a login or a pool holds.
public enum LimitResetText {
    /// "3 limit resets left".
    public static func count(_ count: Int, locale: Locale = .autoupdatingCurrent) -> String {
        Localization.text("\(count) limit resets left", locale: locale)
    }

    /// "1 limit reset left · use by Mar 9", with the soonest expiry; `nil` with none left.
    public static func summary(
        _ resets: [LimitResets], now: Date, timeZone: TimeZone = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent
    ) -> String? {
        let count = LimitResets.count(resets, at: now)
        guard count > 0 else { return nil }
        let text = Self.count(count, locale: locale)
        guard let first = resets.compactMap({ $0.available(at: now).first?.endsAt }).min() else { return text }
        // On the last day a date alone reads like there's a whole day left.
        let deadline = first.timeIntervalSince(now) <= 24 * 60 * 60
            ? ExpiryNudge.moment(first, now: now, timeZone: timeZone, locale: locale)
            : ClockText.day(first, locale: locale, timeZone: timeZone)
        return Localization.text("\(text) · use by \(deadline)", locale: locale)
    }
}
