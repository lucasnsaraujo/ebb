import Foundation
import Testing
@testable import EbbCore

private func fixtureData(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

private let now = UsageLimit.parseTimestamp("2026-12-11T15:00:00+00:00")!
private let utc = TimeZone(identifier: "UTC")!
private let english = Locale(identifier: "en_US")
private let portuguese = Locale(identifier: "pt_BR")

private func resets(_ grants: LimitResets.Grant...) -> LimitResets {
    LimitResets(grants: grants)
}

private func grant(_ id: String = "launch", left: Int = 1, endsIn days: Double) -> LimitResets.Grant {
    LimitResets.Grant(id: id, label: nil, resetsLeft: left, endsAt: now + days * 24 * 3600)
}

@Suite struct LimitResetsTests {
    @Test func aUsageAnswerNamesTheResetsLeftAndWhenTheyExpire() throws {
        let reading = try #require(ClaudeProvider().readUsageCall(fixtureData("claude-usage-limit-resets")))
        let held = try #require(reading.limitResets)
        #expect(held.count(at: now) == 1)
        #expect(held.available(at: now).map(\.id) == ["launch-2610-fable"])
        #expect(held.available(at: now).first?.endsAt == UsageLimit.parseTimestamp("2027-03-09T07:59:00+00:00"))
        #expect(reading.limits?.count == 2)
    }

    @Test func anAnswerTheServerDidNotOpenToResetsHasNone() {
        let closed = #"{"limits":[],"cedar_ember":{"eligible":false,"ineligible_reason":"surface","grants":[]}}"#
        #expect(ClaudeProvider().readUsageCall(Data(closed.utf8))?.limitResets == nil)
        #expect(ClaudeProvider().readUsageCall(Data(#"{"limits":[]}"#.utf8))?.limitResets == nil)
    }

    /// A busy login's limits come from the proxy's headers, which carry no resets, so they're read on their own clock.
    @Test func resetsAreReadEveryFewHoursAndOldReadingsStopShowing() {
        let held = resets(grant(endsIn: 30))
        #expect(DatedLimitResets.isReadDue(nil, now: now))
        #expect(!DatedLimitResets.isReadDue(DatedLimitResets(resets: held, readAt: now - 2 * 3600), now: now))
        #expect(DatedLimitResets.isReadDue(DatedLimitResets(resets: held, readAt: now - 4 * 3600), now: now))
        #expect(DatedLimitResets(resets: held, readAt: now - 11 * 3600).current(at: now) == held)
        #expect(DatedLimitResets(resets: held, readAt: now - 13 * 3600).current(at: now) == nil)
    }

    @Test func spentAndExpiredResetsDontCount() {
        let held = resets(grant("spent", left: 0, endsIn: 30), grant("expired", endsIn: -1), grant("live", left: 2, endsIn: 3))
        #expect(held.count(at: now) == 2)
        #expect(held.available(at: now).map(\.id) == ["live"])
    }

    /// Without Claude Code's user agent the server leaves the reset block closed.
    @Test func usageReadsAskForResetsAsClaudeCode() throws {
        let direct = ClaudeProvider().usageRequest(accessToken: "token")
        #expect(direct.url?.absoluteString == "https://api.anthropic.com/api/oauth/usage?cedar_ember=1&skip_spend=1")
        #expect(direct.value(forHTTPHeaderField: "User-Agent") == "claude-cli/2.1.345 (external, cli)")

        let login = try #require(ProxyAuthFile.parseList(Data(#"{"files":[{"name":"a.json","type":"claude","auth_index":"7"}]}"#.utf8))?.first)
        let call = try #require(ClaudeProvider().usageCall(for: login))
        #expect(call.url == direct.url)
        #expect(call.header["User-Agent"] == "claude-cli/2.1.345 (external, cli)")
    }
}

@Suite struct LimitResetTextTests {
    @Test func thePoolSummaryCountsEveryLoginAndNamesTheSoonestExpiry() {
        let held = [resets(grant(endsIn: 90)), resets(grant(left: 2, endsIn: 20), grant("spent", left: 0, endsIn: 5))]
        #expect(LimitResetText.summary(held, now: now, timeZone: utc, locale: english) == "3 limit resets left · use by Dec 31")
        #expect(LimitResetText.summary([resets(grant(endsIn: 20))], now: now, timeZone: utc, locale: english) == "1 limit reset left · use by Dec 31")
        #expect(LimitResetText.summary([resets(grant(endsIn: 20))], now: now, timeZone: utc, locale: portuguese) == "1 reset de limite restante · use até 31 de dez.")
    }

    /// On the last day a date alone reads like there's a whole day left.
    @Test func theLastDayNamesTheTime() {
        #expect(LimitResetText.summary([resets(grant(endsIn: 0.25))], now: now, timeZone: utc, locale: english) == "1 limit reset left · use by today 9:00\u{202F}PM")
    }

    @Test func aPausedResetDoesntCount() {
        var paused = grant("paused", endsIn: 30)
        paused.isPaused = true
        #expect(resets(paused, grant(endsIn: 40)).count(at: now) == 1)
        let body = #"{"limits":[],"cedar_ember":{"eligible":true,"grants":[{"id":"p","resets_left":1,"paused":true,"ends_at":"2027-03-09T07:59:00+00:00"}]}}"#
        #expect(ClaudeProvider().readUsageCall(Data(body.utf8))?.limitResets?.count(at: now) == 0)
    }

    @Test func aPoolWithoutResetsLeftShowsNothing() {
        #expect(LimitResetText.summary([resets(grant(left: 0, endsIn: 20))], now: now) == nil)
        #expect(LimitResetText.summary([], now: now) == nil)
    }
}

@Suite struct LimitResetNudgeTests {
    private func alerts(_ nudge: inout LimitResetNudge, _ held: [LimitResets], at date: Date = now, locale: Locale = english) -> [String] {
        nudge.alerts(pool: "claude", title: "Claude", resets: held, now: date, timeZone: utc, locale: locale).map(\.title)
    }

    @Test func aWeekBeforeExpiryOneAlertCountsTheWholePool() {
        var nudge = LimitResetNudge()
        let held = [resets(grant(endsIn: 6)), resets(grant(endsIn: 6)), resets(grant(left: 0, endsIn: 6))]
        #expect(alerts(&nudge, held) == ["Claude: 2 limit resets expire Dec 17"])
        #expect(alerts(&nudge, held, at: now + 3600).isEmpty)
    }

    @Test func theDayBeforeExpiryAlertsAgainWithTheTime() {
        var nudge = LimitResetNudge()
        let held = [resets(grant(endsIn: 6))]
        _ = alerts(&nudge, held)
        #expect(alerts(&nudge, held, at: now + 5.2 * 24 * 3600) == ["Claude: 1 limit reset expires tomorrow 3:00\u{202F}PM"])
        #expect(alerts(&nudge, held, at: now + 5.3 * 24 * 3600).isEmpty)
    }

    @Test func resetsFarFromExpiryOrAlreadyUsedSayNothing() {
        var nudge = LimitResetNudge()
        #expect(alerts(&nudge, [resets(grant(endsIn: 30))]).isEmpty)
        #expect(alerts(&nudge, [resets(grant(left: 0, endsIn: 2))]).isEmpty)
    }

    @Test func theAlertReadsInPortuguese() {
        var nudge = LimitResetNudge()
        #expect(alerts(&nudge, [resets(grant(left: 3, endsIn: 0.25))], locale: portuguese) == ["Claude: 3 resets de limite vencem hoje 21:00"])
    }
}
