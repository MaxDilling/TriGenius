import SwiftUI

/// The Tissue Load screen on its own data, for when it isn't opened from the
/// dashboard's card.
struct TissueLoadArea: View {
    @State private var input: TissueCardModel.Input?
    @State private var loaded: Inputs?
    @Environment(CoachRouter.self) private var router

    var body: some View {
        ZStack {
            Color.appBackground.ignoresSafeArea()
            if let input { TissueLoadScreen(input: input, onAskCoach: { router.ask($0) }) }
        }
        .onAppear { load() }
        .onReceive(NotificationCenter.default.publisher(for: .trainingDataDidChange)) { _ in load() }
    }

    /// The forecast moves with the day.
    private struct Inputs: Equatable {
        var revision = TrainingDataStore.shared.revision
        var day = Calendar.current.startOfDay(for: .now)
    }

    private func load() {
        let inputs = Inputs()
        guard loaded != inputs else { return }
        loaded = inputs
        input = TissueCardModel.Input.live(atpPlan: ATPEngine.current())?.input
    }
}
