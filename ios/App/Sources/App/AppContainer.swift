import SwiftUI
import SwiftData
import WidgetKit
import OSLog
import GurbaniSearchKit

/// App-wide dependency root. Owns the CorpusActor + the launch-integrity result + the single shared
/// composition presentation (one root sheet). Injected through the environment.
@MainActor @Observable
final class AppContainer {
    let corpus: CorpusActor?
    let router = Router()
    var startupError: String?
    var integrity: IntegrityReport?
    /// The SINGLE root modal target. One `.sheet(item:)` in RootView drives all modals; setting this
    /// while a sheet is up swaps the content (e.g. drilling from a Trail into a shabad), so there is
    /// never more than one sheet competing to present.
    var presentation: Presentation?
    /// Queued modal to present once the current sheet finishes dismissing (see `present` + RootView onDismiss).
    var pendingPresentation: Presentation?
    /// True from the moment `present` starts a swap-dismiss until RootView's `onDismiss` fires.
    /// Presenting during that window is dropped by SwiftUI, so `present` must keep queueing —
    /// `presentation == nil` alone can't distinguish "no sheet" from "dismiss in flight".
    private var dismissInFlight = false
    /// True while RootView's TabView (the ONLY `.sheet(item:)` host) is mounted. Before the
    /// integrity check passes — and again while a manual re-verify unmounts the TabView —
    /// there is no sheet to dismiss, so `present` must never enter the swap-and-wait path:
    /// its `onDismiss` would never fire and every later `present` would queue forever
    /// (a cold launch from a widget/Spotlight/`sggs://` link during verification hit this).
    var sheetHosted = false
    var meta: CorpusMeta?
    /// Nitnem reading positions + completed days (App Group JSON; never SwiftData).
    let nitnem = NitnemProgressStore()
    /// "My Nitnem" customised sets (order/hidden/added). Sibling file, never a progress migration.
    let nitnemPlan = NitnemPlanStore()
    /// Where the reader is in each Vaar (sibling JSON; never SwiftData).
    let vaarProgress = VaarProgressStore()
    /// The 22 vaar ids in Granth order (set by the first Vaar reader that needs "Next Vaar").
    var vaarOrder: [Int]?
    /// Gentle local reminders (opt-in, no entitlement, no network). Under `SGGS_UITEST` a fake
    /// scheduler stands in so tests never touch the real notification center.
    let reminders: NitnemReminderController
    /// The Hukamnama from Sri Harmandir Sahib: the push registration state machine and what the
    /// card/sheet know. A separate feature from the Hukam of the day. Fakes under `SGGS_UITEST`;
    /// no network at all while the feature is disabled (Release builds until its gates are signed).
    let hukamnamaPush: HukamnamaPushController
    let hukamnama: HukamnamaHome
    /// The day's recording: one player for the whole app, so it plays on after the sheet closes.
    let hukamnamaAudio: HukamnamaAudioPlayer
    #if canImport(UserNotifications)
    /// Retained delegate that routes a tapped reminder to `sggs://nitnem`.
    private var notificationRouter: NotificationRouter?
    #endif

    /// The SwiftData store for saved verses. Built explicitly (never via the implicit
    /// `.modelContainer(for:)` result-builder, which fatalErrors on a corrupt store): a broken
    /// bookmarks store must NEVER take scripture reading down with it. Fallback ladder (see
    /// `openSavedStore`): persistent → [second consecutive failure only] destroy-and-recreate
    /// → in-memory (session-only) → nil (hide Save).
    let modelContainer: ModelContainer?
    /// The persistent store was unusable this launch: we fell back to in-memory (or nothing).
    /// Surfaced as a one-time banner, never a crash.
    var savedStoreDegraded = false
    /// The persistent store was destroyed and recreated (only after a SECOND consecutive
    /// launch failure — a one-off I/O hiccup must never cost the reader their bookmarks).
    var savedStoreDestroyed = false

    static let savedStoreFailKey = "sggs_saved_store_fail_count"

