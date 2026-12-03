import XCTest
import GurbaniSearchKit
@testable import SGGS

// 1.7.8: the Hukamnama sheet is never a dead end. Before today's is published (the ~6 h gap after
// Amritsar midnight), on a held day and on a missed day, the reader gets the latest published day
// under ITS OWN date, proven by the same on-device range hash. Every server shape is exercised
// through the fake service with the HTTP client's own decoders; two bodies are verbatim
// production answers (fetched 2026-12-03):
//   hukamnama-pending-2026-11-29.json      GET /v1/hukamnama/2026-11-29 (a missed day)
//   hukamnama-list-limit1-2026-12-03.json  GET /v1/hukamnama?limit=1
// A pinned app clock cannot make the real server answer pending, so none of this is "tested"
// against production with a pinned clock.

private func data(_ name: String, _ ext: String = "json") throws -> Data {
    let url = try XCTUnwrap(Bundle(for: HukamnamaLatestTests.self).url(forResource: name, withExtension: ext),
                            "fixture \(name).\(ext) missing from the test bundle")
    return try Data(contentsOf: url)
}

private func object(_ d: Data) throws -> [String: Any] {
    try XCTUnwrap(try JSONSerialization.jsonObject(with: d) as? [String: Any])
}

private func body(_ obj: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: obj) }

/// An instant on an Amritsar date at hh:mm IST.
private func ist(_ date: String, _ h: Int, _ m: Int = 0) -> Date {
    AmritsarDate.startOfDay(date)!.addingTimeInterval(TimeInterval(h * 3600 + m * 60))
}

