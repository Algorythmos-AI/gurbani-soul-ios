import Foundation

// Listening to the day's Hukamnama, decided off the View and off AVFoundation: what recording a
// date has, and what the player does with every tap and every system event. The sound itself comes
// from `HukamnamaAudioEngine` (HukamnamaAudioPlayer.swift is the only file that plays anything).
//
// The verses are proven line by line on the phone; a recording cannot be. So it is always shown as
// what it is, SGPC's recording of that date, and it never decides which verses are shown.

/// The `audio` block of one day's record: SGPC's recording, kept and served by our own service.
struct HukamnamaRecording: Equatable, Sendable {
    let date: String
    let url: URL
    let seconds: Double

    /// Longer than any daily Hukamnama; a larger number is malformed.
    static let maxSeconds = 60 * 60

    /// Reads the block out of `GET /v1/hukamnama/<date>`. Nil unless the record is that very day's
    /// and the address is ours: https, the host asked, and a file named for the same date.
    static func decode(_ data: Data, date: String, base: URL) -> HukamnamaRecording? {
        struct Body: Decodable {
            struct Audio: Decodable { let url: String; let content_type: String; let duration_seconds: Int }
            let amritsar_date: String
            let audio: Audio?
        }
        guard let body = try? JSONDecoder().decode(Body.self, from: data), body.amritsar_date == date,
              let audio = body.audio, audio.content_type == "audio/mpeg", (1...maxSeconds).contains(audio.duration_seconds),
              let url = URL(string: audio.url), url.scheme == "https", url.host == base.host, url.port == base.port,
              url.user == nil, url.query == nil, url.fragment == nil,
              isFile(url.path, for: date) else { return nil }
        return HukamnamaRecording(date: date, url: url, seconds: Double(audio.duration_seconds))
    }