    init() {
        do { self.corpus = try CorpusActor() }
        catch {
            // Never surface a raw Error/SQLite string to the user (it would read like
            // "…DBError error 0."); log the detail privately and show a plain sentence.
            self.corpus = nil
            self.startupError = "The scripture database could not be opened. Reinstalling from the App Store usually fixes this."
            Logger(subsystem: "org.sggs", category: "Startup").error("corpus open failed: \(String(describing: error), privacy: .private)")
        }

        let defaults = UserDefaults.standard
        let prior = defaults.integer(forKey: Self.savedStoreFailKey)
        let opened = Self.openSavedStore(url: nil, priorFailures: prior)
        self.modelContainer = opened.container
        self.savedStoreDegraded = opened.degraded
        self.savedStoreDestroyed = opened.destroyed
        if opened.destroyed { SpotlightIndex.removeAll() }   // the store is empty now; so is its index
        else if let store = opened.container {
            switch SpotlightIndex.launchAction(degraded: opened.degraded,
                                               saved: Result { try store.mainContext.fetch(FetchDescriptor<SavedLine>()) }) {
            case .reconcile(let saved): SpotlightIndex.reconcile(with: saved)   // system search = the saved store
            case .leaveAlone: break     // degraded or unreadable: never clear entries we cannot rebuild
            }
        }
        // count consecutive persistent-open failures; a clean open resets the ladder
        defaults.set(opened.degraded && !opened.destroyed ? prior + 1 : 0, forKey: Self.savedStoreFailKey)
        // Gentle reminders: a fake scheduler under UI test, the real notification center otherwise.
        #if canImport(UserNotifications)
        let uiTest = DebugHooks.isUITest
        let scheduler: NotificationScheduling = uiTest ? FakeNotificationScheduler() : SystemNotificationScheduler()
        #else
        let scheduler: NotificationScheduling = FakeNotificationScheduler()
        #endif
        self.reminders = NitnemReminderController(scheduler: scheduler)
        let seams = Self.makeHukamnamaSeams()
        self.hukamnamaPush = HukamnamaPushController(registrar: seams.registrar, service: seams.service)
        self.hukamnama = HukamnamaHome(service: seams.service)
        self.hukamnamaAudio = HukamnamaAudioPlayer(service: seams.service, engine: Self.makeAudioEngine())

        // Reload the Nitnem widget AND refresh reminders the moment a bani is marked read
        // (today's reminder for a now-complete band is removed).
        let remindersRef = self.reminders
        let completed = { [weak self] in await self?.completedReminderBands() ?? [] }
        nitnem.onChange = {
            #if canImport(WidgetKit)
            WidgetCenter.shared.reloadTimelines(ofKind: "NitnemNow")
            #endif
            Task { await remindersRef.reschedule(completedToday: await completed()) }
        }
        // A change to the customised sets re-resolves the widget snapshot and refreshes reminders.
        nitnemPlan.onChange = { [weak self] in
            Task { await self?.refreshWidgetSnapshot(); await self?.refreshReminders() }
        }
        #if canImport(UserNotifications)
        let router = self.router
        let container = self
        let home = self.hukamnama
        let nr = NotificationRouter(onOpen: { url in router.handle(url, container: container) },
                                    onHukamnama: { entry in home.ingest(entry) },
                                    isShowingHukamnama: { date in container.isShowingHukamnama(date: date) })
        self.notificationRouter = nr
        UNUserNotificationCenter.current().delegate = nr
        #endif
    }

