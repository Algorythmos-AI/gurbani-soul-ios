import Foundation
import GurbaniSearchKit
#if canImport(WidgetKit)
import WidgetKit
#endif

/// What the Nitnem home card and the sheet know about the Hukamnama from Sri Harmandir Sahib:
/// the shared store first (written by the NSE, the app and the widget), then the read API —
/// fetched only while the card is visible, at most every 10 minutes.
@MainActor @Observable
final class HukamnamaHome {
    static let fetchInterval: TimeInterval = 10 * 60
    /// After 14:00 IST with nothing new, the day's Hukamnama is late, not merely "not yet".
    static let lateAfterMinuteIST = 14 * 60

    private let service: HukamnamaServing?
    private let storeURL: URL?
    private(set) var entries: [HukamnamaEntry] = []
    private var lastFetch: Date?

    /// The service's list of published days (nil until it has been read), for the calendar.
    private(set) var index: [String: HukamnamaIndexDay]?
    /// The last attempt to read that list failed.
    private(set) var indexFailed = false
    private var lastIndexFetch: Date?
    /// Past days opened from the calendar, for this session only. They are NOT put in the store:
    /// it is what the card and the widget call "the latest", and with little stored an old day
    /// would pass for it.
    private(set) var opened: [String: HukamnamaEntry] = [:]

    init(service: HukamnamaServing?, storeURL: URL? = HukamnamaStore.defaultURL()) {
        self.service = service
        self.storeURL = storeURL
        reloadFromStore()
    }

    func reloadFromStore() { entries = HukamnamaStore.load(url: storeURL) }

    func entry(for date: String) -> HukamnamaEntry? { entries.first { $0.amritsarDate == date } }
    var latestPublished: HukamnamaEntry? { entries.first { $0.status == .published } }

    /// A payload from a foreground push or a tap.
    func ingest(_ entry: HukamnamaEntry) {
        let before = entries
        entries = HukamnamaStore.merge([entry], url: storeURL)
        if entries.isEmpty { reloadFromStore() }
        if entries != before { Self.reloadWidget() }
    }

    /// The widget kind the NSE also reloads (Widgets/HukamnamaWidgetProvider.swift). App-side
    /// reloads are not counted against the widget's budget while the app is in the foreground.
    static let widgetKind = "Hukamnama"

    static func reloadWidget() {
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
        #endif
    }

    /// The card is on screen: fetch today's status unless that happened in the last 10 minutes.
    /// The same read as the sheet's, so a fresh install has the latest published day (dated) the
    /// first time the card appears.
    func refreshIfDue(now: Date = Date()) async {
        if let lastFetch, now.timeIntervalSince(lastFetch) < Self.fetchInterval { return }
        lastFetch = now
        _ = await fetch(date: nil, now: now)
    }

    /// What one read from the service found. `notFound` is the service's 404 (no Hukamnama for
    /// that date) — a different thing from not reaching it, and shown differently.
    enum FetchResult: Equatable, Sendable {
        case found(HukamnamaEntry)
        case notFound
        /// Offline, a refused/busy server or an answer that didn't decode: nothing learned.
        case offline
    }

    /// One read from the service, merged into the store. For today (`date == nil`) every shape
    /// the service has answered with is normalised into "today's status + the latest published
    /// day", each stored under its OWN Amritsar date:
    /// 1. `pending`/`held` for today with `latest`: that day is fetched too, unless already stored.
    /// 2. a published record dated before today (the edge's stopgap, `fallback_for`): stored under
    ///    its own date; today stays unpublished.
    /// 3. `pending`/`held` without `latest` (the service itself, an older edge): when nothing
    ///    earlier is stored, the newest published day is read from `GET /v1/hukamnama?limit=1`.
    /// Only ever one extra read, never a chain.
    func fetch(date: String?, now: Date = Date()) async -> FetchResult {
        guard let service else { return .offline }
        let answer: HukamnamaEntry?
        do { answer = try await service.fetch(date: date) } catch { return .offline }
        let today = AmritsarDate.key(now)
        if let date {
            guard let e = answer else { return .notFound }
            guard e.amritsarDate == date else { return .offline }   // another day's answer is no answer
            if belongsInStore(e, today: today) { ingest(e) } else if e.status == .published { opened[date] = e.withoutHints }
            return .found(e)
        }
        if let e = answer {
            ingest(e)
            if e.amritsarDate == today && e.status == .published { return .found(e) }
        }
        // today is not published (yet): make sure the latest published day is here, dated
        let hint = answer.flatMap { $0.amritsarDate == today ? $0.latest : nil }
        if let hint, hint < today {
            if entry(for: hint)?.status != .published,
               let l = try? await service.fetch(date: hint), l.amritsarDate == hint, l.status == .published {
                ingest(l)
            }
        } else if latestPublished(before: today) == nil,
                  let l = try? await service.fetchLatestPublished(),
                  l.status == .published, l.amritsarDate < today {
            ingest(l)
        }
        return answer.map(FetchResult.found) ?? .notFound
    }

