import AVKit
import SwiftUI

/// The recording of the day on the Hukamnama page, under its date and Ang and above the verses.
/// Nothing is downloaded until Play is tapped, and the verses stay readable whatever happens here.
struct HukamnamaPlayerView: View {
    let date: String
    let ang: Int?
    @Environment(AppContainer.self) private var container
    @Environment(\.palette) private var palette
    /// The scrubber's own position while a finger is on it.
    @State private var dragged: Double?

    private var player: HukamnamaAudioPlayer { container.hukamnamaAudio }

    var body: some View {
        Group {
            if player.isCurrent(date), let track = player.track {
                if player.state == .failed {
                    notice(HukamnamaAudioCopy.failed, retry: { await player.retry() })
                } else {
                    controls(total: track.recording.seconds, elapsed: dragged ?? player.elapsed, state: player.state)
                }
            } else {
                switch player.offers[date] {
                case .ready(let r): controls(total: r.seconds, elapsed: 0, state: .paused)
                case .absent where date == AmritsarDate.key(Date()): notice(HukamnamaAudioCopy.notYet)
                case .absent: notice(HukamnamaAudioCopy.none)
                case .offline: notice(HukamnamaAudioCopy.offline, retry: { await player.look(for: date, force: true) })
                case .checking, nil:
                    ProgressView().frame(maxWidth: .infinity, minHeight: 44)
                        .accessibilityLabel(HukamnamaAudioCopy.loading)
                }
            }
        }
        .task(id: date) { await player.look(for: date) }
    }

    private func controls(total: Double, elapsed: Double, state: HukamnamaAudioPlayer.State) -> some View {
        let current = player.isCurrent(date)
        return VStack(spacing: Theme.Space.s) {
            HStack(spacing: Theme.Space.l) {
                Spacer(minLength: 0)
                skip("gobackward.15", HukamnamaAudioCopy.back, -HukamnamaAudioPlayer.skipSeconds, id: "hukamnamaAudioBack")
                    .disabled(!current)
                HukamnamaPlayButton(state: state, size: 52) {
                    if current { player.toggle() } else { player.play(date: date, ang: ang) }
                }
                .accessibilityIdentifier("hukamnamaAudioPlay")
                skip("goforward.15", HukamnamaAudioCopy.forward, HukamnamaAudioPlayer.skipSeconds, id: "hukamnamaAudioForward")
                    .disabled(!current)
                Spacer(minLength: 0)
            }
            .overlay(alignment: .trailing) {
                HukamnamaRoutePicker(tint: UIColor(palette.accent)).frame(width: 44, height: 44)
            }
            Slider(value: Binding(get: { min(elapsed, total) }, set: { dragged = $0 }), in: 0...total) {
                Text(HukamnamaAudioCopy.position)
            } onEditingChanged: { editing in
                if editing { dragged = player.elapsed } else if let to = dragged { player.seek(to: to); dragged = nil }
            }
            .tint(palette.accent)
            .disabled(!current)
            .accessibilityValue("\(HukamnamaAudioCopy.spoken(elapsed)) of \(HukamnamaAudioCopy.spoken(total))")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: player.skip(HukamnamaAudioPlayer.skipSeconds)
                case .decrement: player.skip(-HukamnamaAudioPlayer.skipSeconds)
                @unknown default: break
                }
            }
            .accessibilityIdentifier("hukamnamaAudioPosition")
            HStack {
                Text(HukamnamaAudioCopy.clock(elapsed)).accessibilityIdentifier("hukamnamaAudioElapsed")
                Spacer()
                Text("-" + HukamnamaAudioCopy.clock(total - elapsed.rounded(.down)))
            }
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            .accessibilityHidden(true)   // the slider already says both
            Text(HukamnamaAudioCopy.credit).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("hukamnamaAudioCredit")
        }
        .frame(maxWidth: 480).frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("hukamnamaAudio")
    }

    private func skip(_ symbol: String, _ label: String, _ seconds: Double, id: String) -> some View {
        Button { player.skip(seconds) } label: {
            Image(systemName: symbol).font(.title2).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .tint(palette.accent)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private func notice(_ text: String, retry: (() async -> Void)? = nil) -> some View {
        HStack(spacing: Theme.Space.m) {
            Label(text, systemImage: "speaker.slash").font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("hukamnamaAudioNotice")
            if let retry {
                Button(HukamnamaAudioCopy.retry) { Task { await retry() } }
                    .buttonStyle(.bordered).font(.footnote)
                    .accessibilityIdentifier("hukamnamaAudioRetry")
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    }
}

/// Play or pause; a ring while the sound is on its way (a tap then pauses).
struct HukamnamaPlayButton: View {
    let state: HukamnamaAudioPlayer.State
    var size: CGFloat = 44
    let action: () -> Void
    @Environment(\.palette) private var palette

    private var isOn: Bool { state == .playing || state == .loading }

    var body: some View {
        Button(action: action) {
            ZStack {
                if state == .loading {
                    ProgressView()
                } else {
                    Image(systemName: isOn ? "pause.circle.fill" : "play.circle.fill")
                        .resizable().scaledToFit().foregroundStyle(palette.accent)
                }
            }
            .frame(width: size, height: size).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(isOn ? HukamnamaAudioCopy.pause : HukamnamaAudioCopy.play)
        .accessibilityValue(state == .loading ? HukamnamaAudioCopy.loading : "")
    }
}

/// The system's AirPlay button.
private struct HukamnamaRoutePicker: UIViewRepresentable {
    let tint: UIColor
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.prioritizesVideoDevices = false
        return v
    }
    func updateUIView(_ v: AVRoutePickerView, context: Context) { v.tintColor = tint; v.activeTintColor = tint }
}

/// The slim bar above the tabs while a recording is open and its page is closed.
struct HukamnamaMiniPlayer: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.palette) private var palette

    var body: some View {
        let player = container.hukamnamaAudio
        if let track = player.track {
            HStack(spacing: Theme.Space.s) {
                HukamnamaPlayButton(state: player.state, size: 36) { player.toggle() }
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityIdentifier("hukamnamaBarPlay")
                Button { container.present(.hukamnama(date: track.date)) } label: {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(HukamnamaAudioCopy.title).font(.footnote.weight(.semibold)).foregroundStyle(.primary)
                        Text(player.state == .failed ? HukamnamaAudioCopy.failed
                             : HukamnamaAudioCopy.subtitle(date: track.date, ang: track.ang))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(HukamnamaAudioCopy.open)
                .accessibilityIdentifier("hukamnamaBarOpen")
                Button { player.close() } label: {
                    Image(systemName: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(HukamnamaAudioCopy.close)
                .accessibilityIdentifier("hukamnamaBarClose")
            }
            .padding(.horizontal, Theme.Space.s)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.card).fill(Ink.card))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(Ink.hairline))
            // the bar keeps one line at the largest text sizes; its page has the full wording
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .padding(.horizontal, Theme.Space.s).padding(.bottom, Theme.Space.xs)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("hukamnamaBar")
        }
    }
}

extension View {
    /// Applied to each tab's screen, so the bar sits above the tab bar and pushes content up.
    func hukamnamaMiniPlayer() -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) { HukamnamaMiniPlayer() }
    }
}
