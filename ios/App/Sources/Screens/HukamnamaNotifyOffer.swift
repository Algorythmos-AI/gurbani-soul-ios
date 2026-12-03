import SwiftUI

/// "Get it each morning": the Hukamnama push offered where people read it (the Nitnem card and the
/// end of the sheet). No push logic of its own — it calls `HukamnamaPushController.setEnabled(true)`,
/// which owns the permission prompt, the token, the registration, its rollback and "Couldn't turn
/// on". Hidden while the reader already wants it; "Turn on in Settings" once iOS has said no.
struct HukamnamaNotifyOffer: View {
    @Environment(AppContainer.self) private var container
    /// The delivery line the controller's first answer gives ("Today's arrives as soon as it's
    /// published", "already out…"), shown only right after the reader turned it on here.
    @State private var turnedOnHere = false

    private var push: HukamnamaPushController { container.hukamnamaPush }

    var body: some View {
        if HukamnamaConfig.enabled, push.isAvailable {
            content
        }
    }

    @ViewBuilder private var content: some View {
        if push.denied {
            VStack(alignment: .leading, spacing: 4) {
                Text(HukamnamaGapCopy.notifyDenied).font(.footnote).foregroundStyle(.secondary)
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    Link(destination: url) {
                        Label(HukamnamaGapCopy.notifySettings, systemImage: "gear")
                            .font(.subheadline.weight(.semibold))
                    }
                    .accessibilityIdentifier("hukamnamaNotifySettings")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("hukamnamaNotifyDenied")
        } else if push.wanted {
            if turnedOnHere, let line = HukamnamaDeliveryCopy.line(
                status: push.deliveryStatus, receivedAt: push.deliveryStatusAt, mode: push.mode,
                settingsChangedAt: push.settingsChangedAt, changePending: push.changePending, now: Date()) {
                Text(line).font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("hukamnamaNotifyStatus")
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    Haptics.tap()
                    Task { turnedOnHere = await push.setEnabled(true) }
                } label: {
                    Label(HukamnamaGapCopy.notifyButton, systemImage: "bell")
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                }
                .disabled(push.busy)
                .accessibilityIdentifier("hukamnamaNotifyButton")
                if let message = push.message {
                    Text(message).font(.footnote).foregroundStyle(Ink.negative)
                        .accessibilityIdentifier("hukamnamaNotifyMessage")
                }
                Text(HukamnamaGapCopy.notifyDisclosure).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
