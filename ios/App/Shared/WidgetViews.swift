import SwiftUI
import WidgetKit
import GurbaniPahar

/// Widget vocabulary + the Raag Now views, in `Shared` so the unit-test target can render
/// every family (`WidgetRenderTests`) without linking the extension bundle.

// MARK: - Shared vocabulary (the widget target has no Theme.swift; Sant Lipi + Source Serif 4
// are bundled and registered in the extension's own Info.plist)

enum WidgetType {
    static func gurmukhi(_ size: CGFloat) -> Font { .custom("SantLipi-ExtraLight", size: size) }
    static func serif(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .custom("SourceSerif4Variable-Roman", size: size).weight(weight)
    }
    static let eyebrow: Font = .system(size: 10, weight: .semibold, design: .default)
}

/// The paper ground every widget (and the Nitnem hero) sits on: `Ink.paper` plus a faint gold
/// light in one corner — the only decoration, at ≤14% so scripture always leads (a glow over an
/// AA-checked surface, never a text background; brand book §6 "Glow").
struct PaperGround: View {
    var palette: AccentPalette = .brandDefault
    var intensity: Double = 0.14
    var center: UnitPoint = .topTrailing
    var body: some View {
        ZStack {
            Ink.paper
            RadialGradient(colors: [palette.accentFill.opacity(intensity), .clear],
                           center: center, startRadius: 0, endRadius: 260)
        }
    }
}

/// Small label in the accent, in sentence case as written ("Hukam of the day", "Raag now"):
/// the brand book's "No all-caps", as `SectionEyebrow` in the app.
struct Eyebrow: View {
    let text: String
    var symbol: String? = nil
    var body: some View {
        HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol).font(.system(size: 10, weight: .semibold)) }
            Text(text).font(WidgetType.eyebrow)
        }
        .foregroundStyle(AccentPalette.brandDefault.accentText)
        .accessibilityHidden(true)
    }
}

/// The ੴ mark, gold, used as the widget's signature.
struct Mark: View {
    var size: CGFloat = 18
    var body: some View {
        Text("ੴ").font(WidgetType.gurmukhi(size))
            .foregroundStyle(AccentPalette.brandDefault.accentText)
            .accessibilityHidden(true)
    }
}

/// Gold rule + citation in the serif. Always the full name of the Granth (brand book §1), and
/// never truncated or clipped (docs/engineering/invariants.md): the action sits beside the citation only when both
/// fit whole; otherwise it drops to its own line, and if the citation alone is wider than the
/// row it wraps rather than truncates. The citation reports its laid-out frame through
/// `CitationFrameKey` so the render tests can prove that at every family and type size.
struct Citation: View {
    let ang: Int
    var action: String? = nil
    /// The serif's point size: 12 everywhere but the small Hukamnama widget.
    var size: CGFloat = 12

    static func text(ang: Int) -> String { "Sri Guru Granth Sahib Ji · Ang \(String(ang))" }
    /// What is drawn: `text(ang:)` with no-break spaces before the "·" and after "Ang", so a
    /// wrap can only fall after the "·" — never "· Ang" leading a line, never "N" alone.
    static func displayText(ang: Int) -> String { "Sri Guru Granth Sahib Ji\u{00A0}· Ang\u{00A0}\(String(ang))" }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                rule
                citation.fixedSize()
                if let action {
                    Spacer(minLength: 4)
                    actionLabel(action).fixedSize()
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    rule
                    citation.fixedSize(horizontal: false, vertical: true)
                }
                if let action { actionLabel(action).padding(.leading, 30) }
            }
        }
        .layoutPriority(1)
    }

    private var rule: some View {
        RoundedRectangle(cornerRadius: 1).fill(AccentPalette.brandDefault.accentFill)
            .frame(width: 22, height: 2).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
    }

    private var citation: some View {
        Text(Self.displayText(ang: ang))
            .font(WidgetType.serif(size))
            .foregroundStyle(.primary)
            .accessibilityLabel(Self.text(ang: ang))
            .background(GeometryReader {
                Color.clear.preference(key: CitationFrameKey.self, value: $0.frame(in: .global))
            })
    }

    private func actionLabel(_ action: String) -> some View {
        Text(action).font(.system(size: 10, weight: .medium))
            .foregroundStyle(AccentPalette.brandDefault.accentText)
    }
}

