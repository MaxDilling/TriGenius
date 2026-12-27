import Foundation

/// Whether the app shows and uses Tissue Load at all. Off until its model is calibrated;
/// Settings → Developer switches it on. Everything built on the forecasts asks here: they
/// come from `TissueCardModel.Input.live`, which has none while it is off. What an exercise
/// trains, the week's sets per muscle and the `StrengthProfile` don't depend on it.
nonisolated enum TissueLoad {
    static let shownKey = "shows_tissue_load"
    static var isShown: Bool { UserDefaults.standard.bool(forKey: shownKey) }
}
