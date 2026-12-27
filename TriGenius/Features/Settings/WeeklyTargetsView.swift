import SwiftUI

// MARK: - Sports & weekly targets
//
// Settings → Sports & Targets: the athlete's sports, how the week's training load
// divides across them, and how far surplus in one discipline counts
// toward the others. Writes `WeeklyStructure.sports` and `sportRatio`; every weekly
// target reads both through `WeeklyStructure.effectiveRatio`.
//
// The sliders are seeded from the store in `init` (not `onAppear`, whose timing
// let the page render an all-zero split) and edited as a local draft; the commit
// happens once the drag ends, since each write persists and reloads the dashboard.

struct WeeklyTargetsView: View {
    @ObservedObject var memory: CoachMemory
    @ObservedObject var settings: AppSettings

    @State private var ratio: [SportFamily: Double]

    /// The slider's step, and the least a trained sport gets: dropping one is the switch's job.
    private static let step = 0.05

    init(memory: CoachMemory, settings: AppSettings) {
        _memory = ObservedObject(wrappedValue: memory)
        _settings = ObservedObject(wrappedValue: settings)
        _ratio = State(initialValue: memory.weeklyStructure.effectiveRatio)
    }

    private var sports: Set<SportFamily> { Set(SportFamily.selectable.filter(memory.weeklyStructure.trains)) }

    var body: some View {
        List {
            Section {
                ForEach(SportFamily.selectable) { sportRow($0) }
            } header: {
                Text("Your sports")
            } footer: {
                Text(sportsFooter)
            }

            if memory.weeklyStructure.offersStrength {
                Section { StrengthInPlanCard() }
            }

            if let race = raceWithSwitchedOffSport {
                Section {
                    Label {
                        Text("\(race.name) includes \(race.sports). No weekly targets while switched off.")
                    } icon: {
                        Image(systemName: "flag.checkered").foregroundStyle(Theme.Palette.warning)
                    }
                    .font(.subheadline)
                }
            }

            Section {
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    HStack {
                        Label("Cross-training credit", systemImage: "arrow.triangle.2.circlepath")
                        Spacer()
                        Text(settings.crossTrainingCreditFactor, format: .percent.precision(.fractionLength(0)))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: $settings.crossTrainingCreditFactor, in: 0...1, step: 0.05)
                }
            } footer: {
                Text("Lets surplus in one discipline partly fill the other weekly rings — 0 % keeps each discipline strict, 100 % treats load as fully interchangeable.")
            }
        }
        .onChange(of: memory.weeklyStructure.effectiveRatio) { _, stored in withAnimation { ratio = stored } }
        .navigationTitle("Sports & Targets")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    // MARK: Sports

    private func sportRow(_ family: SportFamily) -> some View {
        let isOn = sports.contains(family)
        return VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Toggle(isOn: Binding(get: { isOn }, set: { setSport(family, on: $0) })) {
                HStack {
                    Label {
                        Text(family.displayName)
                    } icon: {
                        Image(systemName: family.icon).foregroundStyle(family.color).frame(width: 28)
                    }
                    Spacer()
                    if let share = ratio[family] {
                        Text(share, format: .percent.precision(.fractionLength(0)))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            }
            // An empty choice would read as "never asked".
            .disabled(isOn && sports.count == 1)
            if ratio.count > 1, ratio[family] != nil {
                Slider(value: Binding(get: { ratio[family] ?? 0 },
                                      set: { rebalance(family, to: $0) }),
                       in: Self.step...(1 - Self.step * Double(ratio.count - 1)), step: Self.step,
                       onEditingChanged: { editing in if !editing { commit() } })
                    .tint(family.color)
            }
        }
    }

    private var sportsFooter: String {
        if ratio.isEmpty { return "Your coach plans for these sports." }
        let split = ratio.count > 1 ? "; the percentages split the week's load" : ""
        let sets = ratio[.strength] == nil ? "" : " Strength's target counts hard sets."
        return "Your coach plans for these sports. Each \(memory.weeklyStructure.offersStrength ? "endurance " : "")sport gets a weekly target\(split).\(sets) Switched off, a sport keeps its share for later, and its workouts still count toward your fitness."
            + (sports.count == 1 ? " At least one sport stays on." : "")
    }

    private func setSport(_ family: SportFamily, on: Bool) {
        var chosen = sports
        if on { chosen.insert(family) } else { chosen.remove(family) }
        withAnimation {
            memory.chooseSports(chosen)
            ratio = memory.weeklyStructure.effectiveRatio
        }
    }

    /// The next race that needs a sport the athlete has switched off.
    private var raceWithSwitchedOffSport: (name: String, sports: String)? {
        let today = Calendar.current.startOfDay(for: Date())
        for event in TrainingDataStore.shared.atpEvents().filter({ $0.date >= today }).sorted(by: { $0.date < $1.date }) {
            let off = memory.weeklyStructure.switchedOff(in: event.legs)
            if !off.isEmpty {
                return (event.name.isEmpty ? "Your next race" : event.name, off.map(\.coachName).formatted(.list(type: .and)))
            }
        }
        return nil
    }

    // MARK: Split

    /// Set one discipline's share and take the difference out of the others, so they
    /// keep summing to 100 %. Run is the balance wheel: it absorbs the change first,
    /// and only what run can't give (or take) spills to the others
    /// — dialling in swim, then bike, leaves each where the athlete put it.
    private func rebalance(_ family: SportFamily, to value: Double) {
        var delta = value - (ratio[family] ?? 0)
        ratio[family] = value
        for other in Self.absorbers(for: family) {
            guard let current = ratio[other] else { continue }
            let next = max(current - delta, Self.step)
            delta -= current - next
            ratio[other] = next
        }
    }

    /// The other sports in the order they give up (or take on) share.
    private static func absorbers(for family: SportFamily) -> [SportFamily] {
        switch family {
        case .run:  return [.bike, .swim, .strength]
        case .bike: return [.run, .swim, .strength]
        case .swim: return [.run, .bike, .strength]
        default:    return [.run, .bike, .swim]
        }
    }

    private func commit() {
        memory.updateWeeklyStructure { $0.setEffectiveRatio(ratio) }
    }
}
