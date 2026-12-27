import Combine
import SwiftUI

// MARK: - Dashboard Layout

/// One configurable dashboard content section (the header is fixed). Declaration
/// order is the default display order.
enum DashboardSection: String, CaseIterable, Identifiable {
    case upNext = "up_next"
    /// Stored as "streak", which older versions on the athlete's other devices know it as.
    case thisWeek = "streak"
    case pinned = "pinned"
    case trends = "trends"
    case tissueLoad = "tissue_load"
    case aiInsight = "ai_insight"

    var id: String { rawValue }
    /// Whether the dashboard and its layout editor have the section at all.
    var isOffered: Bool { self != .tissueLoad || TissueLoad.isShown }
    var displayName: String {
        switch self {
        case .upNext: return "Up Next"
        case .thisWeek: return "This Week"
        case .pinned: return "Pinned"
        case .trends: return "Trends"
        case .tissueLoad: return "Tissue Load"
        case .aiInsight: return "AI Summary"
        }
    }
    var icon: String {
        switch self {
        case .upNext: return "calendar.day.timeline.left"
        case .thisWeek: return "target"
        case .pinned: return "pin"
        case .trends: return "chart.line.uptrend.xyaxis"
        case .tissueLoad: return "figure.strengthtraining.traditional"
        case .aiInsight: return "sparkles"
        }
    }
}

/// A section's slot in the athlete's dashboard layout: position (array order) +
/// visibility.
struct DashboardLayoutItem: Identifiable, Equatable {
    let section: DashboardSection
    var isVisible: Bool

    var id: DashboardSection { section }
}

// MARK: - App Settings