    /// The Hukamnama's two seams. Under UI test: a fake registrar (no prompt, no APNs) and a fake
    /// service seeded from `SGGS_UITEST_HUKAMNAMA` (one entry, or an array of entries, JSON);
    /// `SGGS_UITEST_HUKAMNAMA_TODAY` scripts the raw `/today` body (decoded like a real answer) and
    /// `SGGS_UITEST_PUSH_AUTH=denied` makes the fake registrar's prompt refuse. Otherwise the real
    /// ones — and no service at all while the feature is disabled.
    private static func makeHukamnamaSeams() -> (registrar: PushRegistering, service: HukamnamaServing?) {
        #if DEBUG
        if DebugHooks.isUITest {
            var entries: [HukamnamaEntry] = []
            if let json = DebugHooks.environment["SGGS_UITEST_HUKAMNAMA"] {
                let data = Data(json.utf8)
                if let many = try? HukamnamaStore.decoder.decode([HukamnamaEntry].self, from: data) {
                    entries = many
                } else if let e = try? HukamnamaStore.decoder.decode(HukamnamaEntry.self, from: data) {
                    entries = [e]
                }
            }
            let today = DebugHooks.environment["SGGS_UITEST_HUKAMNAMA_TODAY"].map { Data($0.utf8) }
            // SGGS_UITEST_HUKAMNAMA_AUDIO: a comma-separated list of the dates that have a recording
            var recordings: [String: HukamnamaRecording] = [:]
            for date in (DebugHooks.environment["SGGS_UITEST_HUKAMNAMA_AUDIO"] ?? "").split(separator: ",").map(String.init) {
                guard let url = URL(string: "https://example.invalid/\(date).mp3") else { continue }
                recordings[date] = HukamnamaRecording(date: date, url: url, seconds: 296)
            }
            let service = FakeHukamnamaService(entries: entries, todayBody: today, recordings: recordings)
            let denied = DebugHooks.environment["SGGS_UITEST_PUSH_AUTH"] == "denied"
            let registrar = denied ? FakePushRegistrar(status: .notDetermined, grants: false) : FakePushRegistrar()
            return (registrar, service)
        }
        #endif
        #if canImport(UserNotifications) && canImport(UIKit)
        guard HukamnamaConfig.enabled else { return (SystemPushRegistrar(), nil) }
        return (SystemPushRegistrar(), HukamnamaConfig.apiBase.map { HukamnamaHTTPService(base: $0) })
        #else
        return (FakePushRegistrar(), nil)
        #endif
    }

    /// Under UI test nothing is streamed and nothing sounds: a scripted engine answers instead.
    private static func makeAudioEngine() -> HukamnamaAudioEngine {
        #if DEBUG
        if DebugHooks.isUITest {
            return ScriptedHukamnamaAudioEngine(fails: DebugHooks.environment["SGGS_UITEST_HUKAMNAMA_AUDIO_FAILS"] == "1")
        }
        #endif
        return SystemHukamnamaAudioEngine()
    }

    /// Whether the Hukamnama sheet for this Amritsar date is the modal on screen. The "latest"
    /// sheet counts for today's date (it shows today's once it is out). When the reader has moved
    /// to another day inside the sheet, that day counts and not the one it was opened for.
    func isShowingHukamnama(date: String, now: Date = Date()) -> Bool {
        guard case .hukamnama(let asked) = presentation else { return false }
        return (hukamnamaBrowsedDate ?? asked ?? AmritsarDate.key(now)) == date
    }

    /// The day chosen inside the open Hukamnama sheet (its arrows or calendar); nil when none was.
    @ObservationIgnored var hukamnamaBrowsedDate: String?

    /// Launch and foreground: copy the corpus fingerprint into the App Group (the NSE and the
    /// widget compare against it without the DB), keep the server in step, re-read the store.
    func refreshHukamnama() async {
        guard HukamnamaConfig.enabled else { return }
        if HukamnamaStore.localScriptureSHA256 != HukamnamaConfig.scriptureSHA256 {
            HukamnamaStore.localScriptureSHA256 = HukamnamaConfig.scriptureSHA256
            HukamnamaHome.reloadWidget()   // the widget's verse decision reads this fingerprint
        }
        hukamnama.reloadFromStore()
        await hukamnamaPush.refresh()
    }

    /// Which reminder bands have their whole set completed for today's Nitnem day. Used to drop
    /// today's nudge for a band the reader has already finished. Empty if the registry is absent.
    func completedReminderBands() async -> Set<NitnemBand> {
        guard let corpus, corpus.capabilities.hasBanis else { return [] }
        let rows = await corpus.banis().banis
        let rehras = UserDefaults.standard.string(forKey: NitnemPrefs.rehrasVariantKey) ?? NitnemPrefs.rehrasDefault
        func done(_ cat: BaniCategory) -> Bool {
            let set = NitnemSets.resolved(category: cat, plan: nitnemPlan.entries(for: cat), registry: rows, rehrasVariant: rehras)
            return !set.isEmpty && set.allSatisfy { nitnem.isCompleted($0.id) }
        }
        var out: Set<NitnemBand> = []
        if done(.nitnemMorning) { out.insert(.amritVela) }
        if done(.nitnemEvening) { out.insert(.evening) }
        if done(.nitnemNight) { out.insert(.night) }
        return out
    }

