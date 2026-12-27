import SwiftUI

/// Settings → Thresholds & Zones → Heart Rate Zones: the zone model, and the bounds it gives the
/// athlete — which are typed right there for a set of their own.
struct HRZoneSettingsView: View {
    @ObservedObject var settings: AppSettings

    @State private var snapshot = PerformanceSnapshot()
    @State private var drafts = ["", "", "", ""]
    @State private var garmin: GarminCopy?
    @State private var selection: TextSelection?
    @FocusState private var focus: Int?

    private enum GarminCopy: Equatable { case available, loading, failed }

    var body: some View {
        List {
            Section {
                Picker("Zone model", selection: Binding(get: { settings.hrZones.model }, set: choose)) {
                    ForEach(HRZones.Model.allCases) { Text($0.title).tag($0) }
                }
            } footer: {
                Text(settings.hrZones.model.explanation)
            }
            Section {
                if settings.hrZones.model == .manual { manualRows } else { modelRows }
            } header: {
                Text("Your zones")
            } footer: {
                Text("Your whole history follows, except workouts loaded before the app kept their heart rate distribution: reload those under Connections. Training load stays the same, it never depends on these zones.")
            }
        }
        .navigationTitle("Heart Rate Zones")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { focus = nil }
            }
        }
        #endif
        .task {
            reload()
            if await GarminAuth.shared.isAuthenticated { garmin = .available }
        }
        .onReceive(NotificationCenter.default.publisher(for: .trainingDataDidChange)) { _ in reload() }
        .onChange(of: focus) { _, field in
            guard let field else { return commit() }
            let text = drafts[field - 1]
            selection = TextSelection(range: text.startIndex..<text.endIndex)
        }
        .onDisappear { commit() }
    }

    private func choose(_ model: HRZones.Model) {
        focus = nil
        var zones = settings.hrZones
        // A first set of one's own starts from the zones in force.
        if model == .manual, !HRZones.isValid(zones.manualStarts) {
            zones.manualStarts = (bounds(.run) ?? HRZones(model: .maxHR).upperBounds(snapshot: snapshot, family: .run) ?? [])
                .map { Int($0.rounded(.down)) + 1 }
        }
        zones.model = model
        settings.hrZones = zones
        reload()
    }

    // MARK: Zones

    private func bounds(_ family: SportFamily) -> [Double]? {
        ZoneMetric.heartRate.upperBounds(snapshot: snapshot, family: family)
    }

    @ViewBuilder private var modelRows: some View {
        let run = bounds(.run), bike = bounds(.bike)
        if run == nil, bike == nil {
            Text(settings.hrZones.model.missing).foregroundStyle(.secondary)
        } else {
            let split = run != bike
            if split {
                HStack {
                    Spacer()
                    ForEach([SportFamily.run, .bike], id: \.self) { family in
                        Text(family == .run ? "Run" : "Bike").foregroundStyle(family.color).frame(width: 118, alignment: .trailing)
                    }
                }
                .font(.subheadline)
            }
            ForEach(0..<5) { zone in
                HStack {
                    zoneLabel(zone)
                    Spacer()
                    ForEach(split ? [run, bike] : [run], id: \.self) { bounds in
                        Text(bounds.flatMap { ZoneMetric.heartRate.rangeText(zone: zone, bounds: $0) } ?? "—")
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(width: split ? 118 : nil, alignment: .trailing)
                    }
                }
            }
        }
    }

    private func zoneLabel(_ zone: Int) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            Circle().fill(Theme.Palette.zones[zone]).frame(width: 10, height: 10)
            Text("Zone \(zone + 1)")
        }
    }

    @ViewBuilder private var manualRows: some View {
        HStack {
            zoneLabel(0)
            Spacer()
            Text(starts.map { "below \($0[0]) bpm" } ?? "—").foregroundStyle(.secondary).monospacedDigit()
        }
        ForEach(1..<5) { zone in
            HStack {
                zoneLabel(zone)
                Spacer()
                Text("from").foregroundStyle(.secondary)
                TextField("bpm", text: $drafts[zone - 1], selection: focus == zone ? $selection : .constant(nil))
                    .numberPad()
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: 48)
                    .focused($focus, equals: zone)
                    .onSubmit { commit() }
                Text("bpm").foregroundStyle(.secondary)
            }
        }
        if starts == nil {
            Label("Each zone has to begin above the one before. Until then the last valid zones count.",
                  systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(Theme.Palette.warning)
        }
        if let garmin {
            Button { Task { await copyFromGarmin() } } label: {
                HStack {
                    Label("Copy from Garmin", systemImage: "arrow.down.circle")
                    Spacer()
                    if garmin == .loading { ProgressView() }
                }
            }
            .disabled(garmin == .loading)
            if garmin == .failed {
                Text("Garmin returned no heart rate zones.").font(.caption).foregroundStyle(Theme.Palette.warning)
            }
        }
    }

    /// The typed values, nil while they don't rise.
    private var starts: [Int]? {
        let values = drafts.compactMap { Int($0) }
        return HRZones.isValid(values) ? values : nil
    }

    private func commit() {
        guard settings.hrZones.model == .manual, let starts else { return }
        settings.hrZones.manualStarts = starts
    }

    private func copyFromGarmin() async {
        garmin = .loading
        let zones = await GarminService.shared.syncUserSettings().1?["hr_zones"] as? [String: [Int]]
        let floors = (2...5).compactMap { zones?["z\($0)"]?.first }
        guard HRZones.isValid(floors) else { garmin = .failed; return }
        garmin = .available
        drafts = floors.map(String.init)
        commit()
    }

    private func reload() {
        snapshot = TrainingDataStore.shared.latestSnapshot()
        if focus == nil, starts == nil || starts != settings.hrZones.manualStarts {
            let stored = settings.hrZones.manualStarts
            if stored.count == 4 { drafts = stored.map(String.init) }
        }
    }
}

private extension HRZones.Model {
    var explanation: String {
        switch self {
        case .threshold: "Zones 2 to 5 begin at 79, 87, 92 and 99 % of your threshold heart rate, run and bike each on their own."
        case .friel: "Joe Friel's zones. Zones 2 to 5 begin at 85, 90, 95 and 100 % of your threshold heart rate, on the bike at 81, 90, 94 and 100 %. His zones 5a to 5c count as zone 5."
        case .maxHR: "Zones 2 to 5 begin at 60, 70, 80 and 90 % of your max heart rate."
        case .reserve: "Zones 2 to 5 begin at 60, 70, 80 and 90 % of the way from your resting to your max heart rate (Karvonen). Resting is the median of the last 28 days."
        case .manual: "Your own heart rates, the same for every sport."
        }
    }

    var missing: String {
        switch self {
        case .threshold, .friel: "Needs your threshold heart rate. Enter it under Thresholds & Zones."
        case .maxHR: "Needs your max heart rate. Enter it under Thresholds & Zones."
        case .reserve: "Needs your max and resting heart rate."
        case .manual: ""
        }
    }
}
