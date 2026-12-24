import XCTest
import GurbaniSearchKit
@testable import SGGS

// The Hukamnama calendar: Amritsar dates whatever the phone's zone, only published days open, and
// an old day never passes for the latest one. hukamnama-index-2026-12-24.json is a verbatim
// production answer to GET /v1/hukamnama/index.

private func digest(_ c: Character) -> String { String(repeating: c, count: 64) }

private func published(_ date: String, _ h: Character = "a") -> HukamnamaEntry {
    HukamnamaEntry(amritsarDate: date, status: .published, ang: 1, firstLineId: 1, lastLineId: 2, rangeSHA256: digest(h))
}

private func ist(_ date: String, _ h: Int = 12, _ m: Int = 0) -> Date {
    AmritsarDate.startOfDay(date)!.addingTimeInterval(TimeInterval(h * 3600 + m * 60))
}

final class HukamnamaCalendarModelTests: XCTestCase {
    private func month(_ key: String) -> HukamnamaMonth { HukamnamaMonth(containing: key)! }

    private func withSystemTimeZone(_ id: String, _ body: () -> Void) {
        let saved = ProcessInfo.processInfo.environment["TZ"]
        setenv("TZ", id, 1); NSTimeZone.resetSystemTimeZone()
        defer {
            if let saved { setenv("TZ", saved, 1) } else { unsetenv("TZ") }
            NSTimeZone.resetSystemTimeZone()
        }
        body()
    }

    func testTheGridIsTheSameInEveryTimeZone() {
        let cal = HukamnamaCalendar(published: ["2026-11-30", "2026-12-01"], today: "2026-12-24", isComplete: true)
        for zone in ["America/Toronto", "Australia/Sydney", "Asia/Kolkata", "Pacific/Kiritimati", "Pacific/Pago_Pago"] {
            withSystemTimeZone(zone) {
                XCTAssertEqual(month("2026-12-01").title, "December 2026", zone)
                let weeks = cal.weeks(of: month("2026-12-01"), firstWeekday: 1)
                // 1 December 2026 is a Tuesday
                XCTAssertEqual(weeks[0].map { $0?.number }, [nil, nil, 1, 2, 3, 4, 5], zone)
                XCTAssertEqual(weeks.joined().compactMap { $0 }.map(\.number), Array(1...31), zone)
                XCTAssertEqual(weeks[0][2]?.spokenLabel, "Tuesday 1 December 2026", zone)
            }
        }
    }

    func testTodayTurnsAtAmritsarMidnight() {
        XCTAssertEqual(AmritsarDate.key(ist("2026-12-24").addingTimeInterval(12 * 3600 - 1)), "2026-12-24")
        XCTAssertEqual(AmritsarDate.key(ist("2026-12-24").addingTimeInterval(12 * 3600)), "2026-12-25")
    }

    func testWeeksAreWholeFromAnyFirstWeekday() {
        let cal = HukamnamaCalendar(published: ["2026-11-16"], today: "2028-03-01", isComplete: true)
        for first in 1...7 {
            for key in ["2027-02-01", "2028-02-01", "2026-11-01", "2027-08-01"] {   // Feb 2027 starts on a Monday
                let weeks = cal.weeks(of: month(key), firstWeekday: first)
                XCTAssertTrue(weeks.allSatisfy { $0.count == 7 })
                XCTAssertFalse(weeks.contains { $0.allSatisfy { $0 == nil } }, "an empty week: \(key) \(first)")
            }
            XCTAssertEqual(HukamnamaCalendar.weekdays(firstWeekday: first).count, 7)
        }
        XCTAssertEqual(cal.weeks(of: month("2027-02-01"), firstWeekday: 2).count, 4)
        XCTAssertEqual(cal.weeks(of: month("2028-02-01"), firstWeekday: 2).joined().compactMap { $0 }.last?.key, "2028-02-29")
        XCTAssertEqual(HukamnamaCalendar.weekdays(firstWeekday: 2).map(\.full).first, "Monday")
        XCTAssertEqual(HukamnamaCalendar.weekdays(firstWeekday: 2).map(\.full).last, "Sunday")
    }

    func testMonthsCrossTheYear() {
        XCTAssertEqual(month("2026-12-09").adding(1).title, "January 2027")
        XCTAssertEqual(month("2027-01-09").adding(-1), month("2026-12-31"))
        XCTAssertLessThan(month("2026-12-31").index, month("2027-01-01").index)
        XCTAssertNil(HukamnamaMonth(containing: "2026-02-30"))
    }