    /// Reschedule reminders from current preferences (called on foreground).
    func refreshReminders() async {
        await reminders.reschedule(completedToday: await completedReminderBands())
    }

    struct SavedStoreOpen {
        let container: ModelContainer?
        let degraded: Bool
        let destroyed: Bool
    }

    /// The bookmarks-store fallback ladder, pure enough to unit-test against a temp URL:
    ///   persistent → (only if a previous launch ALSO failed) destroy + recreate persistent
    ///   → in-memory (session-only) → nil (Save hidden).
    /// `url == nil` uses SwiftData's default store location.
    static func openSavedStore(url: URL?, priorFailures: Int) -> SavedStoreOpen {
        let schema = Schema(versionedSchema: SavedLineSchemaV1.self)
        func config(inMemory: Bool = false) -> ModelConfiguration {
            if let url { return ModelConfiguration(schema: schema, url: url) }
            return ModelConfiguration(schema: schema, isStoredInMemoryOnly: inMemory)
        }
        func open(_ cfg: ModelConfiguration) -> ModelContainer? {
            try? ModelContainer(for: schema, migrationPlan: SavedLineMigrationPlan.self, configurations: cfg)
        }
        if let persistent = open(config()) {
            return SavedStoreOpen(container: persistent, degraded: false, destroyed: false)
        }
        if priorFailures >= 1, moveAside(storeAt: config().url) {
            // second consecutive failure: the store file is unusable, not merely busy.
            // Bookmarks are user annotations (never scripture) — a clean store beats a
            // permanently dead feature. The old files were MOVED aside first (see moveAside), so
            // a cause that was not corruption costs nothing: support can still recover them.
            if let recreated = open(config()) {
                return SavedStoreOpen(container: recreated, degraded: true, destroyed: true)
            }
        }
        if let memory = open(ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)) {
            return SavedStoreOpen(container: memory, degraded: true, destroyed: false)
        }
        return SavedStoreOpen(container: nil, degraded: true, destroyed: false)
    }

    /// Move an unusable SQLite store (and its -wal/-shm) into a new, uniquely named folder beside
    /// it. Returns true only when every file that existed has been moved — then, and only then, a
    /// fresh store may be created at the path. Nothing is ever deleted: if any move fails, the
    /// files stay where they are and the caller keeps the session in memory.
    /// Order matters: -wal and -shm first, the main file last, so an interruption never leaves a
    /// stale WAL beside a newly created store (a half-done move just fails to open again and is
    /// retried on the next launch).
    static func moveAside(storeAt url: URL) -> Bool {
        let fm = FileManager.default
        let files = ["-wal", "-shm", ""].map { URL(fileURLWithPath: url.path + $0) }.filter { fm.fileExists(atPath: $0.path) }
        guard !files.isEmpty else { return true }
        let folder = url.deletingLastPathComponent()
            .appendingPathComponent("\(url.lastPathComponent).unusable-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(8))")
        guard (try? fm.createDirectory(at: folder, withIntermediateDirectories: false)) != nil else { return false }
        for f in files {
            guard (try? fm.moveItem(at: f, to: folder.appendingPathComponent(f.lastPathComponent))) != nil else { return false }
        }
        Logger(subsystem: "org.sggs", category: "SavedStore").error("unusable bookmarks store moved aside to \(folder.lastPathComponent, privacy: .public)")
        return true
    }

    /// Present a modal through the single root sheet. If a sheet is already up (e.g. opening a shabad
    /// from inside the Trail/Cluster), queue it and dismiss the current one — RootView's sheet
    /// `onDismiss` then presents the queued modal AFTER the dismiss animation completes (presenting
    /// during the dismiss is dropped by SwiftUI).
    func present(_ p: Presentation) {
        guard sheetHosted else {
            // No host yet: nothing is on screen to dismiss. Latest intent wins; the sheet
            // presents as soon as the TabView mounts (`.sheet(item:)` shows a non-nil item).
            pendingPresentation = nil
            dismissInFlight = false
            presentation = p
            return
        }
        if presentation != nil {
            pendingPresentation = p
            dismissInFlight = true
            presentation = nil
        } else if dismissInFlight {
            // A swap-dismiss is still animating; presenting now would be silently dropped by
            // SwiftUI. Replace the queued modal — latest intent wins (rapid taps).
            pendingPresentation = p
        } else {
            presentation = p
        }
    }

    /// Dismiss any covering sheet so a deep-link/intent navigation to the Reader is visible. Clears
    /// the queued modal too (a stale queued shabad must not pop up over the freshly-opened Ang).
    /// RootView's `onDismiss` → `flushPendingPresentation` then re-arms the present protocol.
    func dismissSheetForNavigation() {
        pendingPresentation = nil
        if presentation != nil { presentation = nil }
    }

    /// Called from RootView's sheet onDismiss: flush any queued modal. If another modal was already
    /// presented in the meantime (rapid taps), keep it and drop the stale queue entry.
    /// RootView calls this when the TabView unmounts (integrity re-verify): any in-flight
    /// dismiss can no longer complete, so the protocol is re-armed rather than left latched.
    func sheetHostDidDisappear() {
        sheetHosted = false
        dismissInFlight = false
    }

    /// RootView calls this when the TabView mounts: present anything that was queued while
    /// there was no host (e.g. a deep link that arrived during the integrity check).
    func sheetHostDidAppear() {
        sheetHosted = true
        flushPendingPresentation()
    }

    /// Watchdog-safe flush: presents a queued modal ONLY when nothing is presenting and no
    /// dismiss is in flight. Unlike `flushPendingPresentation` it may be called from any
    /// lifecycle point (e.g. scene becomes active) without racing a swap-dismiss.
    func flushIfIdle() {
        guard sheetHosted, !dismissInFlight, presentation == nil, let p = pendingPresentation else { return }
        pendingPresentation = nil
        presentation = p
    }

    func flushPendingPresentation() {
        dismissInFlight = false
        guard let pending = pendingPresentation else { return }
        pendingPresentation = nil
        guard presentation == nil else { return }
        presentation = pending
    }

    func runIntegrity() async {
        guard let corpus else { return }
        integrity = await LaunchIntegrity.run(corpus: corpus)
    }

    /// Manual re-verify from the failure screen (clears the report so the "verifying" state
    /// shows, then re-runs the full check — a transient I/O failure shouldn't need a reinstall).
    func retryIntegrity() async {
        integrity = nil
        await runIntegrity()
        Task { await indexThemesForSpotlight() }   // a recovered check indexes as launch would have (never holds the retry)
    }

    /// The Vaars in the bundled DB (Explore's Vaars card; nil until loaded). A small precomputed
    /// table — never the ~9k-line `vaarTexts()` build.
    var vaars: [VaarSummary]?
    /// Explore's deferred previews (today's theme, the theme sky), read once per process.
    let exploreLive = ExploreLive()
    /// Number of voices in the bundled roster (Explore caption).
    let contributorCount: Int? = ContributorsStore.load()?.count

    /// The 54 themes into system search, after the integrity check passes (never from a DB that
    /// failed it). Failure is silent: Spotlight is a convenience, never a dependency.
    ///
    /// It never competes with the first screen: the index scan shares the corpus actor with the
    /// Reader, so it runs only once per app build (the bundled DB only changes with a build) and
    /// only after launch has settled.
    func indexThemesForSpotlight() async {
        guard let corpus, integrity?.ok == true, !DebugHooks.isUITest else { return }
        let build = SpotlightIndex.themesIndexStamp(bundle: .main)
        guard UserDefaults.standard.string(forKey: SpotlightIndex.themesIndexedKey) != build else { return }
        try? await Task.sleep(for: .seconds(8))
        guard !Task.isCancelled, let rows = try? await corpus.themeIndex() else { return }
        SpotlightIndex.indexThemes(rows)
        UserDefaults.standard.set(build, forKey: SpotlightIndex.themesIndexedKey)
    }

    func loadMeta() async {
        guard meta == nil, let corpus else { return }
        meta = try? await corpus.meta()
        vaars = await corpus.vaars()
    }

    /// Refresh the <50 KB widget snapshot (App Group JSON): the Hukam of the day for today and
    /// the next two weeks + the fixed-clock pahar→raags table. Widgets NEVER open the corpus DB.
    /// Runs post-launch (after integrity passes) and is cheap enough to run every launch.
    /// On foreground and time-zone change: rewrite the snapshot only when its Hukam days have run
    /// low or no longer hold today, so the widget keeps turning without a cold launch.
    func refreshWidgetSnapshotIfStale() async {
        guard WidgetStore.load()?.hukamDaysNeedRefresh(now: Date(), calendar: .current) ?? true else { return }
        await refreshWidgetSnapshot()
    }

    func refreshWidgetSnapshot() async {
        SharedDefaults.migrateFromStandard()   // clock mode + solar coords moved to the App Group
        guard let corpus, integrity?.ok == true else { return }
        // The Hukam of the day: one verse per local calendar day, the unit's opening verse.
        let calendar = Calendar.current
        let startOfToday = calendar.startOfDay(for: Date())
        var hukamDays: [HukamDay] = []
        // From yesterday: a reader who crosses the date line westward with the app closed lands on
        // an earlier local date, and the widget still has that day's verse.
        for offset in -1..<WidgetSnapshot.hukamDayCount {
            guard let date = calendar.date(byAdding: .day, value: offset, to: startOfToday),
                  let unit = try? await corpus.hukamOfTheDay(day: HukamOfTheDay.dayNumber(of: date, calendar: calendar)),
                  let verse = unit.lines.first(where: { !$0.isHeader }) else {
                if offset < 0 { continue }   // yesterday is a courtesy; from today on the days stay contiguous
                break
            }
            // The unit can open before its seed (a Vaar's saloks precede the pauri): cite the
            // composition and line of the verse actually shown, so a tap opens what was read.
            hukamDays.append(HukamDay(date: WidgetSnapshot.dayKey(date, calendar: calendar),
                                      gurmukhi: verse.gurmukhi,     // verbatim — copied, never edited
                                      translit: verse.translit, ang: verse.ang,
                                      compId: verse.compId, lineId: verse.id))
        }
        let todayKey = WidgetSnapshot.dayKey(startOfToday, calendar: calendar)
        guard let firstVerse = hukamDays.first(where: { $0.date == todayKey }) else { return }
        var paharRaags: [Int: [String]] = [:]
        var paharRaagsGurmukhi: [Int: [String]] = [:]
        let clock = await corpus.timingClock()
        if clock.available {
            for p in 1...8 {
                let claims = clock.raags(forPahar: p)
                paharRaags[p] = claims.compactMap { $0.roman ?? $0.raagName }
                paharRaagsGurmukhi[p] = claims.compactMap { $0.raagName ?? $0.roman }
            }
        }
        // Nitnem: resolve the daily sets (registry facts the DB-less widget can't get itself).
        var nitnemData: NitnemWidgetData? = nil
        if corpus.capabilities.hasBanis {
            let rehras = UserDefaults.standard.string(forKey: NitnemPrefs.rehrasVariantKey) ?? NitnemPrefs.rehrasDefault
            let rows = await corpus.banis().banis
            func brief(_ cat: BaniCategory) -> [NitnemWidgetData.Bani] {
                // honour the reader's customised set so the widget and the home never disagree
                NitnemSets.resolved(category: cat, plan: nitnemPlan.entries(for: cat), registry: rows, rehrasVariant: rehras)
                    .map { NitnemWidgetData.Bani(id: $0.id, key: $0.key, titleEn: $0.titleEn, titleGm: $0.titleGm, minutes: $0.estimatedMinutes, nLines: $0.nLines) }
            }
            nitnemData = NitnemWidgetData(sets: ["morning": brief(.nitnemMorning), "evening": brief(.nitnemEvening), "night": brief(.nitnemNight)])
        }
        WidgetStore.save(WidgetSnapshot(
            generatedAt: Date(),
            // today's verse, for a widget built before the Hukam of the day
            hukamGurmukhi: firstVerse.gurmukhi,
            hukamTranslit: firstVerse.translit,
            hukamAng: firstVerse.ang,
            hukamCompId: firstVerse.compId,
            hukamLineId: firstVerse.lineId,
            paharRaags: paharRaags,
            paharRaagsGurmukhi: paharRaagsGurmukhi,
            clockMode: SharedDefaults.clockMode,
            solarLat: SharedDefaults.solarCoords()?.lat,
            solarLon: SharedDefaults.solarCoords()?.lon,
            nitnem: nitnemData,
            hukamDays: hukamDays))
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }
}

