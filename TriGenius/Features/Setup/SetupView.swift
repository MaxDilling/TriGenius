import HealthKit
import SwiftUI

/// The first launch, step by step, in place of the app: nothing syncs and nothing asks for a
/// permission before `onFinish`, except Apple Health at the end of its own step. Every step
/// is saved when it is left; a setup that was broken off starts over with what it saved.
struct SetupView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var memory: CoachMemory
    let onFinish: () -> Void

    /// Set once the setup was finished, the medical disclaimer in it included (Guideline 1.4.1).
    nonisolated static let doneKey = "medical_disclaimer_accepted"

    private enum Step: Int, CaseIterable { case welcome, disclaimer, sources, training, coach }

    @State private var step = Step.welcome
    @State private var isAskingHealth = false
    @State private var asksConsent = false
    @State private var sports: Set<SportFamily> = []
    @State private var hours: Int?
    @State private var goal = ""

    var body: some View {
        page
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.appBackground)
            .safeAreaBar(edge: .top) { if step != .welcome { progress } }
            .safeAreaBar(edge: .bottom) { continueButton }
            .cloudConsentSheet(isPresented: $asksConsent, settings: settings, onBackendChanged: {})
            .onAppear(perform: readMemory)
            // Another device's answers can arrive over iCloud while this one is being set up.
            .onChange(of: memory.weeklyStructure) { if step.rawValue < Step.training.rawValue { readMemory() } }
    }

    @ViewBuilder private var page: some View {
        switch step {
        case .welcome: welcome
        case .disclaimer: disclaimer
        case .sources: sources
        case .training: training
        case .coach: coach
        }
    }

    // MARK: Chrome

    private var progress: some View {
        HStack(spacing: Theme.Spacing.s) {
            Button { go(-1) } label: {
                Image(systemName: "chevron.left").font(.headline).frame(width: 44, height: 44).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back")
            .disabled(isAskingHealth)
            HStack(spacing: Theme.Spacing.xs) {
                ForEach(Step.allCases.dropFirst(), id: \.self) { other in
                    Capsule().fill(other.rawValue <= step.rawValue ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary)).frame(height: 4)
                }
            }
            .accessibilityHidden(true)
            Color.clear.frame(width: 44, height: 1)
        }
        .frame(maxWidth: 560)
        .padding(.horizontal, Theme.Spacing.s)
    }

    private var continueButton: some View {
        Button(action: leaveStep) {
            Text(buttonTitle).frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .keyboardShortcut(.defaultAction)
        .disabled(isAskingHealth || (step == .training && (sports.isEmpty || hours == nil)))
        .frame(maxWidth: 460)
        .padding(.horizontal, Theme.Spacing.xl)
        .padding(.vertical, Theme.Spacing.m)
    }

    private var buttonTitle: String {
        switch step {
        case .welcome: "Get Started"
        case .disclaimer: "I Understand"
        case .sources, .training: "Continue"
        case .coach: "Start Training"
        }
    }

    private func leaveStep() {
        switch step {
        case .welcome, .disclaimer:
            go(1)
        case .sources:
            guard settings.readSources.contains(.appleHealth), HKHealthStore.isHealthDataAvailable() else { return go(1) }
            isAskingHealth = true
            Task {
                // A refusal is an answer too; the sync reports what it can't read.
                try? await HealthKitService.shared.requestAuthorization()
                isAskingHealth = false
                go(1)
            }
        case .training:
            saveTraining()
            go(1)
        case .coach:
            onFinish()
        }
    }

    private func go(_ offset: Int) {
        guard let next = Step(rawValue: step.rawValue + offset) else { return }
        withAnimation(.snappy) { step = next }
    }

    private func readMemory() {
        sports = memory.weeklyStructure.sports
        hours = memory.weeklyStructure.maxHours
        goal = memory.userProfile.goals.first ?? ""
    }

    private func saveTraining() {
        memory.chooseSports(sports)
        memory.updateWeeklyStructure { $0.maxHours = hours }
        let goal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        memory.updateProfile { $0.goals.replaceEntry($0.goals.first, with: goal.isEmpty ? nil : goal) }
    }

    // MARK: Welcome & disclaimer

    private var welcome: some View {
        textPage {
            HStack(spacing: Theme.Spacing.l) {
                ForEach(SportFamily.triathlon) { family in
                    Image(systemName: family.icon).foregroundStyle(family.color)
                }
            }
            .font(.system(size: 44))
            title("Welcome to TriGenius", "Your training, understood, and a coach who plans with you.")
        } points: {
            point("chart.xyaxis.line", "See where you stand", "Fitness, fatigue and form from your own workouts.")
            point("bubble.left.and.bubble.right.fill", "Ask your coach", "It knows your data, your week and your limits.")
            point("calendar", "Train with a plan", "Workouts go straight to your watch.")
        }
    }

    private var disclaimer: some View {
        textPage {
            Image(systemName: "cross.case").font(.system(size: 56)).foregroundStyle(.tint)
            title("Not a medical device")
        } points: {
            point("checkmark.circle.fill", text: "TriGenius is a training-planning aid. Its coaching, numbers and suggestions are informational only and are not medical advice, diagnosis, or treatment.")
            point("checkmark.circle.fill", text: "It cannot assess injuries or symptoms. For pain, illness, injury, or any health concern, always consult a doctor or another qualified professional.")
            point("checkmark.circle.fill", text: "You are responsible for your own training decisions. Stop and seek help if something feels wrong.")
        }
    }

    private func textPage(@ViewBuilder header: () -> some View, @ViewBuilder points: () -> some View) -> some View {
        ScrollView {
            ZStack {
                Color.clear.containerRelativeFrame(.vertical)
                VStack(spacing: Theme.Spacing.xl) {
                    header()
                    VStack(alignment: .leading, spacing: Theme.Spacing.l, content: points)
                        .frame(maxWidth: 460)
                }
                .padding(.horizontal, Theme.Spacing.xl + Theme.Spacing.s)
                .padding(.vertical, Theme.Spacing.l)
            }
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func title(_ title: String, _ subtitle: String? = nil) -> some View {
        VStack(spacing: Theme.Spacing.s) {
            Text(title).font(.title.bold())
            if let subtitle { Text(subtitle).foregroundStyle(.secondary) }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func point(_ icon: String, _ title: String? = nil, _ detail: String? = nil, text: String? = nil) -> some View {
        HStack(alignment: .top, spacing: Theme.Spacing.l) {
            Image(systemName: icon).font(.title2).foregroundStyle(.tint).frame(width: 36)
            VStack(alignment: .leading, spacing: 2) {
                if let title { Text(title).font(.headline) }
                if let detail = detail ?? text { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Data sources

    private var sources: some View {
        form("Where is your training?", "TriGenius reads your workouts and recovery from here. Choose one or both.") {
            if HKHealthStore.isHealthDataAvailable() {
                Section {
                    choice("Apple Health", "Everything your Apple Watch and other apps save there",
                           icon: DataSource.appleHealth.icon, isOn: settings.readSources.contains(.appleHealth)) { toggle(.appleHealth) }
                    if settings.readSources.contains(.appleHealth) {
                        Label {
                            Text("Apple Health asks next. Turn on every category and choose **All Recorded Data**: with only the past 30 days, your fitness starts out far too low.")
                        } icon: {
                            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Theme.Palette.warning)
                        }
                        .font(.subheadline)
                    }
                }
            }
            Section {
                choice("Garmin", "Your Garmin Connect account",
                       icon: DataSource.garmin.icon, isOn: settings.readSources.contains(.garmin)) { toggle(.garmin) }
                if settings.readSources.contains(.garmin) {
                    GarminLoginSection(settings: settings)
                }
            }
            if settings.readSources.contains(.garmin), WriteTarget.appleWatch.isSupportedOnThisPlatform {
                Section {
                    Picker("Send workouts to", selection: $settings.writeTarget) {
                        ForEach(WriteTarget.allCases) { Text($0.displayName).tag($0) }
                    }
                }
            }
        }
    }

    /// One source always stays on.
    private func toggle(_ source: DataSource) {
        let next = settings.readSources.symmetricDifference([source])
        if !next.isEmpty { withAnimation { settings.readSources = next } }
    }

    // MARK: Training

    private var training: some View {
        form("What do you train?", "Your weekly targets come from this. You can change it at any time.") {
            Section("Your sports") {
                ForEach(SportFamily.selectable) { family in
                    choice(family.displayName, icon: family.icon, color: family.color, isOn: sports.contains(family)) {
                        sports.formSymmetricDifference([family])
                    }
                }
            }
            Section {
                Picker("Time per week", selection: $hours) {
                    if hours == nil { Text("Choose").tag(Int?.none) }
                    ForEach(Set(2...30).union([hours].compactMap { $0 }).sorted(), id: \.self) { Text("\($0) h").tag(Optional($0)) }
                }
            } footer: {
                Text("The most you can train in a normal week, all sports together.")
            }
            Section("Your goal (optional)") {
                TextField("A race, a time, feeling fitter…", text: $goal, axis: .vertical).lineLimit(1...4)
            }
        }
    }

    // MARK: Coach

    private var coach: some View {
        form("Who answers as your coach?", "Everything else in the app works without an AI model.") {
            Section {
                choice("Apple Intelligence", AppleModelAvailability.onDeviceStatus().detail ?? "Free and private: nothing leaves your device",
                       icon: "apple.intelligence", isOn: settings.selectedBackend == .appleIntelligence) {
                    settings.selectedBackend = .appleIntelligence
                }
            }
            Section {
                choice("OpenRouter", "Stronger cloud models with your own API key, paid per use",
                       icon: "cloud", isOn: settings.selectedBackend == .openRouter) {
                    if settings.cloudAIConsent { settings.selectedBackend = .openRouter } else { asksConsent = true }
                }
                if settings.selectedBackend == .openRouter {
                    SecureField("API key", text: $settings.openRouterAPIKey)
                    Link("Create a key at openrouter.ai", destination: URL(string: "https://openrouter.ai/keys")!)
                }
            } footer: {
                Text("You can switch at any time in Settings, AI Model.")
            }
        }
    }

    // MARK: Form parts

    private func form(_ title: String, _ subtitle: String, @ViewBuilder content: () -> some View) -> some View {
        Form {
            Section {
                self.title(title, subtitle).frame(maxWidth: .infinity)
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            content()
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        #if os(iOS)
        .scrollDismissesKeyboard(.interactively)
        #endif
    }

    private func choice(_ title: String, _ detail: String? = nil, icon: String, color: Color = .accentColor,
                        isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Theme.Spacing.l) {
                Image(systemName: icon).font(.title3).foregroundStyle(color).frame(width: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