final class AppSettings: ObservableObject {
    @Published var selectedBackend: BackendType {
        didSet { UserDefaults.standard.set(selectedBackend.rawValue, forKey: "selected_backend") }
    }
    /// Route the Apple Intelligence backend through Private Cloud Compute (the
    /// stronger server model) instead of the on-device model.
    @Published var useAppleCloudCompute: Bool {
        didSet { UserDefaults.standard.set(useAppleCloudCompute, forKey: "use_apple_cloud_compute") }
    }
    /// Whether the athlete has explicitly consented to sending workout + health
    /// data to the third-party cloud AI (OpenRouter). Gates the OpenRouter backend:
    /// on-device Apple Intelligence needs no consent, the cloud path does. Persisted
    /// under `cloud_ai_consent`; only the athlete's answer in `CloudAIConsentView` may set it.
    @Published var cloudAIConsent: Bool {
        didSet { UserDefaults.standard.set(cloudAIConsent, forKey: Self.cloudAIConsentKey) }
    }
    static let cloudAIConsentKey = "cloud_ai_consent"
    /// Stored in the Keychain (synchronizable via iCloud Keychain), never in
    /// UserDefaults — a secret shouldn't sit in plaintext or ride the CloudKit store.
    @Published var openRouterAPIKey: String {
        didSet { KeychainStore.set(openRouterAPIKey, for: KeychainStore.openRouterAPIKey) }
    }
    /// The OpenRouter model id (e.g. `deepseek/deepseek-v4-flash`).
    @Published var openRouterModel: String {
        didSet { UserDefaults.standard.set(openRouterModel, forKey: "openrouter_model") }
    }
    /// The OpenRouter model id for the dashboard AI summary.
    @Published var openRouterSummaryModel: String {
        didSet { UserDefaults.standard.set(openRouterSummaryModel, forKey: "openrouter_summary_model") }
    }
    /// The OpenRouter model id the chat's plan mode switches to.
    @Published var openRouterPlanModel: String {
        didSet { UserDefaults.standard.set(openRouterPlanModel, forKey: "openrouter_plan_model") }
    }
    /// Give the coach the `web_search` tool (a nested OpenRouter call with the
    /// `web` plugin, billed per search). Persisted under `openrouter_web_search`.
    @Published var openRouterWebSearch: Bool {
        didSet { UserDefaults.standard.set(openRouterWebSearch, forKey: "openrouter_web_search") }
    }
    /// Active read sources (parallel). Persisted as a CSV under `read_sources`.
    @Published var readSources: Set<DataSource> {
        didSet {
            UserDefaults.standard.set(Self.encode(readSources), forKey: "read_sources")
            // Keep the single metrics source pointing at an enabled read source.
            if !readSources.contains(metricsSource), let fallback = readSources.sorted(by: { $0.rawValue < $1.rawValue }).first {
                metricsSource = fallback
            }
        }
    }
    /// Which single provider supplies performance markers AND wellness signals
    /// (FTP, VO₂max, thresholds, weight, sleep/HRV/rHR). Avoids double-sourcing the
    /// same metrics from both providers. Persisted under `metrics_source`.
    @Published var metricsSource: DataSource {
        didSet { UserDefaults.standard.set(metricsSource.rawValue, forKey: "metrics_source") }
    }
    /// Where planned workouts are written. Persisted under `write_target`.
    @Published var writeTarget: WriteTarget {
        didSet { UserDefaults.standard.set(writeTarget.rawValue, forKey: "write_target") }
    }
    /// Part of the Garmin login, so it rides the synchronizable Keychain alongside
    /// the OAuth tokens rather than device-local UserDefaults.
    @Published var garminEmail: String {
        didSet { KeychainStore.set(garminEmail, for: KeychainStore.garminEmail) }
    }
    /// LM Studio server URL (OpenAI-compatible, must include the `/v1` suffix).
    @Published var lmStudioBaseURL: String {
        didSet { UserDefaults.standard.set(lmStudioBaseURL, forKey: "lmstudio_base_url") }
    }
    /// The model id loaded in LM Studio (shown in its "Local Server" panel).
    @Published var lmStudioModel: String {
        didSet { UserDefaults.standard.set(lmStudioModel, forKey: "lmstudio_model") }
    }
    /// Developer toggle: surface hidden tool calls in the chat and log prompts to
    /// the console. Read live by `CoachBrain.isDebugEnabled`.
    @Published var debugMode: Bool {
        didSet { UserDefaults.standard.set(debugMode, forKey: "debug_mode") }
    }
    /// Developer toggle for the uncalibrated Tissue Load; read through `TissueLoad.isShown`.
    @Published var showsTissueLoad: Bool {
        didSet { UserDefaults.standard.set(showsTissueLoad, forKey: TissueLoad.shownKey) }
    }
    /// Whether the athlete opted into proactive background notifications. Read by
    /// `BackgroundCoordinator` (which runs outside the SwiftUI environment) via
    /// `proactiveNotificationsKey`.
    @Published var proactiveNotifications: Bool {
        didSet { UserDefaults.standard.set(proactiveNotifications, forKey: Self.proactiveNotificationsKey) }
    }
    static let proactiveNotificationsKey = "proactive_notifications"
    /// Whether `WeekPlanner` may fill free days without asking. Off by default: it costs an
    /// AI request a day.
    @Published var fillsFreeDays: Bool {
        didSet { UserDefaults.standard.set(fillsFreeDays, forKey: "fills_free_days") }
    }
    /// Dashboard section order + visibility (`DashboardLayoutView`). Persisted as an
    /// order-preserving CSV under `dashboard_sections`, hidden sections prefixed `-`.
    /// Hiding the AI summary also skips its LLM call (the card is off by default — it
    /// costs a call per load).
    @Published var dashboardLayout: [DashboardLayoutItem] { didSet { saveDashboard() } }
    static let dashboardSectionsKey = "dashboard_sections"
    /// The playful layer: the streak of weeks on plan and the squirrel.
    @Published var gamification: Bool {
        didSet {
            UserDefaults.standard.set(gamification, forKey: Self.gamificationKey)
            AthleteSettingsSync.layoutDidChange(Self.gamificationKey)
        }
    }
    static let gamificationKey = "gamification"
    /// On until the athlete switches it off: a missing value is not `false`.
    static func storedGamification(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: gamificationKey) as? Bool ?? true
    }
    /// The cards of the dashboard's Pinned section, in order — a CSV of `StatCard` ids.
    @Published var pinnedCards: [StatCard] { didSet { saveDashboard() } }
    static let dashboardPinnedKey = "dashboard_pinned"
    /// The phone's tab bar left to right, before More — a CSV of `AppArea` ids.
    @Published var tabBar: [AppArea] {
        didSet {
            UserDefaults.standard.set(tabBar.map(\.rawValue).joined(separator: ","), forKey: Self.tabBarKey)
            AthleteSettingsSync.layoutDidChange(Self.tabBarKey)
        }
    }
    /// The bar as it is shown. A tab the app doesn't offer right now keeps its stored place.
    var shownTabBar: [AppArea] { tabBar.filter(\.isOffered) }
    static let tabBarKey = "tab_bar"
    /// How much of an over-delivered discipline's surplus TSS credits the other
    /// weekly rings (0 = strict per-discipline, 1 = fully fungible). Read by
    /// `BackgroundCoordinator` (outside SwiftUI) via `storedCreditFactor()`.
    @Published var crossTrainingCreditFactor: Double {
        didSet { UserDefaults.standard.set(crossTrainingCreditFactor, forKey: Self.crossTrainingCreditKey) }
    }
    static let crossTrainingCreditKey = "cross_training_credit"
    static let defaultCrossTrainingCredit = 0.5

    /// Derive cycling FTP from the critical-power estimate (`CriticalPowerEstimate.ftp`),
    /// for watches that never compute one. Off by default — it replaces the synced value,
    /// so the athlete opts in. Read by `TrainingDataStore` (outside SwiftUI) via
    /// `estimateFTPFromCPKey`.
    @Published var estimateFTPFromCP: Bool {
        didSet {
            UserDefaults.standard.set(estimateFTPFromCP, forKey: Self.estimateFTPFromCPKey)
            AthleteSettingsSync.didChange(Self.estimateFTPFromCPKey)
        }
    }
    static let estimateFTPFromCPKey = "estimate_ftp_from_cp"

    /// Estimate cycling critical power and W′ from rides (`CriticalPowerEstimate`). No
    /// source reports either, so the switch only decides whether they are shown. Read by
    /// `TrainingDataStore` via `estimateCPFromRidesKey`.
    @Published var estimateCPFromRides: Bool {
        didSet {
            UserDefaults.standard.set(estimateCPFromRides, forKey: Self.estimateCPFromRidesKey)
            AthleteSettingsSync.didChange(Self.estimateCPFromRidesKey)
        }
    }
    static let estimateCPFromRidesKey = "estimate_cp_from_rides"

    /// Reconstruct cycling VO₂max from submaximal rides (`VO2maxEstimate`). Separate
    /// from the FTP switch because the two are independently useful: a watch may report
    /// a VO₂max worth keeping while its FTP is a placeholder, or the reverse.
    @Published var estimateVO2maxFromRides: Bool {
        didSet {
            UserDefaults.standard.set(estimateVO2maxFromRides, forKey: Self.estimateVO2maxFromRidesKey)
            AthleteSettingsSync.didChange(Self.estimateVO2maxFromRidesKey)
        }
    }
    static let estimateVO2maxFromRidesKey = "estimate_vo2max_from_rides"

    /// Derive LTHR from the athlete's max HR plus sustained efforts in their history
    /// (`LTHREstimate`), for watches that never detect one. Off by default; when on it
    /// *replaces* the source's LTHR, which is the point — the stored one is typically
    /// absent or a hand-entered placeholder. Read by `TrainingDataStore` via
    /// `estimateLTHRFromHRMaxKey`.
    @Published var estimateLTHRFromHRMax: Bool {
        didSet {
            UserDefaults.standard.set(estimateLTHRFromHRMax, forKey: Self.estimateLTHRFromHRMaxKey)
            AthleteSettingsSync.didChange(Self.estimateLTHRFromHRMaxKey)
        }
    }
    static let estimateLTHRFromHRMaxKey = "estimate_lthr_from_hrmax"

    /// Reconstruct the **cycling** threshold HR from power-gated rides (`LTHREstimate`
    /// with `Gate.power`). A separate value, not a variant of the running one: cycling
    /// LTHR runs 5–10 bpm lower in the same athlete, and no watch publishes it — Garmin's
    /// is Firstbeat's, detected while running. Read by `TrainingDataStore` via
    /// `estimateCyclingLTHRFromRidesKey`.
    @Published var estimateCyclingLTHRFromRides: Bool {
        didSet {
            UserDefaults.standard.set(estimateCyclingLTHRFromRides,
                                      forKey: Self.estimateCyclingLTHRFromRidesKey)
            AthleteSettingsSync.didChange(Self.estimateCyclingLTHRFromRidesKey)
        }
    }
    static let estimateCyclingLTHRFromRidesKey = "estimate_cycling_lthr_from_rides"

    /// Reconstruct the running threshold pace from ordinary runs (`LTPaceEstimate`),
    /// for watches that report none or a broken one. Off by default; when on it
    /// *replaces* the source's value. Needs max HR and resting HR. Read by
    /// `TrainingDataStore` via `estimateLTPaceFromRunsKey`.
    @Published var estimateLTPaceFromRuns: Bool {
        didSet {
            UserDefaults.standard.set(estimateLTPaceFromRuns, forKey: Self.estimateLTPaceFromRunsKey)
            AthleteSettingsSync.didChange(Self.estimateLTPaceFromRunsKey)
        }
    }
    static let estimateLTPaceFromRunsKey = "estimate_lt_pace_from_runs"

    /// Reconstruct running VO2max from ordinary runs. The same MAS the threshold pace
    /// rests on, read through the ACSM running economy equation — one reconstruction in
    /// two units, so the two can never describe different athletes. Separate from the
    /// pace opt-in because a watch that reports a usable VO2max may still report no
    /// threshold pace, and vice versa.
    @Published var estimateRunningVO2maxFromRuns: Bool {
        didSet {
            UserDefaults.standard.set(estimateRunningVO2maxFromRuns,
                                      forKey: Self.estimateRunningVO2maxFromRunsKey)
            AthleteSettingsSync.didChange(Self.estimateRunningVO2maxFromRunsKey)
        }
    }
    static let estimateRunningVO2maxFromRunsKey = "estimate_running_vo2max_from_runs"

    /// The athlete's own LT speed as a fraction of reconstructed MAS. Unlike the
    /// cycling constant this is a property of the athlete — the two reference athletes
    /// differ by 8.4 %, worth 21 s/km — so it is an input rather than a constant.
    /// 0 means derive it from the resolved LTHR, which is what an athlete who has never
    /// run a threshold test should stay on.
    @Published var ltPaceFractionOfMAS: Double {
        didSet {
            UserDefaults.standard.set(ltPaceFractionOfMAS, forKey: Self.ltPaceFractionOfMASKey)
            AthleteSettingsSync.didChange(Self.ltPaceFractionOfMASKey)
        }
    }
    static let ltPaceFractionOfMASKey = "lt_pace_fraction_of_mas"

    /// Read straight from defaults for `TrainingDataStore`, which resolves thresholds
    /// off the main actor's settings object.
    static var storedLTPaceFraction: Double? {
        let v = UserDefaults.standard.double(forKey: ltPaceFractionOfMASKey)
        return v > 0 ? v : nil
    }

    /// The heart-rate zone model (`HRZones`). `TrainingDataStore` reads it from defaults.
    @Published var hrZones: HRZones {
        didSet {
            guard hrZones != oldValue else { return }
            UserDefaults.standard.set(hrZones.stored, forKey: HRZones.storageKey)
            AthleteSettingsSync.hrZonesDidChange()
        }
    }

    typealias OpenRouterModel = (model: String, reasoningEffort: String)

    /// A curated shortlist of tool-capable OpenRouter model ids, each fixed to the
    /// `reasoning.effort` it always runs at. OpenRouter exposes hundreds; these
    /// are the ones worth defaulting to for the coach.
    static let availableOpenRouterModels: [OpenRouterModel] = [
        ("openrouter/auto", "medium"),
        ("meta/muse-ember-1.1", "xhigh"),
        ("meta/muse-ember", "xhigh"),
        ("mistralai/mistral-5-flash", "medium"),
        ("google/gemini-helium", "medium"),
        ("google/gemini-3.8-flash", "medium"),
        ("openai/gpt-6.1-terra", "high"),
    ]

    /// The dashboard AI summary's models, same pairing; the first entry is the default.
    static let availableSummaryModels: [OpenRouterModel] = [
        ("meta/muse-ember-1.1", "low"),
        ("openrouter/auto", "low")
    ]

    /// The plan mode's default, from `availableOpenRouterModels`.
    static let defaultPlanModel = "openai/gpt-6.1-terra"

    static func openRouterReasoningEffort(for model: String) -> String? {
        availableOpenRouterModels.first { $0.model == model }?.reasoningEffort
    }

    init() {
        openRouterAPIKey = KeychainStore.string(for: KeychainStore.openRouterAPIKey) ?? ""
        let savedBackend = UserDefaults.standard.string(forKey: "selected_backend") ?? ""
        // Default to the privacy-safe on-device backend; cloud AI is an explicit,
        // consented opt-in.
        selectedBackend = BackendType(rawValue: savedBackend) ?? .appleIntelligence
        useAppleCloudCompute = UserDefaults.standard.bool(forKey: "use_apple_cloud_compute")
        cloudAIConsent = UserDefaults.standard.bool(forKey: Self.cloudAIConsentKey)
        openRouterModel = Self.storedOpenRouterModel()
        openRouterSummaryModel = UserDefaults.standard.string(forKey: "openrouter_summary_model") ?? Self.availableSummaryModels[0].model
        openRouterPlanModel = UserDefaults.standard.string(forKey: "openrouter_plan_model") ?? Self.defaultPlanModel
        openRouterWebSearch = UserDefaults.standard.bool(forKey: "openrouter_web_search")
        estimateFTPFromCP = UserDefaults.standard.bool(forKey: Self.estimateFTPFromCPKey)
        estimateCPFromRides = UserDefaults.standard.bool(forKey: Self.estimateCPFromRidesKey)
        estimateVO2maxFromRides = UserDefaults.standard.bool(forKey: Self.estimateVO2maxFromRidesKey)
        estimateLTHRFromHRMax = UserDefaults.standard.bool(forKey: Self.estimateLTHRFromHRMaxKey)
        estimateCyclingLTHRFromRides = UserDefaults.standard.bool(forKey: Self.estimateCyclingLTHRFromRidesKey)
        estimateLTPaceFromRuns = UserDefaults.standard.bool(forKey: Self.estimateLTPaceFromRunsKey)
        estimateRunningVO2maxFromRuns = UserDefaults.standard.bool(forKey: Self.estimateRunningVO2maxFromRunsKey)
        ltPaceFractionOfMAS = UserDefaults.standard.double(forKey: Self.ltPaceFractionOfMASKey)
        hrZones = .current
        readSources = Self.loadReadSources()
        metricsSource = Self.loadMetricsSource()
        writeTarget = Self.loadWriteTarget()
        garminEmail = KeychainStore.string(for: KeychainStore.garminEmail) ?? ""
        lmStudioBaseURL = UserDefaults.standard.string(forKey: "lmstudio_base_url") ?? "http://localhost:1234/v1"
        lmStudioModel = UserDefaults.standard.string(forKey: "lmstudio_model") ?? "local-model"
        debugMode = UserDefaults.standard.bool(forKey: "debug_mode")
        showsTissueLoad = TissueLoad.isShown
        proactiveNotifications = UserDefaults.standard.bool(forKey: Self.proactiveNotificationsKey)
        fillsFreeDays = UserDefaults.standard.bool(forKey: "fills_free_days")
        dashboardLayout = Self.loadDashboardLayout()
        gamification = Self.storedGamification()
        pinnedCards = Self.loadPinnedCards()
        tabBar = Self.loadTabBar()
        crossTrainingCreditFactor = Self.loadCreditFactor()
    }

    /// Re-read the settings another device changed (`AthleteSettingsSync`). Only what
    /// differs is assigned: a setter uploads its value, and one this device never set
    /// must not reach the cloud.
    func reloadAthleteSettings() {
        assign(\.estimateFTPFromCP, UserDefaults.standard.bool(forKey: Self.estimateFTPFromCPKey))
        assign(\.estimateCPFromRides, UserDefaults.standard.bool(forKey: Self.estimateCPFromRidesKey))
        assign(\.estimateVO2maxFromRides, UserDefaults.standard.bool(forKey: Self.estimateVO2maxFromRidesKey))
        assign(\.estimateLTHRFromHRMax, UserDefaults.standard.bool(forKey: Self.estimateLTHRFromHRMaxKey))
        assign(\.estimateCyclingLTHRFromRides, UserDefaults.standard.bool(forKey: Self.estimateCyclingLTHRFromRidesKey))
        assign(\.estimateLTPaceFromRuns, UserDefaults.standard.bool(forKey: Self.estimateLTPaceFromRunsKey))
        assign(\.estimateRunningVO2maxFromRuns, UserDefaults.standard.bool(forKey: Self.estimateRunningVO2maxFromRunsKey))
        assign(\.ltPaceFractionOfMAS, UserDefaults.standard.double(forKey: Self.ltPaceFractionOfMASKey))
        assign(\.hrZones, .current)
    }

    /// Re-read the layouts another device changed (`AthleteSettingsSync`).
    func reloadLayout() {
        // Read before the first is assigned, which saves both.
        let (layout, cards) = (Self.loadDashboardLayout(), Self.loadPinnedCards())
        assign(\.dashboardLayout, layout)
        assign(\.pinnedCards, cards)
        assign(\.gamification, Self.storedGamification())
        assign(\.tabBar, Self.loadTabBar())
    }

    private func assign<T: Equatable>(_ key: ReferenceWritableKeyPath<AppSettings, T>, _ value: T) {
        if self[keyPath: key] != value { self[keyPath: key] = value }
    }

    func togglePin(_ card: StatCard) {
        if pinnedCards.contains(card) { pinnedCards.removeAll { $0 == card } } else { pinnedCards.append(card) }
    }

    /// Whether a dashboard section is currently shown.
    func isVisible(_ section: DashboardSection) -> Bool {
        section.isOffered && dashboardLayout.first { $0.section == section }?.isVisible ?? false
    }

    /// The cross-training credit factor, defaulting to 0.5 when never set (a bare
    /// `double(forKey:)` returns 0, which would silently disable the feature).
    private static func loadCreditFactor() -> Double {
        UserDefaults.standard.object(forKey: crossTrainingCreditKey) as? Double ?? defaultCrossTrainingCredit
    }
    /// Credit factor as seen by non-SwiftUI callers (the background widget refresh).
    static func storedCreditFactor() -> Double { loadCreditFactor() }

    // MARK: - Dashboard-layout persistence

    private static func encode(_ layout: [DashboardLayoutItem]) -> String {
        layout.map { ($0.isVisible ? "" : "-") + $0.section.rawValue }.joined(separator: ",")
    }

    /// Both together: where This Week comes from a layout of an older version, its place is
    /// read from both.
    private func saveDashboard() {
        for (key, value) in [(Self.dashboardSectionsKey, Self.encode(dashboardLayout)),
                             (Self.dashboardPinnedKey, pinnedCards.map(\.id).joined(separator: ","))]
        where UserDefaults.standard.string(forKey: key) != value {
            UserDefaults.standard.set(value, forKey: key)
            AthleteSettingsSync.layoutDidChange(key)
        }
    }

    private static func loadDashboardLayout() -> [DashboardLayoutItem] {
        dashboardLayout(sections: UserDefaults.standard.string(forKey: dashboardSectionsKey),
                        pinned: UserDefaults.standard.string(forKey: dashboardPinnedKey), gamification: storedGamification())
    }

    /// The stored layout. This Week stands for two cards of older versions, the streak and a
    /// pinned Weekly Target: a layout that shows either has it once, where the first one was.
    static func dashboardLayout(sections: String?, pinned: String?, gamification: Bool) -> [DashboardLayoutItem] {
        guard let sections, !sections.isEmpty else {
            // First run: Tissue Load and the AI summary are opt-in.
            return DashboardSection.allCases.map {
                DashboardLayoutItem(section: $0, isVisible: [.upNext, .thisWeek, .pinned, .trends].contains($0))
            }
        }
        var items = sections.split(separator: ",").compactMap { token -> DashboardLayoutItem? in
            let hidden = token.hasPrefix("-")
            return DashboardSection(rawValue: String(hidden ? token.dropFirst() : token)).map { .init(section: $0, isVisible: !hidden) }
        }
        // Sections the app gained after the layout was stored surface at the end; This Week
        // takes its default place instead.
        if !items.contains(where: { $0.section == .thisWeek }) {
            let place = items.firstIndex { $0.section == .upNext }.map { $0 + 1 } ?? 0
            items.insert(DashboardLayoutItem(section: .thisWeek, isVisible: true), at: place)
        }
        let known = Set(items.map(\.section))
        items += DashboardSection.allCases.filter { !known.contains($0) }.map { DashboardLayoutItem(section: $0, isVisible: true) }

        // Never changed, the older versions' pins ended with the Weekly Target.
        let cards = pinned?.split(separator: ",").map(String.init) ?? ["", StatCard.weeklyTarget.id]
        if let target = cards.firstIndex(of: StatCard.weeklyTarget.id),
           let pins = items.firstIndex(where: { $0.section == .pinned && $0.isVisible }),
           let week = items.firstIndex(where: { $0.section == .thisWeek }),
           week > pins || !items[week].isVisible || !gamification {
            items.remove(at: week)
            items.insert(DashboardLayoutItem(section: .thisWeek, isVisible: true),
                         at: pins - (week < pins ? 1 : 0) + (target == 0 ? 0 : 1))
        }
        return items
    }

    private static func loadPinnedCards() -> [StatCard] {
        guard let csv = UserDefaults.standard.string(forKey: dashboardPinnedKey) else { return StatCard.defaultPinned }
        return csv.split(separator: ",").compactMap { StatCard(stored: String($0)) }.filter(\.isPinnable)
    }

    private static func loadTabBar() -> [AppArea] {
        UserDefaults.standard.string(forKey: tabBarKey).map(AppArea.tabBar(stored:)) ?? AppArea.defaultTabBar
    }

    // MARK: - Read-source / write-target persistence

    private static func encode(_ sources: Set<DataSource>) -> String {
        sources.map(\.rawValue).sorted().joined(separator: ",")
    }

    private static func loadReadSources() -> Set<DataSource> {
        if let csv = UserDefaults.standard.string(forKey: "read_sources"), !csv.isEmpty {
            return Set(csv.split(separator: ",").compactMap { DataSource(rawValue: String($0)) })
        }
        // First run after the read/write split: seed from the legacy single source.
        let legacy = UserDefaults.standard.string(forKey: "data_source") ?? ""
        return [DataSource(rawValue: legacy) ?? .appleHealth]
    }

    /// The single metrics provider, clamped to an enabled read source. Defaults to
    /// Garmin when it's enabled (richer metric history), else Apple Health.
    private static func loadMetricsSource() -> DataSource {
        let enabled = loadReadSources()
        if let raw = UserDefaults.standard.string(forKey: "metrics_source"),
           let s = DataSource(rawValue: raw), enabled.contains(s) {
            return s
        }
        if enabled.contains(.garmin) { return .garmin }
        return enabled.sorted(by: { $0.rawValue < $1.rawValue }).first ?? .appleHealth
    }

    private static func loadWriteTarget() -> WriteTarget {
        if let raw = UserDefaults.standard.string(forKey: "write_target"),
           let t = WriteTarget(rawValue: raw), t.isSupportedOnThisPlatform {
            return t
        }
        // Default: keep writing to Garmin if that was the legacy source and it's
        // available; otherwise prefer the Apple Watch where supported.
        let legacy = UserDefaults.standard.string(forKey: "data_source") ?? ""
        if legacy == DataSource.garmin.rawValue { return .garmin }
        return WriteTarget.appleWatch.isSupportedOnThisPlatform ? .appleWatch : .garmin
    }

    /// Read sources as seen by non-SwiftUI callers (background refresh, coordinator).
    static func storedReadSources() -> Set<DataSource> { loadReadSources() }
    /// The metrics provider as seen by non-SwiftUI callers (the sync coordinator).
    static func storedMetricsSource() -> DataSource { loadMetricsSource() }
    /// Write target as seen by non-SwiftUI callers.
    static func storedWriteTarget() -> WriteTarget { loadWriteTarget() }
    /// OpenRouter model id as seen by non-SwiftUI callers (the web_search tool —
    /// read at execute time, so a model change applies without re-registering).
    static func storedOpenRouterModel() -> String {
        UserDefaults.standard.string(forKey: "openrouter_model") ?? availableOpenRouterModels[0].model
    }

    /// The only place that builds a backend for OpenRouter: without the athlete's consent
    /// to cloud AI, or without a key, what it returns sends nothing.
    static func openRouterBackend(displayName: String = BackendType.openRouter.rawValue, model: String, reasoningEffort: String?,
                                  webSearch: Bool = false, timeout: TimeInterval = 180) -> LLMBackend {
        guard UserDefaults.standard.bool(forKey: cloudAIConsentKey) else { return UnavailableBackend(reason: .noConsent) }
        guard let key = KeychainStore.string(for: KeychainStore.openRouterAPIKey), !key.isEmpty else {
            return UnavailableBackend(reason: .noBackend)
        }
        return OpenAICompatibleBackend(
            displayName: displayName,
            baseURL: OpenAICompatibleBackend.openRouterBaseURL,
            apiKey: key,
            extraHeaders: OpenAICompatibleBackend.openRouterHeaders,
            model: model,
            reasoningEffort: reasoningEffort,
            webSearch: webSearch,
            timeout: timeout
        )
    }

    /// Whether the athlete has yet to allow the selected backend to receive their data.
    var needsCloudConsent: Bool { selectedBackend == .openRouter && !cloudAIConsent }

    /// Whether the active backend is consented to and set up, so a question may be sent
    /// for the athlete.
    var canCoachAnswer: Bool {
        switch selectedBackend {
        case .openRouter: !needsCloudConsent && !openRouterAPIKey.isEmpty
        case .appleIntelligence: AppleModelAvailability.isAvailable(cloud: useAppleCloudCompute)
        case .lmStudio: !lmStudioBaseURL.isEmpty && !lmStudioModel.isEmpty
        }
    }

    func makeBackend() -> LLMBackend {
        makeBackend(openRouterModel: openRouterModel, reasoningEffort: Self.openRouterReasoningEffort(for: openRouterModel))
    }

    /// The chat's plan mode backend. nil switches the mode off: only OpenRouter has
    /// a second model to switch to, and it must differ from the chat's own.
    func makePlanBackend() -> LLMBackend? {
        guard selectedBackend == .openRouter, canCoachAnswer, openRouterPlanModel != openRouterModel else { return nil }
        return makeBackend(openRouterModel: openRouterPlanModel, reasoningEffort: Self.openRouterReasoningEffort(for: openRouterPlanModel))
    }

    /// The dashboard AI summary's backend: the active one, on its own model when that's OpenRouter.
    func makeSummaryBackend() -> LLMBackend {
        let effort = Self.availableSummaryModels.first { $0.model == openRouterSummaryModel }?.reasoningEffort
        return makeBackend(openRouterModel: openRouterSummaryModel, reasoningEffort: effort)
    }

    private func makeBackend(openRouterModel model: String, reasoningEffort: String?) -> LLMBackend {
        switch selectedBackend {
        case .openRouter:
            return Self.openRouterBackend(model: model, reasoningEffort: reasoningEffort)
        case .appleIntelligence:
            return AppleFoundationModelBackend(useCloud: useAppleCloudCompute)
        case .lmStudio:
            return OpenAICompatibleBackend(
                displayName: BackendType.lmStudio.rawValue,
                baseURL: lmStudioBaseURL,
                model: lmStudioModel,
                timeout: 300
            )
        }
    }
}
