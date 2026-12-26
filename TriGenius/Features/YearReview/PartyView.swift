#if os(iOS)
import SwiftUI

// MARK: - Party
//
// Two athletes next to each other watch their year together: what will be shared and who is
// nearby, the code both compare, then the same pages in step on both devices.

extension PartySummary {
    /// This athlete's `days` first days of `year`, or the days so far.
    @MainActor
    static func load(name: String, year: Int, days: Int? = nil) -> PartySummary {
        let store = TrainingDataStore.shared, calendar = Calendar.current
        let january = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) ?? .now
        let season = Season(year: year, today: days.flatMap { calendar.date(byAdding: .day, value: $0 - 1, to: january) } ?? .now)
        let items = store.activityListItems(since: season.start), first = store.firstWorkoutDate
        return PartySummary(name: name, volume: SeasonVolume(items, season: season, firstWorkout: first), items: items, season: season,
                            isComplete: season.isCovered(from: first),
                            pace: store.paceCurve(from: season.start, to: season.end.addingTimeInterval(-1)))
    }
}

struct PartyView: View {
    let year: Int
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var session = PartySession()
    @State private var summary: PartySummary?
    @State private var name = ""

    var body: some View {
        Group {
            if case .watching(let comparison) = session.phase {
                PartyStory(session: session, comparison: comparison) { dismiss() }
                    .transition(.opacity)
            } else {
                NavigationStack {
                    content
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.appBackground)
                        .navigationTitle("Watch Together")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Close", systemImage: "xmark") { dismiss() }
                            }
                        }
                }
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.35), value: session.phase)
        .onAppear {
            name = CoachMemory().userProfile.name.flatMap(PartySummary.cleanName) ?? ""
            summary = .load(name: name, year: year)
            session.look()
        }
        .onDisappear { session.close() }
        .onChange(of: scenePhase) {
            // The connection doesn't survive the background; better a clear end than a frozen page.
            guard scenePhase == .background else { return }
            switch session.phase {
            case .lobby, .ended: break
            default: session.stop(.background)
            }
        }
        .sensoryFeedback(.success, trigger: isWatching) { _, isWatching in isWatching }
    }

    private var isWatching: Bool { if case .watching = session.phase { true } else { false } }

    @ViewBuilder private var content: some View {
        switch session.phase {
        case .lobby: lobby
        case .hosting:
            PartyNotice(icon: "dot.radiowaves.left.and.right", title: "Your party is open", isBusy: !session.isDenied,
                        text: session.isDenied ? Self.denied
                            : "On the other device, open the season page in TriGenius, tap \"Watch Together\" and choose \"\(sharedName)\".") {
                if session.isDenied { settingsButton }
                Button("Cancel") { session.restart() }.buttonStyle(.glass)
            }
        case .joining(let host):
            PartyNotice(icon: "person.2.wave.2", title: "Joining \(host)", isBusy: true, text: "This takes a moment.") {
                Button("Cancel") { session.stop(.unreachable); session.restart() }.buttonStyle(.glass)
            }
        case .comparing(let code, let isConfirmed): PartyCodeView(code: code, isConfirmed: isConfirmed, session: session)
        case .ended(let end): ended(end)
        case .watching: EmptyView()
        }
    }

    // MARK: Lobby

    private var sharedName: String { PartySummary.cleanName(name) ?? "" }

    private var shared: PartySummary? {
        guard var summary, !sharedName.isEmpty else { return nil }
        summary.name = sharedName
        return summary
    }

    private var lobby: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                if let summary { PartyShareCard(summary: summary, name: $name) }
                nearby
            }
            .padding(Theme.Spacing.l)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaBar(edge: .bottom) {
            Button { shared.map(session.open) } label: { Text("Open a Party").frame(maxWidth: 420) }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .fontWeight(.semibold)
                .disabled(shared == nil)
                .padding(Theme.Spacing.l)
        }
    }

    private var nearby: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            SectionHeading("Parties Nearby")
            VStack(alignment: .leading, spacing: 0) {
                if session.isDenied {
                    VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                        Text(Self.denied).font(.subheadline).foregroundStyle(.secondary)
                        settingsButton
                    }
                    .padding(Theme.Spacing.l)
                } else if session.offers.isEmpty {
                    HStack(spacing: Theme.Spacing.m) {
                        ProgressView()
                        Text("Looking around. One of you opens a party, the other finds it here. Keep the devices close, with Wi-Fi switched on.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    .padding(Theme.Spacing.l)
                } else {
                    ForEach(session.offers) { offer in
                        if offer != session.offers.first { Divider().padding(.leading, Theme.Spacing.l) }
                        row(offer)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentCard(padding: 0)
        }
    }

    /// A party about other days first shows this athlete's summary of the same ones.
    private func row(_ offer: PartyOffer) -> some View {
        let fits = summary?.year == offer.year && summary?.days == offer.days
        return HStack(spacing: Theme.Spacing.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(offer.name).font(.headline).lineLimit(1)
                Text(fits ? "\(String(offer.year)), the same days as yours" : "About \(PartyShareCard.period(offer.year, offer.days))")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: Theme.Spacing.s)
            if fits {
                Button("Join") { shared.map { session.join(offer, sharing: $0) } }
                    .buttonStyle(.glassProminent).disabled(shared == nil)
            } else {
                Button("Match Days") { withAnimation { summary = .load(name: name, year: offer.year, days: offer.days) } }
                    .buttonStyle(.glass)
            }
        }
        .fontWeight(.semibold)
        .buttonBorderShape(.capsule)
        .padding(Theme.Spacing.l)
    }

    private static let denied = "TriGenius may not use the local network, so the devices can't find each other. Allow \"Local Network\" for TriGenius in Settings."

    private var settingsButton: some View {
        Button("Open Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
            .buttonStyle(.glass)
    }

    // MARK: End

    private func ended(_ end: PartySession.End) -> some View {
        let (icon, title, text) = Self.wording(end)
        return PartyNotice(icon: icon, title: title, isBusy: false, text: text) {
            Button { summary = .load(name: name, year: year); session.restart() } label: { Text("Start Over") }.buttonStyle(.glassProminent)
            Button("Close") { dismiss() }.buttonStyle(.glass)
        }
    }

    private static func wording(_ end: PartySession.End) -> (String, String, String) {
        switch end {
        case .left(let name): ("hand.wave", "\(name) has left", "The party is over, and what \(name) shared is gone from this device.")
        case .lost: ("wifi.slash", "The connection is gone", "The devices lost each other. Bring them closer together and start over. Nothing of the other athlete is left on this device.")
        case .declined: ("person.2.slash", "The other device stopped", "Nothing was shared.")
        case .otherCode: ("lock", "Good that you checked", "Two different codes mean that this wasn't your friend's device. Nothing was shared.")
        case .unreachable: ("wifi.exclamationmark", "No answer", "The party didn't answer. It may be closed or just have started with somebody else.")
        case .background: ("moon.zzz", "The party has ended", "It can't go on while TriGenius is in the background. Nothing of the other athlete is left on this device.")
        case .version(true): ("arrow.down.app", "TriGenius needs an update", "The other device has a newer version of TriGenius. Update it on this one, then try again.")
        case .version(false): ("arrow.down.app", "The other device needs an update", "It has an older version of TriGenius. Update it there, then try again.")
        case .unreadable: ("questionmark.circle", "That didn't make sense", "What the other device sent can't be a year of training, so it isn't shown and was dropped.")
        case .otherDays: ("calendar.badge.exclamationmark", "Two different periods", "The summaries don't cover the same days, so they can't be compared fairly. Start over and match the days.")
        }
    }
}

// MARK: - What is shared

/// Every value of the summary, exactly as it is sent.
private struct PartyShareCard: View {
    let summary: PartySummary
    @Binding var name: String

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                HStack {
                    Text("Name").foregroundStyle(.secondary)
                    TextField("Your name", text: $name)
                        .multilineTextAlignment(.trailing)
                        .fontWeight(.semibold)
                        .textContentType(.givenName)
                        .submitLabel(.done)
                        // What the field shows is what is sent.
                        .onChange(of: name) { if name.count > PartySummary.longestName { name = String(name.prefix(PartySummary.longestName)) } }
                    Image(systemName: "pencil").foregroundStyle(.secondary)
                }
                Divider()
                row("Period", Self.period(summary.year, summary.days))
                row("Training", "\(durationHM(Double(summary.minutes))), \(summary.workouts) \(summary.workouts == 1 ? "workout" : "workouts"), \(summary.trainedDays) \(summary.trainedDays == 1 ? "day" : "days")")
                ForEach(summary.sports) { sport in row(sport.family.displayName, Self.value(sport)) }
                if !summary.runs.isEmpty {
                    row("Fastest", summary.runs.map { "\(PaceCurve.distanceLabel($0.meters)) \(MMSS.elapsed(Double($0.seconds)))" }.joined(separator: "\n"))
                }
                if !summary.isComplete { row("Note", "Records don't reach back to January 1") }
            }
            .font(.subheadline)
            .cardTitle("What You Share")
            .contentCard()
            Text("Sent only once you both have confirmed the same code, straight to the other device. No single workouts, dates, routes or health data, and nothing is kept after the party. While your party is open, devices nearby can see your name and the period.")
                .font(.footnote).foregroundStyle(.secondary)
                .padding(.horizontal, Theme.Spacing.l)
        }
    }

    static func period(_ year: Int, _ days: Int) -> String {
        let calendar = Calendar.current
        let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) ?? .now
        let last = calendar.date(byAdding: .day, value: days - 1, to: start) ?? start
        return (start..<last).formatted(.interval.day().month(.abbreviated).year())
    }

    private static func value(_ sport: PartySummary.Sport) -> String {
        let count = "\(durationHM(Double(sport.minutes))), \(sport.workouts) \(sport.workouts == 1 ? "session" : "sessions")"
        guard let meters = sport.meters else { return count }
        return "\(meters.partyKm), \(count)" + (sport.longestMeters.map { "\nlongest \($0.partyKm)" } ?? "")
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: Theme.Spacing.l)
            Text(value).multilineTextAlignment(.trailing).monospacedDigit()
        }
    }
}