    /// Whether a day read by its own date goes into the shared store: today or later, a day already
    /// there (a correction), or one newer than the newest there. See `opened` for the rest.
    private func belongsInStore(_ e: HukamnamaEntry, today: String) -> Bool {
        if e.amritsarDate >= today || entry(for: e.amritsarDate) != nil { return true }
        guard e.status == .published, let newest = latestPublished else { return false }
        return e.amritsarDate > newest.amritsarDate
    }

    // MARK: the calendar

    /// Read the list of published days, at most every 10 minutes; at once after a failure or when
    /// `force`d. A failure keeps the list already read.
    func refreshIndex(now: Date = Date(), force: Bool = false) async {
        if !force, !indexFailed, let lastIndexFetch, now.timeIntervalSince(lastIndexFetch) < Self.fetchInterval { return }
        guard let service else { indexFailed = true; return }
        lastIndexFetch = now
        do {
            let days = try await service.fetchIndex()
            index = Dictionary(days.map { ($0.date, $0) }, uniquingKeysWith: { a, _ in a })
            indexFailed = false
        } catch {
            if Task.isCancelled { lastIndexFetch = nil } else { indexFailed = true }
        }
    }

    /// Every day that can be opened, as known now.
    func calendar(now: Date = Date()) -> HukamnamaCalendar {
        let onPhone = entries.filter { $0.status == .published }.map(\.amritsarDate) + Array(opened.keys)
        return HukamnamaCalendar(published: onPhone + (index.map { Array($0.keys) } ?? []),
                                 today: AmritsarDate.key(now), isComplete: index != nil)
    }

    /// The day on this phone was corrected since: the service's list names another range for it.
    private func isSuperseded(_ e: HukamnamaEntry) -> Bool {
        guard let listed = index?[e.amritsarDate]?.rangeSHA256, let own = e.rangeSHA256 else { return false }
        return listed != own
    }

    /// The newest published entry dated before `date`.
    func latestPublished(before date: String) -> HukamnamaEntry? {
        entries.first { $0.status == .published && $0.amritsarDate < date }
    }

    /// What the sheet for `date` shows (nil = the latest, i.e. today's in Amritsar).
    enum SheetPick: Equatable, Sendable {
        case entry(HukamnamaEntry)
        /// Today's is not published (pending, held or late): the newest earlier published day,
        /// shown under its own date with a note that today's isn't out. `delayed` = the card's
        /// "Delayed today" (held, or past 14:00 IST).
        case latest(HukamnamaEntry, delayed: Bool)
        /// A past date the service answered as never published (e.g. a missed day).
        case missed(date: String)
        case notFound
        case offline
    }

    /// The stored entry when it is ready to read; otherwise a fresh read first (a tap with no or a
    /// malformed date must not show yesterday's while today's is out). For the latest: today's
    /// once it is published, else the newest earlier one under its own date — never a dead end
    /// while any day has been published.
    func pick(date: String?, now: Date = Date()) async -> SheetPick {
        let today = AmritsarDate.key(now)
        if let date, date != today { return await pickDay(date, today: today, now: now) }
        if let t = entry(for: today), t.isLocatable { return .entry(t) }
        let result = await fetch(date: nil, now: now)
        let todays = entry(for: today)
        if let t = todays, t.status == .published { return .entry(t) }
        if let previous = latestPublished(before: today) {
            // offline with nothing known about today: the stored one, dated, with no claim about today
            if case .offline = result, todays == nil { return .entry(previous) }
            if case .late = cardState(now: now) { return .latest(previous, delayed: true) }
            return .latest(previous, delayed: false)
        }
        if let t = todays { return .entry(t) }
        switch result {
        case .found(let e): return .entry(e.withoutHints)
        case .notFound: return .notFound
        case .offline: return .offline
        }
    }

    /// An explicit date other than today.
    private func pickDay(_ date: String, today: String, now: Date) async -> SheetPick {
        // a day corrected since it was kept is read again, and never shown from the old copy
        let stored = (entry(for: date) ?? opened[date]).flatMap { isSuperseded($0) ? nil : $0 }
        if let stored, stored.isLocatable { return .entry(stored) }
        // a stored day that is not published is not shown for a PAST date without a fresh answer
        let usable = stored.flatMap { $0.status == .published || date > today ? $0 : nil }
        switch await fetch(date: date, now: now) {
        case .found(let e):
            if e.status != .published && date < today { return .missed(date: date) }
            return .entry(e.withoutHints)
        case .notFound: return usable.map(SheetPick.entry) ?? .notFound
        case .offline: return usable.map(SheetPick.entry) ?? .offline
        }
    }

