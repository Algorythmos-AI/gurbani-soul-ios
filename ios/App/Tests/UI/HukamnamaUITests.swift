import XCTest

/// The Hukamnama from Sri Harmandir Sahib, end to end on the simulator, with the app's fake
/// registrar and fake service (SGGS_UITEST): no APNs, no network.
@MainActor
final class HukamnamaUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }
    override func tearDown() async throws { XCUIApplication().terminate() }

    /// The generated fixture (ios/tools/hukamnama_fixture.py), re-dated to today's Amritsar date
    /// so the link always passes the router's ±400-day window.
    private func fixture() throws -> (json: String, date: String, opening: String, ang: Int) {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "hukamnama-entry", withExtension: "json"))
        var obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = TimeZone(identifier: "Asia/Kolkata")
        f.dateFormat = "yyyy-MM-dd"
        let today = f.string(from: Date())
        obj["amritsar_date"] = today
        let data = try JSONSerialization.data(withJSONObject: obj)
        return (String(decoding: data, as: UTF8.self), today,
                try XCTUnwrap(obj["opening_gurmukhi"] as? String), try XCTUnwrap(obj["ang"] as? Int))
    }

    /// An Amritsar date `days` before today.
    private func amritsarDate(daysAgo days: Int) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = TimeZone(identifier: "Asia/Kolkata")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date().addingTimeInterval(TimeInterval(-86_400 * days)))
    }

    /// The fixture re-dated to `date` (published), as one JSON object.
    private func fixtureObject(dated date: String) throws -> [String: Any] {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "hukamnama-entry", withExtension: "json"))
        var obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        obj["amritsar_date"] = date
        return obj
    }

    private func json(_ value: Any) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
    }

    private func openCard(_ app: XCUIApplication) {
        let nitnem = app.tabBars.buttons["Nitnem"].firstMatch
        XCTAssertTrue(nitnem.waitForExistence(timeout: 90), "the app did not finish launching")
        nitnem.tap()
        let card = app.buttons["hukamnamaCard"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 15), "the Hukamnama card is missing")
        card.tap()
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = "shot \(name)"; a.lifetime = .keepAlways; add(a)
        if let dir = ProcessInfo.processInfo.environment["SGGS_SHOT_DIR"] {
            try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
        }
    }

    /// A cold launch straight to sggs://hukamnama/<date> — as a notification tap does — while a
    /// full (cold) integrity verify runs: the sheet waits for the check, then shows the shabad
    /// read from the app's own corpus, its text equal to the corpus, with the Ang citation.
    func testColdLaunchOpensHukamnamaAfterIntegrity() throws {
        let fx = try fixture()
        let app = XCUIApplication()
        app.launchEnvironment["SGGS_UITEST"] = "1"
        app.launchEnvironment["SGGS_UITEST_COLD_VERIFY"] = "1"
        app.launchEnvironment["SGGS_UITEST_HUKAMNAMA"] = fx.json
        app.launchEnvironment["SGGS_UITEST_OPEN_URL"] = "sggs://hukamnama/\(fx.date)"
        app.launch()
        let header = app.descendants(matching: .any)["hukamnamaHeader"].firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 90), "the Hukamnama sheet did not open after the integrity check")
        XCTAssertTrue(app.staticTexts["Sri Guru Granth Sahib Ji · Ang \(fx.ang)"].firstMatch.waitForExistence(timeout: 10),
                      "the Ang citation is missing")
        // the opening verse, as the corpus stores it (rows speak the verbatim Gurmukhi first)
        let verse = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", fx.opening)).firstMatch
        XCTAssertTrue(verse.waitForExistence(timeout: 10), "the opening verse is not the corpus text")
        XCTAssertFalse(app.descendants(matching: .any)["hukamnamaNeedsUpdate"].exists)
        shot(app, "hukamnama_sheet")
    }

    /// A TAP on a Hukamnama notification while the app is in the background opens the sheet.
    /// Device only (the app needs notification permission, which a fresh simulator lacks): set
    /// TEST_RUNNER_SGGS_DEVICE_CHECKLIST=1. The Debug hook SGGS_DEBUG_LOCAL_HUKAMNAMA posts a local
    /// notification on the Hukamnama thread; its tap takes the same NotificationRouter path as a push.
    func testNotificationTapFromBackgroundOpensTheSheet() throws {
        guard ProcessInfo.processInfo.environment["SGGS_DEVICE_CHECKLIST"] == "1" else {
            throw XCTSkip("device only: set TEST_RUNNER_SGGS_DEVICE_CHECKLIST=1")
        }
        let fx = try fixture()
        let app = XCUIApplication()
        app.launchEnvironment["SGGS_UITEST"] = "1"
        app.launchEnvironment["SGGS_UITEST_HUKAMNAMA"] = fx.json
        app.launchEnvironment["SGGS_DEBUG_LOCAL_HUKAMNAMA"] = "8"
        app.launch()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 90), "the app did not finish launching")
        XCUIDevice.shared.press(.home)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let banner = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "device check")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 30), "the Hukamnama notification never appeared")
        banner.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15), "the tap did not bring the app forward")
        let header = app.descendants(matching: .any)["hukamnamaHeader"].firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 20), "the tap did not open the Hukamnama sheet")
        XCTAssertTrue(app.staticTexts["Sri Guru Granth Sahib Ji · Ang \(fx.ang)"].firstMatch.waitForExistence(timeout: 10))
        shot(app, "hukamnama_from_notification_tap")
    }

    /// 1.7.8, the pre-publish gap (fresh install, nothing stored): the service answers today
    /// `pending` with `latest` = yesterday. The card opens yesterday's shabad, proven from the
    /// corpus, under YESTERDAY's date, with the "isn't published yet" header — never a dead end.
    func testBeforePublishTheCardShowsTheLatestUnderItsOwnDate() throws {
        let yesterday = amritsarDate(daysAgo: 1), today = amritsarDate(daysAgo: 0)
        let entry = try fixtureObject(dated: yesterday)
        let app = XCUIApplication()
        app.launchEnvironment["SGGS_UITEST"] = "1"
        app.launchEnvironment["SGGS_UITEST_HUKAMNAMA"] = try json(entry)
        app.launchEnvironment["SGGS_UITEST_HUKAMNAMA_TODAY"] = try json(
            ["amritsar_date": today, "status": "pending", "expected_by": "\(today)T00:00:00+00:00", "latest": yesterday])
        app.launch()
        openCard(app)
        let note = app.descendants(matching: .any)["hukamnamaShowingLatest"].firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 20), "the gap header is missing")
        // the wording follows the real clock ("isn't published yet", or "Delayed today" after
        // 14:00 IST; both unit-tested with a pinned clock): here only the shown day's own date
        XCTAssertTrue(note.label.contains("Showing "), note.label)
        XCTAssertTrue(note.label.hasSuffix(" · Amritsar."), note.label)
        XCTAssertTrue(app.descendants(matching: .any)["hukamnamaHeader"].firstMatch.exists)
        let opening = try XCTUnwrap(entry["opening_gurmukhi"] as? String)
        let verse = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", opening)).firstMatch
        XCTAssertTrue(verse.waitForExistence(timeout: 10), "yesterday's verse is not shown")
        XCTAssertFalse(app.descendants(matching: .any)["hukamnamaNotYet"].exists, "the dead end is back")
        shot(app, "hukamnama_showing_latest")
    }

    /// 1.7.8, a missed day (29 Nov 2026 shape): an explicit past date the service answers
    /// `pending` says so, and its button swaps to the latest sheet.
    func testAMissedDayOffersTheLatest() throws {
        let yesterday = amritsarDate(daysAgo: 1), missed = amritsarDate(daysAgo: 3)
        let app = XCUIApplication()
        app.launchEnvironment["SGGS_UITEST"] = "1"
        app.launchEnvironment["SGGS_UITEST_HUKAMNAMA"] = try json([
            try fixtureObject(dated: yesterday),
            ["amritsar_date": missed, "status": "pending", "expected_by": "\(missed)T00:00:00+00:00", "latest": yesterday],
        ])
        app.launchEnvironment["SGGS_UITEST_OPEN_URL"] = "sggs://hukamnama/\(missed)"
        app.launch()
        let screen = app.descendants(matching: .any)["hukamnamaMissedDay"].firstMatch
        XCTAssertTrue(screen.waitForExistence(timeout: 90), "the missed-day screen is missing")
        XCTAssertTrue(app.staticTexts["No Hukamnama was published for this date"].firstMatch.exists)
        XCTAssertFalse(app.descendants(matching: .any)["hukamnamaNotYet"].exists)
        shot(app, "hukamnama_missed_day")
        let latest = app.buttons["hukamnamaMissedDayLatest"].firstMatch
        XCTAssertTrue(latest.exists)
        latest.tap()
        XCTAssertTrue(app.descendants(matching: .any)["hukamnamaShowingLatest"].firstMatch.waitForExistence(timeout: 20),
                      "the button did not open the latest sheet")
        XCTAssertFalse(app.descendants(matching: .any)["hukamnamaMissedDay"].exists)
    }

    /// The arrows step through published days only and the date changes inside the open sheet; the
    /// calendar opens a day of its own; a missed day can't be opened.
    func testArrowsAndCalendarChangeTheDayInPlace() throws {
        let today = amritsarDate(daysAgo: 0), older = amritsarDate(daysAgo: 1), missed = amritsarDate(daysAgo: 2)
        let oldest = amritsarDate(daysAgo: 3)
        let app = XCUIApplication()
        app.launchEnvironment["SGGS_UITEST"] = "1"
        app.launchEnvironment["SGGS_UITEST_HUKAMNAMA"] = try json([today, older, oldest].map { try fixtureObject(dated: $0) })
        app.launch()
        openCard(app)
        let date = app.staticTexts["hukamnamaDate"].firstMatch
        XCTAssertTrue(date.waitForExistence(timeout: 20), "the date is missing")
        let previous = app.buttons["hukamnamaPreviousDay"].firstMatch, next = app.buttons["hukamnamaNextDay"].firstMatch
        XCTAssertTrue(waitEnabled(previous), "the day before is published, so the arrow must work")
        XCTAssertFalse(next.isEnabled, "nothing comes after today")
        let todays = date.label
        shot(app, "hukamnama_day_arrows")

        previous.tap()
        XCTAssertTrue(waitDate(app, differsFrom: [todays]), "the arrow did not change the day")
        let olders = date.label
        XCTAssertTrue(waitEnabled(previous))
        previous.tap()
        XCTAssertTrue(waitDate(app, differsFrom: [todays, olders]), "the arrow did not step over the missed day")
        XCTAssertFalse(app.descendants(matching: .any)["hukamnamaMissedDay"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["hukamnamaCitation"].firstMatch.exists, "an older day must still be cited")

        app.buttons["hukamnamaCalendarButton"].firstMatch.tap()
        let month = app.staticTexts["hukamnamaMonth"].firstMatch
        XCTAssertTrue(month.waitForExistence(timeout: 10), "the calendar did not open")
        shot(app, "hukamnama_calendar")
        // the days may lie either side of a month's end: turn to the month that holds them
        XCTAssertTrue(showMonth(of: missed, in: app))
        XCTAssertFalse(app.buttons["hukamnamaDay-\(missed)"].firstMatch.isEnabled, "a missed day must not open")
        XCTAssertTrue(showMonth(of: older, in: app))
        app.buttons["hukamnamaDay-\(older)"].firstMatch.tap()
        XCTAssertTrue(month.waitForNonExistence(timeout: 10), "choosing a day must close the calendar")
        XCTAssertTrue(waitDate(app, equals: olders), "the calendar opened another day: \(date.label)")

        app.buttons["hukamnamaCalendarButton"].firstMatch.tap()
        let latest = app.buttons["hukamnamaCalendarLatest"].firstMatch
        XCTAssertTrue(latest.waitForExistence(timeout: 10))
        latest.tap()
        XCTAssertTrue(waitDate(app, equals: todays), "Latest did not return to today")
    }

    /// The recording: nothing plays before Play, it plays on after the page closes with a bar above
    /// the tabs, another day offers its own Play, and closing the bar ends it. (Scripted engine: no
    /// sound and no network.)
    func testTheRecordingPlaysOnAfterThePageCloses() throws {
        let today = amritsarDate(daysAgo: 0), older = amritsarDate(daysAgo: 1)
        let app = XCUIApplication()
        app.launchEnvironment["SGGS_UITEST"] = "1"
        app.launchEnvironment["SGGS_UITEST_HUKAMNAMA"] = try json([today, older].map { try fixtureObject(dated: $0) })
        app.launchEnvironment["SGGS_UITEST_HUKAMNAMA_AUDIO"] = today
        app.launch()
        openCard(app)
        let play = app.buttons["hukamnamaAudioPlay"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 20), "the player is missing")
        XCTAssertEqual(play.label, "Play the Hukamnama recording")
        XCTAssertFalse(app.buttons["hukamnamaAudioForward"].firstMatch.isEnabled, "nothing to skip before Play")
        XCTAssertTrue(app.staticTexts["hukamnamaAudioCredit"].firstMatch.exists)
        shot(app, "hukamnama_player_ready")
        play.tap()
        XCTAssertTrue(poll { play.label == "Pause" }, "Play did not start: \(play.label)")
        app.buttons["hukamnamaAudioForward"].firstMatch.tap()
        let position = app.descendants(matching: .any)["hukamnamaAudioPosition"].firstMatch
        XCTAssertTrue(poll { (position.value as? String)?.hasPrefix("15 seconds") == true }, "\(String(describing: position.value))")
        shot(app, "hukamnama_player_playing")

        // a day without a recording says so, and its verses are there all the same
        app.buttons["hukamnamaPreviousDay"].firstMatch.tap()
        let notice = app.descendants(matching: .any)["hukamnamaAudioNotice"].firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 15), "a day without a recording must say so")
        XCTAssertTrue(app.descendants(matching: .any)["hukamnamaCitation"].firstMatch.exists)

        app.buttons["Done"].firstMatch.tap()
        let bar = app.buttons["hukamnamaBarPlay"].firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 10), "the bar is missing after the page closed")
        XCTAssertEqual(bar.label, "Pause", "closing the page must not stop the recording")
        XCTAssertTrue(app.tabBars.buttons["Search"].firstMatch.isHittable, "the bar covers the tabs")
        shot(app, "hukamnama_player_bar")
        app.tabBars.buttons["Search"].firstMatch.tap()
        XCTAssertTrue(app.buttons["hukamnamaBarOpen"].firstMatch.waitForExistence(timeout: 5), "the bar must follow to every tab")
        app.buttons["hukamnamaBarOpen"].firstMatch.tap()
        XCTAssertTrue(poll { play.exists && play.label == "Pause" }, "the bar must open the recording's own day")
        app.buttons["Done"].firstMatch.tap()
        let close = app.buttons["hukamnamaBarClose"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        close.tap()
        XCTAssertTrue(bar.waitForNonExistence(timeout: 5), "closing the bar must end the recording")
    }

    func testAFailedRecordingOffersTryAgain() throws {
        let today = amritsarDate(daysAgo: 0)
        let app = XCUIApplication()
        app.launchEnvironment["SGGS_UITEST"] = "1"
        app.launchEnvironment["SGGS_UITEST_HUKAMNAMA"] = try json(try fixtureObject(dated: today))
        app.launchEnvironment["SGGS_UITEST_HUKAMNAMA_AUDIO"] = today
        app.launchEnvironment["SGGS_UITEST_HUKAMNAMA_AUDIO_FAILS"] = "1"
        app.launch()
        openCard(app)
        let play = app.buttons["hukamnamaAudioPlay"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 20))
        play.tap()
        XCTAssertTrue(app.buttons["hukamnamaAudioRetry"].firstMatch.waitForExistence(timeout: 10), "a failure must offer another try")
        XCTAssertTrue(app.descendants(matching: .any)["hukamnamaCitation"].firstMatch.exists, "the verses must stay")
        shot(app, "hukamnama_player_failed")
    }

    private func showMonth(of key: String, in app: XCUIApplication) -> Bool {
        let cell = app.buttons["hukamnamaDay-\(key)"].firstMatch
        if cell.waitForExistence(timeout: 3) { return true }
        for id in ["hukamnamaPreviousMonth", "hukamnamaNextMonth"] {
            let arrow = app.buttons[id].firstMatch
            guard arrow.exists, arrow.isEnabled else { continue }
            arrow.tap()
            if cell.waitForExistence(timeout: 3) { return true }
        }
        return false
    }

    private func waitEnabled(_ e: XCUIElement) -> Bool {
        poll { e.exists && e.isEnabled }
    }
    private func waitDate(_ app: XCUIApplication, differsFrom old: [String]) -> Bool {
        poll { let d = app.staticTexts["hukamnamaDate"].firstMatch; return d.exists && !old.contains(d.label) }
    }
    private func waitDate(_ app: XCUIApplication, equals label: String) -> Bool {
        poll { let d = app.staticTexts["hukamnamaDate"].firstMatch; return d.exists && d.label == label }
    }
    private func poll(timeout: TimeInterval = 15, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return condition()
    }

    /// 1.7.8, "Get it each morning" on the Nitnem card: one tap registers through the existing
    /// controller (fake registrar + fake service) and the offer hides.
    func testTheCardOffersNotificationsAndHidesOnceOn() throws {
        let fx = try fixture()
        let app = XCUIApplication()
        app.launchEnvironment["SGGS_UITEST"] = "1"
        app.launchEnvironment["SGGS_UITEST_HUKAMNAMA"] = fx.json
        app.launch()
        let nitnem = app.tabBars.buttons["Nitnem"].firstMatch
        XCTAssertTrue(nitnem.waitForExistence(timeout: 90))
        nitnem.tap()
        let offer = app.buttons["hukamnamaNotifyButton"].firstMatch
        XCTAssertTrue(offer.waitForExistence(timeout: 15), "the offer is missing under the card")
        shot(app, "hukamnama_card_offer")
        offer.tap()
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: offer)
        waitForExpectations(timeout: 15)
        // and it stays off the sheet too
        app.buttons["hukamnamaCard"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["hukamnamaHeader"].firstMatch.waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["hukamnamaNotifyButton"].firstMatch.exists)
    }

    /// When iOS says no, the offer turns into "Turn on in Settings".
    func testADeniedOfferPointsToSettings() throws {
        let fx = try fixture()
        let app = XCUIApplication()
        app.launchEnvironment["SGGS_UITEST"] = "1"
        app.launchEnvironment["SGGS_UITEST_HUKAMNAMA"] = fx.json
        app.launchEnvironment["SGGS_UITEST_PUSH_AUTH"] = "denied"
        app.launch()
        let nitnem = app.tabBars.buttons["Nitnem"].firstMatch
        XCTAssertTrue(nitnem.waitForExistence(timeout: 90))
        nitnem.tap()
        let offer = app.buttons["hukamnamaNotifyButton"].firstMatch
        XCTAssertTrue(offer.waitForExistence(timeout: 15))
        offer.tap()
        XCTAssertTrue(app.descendants(matching: .any)["hukamnamaNotifySettings"].firstMatch.waitForExistence(timeout: 15),
                      "a denial must point to Settings")
        XCTAssertFalse(offer.exists)
        shot(app, "hukamnama_card_offer_denied")
    }

    /// A malformed date is ignored: the app opens normally, no sheet.
    func testMalformedDateIsIgnored() throws {
        let fx = try fixture()
        let app = XCUIApplication()
        app.launchEnvironment["SGGS_UITEST"] = "1"
        app.launchEnvironment["SGGS_UITEST_HUKAMNAMA"] = fx.json
        app.launchEnvironment["SGGS_UITEST_OPEN_URL"] = "sggs://hukamnama/2026-02-30"
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Nitnem"].firstMatch.waitForExistence(timeout: 60))
        XCTAssertFalse(app.descendants(matching: .any)["hukamnamaHeader"].waitForExistence(timeout: 4))
    }

    /// Reminders → the Hukamnama section: on registers (fake registrar + fake service), the mode
    /// switches to a chosen time, off unregisters. The state line is shown only under SGGS_UITEST.
    func testReminderToggleRegistersAndUnregisters() throws {
        let app = XCUIApplication()
        app.launchEnvironment["SGGS_UITEST"] = "1"
        app.launch()
        let more = app.tabBars.buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 60))
        more.tap()
        let link = app.buttons["nitnemRemindersLink"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 12))
        link.tap()
        let toggle = app.switches["hukamnamaToggle"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 8), "Hukamnama toggle missing")
        let state = app.staticTexts["hukamnamaDebugState"].firstMatch
        XCTAssertTrue(state.waitForExistence(timeout: 5))
        XCTAssertTrue(state.label.contains("wanted=false"), state.label)

        flip(toggle)
        XCTAssertTrue(waitLabel(state, contains: "effective=true"), "turning on did not register: \(state.label)")
        XCTAssertTrue(app.staticTexts["hukamnamaEstimate"].firstMatch.waitForExistence(timeout: 5), "estimate line missing")
        shot(app, "hukamnama_reminders_on")

        let atTime = app.buttons["At a time I choose"].firstMatch
        XCTAssertTrue(atTime.waitForExistence(timeout: 5))
        atTime.tap()
        XCTAssertTrue(waitLabel(state, contains: "mode=scheduled"), state.label)
        XCTAssertTrue(app.datePickers["hukamnamaTime"].firstMatch.waitForExistence(timeout: 5), "time picker missing")

        flip(toggle)
        XCTAssertTrue(waitLabel(state, contains: "wanted=false"), "turning off did not unregister: \(state.label)")
    }

    /// A SwiftUI Toggle in a List: tap the switch itself (its right edge), then fall back.
    private func flip(_ toggle: XCUIElement) {
        let before = toggle.value as? String
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        if waitValue(toggle, differsFrom: before) { return }
        toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
        _ = waitValue(toggle, differsFrom: before)
    }

    private func waitValue(_ e: XCUIElement, differsFrom v: String?, timeout: TimeInterval = 4) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if (e.value as? String) != v { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return false
    }

    private func waitLabel(_ e: XCUIElement, contains s: String, timeout: TimeInterval = 10) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if e.exists, e.label.contains(s) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return e.label.contains(s)
    }
}