extension Int {
    /// Metres as "37.6 km".
    var partyKm: String { "\((Double(self) / 1000).formatted(.number.precision(.fractionLength(1)))) km" }
}

// MARK: - Code

private struct PartyCodeView: View {
    let code: String
    let isConfirmed: Bool
    let session: PartySession

    var body: some View {
        PartyNotice(icon: "lock.shield", title: "Same code on both?", isBusy: isConfirmed,
                    text: isConfirmed ? "Waiting for the other device."
                        : "Compare it with the other device. When you both confirm, your summaries are shared and the party starts.") {
            if !isConfirmed {
                Button { session.confirm() } label: { Text("Same Code, Share") }.buttonStyle(.glassProminent)
                Button("Different Code") { session.stop(.otherCode) }.buttonStyle(.glass)
            } else {
                Button("Cancel") { session.stop(.declined); session.restart() }.buttonStyle(.glass)
            }
        } detail: {
            Text("\(code.prefix(3))\u{2009}\(code.suffix(3))")
                .font(.system(.largeTitle, design: .rounded, weight: .heavy)).scaleEffect(1.6)
                .monospacedDigit().tracking(3)
                .padding(.vertical, Theme.Spacing.xl)
                .accessibilityLabel(code.map(String.init).joined(separator: " "))
        }
        .sensoryFeedback(.impact, trigger: code, condition: { _, _ in true })
    }
}

