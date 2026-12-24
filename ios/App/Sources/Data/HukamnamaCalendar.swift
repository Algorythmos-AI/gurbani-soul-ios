import Foundation

// The Hukamnama calendar, decided off the View: which days can be opened, what the days before
// and after the one on screen are, and how a month is laid out. Every date is an AMRITSAR date
// ("yyyy-MM-dd", `AmritsarDate`). The reader's own time zone never enters this file; only the
// weekday their week starts on does.

/// One published day from `GET /v1/hukamnama/index`. The index also carries a raag and an author:
/// they are not read, because the phone cannot prove them against its own copy of the text.
struct HukamnamaIndexDay: Equatable, Sendable {
    let date: String
    /// The published range's hash: tells the app that a day it stored has since been corrected.
    let rangeSHA256: String?
}

/// A calendar month in Amritsar.
struct HukamnamaMonth: Hashable, Sendable {
    let year: Int
    let month: Int

    /// The month of an Amritsar date key; nil when the key is not a real date.
    init?(containing key: String) {
        guard AmritsarDate.isValidKey(key) else { return nil }
        let parts = key.split(separator: "-").compactMap { Int($0) }
        year = parts[0]; month = parts[1]
    }
    private init(index: Int) { year = index / 12; month = index % 12 + 1 }
    /// Months since year 0: how months are compared. (Not `Comparable`: one more `<` in the module
    /// makes the compiler give up on a long `.sorted` expression elsewhere in the app.)
    var index: Int { year * 12 + month - 1 }

    func adding(_ months: Int) -> HukamnamaMonth { HukamnamaMonth(index: index + months) }

    var firstKey: String { String(format: "%04ld-%02ld-01", year, month) }

    /// "December 2026": always with the year, so two Decembers can't be confused.
    var title: String {
        guard let d = AmritsarDate.startOfDay(firstKey) else { return "" }
        return AmritsarDate.format(d, "LLLL yyyy")
    }
}

/// One cell of the month grid.
struct HukamnamaCalendarDay: Equatable, Identifiable, Sendable {
    enum State: Equatable, Sendable {
        /// Published: opens that day's Hukamnama.
        case published
        /// Today, not published yet: opens the latest, which says when today's usually arrives.
        case todayPending
        /// Between the first published day and today, and never published.
        case missing
        /// The list of days could not be read and this day is not on the phone: no claim made.
        case unknown
        /// After today, or before the first published day.
        case outside
    }
    let key: String
    let state: State
    let isToday: Bool
    var id: String { key }
    var number: Int { Int(key.suffix(2)) ?? 0 }
    var opens: Bool { state == .published || state == .todayPending }

    /// What VoiceOver says: the whole date, then what the cell's look means.
    var spokenLabel: String {
        var parts = [AmritsarDate.startOfDay(key).map { AmritsarDate.format($0, "EEEE d MMMM yyyy") } ?? key]
        if isToday { parts.append(HukamnamaCalendarCopy.today) }
        switch state {
        case .published: break
        case .todayPending: parts.append(HukamnamaCalendarCopy.notYet)
        case .missing: parts.append(HukamnamaCalendarCopy.missing)
        case .unknown: parts.append(HukamnamaCalendarCopy.unknown)
        case .outside: parts.append(HukamnamaCalendarCopy.outside)
        }
        return parts.joined(separator: ", ")
    }
}

/// The days that can be opened, as known now: the service's list of published days together with
/// the published days on this phone.
struct HukamnamaCalendar: Equatable, Sendable {
    /// Published days up to today, oldest first.
    let days: [String]
    let today: String
    /// Whether the service's list was read. When it wasn't, a day that is not on the phone is
    /// `unknown`: the app never says a day was missed on the strength of not being online.
    let isComplete: Bool
    private let known: Set<String>

    init(published: some Sequence<String>, today: String, isComplete: Bool) {
        known = Set(published.filter { AmritsarDate.isValidKey($0) && $0 <= today })
        days = known.sorted()
        self.today = today
        self.isComplete = isComplete
    }