/// The shared shabad/hukam modal target (passed to ShabadSheet).
enum CompositionPresentation: Identifiable, Hashable {
    /// `focusLineId`: the verse the sheet scrolls to and highlights (nil = top). Deliberately
    /// NOT part of `id` — `.sheet(item:)` keys on `id`, and a focus change must never re-present.
    case shabad(compId: Int, focusLineId: Int? = nil)
    /// A fresh draw: a new Hukam unit each time.
    case hukam
    /// The Hukam of the day: today's unit, the same one the widget shows.
    case hukamOfTheDay
    var id: String {
        switch self {
        case .shabad(let c, _): return "shabad-\(c)"
        case .hukam: return "hukam"
        case .hukamOfTheDay: return "hukam-today"
        }
    }
}

/// Every root modal, behind ONE `.sheet(item:)`. Identifiable only (associated values needn't be Hashable).
enum Presentation: Identifiable {
    case shabad(compId: Int, focusLineId: Int? = nil)
    case hukam
    case hukamOfTheDay
    case trail(TrailStart)
    /// The verses two themes share (or one theme carries alone) — the Constellation's pair sheet.
    case pair(PairRequest)
    /// The theme card (description, Gurmukhi words, where the theme concentrates).
    case themeCard(String)
    /// The bani reader's Contents sheet (jump to a pauri/ashtapadi) — routed through the one
    /// sheet host so it can never collide with a deep-linked shabad/hukam.
    case baniContents(BaniContentsRequest)
    /// The bani reader's reading-settings sheet (size, spacing, paper tone, toggles).
    case readingSettings
    /// The Hukamnama from Sri Harmandir Sahib for an Amritsar date (nil = the latest). Never the
    /// Hukam of the day — a separate feature with its own sheet (G3 R6).
    case hukamnama(date: String?)
    var id: String {
        switch self {
        case .shabad(let c, _): return "shabad-\(c)"
        case .hukam: return "hukam"
        case .hukamOfTheDay: return "hukam-today"
        case .trail(let t): return "trail-\(t.id)"
        case .pair(let r): return "pair-\(r.id)"
        case .themeCard(let c): return "theme-card-\(c)"
        case .baniContents(let r): return "contents-\(r.baniId)"
        case .readingSettings: return "reading-settings"
        case .hukamnama(let d): return "hukamnama-\(d ?? "latest")"
        }
    }
    /// The shabad/hukam subset, for ShabadSheet.
    var composition: CompositionPresentation? {
        switch self {
        case .shabad(let c, let l): return .shabad(compId: c, focusLineId: l)
        case .hukam: return .hukam
        case .hukamOfTheDay: return .hukamOfTheDay
        default: return nil
        }
    }
}

/// A verse the Semantic Trail starts (or steps to). Carries verbatim text so the Trail can pin it.
struct TrailStart: Identifiable, Hashable {
    let id: Int            // line id
    let gurmukhi: String
    let translit: String
    let ang: Int
    let compId: Int
}

/// Generic async load state for screen models.
enum LoadState<T: Sendable>: Sendable {
    case idle, loading, loaded(T), empty, failed(String)
}