    /// "/v1/hukamnama/audio/2026-12-24-0123456789abcdef.mp3"
    private static func isFile(_ path: String, for date: String) -> Bool {
        let prefix = "/v1/hukamnama/audio/\(date)-", suffix = ".mp3"
        guard path.hasPrefix(prefix), path.hasSuffix(suffix) else { return false }
        let mark = path.dropFirst(prefix.count).dropLast(suffix.count)
        return mark.utf8.count == 16 && mark.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

/// What the engine and the system tell the player.
enum HukamnamaAudioEvent: Equatable, Sendable {
    case playing, waiting
    /// The system stopped the sound without a reason we were told (AirPlay went away, say).
    case stopped
    case time(Double)
    case ended
    case failed
    /// A call, Siri or another app took the sound.
    case interrupted
    case interruptionEnded(shouldResume: Bool)
    /// Headphones were unplugged, or the speaker went away.
    case routeLost
    // lock screen, Control Center, headphones
    case remotePlay, remotePause, remoteToggle, remoteSkip(Double), remoteSeek(Double)
}

@MainActor
protocol HukamnamaAudioEngine: AnyObject {
    var onEvent: ((HukamnamaAudioEvent) -> Void)? { get set }
    /// Takes the audio session and starts loading; false when the session can't be had.
    func start(_ track: HukamnamaAudioPlayer.Track) -> Bool
    func play()
    func pause()
    func seek(to seconds: Double)
    /// Stops, frees the file and gives the sound back to other apps.
    func stop()
}

/// The one player of the app. It outlives the Hukamnama sheet: closing the sheet keeps the
/// recording playing, with a slim bar above the tabs. It never starts by itself.
@MainActor @Observable
final class HukamnamaAudioPlayer {
    struct Track: Equatable, Sendable {
        let recording: HukamnamaRecording
        let ang: Int?
        var date: String { recording.date }
    }

    /// Whether a date has a recording to offer.
    enum Offer: Equatable, Sendable {
        case checking
        case ready(HukamnamaRecording)
        /// The service has none for this date (yet). Not called `none`: Optional has a case of that name.
        case absent
        case offline
    }

    enum State: Equatable, Sendable { case loading, playing, paused, failed }

    /// How long the sound may be missing before the player says it failed.
    static let patience: Duration = .seconds(20)
    static let skipSeconds = 15.0
    static let askAgainAfter: TimeInterval = 60

    private let service: HukamnamaServing?
    private let engine: HukamnamaAudioEngine
    private let patience: Duration
    @ObservationIgnored private var waitTask: Task<Void, Never>?
    @ObservationIgnored private var resumesAfterInterruption = false
    /// iOS often stops the sound just before it says a call took it; the reader did not pause.
    @ObservationIgnored private var stoppedBySystem = false
    /// Counts starts, so a slow look-up never starts a recording the reader has moved on from.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var askedAt: [String: Date] = [:]
    /// The record is being read again after a failure: the engine has nothing to play yet.
    @ObservationIgnored private var isRetrying = false

    private(set) var offers: [String: Offer] = [:]
    private(set) var track: Track?
    private(set) var state: State = .paused
    private(set) var elapsed = 0.0

    init(service: HukamnamaServing?, engine: HukamnamaAudioEngine, patience: Duration = HukamnamaAudioPlayer.patience) {
        self.service = service
        self.engine = engine
        self.patience = patience
        engine.onEvent = { [weak self] in self?.handle($0) }
    }

    func isCurrent(_ date: String) -> Bool { track?.date == date }

    // MARK: what a date offers

    /// Ask whether `date` has a recording. Nothing is downloaded: this reads the day's public record.
    /// A known recording is kept. "absent" and "offline" stay on screen while they are asked again,
    /// at most once a minute: the page calls this every time the player scrolls back into view.
    /// `force` is the reader's own "Try again".
    func look(for date: String, force: Bool = false, now: Date = Date()) async {
        if case .ready = offers[date] { return }
        if !force, let last = askedAt[date], abs(now.timeIntervalSince(last)) < Self.askAgainAfter { return }
        if force || offers[date] == nil { offers[date] = .checking }
        askedAt[date] = now
        await ask(date)
    }

    private func ask(_ date: String) async {
        guard let service else { offers[date] = Offer.absent; return }
        do {
            let found = try await service.fetchRecording(date: date)
            offers[date] = found.map(Offer.ready) ?? Offer.absent
        } catch {
            guard Task.isCancelled else { offers[date] = .offline; return }
            // a view that went away cancels its read: ask afresh next time, and claim nothing
            askedAt[date] = nil
            if offers[date] == .checking { offers[date] = nil }
        }
    }

    // MARK: the reader's controls

    func play(date: String, ang: Int?) {
        if isCurrent(date), state != .failed { resume(); return }
        guard case .ready(let recording) = offers[date] else { return }
        start(Track(recording: recording, ang: ang), at: isCurrent(date) ? elapsed : 0)
    }

    private func start(_ next: Track, at position: Double) {
        generation += 1
        isRetrying = false
        engine.stop()
        track = next
        elapsed = position
        resumesAfterInterruption = false
        stoppedBySystem = false
        guard engine.start(next) else { fail(); return }
        if position > 0 { engine.seek(to: position) }
        engine.play()
        wait()
    }

    func toggle() {
        switch state {
        case .playing, .loading: pause()
        case .paused: resume()
        case .failed: Task { await retry() }
        }
    }

    func pause() {
        guard track != nil, state != .failed else { return }
        if isRetrying {   // the reader changed their mind: nothing may start when the answer comes
            generation += 1
            fail()
            return
        }
        resumesAfterInterruption = false
        stoppedBySystem = false
        waitTask?.cancel()
        state = .paused
        engine.pause()
    }

    private func resume() {
        guard track != nil, state == .paused else { return }
        resumesAfterInterruption = false
        stoppedBySystem = false
        engine.play()
        wait()
    }

    /// After a failure: the day's record is read again first, since SGPC may have replaced the file,
    /// then the recording goes on from where it stopped.
    func retry() async {
        guard let failed = track, state == .failed else { return }
        generation += 1
        let mine = generation, position = elapsed
        isRetrying = true
        state = .loading
        await ask(failed.date)
        guard mine == generation, track == failed else { return }
        guard case .ready(let recording) = offers[failed.date] else { fail(); return }
        let same = recording == failed.recording
        start(Track(recording: recording, ang: failed.ang), at: same ? position : 0)
    }

    func skip(_ seconds: Double) { seek(to: elapsed + seconds) }

    func seek(to seconds: Double) {
        guard let track, state != .failed, !isRetrying, seconds.isFinite else { return }
        elapsed = min(max(0, seconds), track.recording.seconds)
        engine.seek(to: elapsed)
    }

    /// The bar's close button: stop, and forget the position.
    func close() {
        generation += 1
        isRetrying = false
        waitTask?.cancel()
        resumesAfterInterruption = false
        engine.stop()
        track = nil
        state = .paused
        elapsed = 0
    }

    // MARK: events

    private func handle(_ event: HukamnamaAudioEvent) {
        guard track != nil, state != .failed else { return }
        switch event {
        case .playing:
            guard state != .paused else { return }   // a late report after the reader paused
            waitTask?.cancel()
            state = .playing
        case .waiting:
            if state == .playing { wait() }
        case .stopped:
            guard state == .playing else { return }
            state = .paused
            stoppedBySystem = true
        case .time(let t):
            // while loading, the engine still reports where it was before a seek or a retry
            if state == .playing, t.isFinite, t >= 0 { elapsed = min(t, track?.recording.seconds ?? t) }
        case .ended: close()
        case .failed: fail()
        case .interrupted:
            let was = state != .paused || stoppedBySystem
            pause()
            resumesAfterInterruption = was
        case .interruptionEnded(let should):
            let resumes = resumesAfterInterruption && should
            resumesAfterInterruption = false
            if resumes { resume() }
        case .routeLost, .remotePause: pause()
        case .remotePlay: resume()
        case .remoteToggle: toggle()
        case .remoteSkip(let s): skip(s)
        case .remoteSeek(let s): seek(to: s)
        }
    }

    /// Loading or stalled: give the sound `patience` to come, then say it failed.
    private func wait() {
        state = .loading
        waitTask?.cancel()
        waitTask = Task { [weak self, patience] in
            try? await Task.sleep(for: patience)
            guard !Task.isCancelled, let self, self.state == .loading else { return }
            self.fail()
        }
    }

    private func fail() {
        isRetrying = false
        waitTask?.cancel()
        resumesAfterInterruption = false
        engine.stop()
        state = .failed
    }
}

/// The English copy of the player (owner review sheet: docs/review/hukamnama-player-copy.md).
/// Display strings only, never Gurmukhi or scripture text.
enum HukamnamaAudioCopy {
    static let credit = "Recording: SGPC, Sri Amritsar"
    static let play = "Play the Hukamnama recording"
    static let pause = "Pause"
    static let back = "Back 15 seconds"
    static let forward = "Forward 15 seconds"
    static let position = "Position"
    static let loading = "Loading"
    static let notYet = "Audio not available yet"
    static let none = "No recording for this date"
    static let offline = "Connect to the internet to listen"
    static let failed = "Couldn't play the recording"
    static let retry = "Try again"
    static let close = "Stop and close the player"
    static let open = "Open this Hukamnama"
    static let title = "Hukamnama · Sri Harmandir Sahib"

    /// "Thu 24 Dec · Ang 733": the bar's and the lock screen's second line.
    static func subtitle(date: String, ang: Int?, now: Date = Date()) -> String {
        let day = (AmritsarDate.datedLabel(date, now: now) ?? date).replacingOccurrences(of: " · Amritsar", with: "")
        return ang.map { "\(day) · Ang \(String($0))" } ?? day
    }

    /// "4:56", "-0:07"
    static func clock(_ seconds: Double) -> String {
        let s = Int(max(0, seconds.isFinite ? seconds : 0).rounded(.down))
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    /// "4 minutes 56 seconds", for VoiceOver.
    static func spoken(_ seconds: Double) -> String {
        let s = Int(max(0, seconds.isFinite ? seconds : 0).rounded(.down)), m = s / 60, r = s % 60
        let minutes = "\(m) minute\(m == 1 ? "" : "s")", rest = "\(r) second\(r == 1 ? "" : "s")"
        return m == 0 ? rest : r == 0 ? minutes : "\(minutes) \(rest)"
    }
}

#if DEBUG
/// Records what the player asked for and answers at once: used by UI and unit tests.
@MainActor
final class ScriptedHukamnamaAudioEngine: HukamnamaAudioEngine {
    enum Call: Equatable { case start(String), play, pause, seek(Double), stop }
    var onEvent: ((HukamnamaAudioEvent) -> Void)?
    private(set) var calls: [Call] = []
    /// False: `play` says nothing, as a stream that never arrives.
    var answers: Bool
    var fails: Bool
    var canStart = true
    init(fails: Bool = false, answers: Bool = true) { self.fails = fails; self.answers = answers }

    func start(_ track: HukamnamaAudioPlayer.Track) -> Bool { calls.append(.start(track.date)); return canStart }
    func play() {
        calls.append(.play)
        guard answers else { return }
        // later, as a real engine answers: never from inside the player's own call
        Task { [weak self] in
            guard let self, self.calls.last != .stop else { return }
            self.onEvent?(self.fails ? .failed : .playing)
        }
    }
    func pause() { calls.append(.pause) }
    func seek(to seconds: Double) { calls.append(.seek(seconds)) }
    func stop() { calls.append(.stop) }
}
#endif
