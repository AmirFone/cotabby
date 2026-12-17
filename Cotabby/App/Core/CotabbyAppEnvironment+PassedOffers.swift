import Foundation

/// File overview:
/// What bringing back a spelling offer the writer typed past (`PassedOffers`) needs to know about
/// the rest of the app. Kept out of `CotabbyAppEnvironment.init`, which builds the object graph and
/// is long enough; this only reads objects that are already there.
extension CotabbyAppEnvironment {
    /// Part of the spelling offers and not of the sentence check whose card it uses, so it follows
    /// the offers' switch. Everything is held weakly: the controller that keeps these closures is
    /// itself kept by the environment.
    static func passedOfferRules(
        settings: SuggestionSettingsModel, focusModel: FocusTrackingModel, coordinator: SuggestionCoordinator,
        strip: WordPredictionController, bar: CandidateListController
    ) -> SentenceCheckController.PassedOfferRules {
        .init(
            isEnabled: { [weak settings, weak focusModel, weak coordinator] in
                guard let settings = settings?.snapshot, settings.suppressCompletionsOnTypo, settings.offerTypoCorrections,
                      let focusModel, let coordinator else { return false }
                return coordinator.currentDisabledReason(focusSnapshot: focusModel.snapshot) == nil
            },
            isStillASlip: { [weak coordinator] in coordinator?.isStillASlip($0) ?? false },
            isBehindTheKeys: { [weak strip] in strip?.isBehindTheKeys($0) ?? false },
            isAnotherPanelUp: { [weak bar] in bar?.isShowingChoices ?? false }
        )
    }
}
