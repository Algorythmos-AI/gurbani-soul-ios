import XCTest
@testable import SGGS

// Listening to the Hukamnama: which recording a date may play, and what the player does with every
// tap and system event. The engine is scripted; HukamnamaAudioEngineTests plays a real tone.

private let base = URL(string: "https://api.example.org")!
private let mark = "0123456789abcdef"

private func recording(_ date: String, seconds: Double = 296, mark m: String = mark) -> HukamnamaRecording {
    HukamnamaRecording(date: date, url: URL(string: "https://api.example.org/v1/hukamnama/audio/\(date)-\(m).mp3")!, seconds: seconds)
}

final class HukamnamaRecordingTests: XCTestCase {
    private func body(date: String = "2026-12-24", url: String? = nil, type: String = "audio/mpeg", seconds: Any = 296) throws -> Data {
        let address = url ?? "https://api.example.org/v1/hukamnama/audio/2026-12-24-\(mark).mp3"
        return try JSONSerialization.data(withJSONObject: [
            "amritsar_date": date, "status": "published", "ang": 733,
            "audio": ["url": address, "content_type": type, "duration_seconds": seconds, "bytes": 4_736_000,
                      "sha256": String(repeating: "a", count: 64), "credit": "x", "source_url": "https://sgpc.net/x.mp3"],
        ])
    }
    private func decode(_ data: Data) -> HukamnamaRecording? { HukamnamaRecording.decode(data, date: "2026-12-24", base: base) }

    func testReadsTheDaysRecording() throws {
        XCTAssertEqual(decode(try body()), recording("2026-12-24"))
    }