    func testWhatEachDayMeans() {
        let days = ["2026-11-16", "2026-11-28", "2026-11-30", "2027-05-01", "garbage"]
        let cal = HukamnamaCalendar(published: days, today: "2026-12-02", isComplete: true)
        XCTAssertEqual(cal.days, ["2026-11-16", "2026-11-28", "2026-11-30"], "no future or unreal day")
        XCTAssertEqual(cal.state(of: "2026-11-30"), .published)
        XCTAssertEqual(cal.state(of: "2026-11-29"), .missing)
        XCTAssertEqual(cal.state(of: "2026-12-02"), .todayPending)
        XCTAssertEqual(cal.state(of: "2026-12-03"), .outside)
        XCTAssertEqual(cal.state(of: "2026-11-15"), .outside)
        XCTAssertEqual(cal.firstMonth, month("2026-11-01")); XCTAssertEqual(cal.lastMonth, month("2026-12-01"))
        // without the service's list the app never says a day was missed
        let offline = HukamnamaCalendar(published: days, today: "2026-12-02", isComplete: false)
        XCTAssertEqual(offline.state(of: "2026-11-29"), .unknown)
        XCTAssertEqual(offline.state(of: "2026-10-01"), .unknown)
        XCTAssertEqual(offline.state(of: "2026-11-30"), .published)
        let empty = HukamnamaCalendar(published: [], today: "2026-12-02", isComplete: true)
        XCTAssertEqual(empty.firstMonth, empty.lastMonth)
        XCTAssertEqual(empty.state(of: "2026-12-01"), .outside)
    }

    func testTheArrowsStepOverMissedDays() {
        let cal = HukamnamaCalendar(published: ["2026-11-28", "2026-11-30", "2026-12-01"], today: "2026-12-02", isComplete: true)
        XCTAssertEqual(cal.previous(before: "2026-11-30"), "2026-11-28")
        XCTAssertEqual(cal.next(after: "2026-11-28"), "2026-11-30")
        XCTAssertNil(cal.previous(before: "2026-11-28"))
        // before today's is out, yesterday's is on screen: nothing after it, and "previous" moves on
        XCTAssertNil(cal.next(after: "2026-12-01"))
        XCTAssertEqual(cal.previous(before: "2026-12-01"), "2026-11-30")
        // from a missed day, both ways
        XCTAssertEqual(cal.previous(before: "2026-11-29"), "2026-11-28")
        XCTAssertEqual(cal.next(after: "2026-11-29"), "2026-11-30")
    }

    func testTheYearIsShownOnceItIsNotThisYear() {
        XCTAssertEqual(AmritsarDate.datedLabel("2026-12-31", now: ist("2026-12-31")), "Thu 31 Dec · Amritsar")
        XCTAssertEqual(AmritsarDate.datedLabel("2026-12-31", now: ist("2027-01-01", 0, 1)), "Thu 31 Dec 2026 · Amritsar")
        XCTAssertNil(AmritsarDate.datedLabel("2026-02-30"))
    }

    func testTheCopyHasNoGurmukhi() {
        let c = HukamnamaCalendarCopy.self
        for s in [c.title, c.previousDay, c.nextDay, c.zone, c.first("16 November 2026"), c.offline, c.missing, c.unknown, c.outside] {
            XCTAssertFalse(s.unicodeScalars.contains { (0x0A00...0x0A7F).contains($0.value) }, s)
        }
    }

    func testTheProductionIndexDecodes() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "hukamnama-index-2026-12-24", withExtension: "json"))
        let days = try HukamnamaHTTPService.decodeIndex(Data(contentsOf: url))
        XCTAssertEqual(days.count, 39)
        XCTAssertEqual(days.first?.date, "2026-12-24"); XCTAssertEqual(days.last?.date, "2026-11-16")
        XCTAssertTrue(days.allSatisfy { $0.rangeSHA256 != nil })
    }

    func testABadDayIsSkippedAndABadBodyIsRefused() throws {
        let body = #"{"days":[{"amritsar_date":"2026-12-01","range_sha256":"nope"},{"amritsar_date":"2026-13-01"},7,"#
            + #"{"amritsar_date":null},{"amritsar_date":"2026-12-03"},{"amritsar_date":"2026-12-01"}]}"#
        XCTAssertEqual(try HukamnamaHTTPService.decodeIndex(Data(body.utf8)),
                       [HukamnamaIndexDay(date: "2026-12-03", rangeSHA256: nil), HukamnamaIndexDay(date: "2026-12-01", rangeSHA256: nil)])
        for bad in ["", "[]", "{}", #"{"days":3}"#] {
            XCTAssertThrowsError(try HukamnamaHTTPService.decodeIndex(Data(bad.utf8)), bad)
        }
    }
}