    /// Changes whenever the sheet's entry does (published, corrected, held…), so an open sheet
    /// reloads the moment a push or a read brings it.
    func revision(date: String?, now: Date = Date()) -> String {
        guard let e = entry(for: date ?? AmritsarDate.key(now)) else { return "none" }
        return "\(e.status.rawValue)-\(e.rangeSHA256 ?? "")-\(e.firstLineId ?? 0)-\(e.lastLineId ?? 0)"
    }

    enum CardState: Equatable, Sendable {
        /// Today's (Amritsar) Hukamnama is published.
        case published(HukamnamaEntry)
        /// Not yet published today; the last one we have (dated), if any.
        case notYet(previous: HukamnamaEntry?)
        /// Held for a check, or past 14:00 IST with nothing new.
        case late(previous: HukamnamaEntry?)
    }

    func cardState(now: Date = Date()) -> CardState {
        let today = AmritsarDate.key(now)
        let previous = entries.first { $0.status == .published && $0.amritsarDate < today }
        if let e = entry(for: today) {
            switch e.status {
            case .published: return .published(e)
            case .held: return .late(previous: previous)
            case .pending: break
            }
        }
        let cal = AmritsarDate.calendar
        let c = cal.dateComponents([.hour, .minute], from: now)
        let minuteIST = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        return minuteIST >= Self.lateAfterMinuteIST ? .late(previous: previous) : .notYet(previous: previous)
    }
}

/// What the Hukamnama sheet shows, decided off the View so every case is unit-tested. Lines come
/// only from `HukamnamaLocator.resolve` (the on-device `range_sha256` proof); an earlier day shown
/// before today's is published keeps its own date and fails the proof exactly like today's would.
enum HukamnamaSheetPhase: Equatable, Sendable {
    case loading
    /// `gap`: today's isn't published, so the header says so above an EARLIER day's lines.
    case lines(HukamnamaEntry, [ReaderLine], gap: Gap?)
    case notYet(date: String)
    case held(date: String)
    case needsUpdate(ang: Int?)
    case offline
    case notFound
    /// A past date that was never published: offer the latest instead.
    case missed(date: String)

    enum Gap: Equatable, Sendable { case notYet, delayed }

    static func resolve(_ pick: HukamnamaHome.SheetPick, source: HukamnamaLineSource) async -> Self {
        let entry: HukamnamaEntry
        var gap: Gap?
        switch pick {
        case .entry(let e): entry = e
        case .latest(let e, let delayed): entry = e; gap = delayed ? .delayed : .notYet
        case .missed(let d): return .missed(date: d)
        case .notFound: return .notFound
        case .offline: return .offline
        }
        switch entry.status {
        case .pending: return .notYet(date: entry.amritsarDate)
        case .held: return .held(date: entry.amritsarDate)
        case .published: break
        }
        switch await HukamnamaLocator.resolve(entry, source: source) {
        case .verified(let lines), .relocated(let lines): return .lines(entry, lines, gap: gap)
        case .needsUpdate(let ang): return .needsUpdate(ang: ang)
        }
    }
}

/// The English copy added in 1.7.8 for the Hukamnama card and sheet (owner review sheet:
/// docs/review/hukamnama-1.7.8-copy.md). Display strings only — never Gurmukhi or scripture text.
enum HukamnamaGapCopy {
    /// The header above an earlier day's lines while today's isn't out.
    static func header(_ gap: HukamnamaSheetPhase.Gap, showing date: String, now: Date = Date()) -> String {
        let label = AmritsarDate.datedLabel(date, now: now) ?? date
        switch gap {
        case .notYet:
            return "Today's Hukamnama isn't published yet — usually around \(HukamnamaSchedule.usualLocalTime(now: now)) your time. Showing \(label)."
        case .delayed:
            return "Delayed today — it will appear here once it has been checked. Showing \(label)."
        }
    }
    static let missedTitle = "No Hukamnama was published for this date"
    static let missedButton = "Read the latest Hukamnama"
    static let notifyButton = "Get it each morning"
    static let notifySettings = "Turn on in Settings"
    static let notifyDenied = "Notifications are turned off for Gurbani Soul in iOS Settings."
    /// Under the offer: what turning it on sends, as the Reminders footer says.
    static let notifyDisclosure = "Sends this device's notification token to Algorythmos to deliver it. Turn it off any time in More → Nitnem → Reminders."
}