    func testARecordWithoutARecordingHasNone() throws {
        XCTAssertNil(decode(Data(#"{"amritsar_date":"2026-12-24","status":"published"}"#.utf8)))
        XCTAssertNil(decode(Data(#"{"amritsar_date":"2026-12-24","audio":null}"#.utf8)))
        XCTAssertNil(decode(Data("[]".utf8)))
    }

    /// `/today` can answer with an earlier day, and a recording must never play under another date.
    func testAnotherDaysRecordingIsRefused() throws {
        XCTAssertNil(decode(try body(date: "2026-12-23")))
        XCTAssertNil(decode(try body(url: "https://api.example.org/v1/hukamnama/audio/2026-12-23-\(mark).mp3")))
    }

    func testOnlyOurOwnAddressIsAccepted() throws {
        let file = "/v1/hukamnama/audio/2026-12-24-\(mark).mp3"
        for bad in ["http://api.example.org\(file)", "https://sgpc.net\(file)", "https://api.example.org:8443\(file)",
                    "https://u@api.example.org\(file)", "https://api.example.org\(file)?x=1", "https://api.example.org\(file)#t",
                    "https://api.example.org.evil.net\(file)", "https://api.example.org/2026-12-24-\(mark).mp3",
                    "https://api.example.org/v1/hukamnama/audio/2026-12-24-../../x.mp3",
                    "https://api.example.org/v1/hukamnama/audio/2026-12-24-0123456789ABCDEF.mp3", "file:///etc/hosts", ""] {
            XCTAssertNil(decode(try body(url: bad)), bad)
        }
    }

    func testAnImpossibleLengthOrTypeIsRefused() throws {
        XCTAssertNil(decode(try body(seconds: 0)))
        XCTAssertNil(decode(try body(seconds: -4)))
        XCTAssertNil(decode(try body(seconds: 3601)))
        XCTAssertNil(decode(try body(seconds: "296")))
        XCTAssertNil(decode(try body(type: "text/html")))
    }

    func testTimesAsShownAndSpoken() {
        XCTAssertEqual(HukamnamaAudioCopy.clock(296.9), "4:56")
        XCTAssertEqual(HukamnamaAudioCopy.clock(7), "0:07")
        XCTAssertEqual(HukamnamaAudioCopy.clock(-3), "0:00")
        XCTAssertEqual(HukamnamaAudioCopy.clock(.nan), "0:00")
        XCTAssertEqual(HukamnamaAudioCopy.spoken(61), "1 minute 1 second")
        XCTAssertEqual(HukamnamaAudioCopy.spoken(120), "2 minutes")
        XCTAssertEqual(HukamnamaAudioCopy.spoken(0), "0 seconds")
    }

    func testTheSecondLineNamesTheDayAndTheAng() {
        let now = AmritsarDate.startOfDay("2026-12-24")!
        XCTAssertEqual(HukamnamaAudioCopy.subtitle(date: "2026-12-24", ang: 1024, now: now), "Thu 24 Dec · Ang 1024")
        XCTAssertFalse(HukamnamaAudioCopy.subtitle(date: "2026-12-24", ang: nil, now: now).contains("Ang"))
    }
}

@MainActor
final class HukamnamaAudioPlayerTests: XCTestCase {
    private let day = "2026-12-24", other = "2026-12-23"
    private var engine: ScriptedHukamnamaAudioEngine!
    private var service: FakeHukamnamaService!
    private var player: HukamnamaAudioPlayer!

    override func setUp() async throws {
        make()
    }

    private func make(answers: Bool = true, fails: Bool = false, patience: Duration = .seconds(30)) {
        engine = ScriptedHukamnamaAudioEngine(fails: fails, answers: answers)
        service = FakeHukamnamaService(recordings: [day: recording(day), other: recording(other, seconds: 200)])
        player = HukamnamaAudioPlayer(service: service, engine: engine, patience: patience)
    }

    private func waitState(_ s: HukamnamaAudioPlayer.State, _ line: UInt = #line) async {
        for _ in 0..<400 where player.state != s { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(player.state, s, line: line)
    }

    private func startPlaying() async {
        await player.look(for: day)
        player.play(date: day, ang: 733)
        await waitState(.playing)
    }

    func testNothingLoadsOrPlaysBeforeTheTap() async {
        await player.look(for: day)
        XCTAssertEqual(player.offers[day], .ready(recording(day)))
        XCTAssertEqual(engine.calls, [])
        XCTAssertNil(player.track)
    }

    func testPlayBeforeTheLookUpDoesNothing() {
        player.play(date: day, ang: 1)
        XCTAssertEqual(engine.calls, [])
        XCTAssertNil(player.track)
    }

    func testPlayPauseAndGoOn() async {
        await startPlaying()
        player.toggle()
        XCTAssertEqual(player.state, .paused)
        player.toggle()
        XCTAssertEqual(player.state, .loading)
        await waitState(.playing)
        XCTAssertEqual(engine.calls, [.stop, .start(day), .play, .pause, .play])
    }

    func testALateReportNeverUndoesAPause() async {
        await startPlaying()
        player.pause()
        engine.onEvent?(.playing)
        engine.onEvent?(.waiting)
        XCTAssertEqual(player.state, .paused)
    }

    func testNoRecordingAndOfflineAreAskedAgain() async {
        await service.setRecording(nil, for: day)
        await player.look(for: day)
        XCTAssertEqual(player.offers[day], .absent)
        await service.setOffline(true)
        await player.look(for: day, now: Date().addingTimeInterval(61))
        XCTAssertEqual(player.offers[day], .offline)
        await service.setOffline(false)
        await service.setRecording(recording(day), for: day)
        await player.look(for: day, force: true)
        XCTAssertEqual(player.offers[day], .ready(recording(day)))
        await player.look(for: day)
        let asked = await service.recordingFetches
        XCTAssertEqual(asked.count, 3, "a known recording is not asked for again")
    }

    /// Scrolling the player out of sight and back must not flicker or ask the service each time.
    func testAKnownAnswerStaysOnScreenAndIsNotAskedAgainAtOnce() async {
        await service.setRecording(nil, for: day)
        await player.look(for: day)
        for _ in 0..<5 { await player.look(for: day) }
        var asked = await service.recordingFetches
        XCTAssertEqual(asked.count, 1)

        await service.hold()
        let again = Task { await player.look(for: day, now: Date().addingTimeInterval(61)) }
        for _ in 0..<400 where await service.parkedCount == 0 { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(player.offers[day], .absent, "the last answer stays while it is asked again")
        await service.resume()
        await again.value
        asked = await service.recordingFetches
        XCTAssertEqual(asked.count, 2)
    }

    func testAnotherDayReplacesTheOneThatPlays() async {
        await startPlaying()
        engine.onEvent?(.time(40))
        await player.look(for: other)
        XCTAssertTrue(player.isCurrent(day), "looking at another day must not stop the sound")
        XCTAssertEqual(player.state, .playing)
        player.play(date: other, ang: 5)
        await waitState(.playing)
        XCTAssertTrue(player.isCurrent(other))
        XCTAssertEqual(player.elapsed, 0)
        XCTAssertEqual(engine.calls.suffix(3), [.stop, .start(other), .play])
    }

    func testSeeksStayInsideTheRecording() async {
        await startPlaying()
        engine.onEvent?(.time(10))
        player.skip(-15)
        XCTAssertEqual(player.elapsed, 0)
        player.skip(15)
        XCTAssertEqual(player.elapsed, 15)
        player.seek(to: 9_999)
        XCTAssertEqual(player.elapsed, 296)
        player.seek(to: .nan)
        XCTAssertEqual(player.elapsed, 296)
    }

    func testTheEndClosesThePlayer() async {
        await startPlaying()
        engine.onEvent?(.stopped)   // iOS stops the clock just before it says the item ended
        engine.onEvent?(.ended)
        XCTAssertNil(player.track)
        XCTAssertEqual(player.elapsed, 0)
        XCTAssertEqual(engine.calls.last, .stop)
    }

    // MARK: calls, Siri, headphones

    func testACallPausesAndResumesOnlyWhenIOSSaysSo() async {
        await startPlaying()
        engine.onEvent?(.interrupted)
        XCTAssertEqual(player.state, .paused)
        engine.onEvent?(.interruptionEnded(shouldResume: true))
        await waitState(.playing)

        engine.onEvent?(.interrupted)
        engine.onEvent?(.interruptionEnded(shouldResume: false))
        XCTAssertEqual(player.state, .paused)
    }

    func testACallResumesEvenWhenIOSStoppedTheSoundFirst() async {
        await startPlaying()
        engine.onEvent?(.stopped)
        XCTAssertEqual(player.state, .paused)
        engine.onEvent?(.interrupted)
        engine.onEvent?(.interruptionEnded(shouldResume: true))
        await waitState(.playing)
    }

    func testACallNeverStartsWhatTheReaderPaused() async {
        await startPlaying()
        player.pause()
        engine.onEvent?(.interrupted)
        engine.onEvent?(.interruptionEnded(shouldResume: true))
        XCTAssertEqual(player.state, .paused)

        // paused from the lock screen during the call
        player.toggle()
        await waitState(.playing)
        engine.onEvent?(.interrupted)
        engine.onEvent?(.remotePause)
        engine.onEvent?(.interruptionEnded(shouldResume: true))
        XCTAssertEqual(player.state, .paused)
    }

    func testUnpluggedHeadphonesPauseAndStayPaused() async {
        await startPlaying()
        engine.onEvent?(.routeLost)
        XCTAssertEqual(player.state, .paused)
        engine.onEvent?(.interruptionEnded(shouldResume: true))
        XCTAssertEqual(player.state, .paused)
    }

    func testLockScreenControls() async {
        await startPlaying()
        engine.onEvent?(.time(100))
        engine.onEvent?(.remoteSkip(-15))
        XCTAssertEqual(player.elapsed, 85)
        engine.onEvent?(.remoteSeek(200))
        XCTAssertEqual(player.elapsed, 200)
        engine.onEvent?(.remoteToggle)
        XCTAssertEqual(player.state, .paused)
        engine.onEvent?(.remotePlay)
        await waitState(.playing)
        engine.onEvent?(.remotePause)
        XCTAssertEqual(player.state, .paused)
    }

    // MARK: failures

    func testASoundThatNeverComesFails() async {
        make(answers: false, patience: .milliseconds(30))
        await player.look(for: day)
        player.play(date: day, ang: 1)
        XCTAssertEqual(player.state, .loading)
        await waitState(.failed)
        XCTAssertEqual(engine.calls.last, .stop)
        XCTAssertTrue(player.isCurrent(day), "the failure stays with its date")
    }

    func testAStallThatRecoversDoesNotFail() async {
        await startPlaying()
        engine.onEvent?(.waiting)
        XCTAssertEqual(player.state, .loading)
        engine.onEvent?(.playing)
        XCTAssertEqual(player.state, .playing)
    }

    func testNoAudioSessionFails() async {
        engine.canStart = false
        await player.look(for: day)
        player.play(date: day, ang: 1)
        XCTAssertEqual(player.state, .failed)
        XCTAssertFalse(engine.calls.contains(.play))
    }

    func testTryAgainGoesOnFromTheSamePlace() async {
        await startPlaying()
        engine.onEvent?(.time(120))
        engine.onEvent?(.failed)
        XCTAssertEqual(player.state, .failed)
        XCTAssertEqual(player.elapsed, 120)
        await player.retry()
        engine.onEvent?(.time(0))   // the new item, before its seek lands
        XCTAssertEqual(player.elapsed, 120)
        await waitState(.playing)
        XCTAssertEqual(engine.calls.suffix(4), [.stop, .start(day), .seek(120), .play])
    }

    func testTryAgainTakesAReplacedRecordingFromItsStart() async {
        await startPlaying()
        engine.onEvent?(.time(120))
        engine.onEvent?(.failed)
        let replaced = recording(day, seconds: 300, mark: "fedcba9876543210")
        await service.setRecording(replaced, for: day)
        await player.retry()
        XCTAssertEqual(player.track?.recording, replaced)
        XCTAssertEqual(player.elapsed, 0)
    }

    func testTryAgainOfflineStaysFailed() async {
        await startPlaying()
        engine.onEvent?(.failed)
        await service.setOffline(true)
        await player.retry()
        XCTAssertEqual(player.state, .failed)
        await service.setOffline(false)
        await player.retry()
        await waitState(.playing)
    }

    func testClosingDuringARetryWins() async {
        await startPlaying()
        engine.onEvent?(.failed)
        await service.hold()
        let retry = Task { await player.retry() }
        for _ in 0..<400 where await service.parkedCount == 0 { try? await Task.sleep(for: .milliseconds(5)) }
        player.close()
        await service.resume()
        await retry.value
        XCTAssertNil(player.track, "a slow answer must not bring back a closed recording")
        XCTAssertEqual(engine.calls.last, .stop)
    }

    func testPausingDuringARetryStartsNothing() async {
        await startPlaying()
        engine.onEvent?(.time(120))
        engine.onEvent?(.failed)
        await service.hold()
        let retry = Task { await player.retry() }
        for _ in 0..<400 where await service.parkedCount == 0 { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(player.state, .loading)
        player.toggle()
        await service.resume()
        await retry.value
        XCTAssertEqual(player.state, .failed)
        XCTAssertEqual(engine.calls.last, .stop, "the sound must not start after the reader paused")
        XCTAssertEqual(player.elapsed, 120)
        await player.retry()
        await waitState(.playing)
        XCTAssertEqual(player.elapsed, 120)
    }

    func testEventsAfterClosingAreIgnored() async {
        await startPlaying()
        player.close()
        engine.onEvent?(.playing)
        engine.onEvent?(.remotePlay)
        engine.onEvent?(.time(5))
        XCTAssertNil(player.track)
        XCTAssertEqual(player.state, .paused)
        XCTAssertEqual(player.elapsed, 0)
    }
}