final class HukamnamaLatestTests: XCTestCase {
    nonisolated(unsafe) private var dir: URL!
    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("hukamnama-latest-\(UUID().uuidString)")
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }
    private var storeURL: URL { dir.appendingPathComponent(HukamnamaStore.filename) }

    private let today = "2026-12-03"
    private let yesterday = "2026-12-02"
    /// 06:30 IST: after the Amritsar rollover, before the service publishes (01:00 UTC).
    private var morning: Date { ist(today, 6, 30) }

    private func published(_ date: String, hash: Character = "a") -> HukamnamaEntry {
        HukamnamaEntry(amritsarDate: date, status: .published, ang: 1, firstLineId: 1, lastLineId: 2,
                       rangeSHA256: String(repeating: hash, count: 64))
    }

    /// The verbatim 29 Nov production answer, re-dated into today's gap: pending today, latest yesterday.
    private func shape1Body(status: String = "pending") throws -> Data {
        var o = try object(data("hukamnama-pending-2026-11-29"))
        o["amritsar_date"] = today
        o["latest"] = yesterday
        o["status"] = status
        return try body(o)
    }

    // MARK: decoding

    func testTheProductionPendingAnswerDecodes() throws {
        let e = try HukamnamaHTTPService.decodeDay(data("hukamnama-pending-2026-11-29"))
        XCTAssertEqual(e.amritsarDate, "2026-11-29")
        XCTAssertEqual(e.status, .pending)
        XCTAssertEqual(e.latest, "2026-12-03")
        XCTAssertNil(e.fallbackFor)
        XCTAssertEqual(e.scriptureSHA256?.count, 64)
        XCTAssertNotNil(e.expectedBy)
    }

    func testHintsAreLenientAndNeverFatal() throws {
        var o = try object(data("hukamnama-pending-2026-11-29"))
        for bad: Any in [123, "2026-02-30", NSNull(), "tomorrow", ["2026-12-03"]] {
            o["latest"] = bad
            o["fallback_for"] = bad
            let e = try HukamnamaHTTPService.decodeDay(body(o))
            XCTAssertNil(e.latest, "\(bad)"); XCTAssertNil(e.fallbackFor, "\(bad)")
            XCTAssertEqual(e.status, .pending, "a bad hint must never cost the entry")
        }
        o["latest"] = nil
        o["fallback_for"] = "2026-12-04"
        XCTAssertEqual(try HukamnamaHTTPService.decodeDay(body(o)).fallbackFor, "2026-12-04")
        // without either key: exactly the 1.7.7 entry
        o["fallback_for"] = nil
        let plain = try HukamnamaHTTPService.decodeDay(body(o))
        XCTAssertNil(plain.latest); XCTAssertNil(plain.fallbackFor)
    }

    func testHintsAreNeverStored() throws {
        let e = try HukamnamaHTTPService.decodeDay(data("hukamnama-pending-2026-11-29"))
        let written = HukamnamaStore.merge([e], url: storeURL)
        XCTAssertEqual(written, [e.withoutHints])
        let file = try String(contentsOf: storeURL, encoding: .utf8)
        XCTAssertFalse(file.contains("latest"), file)
        XCTAssertFalse(file.contains("fallback_for"), file)
        XCTAssertEqual(HukamnamaStore.load(url: storeURL), [e.withoutHints])
    }

    func testTheListAnswerDecodes() throws {
        let e = try XCTUnwrap(HukamnamaHTTPService.decodeLatestPublished(data("hukamnama-list-limit1-2026-12-03")))
        XCTAssertEqual(e.amritsarDate, "2026-12-03")
        XCTAssertTrue(e.isLocatable)
        // an undecodable item is skipped, a pending one never counts as "latest", no items = nil
        let mixed = #"{"items":[{"status":7},{"amritsar_date":"2026-12-02","status":"pending"},{"amritsar_date":"2026-12-01","status":"published","ang":1,"first_line_id":1,"last_line_id":2,"range_sha256":"\#(String(repeating: "a", count: 64))"}]}"#
        XCTAssertEqual(try HukamnamaHTTPService.decodeLatestPublished(Data(mixed.utf8))?.amritsarDate, "2026-12-01")
        XCTAssertNil(try HukamnamaHTTPService.decodeLatestPublished(Data(#"{"items":[]}"#.utf8)))
        XCTAssertThrowsError(try HukamnamaHTTPService.decodeLatestPublished(Data(#"{"days":[]}"#.utf8)))
    }

    // MARK: shape 1 — pending today with `latest` (the production edge)

    @MainActor func testShape1FetchesTheLatestDayAndShowsItUnderItsOwnDate() async throws {
        let svc = FakeHukamnamaService(entries: [published(yesterday)], todayBody: try shape1Body())
        let home = HukamnamaHome(service: svc, storeURL: storeURL)
        let pick = await home.pick(date: nil, now: morning)
        XCTAssertEqual(pick, .latest(published(yesterday), delayed: false))
        let fetches = await svc.fetches
        XCTAssertEqual(fetches, [nil, yesterday], "one hop to `latest`, no more")
        XCTAssertEqual(home.entry(for: today)?.status, .pending, "today stays pending (I1)")
        XCTAssertEqual(home.cardState(now: morning), .notYet(previous: published(yesterday)))
        let listed = await svc.listFetches
        XCTAssertEqual(listed, 0)
    }

    @MainActor func testShape1DoesNotRefetchAStoredLatest() async throws {
        HukamnamaStore.merge([published(yesterday)], url: storeURL)
        let svc = FakeHukamnamaService(todayBody: try shape1Body())
        let home = HukamnamaHome(service: svc, storeURL: storeURL)
        await home.refreshIfDue(now: morning)
        let fetches = await svc.fetches
        XCTAssertEqual(fetches, [nil])
    }

    @MainActor func testShape1IgnoresALatestThatIsNotBeforeToday() async throws {
        var o = try object(shape1Body())
        o["latest"] = "2026-12-05"   // the server's clock or the device's is off: never followed
        let svc = FakeHukamnamaService(entries: [published("2026-12-05")], todayBody: try body(o))
        let home = HukamnamaHome(service: svc, storeURL: storeURL)
        _ = await home.fetch(date: nil, now: morning)
        let fetches = await svc.fetches
        XCTAssertFalse(fetches.contains("2026-12-05"))
    }

    @MainActor func testHeldAndLateDaysUseTheDelayedWording() async throws {
        let held = FakeHukamnamaService(entries: [published(yesterday)], todayBody: try shape1Body(status: "held"))
        let a = HukamnamaHome(service: held, storeURL: storeURL)
        let heldPick = await a.pick(date: nil, now: morning)
        XCTAssertEqual(heldPick, .latest(published(yesterday), delayed: true))
        try? FileManager.default.removeItem(at: storeURL)
        let late = FakeHukamnamaService(entries: [published(yesterday)], todayBody: try shape1Body())
        let b = HukamnamaHome(service: late, storeURL: storeURL)
        let latePick = await b.pick(date: nil, now: ist(today, 15))
        XCTAssertEqual(latePick, .latest(published(yesterday), delayed: true), "past 14:00 IST, as the card says")
    }

    // MARK: shape 2 — an earlier published record standing in for today (the edge's stopgap)

    @MainActor func testShape2IsStoredUnderItsOwnDateAndTodayStaysUnpublished() async throws {
        let entry = try XCTUnwrap(HukamnamaHTTPService.decodeLatestPublished(data("hukamnama-list-limit1-2026-12-03")))
        var o = try object(data("hukamnama-list-limit1-2026-12-03"))
        var record = try XCTUnwrap((o["items"] as? [[String: Any]])?.first)
        record["fallback_for"] = "2026-12-04"
        o = record
        let svc = FakeHukamnamaService(todayBody: try body(o))
        let home = HukamnamaHome(service: svc, storeURL: storeURL)
        let dayAfter = ist("2026-12-04", 6, 30)
        let pick = await home.pick(date: nil, now: dayAfter)
        XCTAssertEqual(pick, .latest(entry, delayed: false))
        XCTAssertNil(home.entry(for: "2026-12-04"), "today is never filled from another day's record")
        XCTAssertEqual(home.entry(for: "2026-12-03"), entry)
        XCTAssertEqual(home.revision(date: nil, now: dayAfter), "none", "the open sheet still waits for today's")
        let calls = await (svc.fetches, svc.listFetches)
        XCTAssertEqual(calls.0, [nil]); XCTAssertEqual(calls.1, 0)
        // the widget reads the same store: dated, never today's
        let entries = HukamnamaStore.load(url: storeURL)
        XCTAssertEqual(HukamnamaTimeline.state(entries: entries, now: dayAfter), .notYet(previous: entry))
        XCTAssertEqual(HukamnamaTimeline.state(entries: entries, now: ist("2026-12-04", 3)), .current(entry))
    }

    @MainActor func testAnOlderRecordWithoutFallbackForIsTheSameShape() async {
        // the 1.7.7 fake's own default (today's, else the newest), unchanged, on the real clock
        let now = Date()
        let realYesterday = AmritsarDate.key(now.addingTimeInterval(-86_400))
        let svc = FakeHukamnamaService(entries: [published(realYesterday)])
        let home = HukamnamaHome(service: svc, storeURL: storeURL)
        let pick = await home.pick(date: nil, now: now)
        guard case .latest(let shown, _) = pick else { return XCTFail("\(pick)") }
        XCTAssertEqual(shown, published(realYesterday))
        XCTAssertNil(home.entry(for: AmritsarDate.key(now)))
    }

    // MARK: shape 3 — pending without `latest` (the service itself, an older edge)

    @MainActor func testShape3AsksTheListOnceWhenNothingEarlierIsStored() async throws {
        let pending = #"{"amritsar_date":"2026-12-04","status":"pending","scripture_sha256":"\#(String(repeating: "0", count: 64))","expected_by":"2026-12-04T00:00:00+00:00"}"#
        let svc = FakeHukamnamaService(todayBody: Data(pending.utf8), listBody: try data("hukamnama-list-limit1-2026-12-03"))
        let home = HukamnamaHome(service: svc, storeURL: storeURL)
        let dayAfter = ist("2026-12-04", 6, 30)
        let pick = await home.pick(date: nil, now: dayAfter)
        let listed = try XCTUnwrap(HukamnamaHTTPService.decodeLatestPublished(data("hukamnama-list-limit1-2026-12-03")))
        XCTAssertEqual(pick, .latest(listed, delayed: false))
        let n = await svc.listFetches
        XCTAssertEqual(n, 1)
        // stored now: the next read needs no list
        _ = await home.fetch(date: nil, now: dayAfter.addingTimeInterval(700))
        let again = await svc.listFetches
        XCTAssertEqual(again, 1)
    }

    @MainActor func testShape3NeverTakesAListItemDatedTodayOrLater() async throws {
        let pending = #"{"amritsar_date":"2026-12-03","status":"pending"}"#
        let svc = FakeHukamnamaService(todayBody: Data(pending.utf8), listBody: try data("hukamnama-list-limit1-2026-12-03"))
        let home = HukamnamaHome(service: svc, storeURL: storeURL)
        let pick = await home.pick(date: nil, now: morning)
        XCTAssertEqual(pick, .entry(HukamnamaEntry(amritsarDate: today, status: .pending)), "nothing earlier: today's message")
        XCTAssertNil(home.latestPublished(before: today))
    }

    // MARK: missed days and offline

    @MainActor func testAMissedDayIsNotNotYetPublished() async throws {
        let missed = try HukamnamaHTTPService.decodeDay(data("hukamnama-pending-2026-11-29"))
        let svc = FakeHukamnamaService(entries: [missed])
        let home = HukamnamaHome(service: svc, storeURL: storeURL)
        let pick = await home.pick(date: "2026-11-29", now: morning)
        XCTAssertEqual(pick, .missed(date: "2026-11-29"))
        // offline, with that pending day stored: no claim either way
        await svc.setOffline(true)
        let offline = await home.pick(date: "2026-11-29", now: morning)
        XCTAssertEqual(offline, .offline)
        // a FUTURE or today's pending date is still "not yet"
        let future = HukamnamaHome(service: FakeHukamnamaService(entries: [HukamnamaEntry(amritsarDate: "2026-12-05", status: .pending)]),
                                   storeURL: dir.appendingPathComponent("future.json"))
        let f = await future.pick(date: "2026-12-05", now: morning)
        XCTAssertEqual(f, .entry(HukamnamaEntry(amritsarDate: "2026-12-05", status: .pending)))
    }

    @MainActor func testOfflineWithAStoredPendingTodayStillShowsTheLatest() async {
        HukamnamaStore.merge([published(yesterday), HukamnamaEntry(amritsarDate: today, status: .pending)], url: storeURL)
        let svc = FakeHukamnamaService()
        await svc.setOffline(true)
        let home = HukamnamaHome(service: svc, storeURL: storeURL)
        let pick = await home.pick(date: nil, now: morning)
        XCTAssertEqual(pick, .latest(published(yesterday), delayed: false))
        // offline with nothing known about today: the stored day, dated, as in 1.7.7
        try? FileManager.default.removeItem(at: storeURL)
        HukamnamaStore.merge([published(yesterday)], url: storeURL)
        let plain = HukamnamaHome(service: svc, storeURL: storeURL)
        let p = await plain.pick(date: nil, now: morning)
        XCTAssertEqual(p, .entry(published(yesterday)))
    }

    func testTheMergeRuleIsUnchanged() {
        var withHints = published(yesterday)
        withHints.latest = yesterday
        let merged = HukamnamaStore.merged(existing: [published(yesterday)],
                                           incoming: [HukamnamaEntry(amritsarDate: yesterday, status: .pending, latest: yesterday)])
        XCTAssertEqual(merged, [published(yesterday)], "published is never downgraded")
        XCTAssertEqual(HukamnamaStore.merged(existing: [], incoming: [withHints]), [published(yesterday)])
    }

    // MARK: the card

    func testTheCardOpensTheLatestSheetDuringTheGap() {
        XCTAssertNil(HukamnamaCard.target(.notYet(previous: published(yesterday))))
        XCTAssertNil(HukamnamaCard.target(.notYet(previous: nil)))
        XCTAssertNil(HukamnamaCard.target(.late(previous: published(yesterday))))
        XCTAssertEqual(HukamnamaCard.target(.published(published(today))), today)
    }

    // MARK: copy

    func testGapCopy() {
        let notYet = HukamnamaGapCopy.header(.notYet, showing: yesterday, now: morning)
        XCTAssertTrue(notYet.hasPrefix("Today's Hukamnama isn't published yet — usually around "), notYet)
        XCTAssertTrue(notYet.hasSuffix(" your time. Showing Wed 2 Dec · Amritsar."), notYet)
        XCTAssertEqual(HukamnamaGapCopy.header(.delayed, showing: yesterday),
                       "Delayed today — it will appear here once it has been checked. Showing Wed 2 Dec · Amritsar.")
        for s in [notYet, HukamnamaGapCopy.missedTitle, HukamnamaGapCopy.missedButton, HukamnamaGapCopy.notifyButton,
                  HukamnamaGapCopy.notifySettings, HukamnamaGapCopy.notifyDenied, HukamnamaGapCopy.notifyDisclosure] {
            XCTAssertFalse(s.unicodeScalars.contains { (0x0A00...0x0A7F).contains($0.value) }, "no Gurmukhi in UI copy: \(s)")
        }
    }
}

// MARK: - The sheet's decision, with the real corpus (I2: lines only after the range proof)

final class HukamnamaSheetPhaseTests: XCTestCase {
    private func fixtureEntry(date: String) throws -> HukamnamaEntry {
        var e = try HukamnamaStore.decoder.decode(HukamnamaEntry.self, from: data("hukamnama-entry"))
        e.amritsarDate = date
        return e
    }

    func testTheLatestIsShownWithTheGapHeaderOnlyAfterTheProof() async throws {
        let corpus = try CorpusActor()
        let e = try fixtureEntry(date: "2026-12-02")
        let lines = try await corpus.lines(from: e.firstLineId!, to: e.lastLineId!)
        let shown = await HukamnamaSheetPhase.resolve(.latest(e, delayed: false), source: corpus)
        XCTAssertEqual(shown, .lines(e, lines, gap: .notYet))
        let held = await HukamnamaSheetPhase.resolve(.latest(e, delayed: true), source: corpus)
        XCTAssertEqual(held, .lines(e, lines, gap: .delayed))
        let plain = await HukamnamaSheetPhase.resolve(.entry(e), source: corpus)
        XCTAssertEqual(plain, .lines(e, lines, gap: nil), "an explicit day carries no gap header")
    }

    func testAFallbackThatDoesNotHashIsNeverShown() async throws {
        let corpus = try CorpusActor()
        var e = try fixtureEntry(date: "2026-12-02")
        e.rangeSHA256 = String(repeating: "0", count: 64)
        let r = await HukamnamaSheetPhase.resolve(.latest(e, delayed: false), source: corpus)
        XCTAssertEqual(r, .needsUpdate(ang: e.ang), "no line renders without the on-device proof")
    }

    func testTheProductionListRecordProvesOnThisCorpus() async throws {
        // the verbatim production record (Ang 725, 2026-12-03) is what a fresh install would show
        let corpus = try CorpusActor()
        let e = try XCTUnwrap(HukamnamaHTTPService.decodeLatestPublished(data("hukamnama-list-limit1-2026-12-03")))
        let r = await HukamnamaSheetPhase.resolve(.latest(e, delayed: false), source: corpus)
        guard case .lines(let shown, let lines, .notYet) = r else { return XCTFail("\(r)") }
        XCTAssertEqual(shown, e)
        XCTAssertEqual(lines.first?.id, e.firstLineId); XCTAssertEqual(lines.last?.id, e.lastLineId)
    }

    func testMessageStates() async throws {
        let corpus = try CorpusActor()
        let missed = await HukamnamaSheetPhase.resolve(.missed(date: "2026-11-29"), source: corpus)
        XCTAssertEqual(missed, .missed(date: "2026-11-29"))
        let pending = await HukamnamaSheetPhase.resolve(.entry(HukamnamaEntry(amritsarDate: "2026-12-03", status: .pending)), source: corpus)
        XCTAssertEqual(pending, .notYet(date: "2026-12-03"))
        let held = await HukamnamaSheetPhase.resolve(.entry(HukamnamaEntry(amritsarDate: "2026-12-03", status: .held)), source: corpus)
        XCTAssertEqual(held, .held(date: "2026-12-03"))
        let offline = await HukamnamaSheetPhase.resolve(.offline, source: corpus)
        XCTAssertEqual(offline, .offline)
        let notFound = await HukamnamaSheetPhase.resolve(.notFound, source: corpus)
        XCTAssertEqual(notFound, .notFound)
    }
}

// MARK: - "Get it each morning" (the existing controller, offered on the card and the sheet)

@MainActor
final class HukamnamaNotifyOfferTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let name = "hukamnama-offer-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    func testFirstTapPromptsThenADenialTurnsIntoSettings() async {
        let reg = FakePushRegistrar(status: .notDetermined, grants: false)
        let push = HukamnamaPushController(registrar: reg, service: FakeHukamnamaService(), defaults: defaults(),
                                           scriptureSHA256: nil, installID: "test")
        XCTAssertTrue(push.isAvailable)
        XCTAssertFalse(push.denied, "before any tap: the offer, not Settings")
        let on = await push.setEnabled(true)
        XCTAssertFalse(on); XCTAssertTrue(push.denied, "after iOS said no: Turn on in Settings")
        XCTAssertFalse(push.wanted)
        let prompts = await reg.promptCount
        XCTAssertEqual(prompts, 1)
    }

    func testATapRegistersAndTheOfferHides() async {
        let svc = FakeHukamnamaService()
        await svc.set(nextStatus: HukamnamaDeviceStatus(amritsarDate: AmritsarDate.key(Date()), status: .pending, delivery: .due))
        let push = HukamnamaPushController(registrar: FakePushRegistrar(status: .notDetermined), service: svc,
                                           defaults: defaults(), scriptureSHA256: nil, installID: "test")
        let on = await push.setEnabled(true)
        XCTAssertTrue(on); XCTAssertTrue(push.wanted); XCTAssertTrue(push.effective)
        let puts = await svc.puts.count
        XCTAssertEqual(puts, 1)
        // the status line reused under the hidden offer
        XCTAssertEqual(HukamnamaDeliveryCopy.line(status: push.deliveryStatus, receivedAt: push.deliveryStatusAt, mode: push.mode,
                                                  settingsChangedAt: push.settingsChangedAt, changePending: push.changePending, now: Date()),
                       HukamnamaDeliveryCopy.arrivesWhenPublished)
    }

    func testNoServiceNoOffer() {
        let push = HukamnamaPushController(registrar: FakePushRegistrar(), service: nil, defaults: defaults(),
                                           scriptureSHA256: nil, installID: "test")
        XCTAssertFalse(push.isAvailable)
    }
}