/// The citation text's laid-out frame (global space). Read only by the render tests.
struct CitationFrameKey: PreferenceKey {
    static let defaultValue: CGRect = .null
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if !next.isNull { value = next }
    }
}

/// Paper ground for the home-screen families; the lock screen gets the system's own material.
struct RaagNowGround: View {
    @Environment(\.widgetFamily) private var family
    var body: some View {
        switch family {
        case .accessoryCircular, .accessoryRectangular, .accessoryInline: AccessoryWidgetBackground()
        default: PaperGround()
        }
    }
}

struct RaagNowView: View {
    let entry: RaagNowEntry
    /// Set by the render tests; live widgets read the environment.
    var familyOverride: WidgetFamily? = nil
    @Environment(\.widgetFamily) private var envFamily
    @Environment(\.widgetRenderingMode) private var renderingMode

    private var family: WidgetFamily { familyOverride ?? envFamily }
    private var mono: Bool { renderingMode != .fullColor }
    private var isDay: Bool { (1...4).contains(entry.pahar) }
    private var palette: AccentPalette { .brandDefault }

    var body: some View {
        Group {
            switch family {
            case .systemSmall: small
            case .systemMedium: medium
            case .systemLarge: large
            case .accessoryCircular: circular
            case .accessoryRectangular: rectangular
            case .accessoryInline: inline
            default: medium
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(a11y)
        // One clock for the whole entry: the live time, the face's date and the window texts
        // read in the zone the ring and hands were resolved in, even after the phone changes zone.
        .environment(\.timeZone, entry.timeZone)
        .widgetURL(URL(string: "sggs://clock"))
    }

    // MARK: pieces

    /// A raag chip: Gurmukhi name (verbatim) over its roman form; roman only if the snapshot
    /// predates the Gurmukhi field.
    private func chip(_ i: Int, gurmukhiSize: CGFloat = 15) -> some View {
        let roman = entry.raags[i].capitalized
        let gm = i < entry.raagsGurmukhi.count ? entry.raagsGurmukhi[i] : nil
        return VStack(spacing: 1) {
            if let gm { Text(gm).font(WidgetType.gurmukhi(gurmukhiSize)).foregroundStyle(.primary) }
            Text(roman).font(.system(size: gm == nil ? 12 : 9, weight: .medium))
                .foregroundStyle(gm == nil ? .primary : .secondary)
        }
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(palette.accentFill.opacity(0.16),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(palette.accent.opacity(0.45), lineWidth: 0.5))
    }

    private func chips(limit: Int, gurmukhiSize: CGFloat = 15) -> some View {
        HStack(spacing: 6) {
            ForEach(0..<min(limit, entry.raags.count), id: \.self) { chip($0, gurmukhiSize: gurmukhiSize) }
            if entry.raags.count > limit {
                Text("+\(entry.raags.count - limit)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.accentText)
            }
        }
        .lineLimit(1)
    }

    private var emptyText: String {
        entry.pahar == 7 ? "Deliberately silent — no raags are assigned to this watch."
        : entry.hasSnapshot ? "No raags named for this watch." : "Open Gurbani Soul once to load."
    }

    /// The live local time — WidgetKit keeps this text current between timeline entries.
    private func liveTime(_ size: CGFloat) -> some View {
        Text(entry.date, style: .time)
            .font(WidgetType.serif(size, weight: .semibold))
            .monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.6)
            .foregroundStyle(.primary)
    }

    /// "next watch in 2 hrs, 17 min" — `.relative` counts live between timeline entries.
    private var nextLine: some View {
        HStack(spacing: 3) {
            Text("next watch in")
            Text(entry.boundaryDate, style: .relative)
        }
        .font(.system(size: 10)).foregroundStyle(.secondary)
        .lineLimit(1).minimumScaleFactor(0.8)
    }

    /// Ring + static face, then the hands at the entry's minute (WidgetKit cannot animate, so
    /// no seconds hand; the minute-dense timeline keeps them current). The ring is on the face's
    /// 12-hour scale and shows the entry's half of the day; the lock-screen ring (no face) draws
    /// its own needle at the hour hand's angle. Ring, half and hands all read `entry.timeZone`:
    /// an entry saved before a time-zone change must not put the hands in one zone and the lit
    /// watch in another.
    private func dial(_ style: DialStyle) -> some View {
        ZStack {
            PaharDialRenderer(model: entry.model, style: style, palette: palette,
                              numerals: style == .full ? PaharFormat.dialNumerals(half: entry.model.half) : [], monochrome: mono,
                              faceDate: entry.date, faceTimeZone: entry.timeZone)
            ClockHandsLayer(date: entry.date, style: style, palette: palette, showSeconds: false, monochrome: mono,
                            timeZone: entry.timeZone)
        }
    }

    /// "Sky over 33.9°S 151.2°E": whose sky the watches follow, when that is not this phone's zone.
    private func skyLine(_ place: String, size: CGFloat) -> some View {
        Text("Sky over \(place)")
            .font(.system(size: size, weight: .medium)).foregroundStyle(.secondary)
            .lineLimit(1).minimumScaleFactor(0.7)
    }

    private var solarBadge: some View {
        Group {
            if entry.solar {
                Image(systemName: "sun.horizon.fill").font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(palette.accentText)
            }
        }
    }

    // MARK: families

    private var small: some View {
        VStack(spacing: 2) {
            HStack {
                Eyebrow(text: "Raag now", symbol: isDay ? "sun.max.fill" : "moon.stars.fill")
                Spacer()
                solarBadge
                Mark(size: 14)
            }
            // the face stays clean at this size (quarter numerals + hands); the readout sits below
            dial(.compact)
            HStack(alignment: .firstTextBaseline) {
                liveTime(13)
                Spacer(minLength: 4)
                Text(Pahar.label(entry.pahar))
                    .font(.system(size: 9, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            if let place = entry.skyPlace { skyLine(place, size: 8) }   // the dial gives way
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var medium: some View {
        HStack(spacing: 12) {
            dial(.compact)
                .aspectRatio(1, contentMode: .fit)
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Eyebrow(text: "Raag now", symbol: isDay ? "sun.max.fill" : "moon.stars.fill")
                    Spacer()
                    solarBadge
                    Mark(size: 15)
                }
                Spacer(minLength: 4)
                liveTime(24)
                Text(Pahar.label(entry.pahar))
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.8)
                Text(entry.windowText)
                    .font(.system(size: 10)).foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 6)
                if entry.raags.isEmpty {
                    Text(emptyText).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                } else {
                    chips(limit: 2, gurmukhiSize: 14)
                }
                Spacer(minLength: 4)
                // no room for both: whose sky it is outranks the countdown
                if let place = entry.skyPlace { skyLine(place, size: 10) } else { nextLine }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var large: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Eyebrow(text: "Raag now", symbol: isDay ? "sun.max.fill" : "moon.stars.fill")
                Spacer()
                solarBadge
                Mark(size: 18)
            }
            HStack(alignment: .center, spacing: 12) {
                dial(.compact)                      // no numerals at this size; a fuller ring instead
                    .frame(width: 150, height: 150)
                VStack(alignment: .leading, spacing: 2) {
                    liveTime(26)
                    Text(Pahar.label(entry.pahar))
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1).minimumScaleFactor(0.8)
                    Text(entry.windowText)
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    if let place = entry.skyPlace { skyLine(place, size: 10) }
                    Spacer(minLength: 4)
                    if entry.raags.isEmpty {
                        Text(emptyText).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                    } else {
                        chips(limit: 2, gurmukhiSize: 13)
                    }
                    Spacer(minLength: 4)
                    nextLine
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 150)
            watchList
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Column labels over the watch list: the number at the right is how many raags the
    /// Granth assigns to that watch (the dots on the ring), so it is named, not left bare.
    static let watchHeader = (watch: "Watch", hours: "Hours", raags: "Raags")

    private func watchRow<A: View, B: View, C: View, D: View>(_ a: A, _ b: B, _ c: C, _ d: D) -> some View {
        HStack(spacing: 6) {
            a.frame(width: 18, alignment: .leading)
            b
            Spacer(minLength: 4)
            c
            d.frame(width: 34, alignment: .trailing)
        }
        .padding(.horizontal, 6)
    }

    /// The eight watches, the current one on a faint gold row. Rows share the height left under
    /// the dial, so the list ends at the widget's foot instead of leaving a gap below P8.
    private var watchList: some View {
        VStack(spacing: 0) {
            watchRow(Text(""), Text(Self.watchHeader.watch), Text(Self.watchHeader.hours), Text(Self.watchHeader.raags))
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.bottom, 2)
                .accessibilityHidden(true)
            ForEach(1...8, id: \.self) { p in
                let current = p == entry.pahar
                let n = entry.beads[p] ?? 0
                watchRow(
                    Text("P\(p)").font(.system(size: 9, weight: .bold)).monospacedDigit()
                        .foregroundStyle(current ? palette.accentText : .secondary),
                    Text(Pahar.label(p)).font(.system(size: 10, weight: current ? .semibold : .regular))
                        .lineLimit(1).minimumScaleFactor(0.8),
                    Text(PaharFormat.window(entry.windows[p - 1], on: entry.date, tz: entry.timeZone))
                        .font(.system(size: 9)).monospacedDigit().foregroundStyle(.secondary)
                        .lineLimit(1).minimumScaleFactor(0.8),
                    Text(n == 0 ? (p == 7 ? "silent" : "—") : "\(n)")
                        .font(.system(size: 9, weight: current ? .semibold : .medium)).monospacedDigit()
                        .foregroundStyle(current ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                )
                .frame(maxHeight: 22)
                .frame(maxHeight: .infinity)
                .background(current ? palette.accentFill.opacity(0.16) : .clear,
                            in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var circular: some View {
        ZStack {
            dial(.mono)
            VStack(spacing: -1) {
                Text("P\(entry.pahar)").font(.system(size: 13, weight: .bold, design: .rounded)).monospacedDigit()
                Text(isDay ? "day" : "night").font(.system(size: 7, weight: .medium))
            }
        }
        .widgetAccentable()
    }

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Image(systemName: isDay ? "sun.max.fill" : "moon.stars.fill").font(.system(size: 10, weight: .semibold))
                Text(Pahar.label(entry.pahar)).font(.system(size: 13, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .widgetAccentable()
            if entry.raags.isEmpty {
                Text(entry.pahar == 7 ? "Deliberately silent" : emptyText)
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            } else if !entry.raagsGurmukhi.isEmpty {
                Text(entry.raagsGurmukhi.prefix(4).joined(separator: "  "))
                    .font(WidgetType.gurmukhi(13)).lineLimit(1).minimumScaleFactor(0.8)
            } else {
                Text(entry.raags.prefix(3).map(\.capitalized).joined(separator: " · "))
                    .font(.system(size: 11)).lineLimit(1).minimumScaleFactor(0.8)
            }
            if let place = entry.skyPlace {
                skyLine(place, size: 10)
            } else {
                HStack(spacing: 3) {
                    Text("next in")
                    Text(entry.boundaryDate, style: .relative)
                }
                .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var inline: some View {
        let names = entry.raagsGurmukhi.isEmpty ? entry.raags.prefix(3).map(\.capitalized) : Array(entry.raagsGurmukhi.prefix(3))
        if let place = entry.skyPlace { return Text("P\(entry.pahar) · sky over \(place)") }
        return Text("P\(entry.pahar) · " + (names.isEmpty ? Pahar.label(entry.pahar) : names.joined(separator: ", ")))
    }

    private var a11y: String {
        let names = entry.raagsGurmukhi.isEmpty ? entry.raags.map { $0.capitalized } : entry.raagsGurmukhi
        return "Raag now. \(PaharFormat.time(entry.date, tz: entry.timeZone)). \(Pahar.label(entry.pahar)), \(entry.windowText). "
            + (names.isEmpty ? "No raags named." : names.joined(separator: ", "))
            + (entry.skyPlace.map { ". Sky over \($0), not this phone's time zone." } ?? "")
    }
}

