import SwiftUI

/// The tab shell (Nitnem · Reader · Search · Explore · More) + the single shared composition
/// sheet + the fail-closed integrity gate.
struct RootView: View {
    @Environment(AppContainer.self) private var container
    @AppStorage("sggs_appearance") private var appearance = "system"
    @AppStorage(AccentPalette.storageKey) private var accentChoice = AccentPalette.brandDefault.rawValue
    @State private var savedStoreNoticeDismissed = false

    private var palette: AccentPalette { AccentPalette(rawValue: accentChoice) ?? .brandDefault }

    var body: some View {
        @Bindable var c = container
        @Bindable var router = container.router
        Group {
            if let startupError = container.startupError {
                // A missing/unopenable bundled DB is NOT an integrity failure — say what
                // actually happened instead of "integrity check failed" with no detail.
                VStack(spacing: 14) {
                    Image(systemName: "externaldrive.badge.xmark")
                        .font(.largeTitle).foregroundStyle(Ink.negative)
                    Text("Scripture database unavailable").font(.headline)
                    Text(startupError)
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Text("Reinstalling the app restores the bundled corpus.")
                        .font(.caption).foregroundStyle(.tertiary)
                }
                .padding(32)
            } else if container.integrity == nil {
                // Still verifying — do NOT present scripture before the integrity check passes.
                // The launch screen's own logo and background, at the same size and the same
                // screen-centred position, so the launch screen hands over without a jump.
                ZStack {
                    Color("LaunchBackground")
                    Image("LaunchLogo").accessibilityLabel("Gurbani Soul")
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("Verifying scripture integrity…").font(.caption).foregroundStyle(.secondary)
                    }
                    .offset(y: 150)
                }
                .ignoresSafeArea()
            } else if let report = container.integrity, !report.ok {
                IntegrityFailView(report: report, onRetry: {
                    Task { await container.retryIntegrity() }
                })
            } else {
                TabView(selection: $router.selectedTab) {
                    NitnemScreen().hukamnamaMiniPlayer().tabItem { Label("Nitnem", systemImage: "sun.horizon") }.tag(Tab.nitnem)
                    ReaderScreen().hukamnamaMiniPlayer().tabItem { Label("Reader", systemImage: "book") }.tag(Tab.reader)
                    SearchScreen().hukamnamaMiniPlayer().tabItem { Label("Search", systemImage: "magnifyingglass") }.tag(Tab.search)
                    ExploreScreen().hukamnamaMiniPlayer().tabItem { Label("Explore", systemImage: "square.grid.2x2") }.tag(Tab.explore)
                    MoreScreen().hukamnamaMiniPlayer().tabItem { Label("More", systemImage: "ellipsis") }.tag(Tab.more)
                }
                .onAppear {
                    #if DEBUG
                    LaunchClock.mark(.tabsShown)
                    #endif
                    container.sheetHostDidAppear()
                }
                .onDisappear { container.sheetHostDidDisappear() }
                .sheet(item: $c.presentation, onDismiss: { container.flushPendingPresentation() }) { p in
                    switch p {
                    case .shabad, .hukam, .hukamOfTheDay: ShabadSheet(presentation: p.composition ?? .hukam)
                    case .trail(let start): TrailScreen(start: start)
                    case .pair(let request): PairSheet(request: request)
                    case .themeCard(let concept): ThemeCardSheet(concept: concept)
                    case .baniContents(let r): BaniContentsSheet(request: r)
                    case .readingSettings: ReadingSettingsSheet()
                    case .hukamnama(let date): HukamnamaSheet(date: date)
                    }
                }
                .safeAreaInset(edge: .top) {
                    if container.savedStoreDegraded && !savedStoreNoticeDismissed {
                        HStack(spacing: 8) {
                            Image(systemName: "bookmark.slash").foregroundStyle(.secondary)
                            Text(container.modelContainer == nil
                                 ? "Saved verses are unavailable this session."
                                 : container.savedStoreDestroyed
                                 ? "Saved verses from before were lost — the bookmarks store was reset."
                                 : "Saved verses won't persist this session — the bookmarks store couldn't be opened.")
                                .font(.caption)
                            Spacer()
                            Button { savedStoreNoticeDismissed = true } label: {
                                Image(systemName: "xmark").font(.caption2)
                            }
                            .accessibilityLabel("Dismiss notice")
                        }
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(.thinMaterial)
                    }
                }
            }
        }
        #if DEBUG
        .onAppear { LaunchClock.mark(.rootShown) }
        #endif
        .tint(palette.accent)
        .environment(\.palette, palette)
        .preferredColorScheme(appearance == "light" ? .light : appearance == "dark" ? .dark : nil)
    }
}

struct IntegrityFailView: View {
    let report: IntegrityReport?
    /// Re-runs the launch verification (a transient I/O hiccup shouldn't need a reinstall).
    var onRetry: (() -> Void)? = nil
    @State private var retrying = false
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.shield").font(.largeTitle).foregroundStyle(Ink.negative)
            Text("Scripture integrity check failed").font(.headline)
            Text("The app will not display scripture that cannot be verified against the certified corpus.")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let report {
                ForEach(report.checks.filter { !$0.passed }) { c in
                    Text("• \(c.name)").font(.caption).foregroundStyle(Ink.negative)
                }
            }
            if let onRetry {
                Button {
                    retrying = true
                    onRetry()
                } label: {
                    if retrying { ProgressView() } else { Text("Verify again") }
                }
                .buttonStyle(.borderedProminent)
                .disabled(retrying)
            }
            Text("If this keeps failing, reinstall the app.")
                .font(.caption).foregroundStyle(.tertiary)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Ink.canvas.ignoresSafeArea())
    }
}