@MainActor
final class HukamnamaArchiveTests: XCTestCase {
    nonisolated(unsafe) private var dir: URL!
    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("hukamnama-archive-\(UUID().uuidString)")
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }
    private var storeURL: URL { dir.appendingPathComponent(HukamnamaStore.filename) }
    private let now = ist("2026-12-24")

    /// The trap: with little stored, an old day opened from the calendar must not become what the
    /// card and the widget call the latest.
    func testAnOldDayNeverPassesForTheLatest() async {
        let old = published("2026-11-16")
        let empty = HukamnamaHome(service: FakeHukamnamaService(entries: [old]), storeURL: storeURL)
        let first = await empty.pick(date: "2026-11-16", now: now)
        XCTAssertEqual(first, .entry(old))
        XCTAssertNil(empty.latestPublished)
        XCTAssertEqual(HukamnamaStore.load(url: storeURL), [], "the widget's file is untouched")

        HukamnamaStore.merge([published("2026-12-23", "b")], url: storeURL)
        let home = HukamnamaHome(service: FakeHukamnamaService(entries: [old]), storeURL: storeURL)
        let card = home.cardState(now: now)
        _ = await home.pick(date: "2026-11-16", now: now)
        XCTAssertEqual(home.cardState(now: now), card)
        XCTAssertEqual(HukamnamaStore.load(url: storeURL).map(\.amritsarDate), ["2026-12-23"])
    }

    func testAnOpenedDayStaysReadableOffline() async {
        let svc = FakeHukamnamaService(entries: [published("2026-11-16"), published("2026-11-17", "b")])
        let home = HukamnamaHome(service: svc, storeURL: storeURL)
        _ = await home.pick(date: "2026-11-16", now: now)
        await svc.setOffline(true)
        let again = await home.pick(date: "2026-11-16", now: now)
        XCTAssertEqual(again, .entry(published("2026-11-16")))
        let other = await home.pick(date: "2026-11-17", now: now)
        XCTAssertEqual(other, .offline)
        await home.refreshIndex(now: now)
        XCTAssertTrue(home.indexFailed)
        let cal = home.calendar(now: now)
        XCTAssertEqual(cal.days, ["2026-11-16"]); XCTAssertFalse(cal.isComplete)
    }

    /// A day corrected after the phone kept it: read again, and never shown from the old copy.
    func testACorrectedDayIsReadAgain() async {
        HukamnamaStore.merge([published("2026-12-20", "a"), published("2026-12-23", "c")], url: storeURL)
        let svc = FakeHukamnamaService(entries: [published("2026-12-20", "b"), published("2026-12-23", "c")])
        let home = HukamnamaHome(service: svc, storeURL: storeURL)
        await home.refreshIndex(now: now)
        await svc.setOffline(true)
        let offline = await home.pick(date: "2026-12-20", now: now)
        XCTAssertEqual(offline, .offline, "the superseded range is not shown")
        await svc.setOffline(false)
        let fixed = await home.pick(date: "2026-12-20", now: now)
        XCTAssertEqual(fixed, .entry(published("2026-12-20", "b")))
        XCTAssertEqual(home.entry(for: "2026-12-20")?.rangeSHA256, digest("b"), "the stored copy is corrected too")
        let fetches = await svc.fetches.count
        _ = await home.pick(date: "2026-12-23", now: now)
        let after = await svc.fetches.count
        XCTAssertEqual(after, fetches, "an unchanged stored day needs no read")
    }

    func testAnotherDaysAnswerIsNotShown() async {
        let svc = AnswersWithTheWrongDay()
        let home = HukamnamaHome(service: svc, storeURL: storeURL)
        let pick = await home.pick(date: "2026-11-16", now: now)
        XCTAssertEqual(pick, .offline)
        XCTAssertTrue(home.opened.isEmpty)
    }

    func testTheListIsReadAtMostEveryTenMinutesAndAtOnceAfterAFailure() async {
        let svc = FakeHukamnamaService(entries: [published("2026-12-01")])
        let home = HukamnamaHome(service: svc, storeURL: storeURL)
        await svc.setOffline(true)
        await home.refreshIndex(now: now)
        XCTAssertTrue(home.indexFailed); XCTAssertNil(home.index)
        await svc.setOffline(false)
        await home.refreshIndex(now: now)
        XCTAssertFalse(home.indexFailed); XCTAssertEqual(home.calendar(now: now).days, ["2026-12-01"])
        await home.refreshIndex(now: now.addingTimeInterval(60))
        var n = await svc.indexFetches
        XCTAssertEqual(n, 2)
        await svc.setOffline(true)
        await home.refreshIndex(now: now.addingTimeInterval(700))
        n = await svc.indexFetches
        XCTAssertEqual(n, 3)
        XCTAssertNotNil(home.index, "a failure keeps the list already read")
        XCTAssertTrue(home.calendar(now: now).isComplete)
    }
}

/// A service that answers every date with one other day's record.
private struct AnswersWithTheWrongDay: HukamnamaServing {
    func fetchRecording(date: String) async throws -> HukamnamaRecording? { nil }
    func register(token: String, body: HukamnamaDeviceBody) async throws -> HukamnamaDeviceStatus? { nil }
    func unregister(token: String) async throws {}
    func fetch(date: String?) async throws -> HukamnamaEntry? { published("2026-11-20") }
    func fetchLatestPublished() async throws -> HukamnamaEntry? { nil }
    func fetchIndex() async throws -> [HukamnamaIndexDay] { [] }
}