/// One calm state of the party: what it is, what to do, at most two ways on.
private struct PartyNotice<Actions: View, Detail: View>: View {
    let icon: String
    let title: String
    let isBusy: Bool
    let text: String
    @ViewBuilder let actions: Actions
    @ViewBuilder let detail: Detail

    init(icon: String, title: String, isBusy: Bool, text: String,
         @ViewBuilder actions: () -> Actions, @ViewBuilder detail: () -> Detail = { EmptyView() }) {
        (self.icon, self.title, self.isBusy, self.text, self.actions, self.detail) = (icon, title, isBusy, text, actions(), detail())
    }

    var body: some View {
        VStack(spacing: Theme.Spacing.l) {
            Spacer()
            Image(systemName: icon).font(.system(.largeTitle, weight: .semibold)).imageScale(.large)
                .foregroundStyle(.tint)
                .symbolEffect(.variableColor.iterative, isActive: isBusy)
            Text(title).font(.title.bold())
            detail
            Text(text).foregroundStyle(.secondary)
            Spacer()
            GlassEffectContainer { VStack(spacing: Theme.Spacing.m) { actions } }
                .buttonSizing(.flexible)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .fontWeight(.semibold)
                .frame(maxWidth: 420)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: false)
        .padding(Theme.Spacing.xl)
        .frame(maxWidth: 560)
    }
}
#endif
