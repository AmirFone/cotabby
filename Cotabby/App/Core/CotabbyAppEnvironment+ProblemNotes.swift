import AppKit
import Carbon.HIToolbox
import Logging

/// File overview:
/// Builds the problem note (`ProblemNoteController`) and connects its four ways in. Kept out of the
/// environment's initializer, which is a long list of such connections already.
extension CotabbyAppEnvironment {
    /// The app the writer is in. Asked of macOS and not read off the focus snapshot: the notes
    /// matter most in an app Cotabby cannot read, and there the snapshot may name the one before it.
    static func appInFront() -> String? {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    }

    static func makeProblemNotes(
        focusModel: FocusTrackingModel, trainingLog: TrainingLog, strip: WordPredictionController,
        panels: [CandidateListPanelController], disabledReason: @escaping (FocusSnapshot) -> String?
    ) -> ProblemNoteController {
        ProblemNoteController(
            panel: ProblemNotePanelController(),
            version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            moment: { [weak focusModel, weak strip] in
                let snapshot = focusModel?.snapshot ?? .inactive
                return ProblemNote.Moment(
                    snapshot: snapshot,
                    // From the menu bar Cotabby itself is in front; the note is about the app before it.
                    app: appInFront() == Bundle.main.bundleIdentifier
                        ? focusModel?.latestExternalApplication?.bundleIdentifier : appInFront(),
                    shown: panels.flatMap(\.wordsOnScreen),
                    reason: disabledReason(snapshot) ?? strip?.lastHideReason,
                    recent: trainingLog.recentSummary
                )
            },
            save: { if !trainingLog.noteProblem($0) { throw ProblemNoteNotSaved() } }
        )
    }

    static func listen(
        for notes: ProblemNoteController, inputMonitor: InputMonitor, focusModel: FocusTrackingModel,
        panels: [CandidateListPanelController]
    ) {
        for panel in panels {
            panel.onFeedback = { [weak notes] shown in notes?.open(near: NSEvent.mouseLocation, shown: shown) }
        }
        inputMonitor.onClickCount = { [weak notes, weak focusModel] count in
            notes?.noteClick(count: count, at: NSEvent.mouseLocation, scene: .init(
                app: appInFront(), isPanelUp: panels.contains { !$0.wordsOnScreen.isEmpty },
                isSecureField: focusModel?.snapshot.context?.isSecure ?? false
            ))
        }
        // The card has the keyboard while it is up, and what is typed there is not the writer's
        // text: no strip, no fixes, and nothing of it in the training record. Only while it has
        // it: left up behind a click into the text, the card is not what is being typed in.
        let wasProcessing = inputMonitor.shouldProcessEventsProvider
        inputMonitor.shouldProcessEventsProvider = { [weak notes] in notes?.cardHasKeys != true && wasProcessing() }
        guard !AppDelegate.isRunningUnderXCTest else { return }
        notes.shortcut = GlobalHotKey(keyCode: kVK_ANSI_F, modifiers: controlKey | optionKey) { [weak notes, weak focusModel] in
            let caret = focusModel?.snapshot.context?.caretRect
            notes?.open(near: caret.map { CGPoint(x: $0.minX, y: $0.minY) } ?? NSEvent.mouseLocation)
        }
        if notes.shortcut == nil { CotabbyLogger.app.warning("Could not register the feedback shortcut") }
    }
}

extension ProblemNote.Moment {
    /// Nothing is taken from a password field but the fact that it was one.
    init(snapshot: FocusSnapshot, app: String?, shown: [String], reason: String?, recent: RecentActivity.Summary) {
        let context = snapshot.context.flatMap { $0.isSecure ? nil : $0 }
        let status: String
        if case .supported = snapshot.capability { status = reason ?? "" } else { status = snapshot.capability.summary }
        self.init(
            before: context.map { String($0.precedingText.suffix(ProblemNote.mostBefore)) },
            after: context.map { String($0.trailingText.prefix(ProblemNote.mostAfter)) },
            textLength: context?.precedingText.count, app: app, field: context?.role,
            status: status, shown: shown, recent: recent
        )
    }
}
