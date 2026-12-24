import SwiftUI

/// Choose a Hukamnama by its Amritsar date: one month at a time, in the look of the Reading
/// journey. Published days open; a missed day and a day still to come do not, and say why to
/// VoiceOver. What each cell means is decided in `HukamnamaCalendar`, never here.
struct HukamnamaCalendarSheet: View {
    /// The day on screen behind this sheet.
    let shown: String
    /// Called with the chosen Amritsar date (nil = the latest); the sheet closes itself.
    let choose: (String?) -> Void

    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    @State private var month: HukamnamaMonth?

    var body: some View {
        let home = container.hukamnama
        NavigationStack {
            ScrollView {
                VStack(spacing: Theme.Space.m) {
                    HukamnamaMonthView(calendar: home.calendar(), month: visibleMonth, shown: shown,
                                       firstWeekday: Calendar.current.firstWeekday,
                                       turn: { month = $0 }, open: pick)
                    note(home)
                }
                .padding(Theme.Space.l)
                .frame(maxWidth: 560).frame(maxWidth: .infinity)
            }
            .background(Ink.canvas.ignoresSafeArea())
            .navigationTitle(HukamnamaCalendarCopy.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(HukamnamaCalendarCopy.latest) { pick(nil) }
                        .accessibilityIdentifier("hukamnamaCalendarLatest")
                }
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.fraction(0.75), .large])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("hukamnamaCalendar")
        .task { await home.refreshIndex() }
    }

    private var visibleMonth: HukamnamaMonth? { month ?? HukamnamaMonth(containing: shown) }

    private func pick(_ key: String?) {
        choose(key)
        dismiss()
    }

    private func note(_ home: HukamnamaHome) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text(HukamnamaCalendarCopy.zone)
            if home.index != nil {
                if let first = home.calendar().days.first, let label = AmritsarDate.startOfDay(first) {
                    Text(HukamnamaCalendarCopy.first(AmritsarDate.format(label, "d MMMM yyyy")))
                }
            } else if home.indexFailed {
                Text(HukamnamaCalendarCopy.offline).accessibilityIdentifier("hukamnamaCalendarOffline")
                Button(HukamnamaCalendarCopy.retry) { Task { await home.refreshIndex(force: true) } }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("hukamnamaCalendarRetry")
            } else {
                ProgressView()
            }
        }
        .font(.footnote).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The month card. Plain values in, taps out, so every state can be drawn in a test.
struct HukamnamaMonthView: View {
    let calendar: HukamnamaCalendar
    let month: HukamnamaMonth?
    let shown: String
    let firstWeekday: Int
    let turn: (HukamnamaMonth) -> Void
    let open: (String) -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        if let month {
            VStack(spacing: Theme.Space.m) {
                HStack {
                    arrow("chevron.left", HukamnamaCalendarCopy.previousMonth, id: "hukamnamaPreviousMonth",
                          enabled: calendar.firstMonth.map { month.index > $0.index } ?? false) { turn(month.adding(-1)) }
                    Spacer()
                    Text(month.title).font(.headline)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("hukamnamaMonth")
                    Spacer()
                    arrow("chevron.right", HukamnamaCalendarCopy.nextMonth, id: "hukamnamaNextMonth",
                          enabled: calendar.lastMonth.map { month.index < $0.index } ?? false) { turn(month.adding(1)) }
                }
                Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                    GridRow {
                        ForEach(HukamnamaCalendar.weekdays(firstWeekday: firstWeekday), id: \.full) { day in
                            Text(day.short).font(.caption).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .accessibilityLabel(day.full)
                        }
                    }
                    ForEach(Array(calendar.weeks(of: month, firstWeekday: firstWeekday).enumerated()), id: \.offset) { _, week in
                        GridRow {
                            ForEach(Array(week.enumerated()), id: \.offset) { _, day in
                                if let day {
                                    HukamnamaDayCell(day: day, isShown: day.key == shown) { open(day.key) }
                                } else {
                                    Color.clear.frame(maxWidth: .infinity, minHeight: 44).accessibilityHidden(true)
                                }
                            }
                        }
                    }
                }
                // seven columns can't hold accessibility sizes; the spoken labels carry the full date
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            }
            .padding(Theme.Space.l)
            .background(Ink.card, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(Ink.hairline))
        }
    }

    private func arrow(_ symbol: String, _ label: String, id: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(minWidth: 44, minHeight: 44) }
            .buttonStyle(.plain)
            .foregroundStyle(enabled ? AnyShapeStyle(palette.accent) : AnyShapeStyle(.tertiary))
            .disabled(!enabled)
            .accessibilityLabel(label)
            .accessibilityIdentifier(id)
    }
}

/// One day: filled when it is the day on screen, outlined when it opens, ringed when it is today,
/// bare and dimmed when there is nothing to open.
private struct HukamnamaDayCell: View {
    let day: HukamnamaCalendarDay
    let isShown: Bool
    let action: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: action) {
            ZStack {
                if isShown && day.opens {
                    Circle().fill(palette.accentFill).overlay(Circle().strokeBorder(palette.accent))
                } else if day.opens {
                    Circle().strokeBorder(Ink.hairline, lineWidth: 1)
                }
                Text("\(day.number)")
                    .font(.callout.weight(day.isToday || isShown ? .bold : .regular))
                    .foregroundStyle(isShown && day.opens ? AnyShapeStyle(palette.onAccent)
                                     : day.opens ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                    .strikethrough(day.state == .missing)
                    .lineLimit(1).minimumScaleFactor(0.7)
                if day.isToday { Circle().strokeBorder(palette.accent, lineWidth: 2).padding(-2) }
            }
            .frame(maxWidth: 40, maxHeight: 40)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!day.opens)
        .accessibilityLabel(day.spokenLabel)
        .accessibilityAddTraits(isShown ? .isSelected : [])
        .accessibilityIdentifier("hukamnamaDay-\(day.key)")
    }
}
