import AVFoundation
import MediaPlayer
import XCTest
@testable import SGGS

// The real AVPlayer engine, on a short tone made here (no recording of SGPC's is in the repository).

@MainActor
final class HukamnamaAudioEngineTests: XCTestCase {
    private var file: URL!

    override func setUp() async throws {
        file = FileManager.default.temporaryDirectory.appendingPathComponent("tone-\(UUID().uuidString).wav")
        try Self.tone(seconds: 3).write(to: file)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: file) }

    /// A quiet 440 Hz mono 16-bit WAV.
    private static func tone(seconds: Int, rate: Int = 8_000) -> Data {
        func le<T: FixedWidthInteger>(_ v: T) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        var pcm = Data()
        for i in 0..<(seconds * rate) {
            let angle: Double = 2 * Double.pi * 440 * Double(i) / Double(rate)
            pcm.append(le(Int16(600 * sin(angle))))
        }
        var wav = Data("RIFF".utf8)
        wav.append(le(UInt32(36 + pcm.count)))
        wav.append(Data("WAVEfmt ".utf8))
        wav.append(le(UInt32(16)))
        wav.append(le(UInt16(1)))            // PCM
        wav.append(le(UInt16(1)))            // mono
        wav.append(le(UInt32(rate)))
        wav.append(le(UInt32(rate * 2)))     // bytes per second
        wav.append(le(UInt16(2)))
        wav.append(le(UInt16(16)))
        wav.append(Data("data".utf8))
        wav.append(le(UInt32(pcm.count)))
        wav.append(pcm)
        return wav
    }

    private func wait(_ what: String, _ condition: () -> Bool) async {
        for _ in 0..<600 where !condition() { try? await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(condition(), what)
    }

    /// Skips, naming the reason, where AVPlayer itself cannot play (a machine with no sound output):
    /// a bare player is asked first, so a failure below is ours.
    private func requireSoundOutput() async throws {
        do { try AVAudioSession.sharedInstance().setCategory(.playback); try AVAudioSession.sharedInstance().setActive(true) }
        catch { throw XCTSkip("no audio session on this machine: \(error)") }
        let bare = AVPlayer(url: file)
        bare.play()
        for _ in 0..<200 where bare.currentTime().seconds < 0.2 { try? await Task.sleep(for: .milliseconds(50)) }
        let played = bare.currentTime().seconds >= 0.2
        bare.pause()
        try XCTSkipUnless(played, "AVPlayer plays nothing on this machine")
    }

    func testARealFilePlaysSeeksAndEnds() async throws {
        try await requireSoundOutput()
        let date = "2026-12-24"
        let service = FakeHukamnamaService(recordings: [date: HukamnamaRecording(date: date, url: file, seconds: 3)])
        let player = HukamnamaAudioPlayer(service: service, engine: SystemHukamnamaAudioEngine())
        await player.look(for: date)
        player.play(date: date, ang: 733)
        await wait("never played") { player.state == .playing || player.state == .failed }
        XCTAssertEqual(player.state, .playing)
        XCTAssertEqual(MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyAlbumTitle] as? String,
                       HukamnamaAudioCopy.credit)
        player.pause()
        player.seek(to: 2)
        XCTAssertEqual(player.elapsed, 2)
        player.toggle()
        await wait("never ended") { player.track == nil || player.state == .failed }
        XCTAssertNil(player.track, "the end must close the player")
        XCTAssertNil(MPNowPlayingInfoCenter.default().nowPlayingInfo, "the lock screen must be cleared")
    }

    func testAMissingFileFails() async throws {
        let date = "2026-12-24", gone = file.deletingLastPathComponent().appendingPathComponent("gone-\(UUID().uuidString).wav")
        let service = FakeHukamnamaService(recordings: [date: HukamnamaRecording(date: date, url: gone, seconds: 3)])
        let player = HukamnamaAudioPlayer(service: service, engine: SystemHukamnamaAudioEngine())
        await player.look(for: date)
        player.play(date: date, ang: nil)
        await wait("never failed") { player.state == .failed }
    }

    func testSystemNotificationsBecomeEvents() {
        typealias E = SystemHukamnamaAudioEngine
        let type = AVAudioSessionInterruptionTypeKey, option = AVAudioSessionInterruptionOptionKey
        let ended = AVAudioSession.InterruptionType.ended.rawValue
        XCTAssertEqual(E.interruption([type: AVAudioSession.InterruptionType.began.rawValue]), .interrupted)
        XCTAssertEqual(E.interruption([type: ended, option: AVAudioSession.InterruptionOptions.shouldResume.rawValue]),
                       .interruptionEnded(shouldResume: true))
        XCTAssertEqual(E.interruption([type: ended]), .interruptionEnded(shouldResume: false))
        XCTAssertNil(E.interruption(nil))
        let reason = AVAudioSessionRouteChangeReasonKey
        XCTAssertEqual(E.routeChange([reason: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue]), .routeLost)
        XCTAssertNil(E.routeChange([reason: AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue]))
        XCTAssertNil(E.routeChange(nil))
    }
}
