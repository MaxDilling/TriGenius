import SwiftUI

/// The Tissue Load screen on its own data, for when it isn't opened from the
/// dashboard's card.
struct TissueLoadArea: View {
    @State private var input: TissueCardModel.Input?
    @Environment(CoachRouter.self) private var router

    var body: some View {
        ZStack {
            Color.appBackground.ignoresSafeArea()
            if let input { TissueLoadScreen(input: input, onAskCoach: { router.ask($0) }) }
        }
        // The forecast moves with the day, so every visit reads it anew.
        .onAppear { load() }
        .onReceive(NotificationCenter.default.publisher(for: .trainingDataDidChange)) { _ in load() }
    }

    private func load() {
        input = TissueCardModel.Input.live(atpPlan: ATPEngine.current()).input
    }
}
