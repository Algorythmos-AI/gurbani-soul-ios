import AVFoundation
import Combine
import MediaPlayer
import UIKit

// THE ONLY FILE IN THE APP THAT PLAYS SOUND, and the second that reaches our server
// (ios/tests `test_audio_only_in_the_hukamnama_player` allows AVFoundation and MediaPlayer here and
// nowhere else). It streams one file, the day's Hukamnama recording, from the address
// `HukamnamaRecording.decode` accepted, and only after the reader taps Play. The request carries no
// account, no push token and nothing about the reader (AVPlayer itself adds the system's own
// user agent and a random playback-session id). What to do about each event is decided in
// `HukamnamaAudioPlayer`.

/// AVPlayer, the audio session, the lock screen and the headphones.
@MainActor
final class SystemHukamnamaAudioEngine: HukamnamaAudioEngine {
    var onEvent: ((HukamnamaAudioEvent) -> Void)?
    private var player: AVPlayer?
    private var timer: Any?
    private var watching = Set<AnyCancellable>()
    private var commands: [(MPRemoteCommand, Any)] = []
    private var info: [String: Any] = [:]
    /// The seek in progress: until it lands, the clock still tells the old position.
    private var seeking: Int?
    private var seeks = 0

    func start(_ track: HukamnamaAudioPlayer.Track) -> Bool {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
        } catch { return false }
        let item = AVPlayerItem(url: track.recording.url)
        let player = AVPlayer(playerItem: item)
        self.player = player
        watch(player, item)
        timer = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] t in
            let seconds = t.seconds
            MainActor.assumeIsolated {
                guard let self, self.seeking == nil else { return }
                self.onEvent?(.time(seconds))
            }
        }
        showOnLockScreen(track)
        return true
    }

    func play() {
        // after a call, the session has to be taken again
        try? AVAudioSession.sharedInstance().setActive(true)
        player?.play()
    }

    func pause() {
        player?.pause()
        refreshLockScreen(rate: 0)
    }

    func seek(to seconds: Double) {
        guard let player else { return }
        seeks += 1
        let mine = seeks
        seeking = mine
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600)) { [weak self] _ in
            Task { @MainActor in self?.landed(mine) }
        }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = seconds
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func landed(_ seek: Int) { if seeking == seek { seeking = nil } }

    func stop() {
        guard let player else { return }
        if let timer { player.removeTimeObserver(timer) }
        timer = nil
        watching = []
        seeking = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        self.player = nil
        for (command, target) in commands { command.removeTarget(target); command.isEnabled = false }
        commands = []
        info = [:]
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        // let music that was playing before go on
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: watching

    private func watch(_ player: AVPlayer, _ item: AVPlayerItem) {
        watching = []
        player.publisher(for: \.timeControlStatus).removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                MainActor.assumeIsolated {
                    switch status {
                    case .playing: self?.refreshLockScreen(rate: 1); self?.onEvent?(.playing)
                    case .waitingToPlayAtSpecifiedRate: self?.refreshLockScreen(rate: 0); self?.onEvent?(.waiting)
                    case .paused: self?.refreshLockScreen(rate: 0); self?.onEvent?(.stopped)
                    @unknown default: break
                    }
                }
            }.store(in: &watching)
        item.publisher(for: \.status).receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                if status == .failed { MainActor.assumeIsolated { self?.onEvent?(.failed) } }
            }.store(in: &watching)
        on(AVPlayerItem.didPlayToEndTimeNotification, item) { _ in .ended }
        on(AVPlayerItem.failedToPlayToEndTimeNotification, item) { _ in .failed }
        on(AVAudioSession.mediaServicesWereResetNotification, nil) { _ in .failed }
        on(AVAudioSession.interruptionNotification, nil) { Self.interruption($0.userInfo) }
        on(AVAudioSession.routeChangeNotification, nil) { Self.routeChange($0.userInfo) }
    }

    private func on(_ name: Notification.Name, _ object: AnyObject?, _ event: @escaping (Notification) -> HukamnamaAudioEvent?) {
        NotificationCenter.default.publisher(for: name, object: object).receive(on: DispatchQueue.main)
            .sink { [weak self] n in MainActor.assumeIsolated { if let e = event(n) { self?.onEvent?(e) } } }
            .store(in: &watching)
    }

    nonisolated static func interruption(_ info: [AnyHashable: Any]?) -> HukamnamaAudioEvent? {
        guard let raw = info?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return nil }
        guard type == .ended else { return .interrupted }
        let options = AVAudioSession.InterruptionOptions(rawValue: info?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
        return .interruptionEnded(shouldResume: options.contains(.shouldResume))
    }

    nonisolated static func routeChange(_ info: [AnyHashable: Any]?) -> HukamnamaAudioEvent? {
        guard let raw = info?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return nil }
        return .routeLost
    }

    // MARK: lock screen, Control Center, headphones

    private func showOnLockScreen(_ track: HukamnamaAudioPlayer.Track) {
        info = [
            MPMediaItemPropertyTitle: HukamnamaAudioCopy.title,
            MPMediaItemPropertyArtist: HukamnamaAudioCopy.subtitle(date: track.date, ang: track.ang),
            MPMediaItemPropertyAlbumTitle: HukamnamaAudioCopy.credit,
            MPMediaItemPropertyPlaybackDuration: track.recording.seconds,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: 0.0,
            MPNowPlayingInfoPropertyPlaybackRate: 0.0,
        ]
        if let logo = UIImage(named: "LaunchLogo") { info[MPMediaItemPropertyArtwork] = Self.artwork(logo) }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info

        let center = MPRemoteCommandCenter.shared()
        add(center.playCommand) { _ in .remotePlay }
        add(center.pauseCommand) { _ in .remotePause }
        add(center.togglePlayPauseCommand) { _ in .remoteToggle }
        let skip = HukamnamaAudioPlayer.skipSeconds
        center.skipBackwardCommand.preferredIntervals = [NSNumber(value: skip)]
        center.skipForwardCommand.preferredIntervals = [NSNumber(value: skip)]
        add(center.skipBackwardCommand) { _ in .remoteSkip(-skip) }
        add(center.skipForwardCommand) { _ in .remoteSkip(skip) }
        add(center.changePlaybackPositionCommand) { e in
            (e as? MPChangePlaybackPositionCommandEvent).map { .remoteSeek($0.positionTime) }
        }
    }

    private func refreshLockScreen(rate: Double) {
        guard let player, !info.isEmpty else { return }
        let now = player.currentTime().seconds
        if now.isFinite { info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = now }
        info[MPNowPlayingInfoPropertyPlaybackRate] = rate
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func add(_ command: MPRemoteCommand, _ event: @escaping @Sendable (MPRemoteCommandEvent) -> HukamnamaAudioEvent?) {
        command.isEnabled = true
        let send: @MainActor @Sendable (HukamnamaAudioEvent) -> Void = { [weak self] in self?.onEvent?($0) }
        commands.append((command, command.addTarget(handler: Self.handler(event, send))))
    }

    /// Built outside the main actor on purpose: the system may call it, and the artwork closure
    /// below, on any thread, and a closure formed on the main actor would trap there.
    nonisolated private static func handler(_ event: @escaping @Sendable (MPRemoteCommandEvent) -> HukamnamaAudioEvent?,
                                            _ send: @escaping @MainActor @Sendable (HukamnamaAudioEvent) -> Void)
        -> (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        { e in
            guard let what = event(e) else { return .commandFailed }
            Task { @MainActor in send(what) }
            return .success
        }
    }

    nonisolated private static func artwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
}