    /// The nearest published day before / after `key`. Missed days are stepped over, so the arrows
    /// always land on a Hukamnama; the calendar still shows the gap.
    func previous(before key: String) -> String? { days.last { $0 < key } }
    func next(after key: String) -> String? { days.first { $0 > key } }

    var lastMonth: HukamnamaMonth? { HukamnamaMonth(containing: today) }
    var firstMonth: HukamnamaMonth? { days.first.flatMap(HukamnamaMonth.init(containing:)) ?? lastMonth }

    func state(of key: String) -> HukamnamaCalendarDay.State {
        if known.contains(key) { return .published }
        if key == today { return .todayPending }
        if key > today { return .outside }
        guard isComplete else { return .unknown }
        guard let first = days.first, key > first else { return .outside }
        return .missing
    }

    /// The month as whole weeks from `firstWeekday` (1 = Sunday); nil = a blank cell.
    func weeks(of month: HukamnamaMonth, firstWeekday: Int) -> [[HukamnamaCalendarDay?]] {
        let cal = AmritsarDate.calendar
        guard let start = AmritsarDate.startOfDay(month.firstKey),
              let length = cal.range(of: .day, in: .month, for: start)?.count else { return [] }
        let lead = (cal.component(.weekday, from: start) - firstWeekday + 7) % 7
        var cells = [HukamnamaCalendarDay?](repeating: nil, count: lead)
        for d in 1...length {
            let key = String(format: "%04ld-%02ld-%02ld", month.year, month.month, d)
            cells.append(HukamnamaCalendarDay(key: key, state: state(of: key), isToday: key == today))
        }
        cells += [HukamnamaCalendarDay?](repeating: nil, count: (7 - cells.count % 7) % 7)
        return stride(from: 0, to: cells.count, by: 7).map { Array(cells[$0..<$0 + 7]) }
    }

    /// Weekday letters and full names in English, like the feature's other dates, from `firstWeekday`.
    static func weekdays(firstWeekday: Int) -> [(short: String, full: String)] {
        let full = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
        return (0..<7).map { i in
            let name = full[(firstWeekday - 1 + i) % 7]
            return (String(name.prefix(1)), name)
        }
    }
}

extension AmritsarDate {
    /// `date` in Amritsar's calendar and zone, in the feature's one display language.
    static func format(_ date: Date, _ pattern: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.calendar = calendar
        f.timeZone = timeZone
        f.dateFormat = pattern
        return f.string(from: date)
    }

    /// `label`, with the year once it is not the current Amritsar year: "Thu 31 Dec 2026 · Amritsar".
    static func datedLabel(_ key: String, now: Date = Date()) -> String? {
        guard let d = startOfDay(key) else { return nil }
        if key.prefix(4) == self.key(now).prefix(4) { return label(key) }
        return "\(format(d, "EEE d MMM yyyy")) · Amritsar"
    }
}

/// The English copy of the calendar (owner review sheet: docs/review/hukamnama-calendar-copy.md).
/// Display strings only, never Gurmukhi or scripture text.
enum HukamnamaCalendarCopy {
    static let title = "Choose a date"
    static let open = "Choose a date"
    static let previousDay = "Previous Hukamnama"
    static let nextDay = "Next Hukamnama"
    static let previousMonth = "Previous month"
    static let nextMonth = "Next month"
    static let zone = "Dates are Amritsar dates."
    static func first(_ label: String) -> String { "The first Hukamnama here is from \(label)." }
    static let offline = "Connect to the internet to see every day. The days on this phone still open."
    static let retry = "Try again"
    static let latest = "Latest"
    // spoken after the date
    static let today = "today"
    static let notYet = "not published yet"
    static let missing = "no Hukamnama was published"
    static let unknown = "needs an internet connection"
    static let outside = "not available"
}
