import Combine
import CoreGraphics
import Foundation
import Logging

/// File overview:
/// Owns the pick-one-of-a-few list that appears above the caret when Cotabby is not sure which word
/// the writer meant, and the Down-arrow list of alternative continuations behind a ghost suggestion.
///
/// It is a sibling of `EmojiPickerController`, not part of `SuggestionCoordinator`, for the same reason
/// the emoji picker is: a selectable panel with its own key ownership is a separate state machine from
/// ghost-text prediction. The coordinator decides *what* to offer (it runs the typo gate and the
/// engine); this controller decides how the writer navigates and commits it.
///
/// Key flow mirrors the emoji picker. `observe(_:)` gets first look at every keystroke through
/// `InlineCommandCoordinator` and records whether the active tap should swallow it; `decideCaptureKey`
/// returns that decision to the tap. While the list is visible it claims Up, Down, Tab, Return, and
/// Escape (and Left/Right for the horizontal spelling bar). Letters, Space, and Backspace pass through untouched so typing never stalls; the typo gate
/// then refreshes or dismisses the list on the next prediction cycle.
@MainActor
final class CandidateListController: CandidateOfferPresenting, InlineCaptureParticipant {
    private enum Phase: Equatable {
        case idle
        /// Offered but hidden behind a ghost suggestion until the writer presses Down.
        case armed(CandidateOffer)
        case showing(CandidateOffer)
    }

    private struct PendingDecision {
        let keyCode: CGKeyCode
        let consume: Bool
    }

    private enum KeyCode {
        static let returnKey: CGKeyCode = 36
        static let keypadEnter: CGKeyCode = 76
        static let escape: CGKeyCode = 53
        static let left: CGKeyCode = 123
        static let right: CGKeyCode = 124
        static let down: CGKeyCode = 125
        static let up: CGKeyCode = 126
        static let delete: CGKeyCode = 51
        static let forwardDelete: CGKeyCode = 117
        /// Option+1…4 pick a slot directly, left to right.
        static let digits: [CGKeyCode] = [18, 19, 20, 21]
    }

    private let panel: any CandidateListPanelPresenting
    private let focusModel: any SuggestionFocusProviding
    private let inserter: any SuggestionInserting
    private let isWordAcceptKey: (InputMonitorKeyEvent) -> Bool
    private let acceptKeyLabel: () -> String
    private let correctionMemory: PersonalCorrectionMemory
    private let qualityMetricsStore: SuggestionQualityMetricsStore
    /// Closes the list when the writer stops typing and keeps it closed until the next key, the
    /// same clock the word strip goes by.
    private let idle: InlinePanelIdleTimer

    private var phase: Phase = .idle
    private var selectedIndex = 0
    /// Return commits a spelling bar only after the writer moved the highlight; otherwise it closes
    /// the bar and reaches the app, so sending a chat message never turns into a correction.
    private var hasNavigated = false
    /// Keys typed while the bar stood there for one word (see `noteTypedPast`).
    private var keysTypedPast = 0
    private var pendingDecision: PendingDecision?
    /// Counts every key heard, so a pick that is tried again later can tell that the writer has
    /// typed on since (`typeAgainOrGiveUp`).
    private var keysHeard: UInt64 = 0
    /// The key that last picked a choice, until another key is pressed. Held a moment too long
    /// it repeats, and the bar is gone by the first repeat: each one reached the app, where
    /// Option and a digit types a symbol and Tab moves focus. The word strip keeps the same.
    private var heldPickKey: CGKeyCode?
    /// Numbers the keys this bar took, and remembers the one whose key reached the app anyway
    /// (`noteClaimedKeyReachedTheApp`).
    private var claimsMade = 0
    private var keysHeardAtLastClaim: UInt64 = 0
    private var claimWhoseKeyReachedTheApp: Int?
    /// True while an input method is composing. Its Tab, arrows and Return belong to its own
    /// list of candidates, and a pick typed into a composition is refused by the inserter anyway.
    var isComposingIME: () -> Bool = { false }
    /// The Accessibility element of the field the list on screen was opened in: the second of a
    /// field's two names (see `handleFocusSnapshot`).
    private var shownElement: String?
    private var cancellables = Set<AnyCancellable>()
    private var lastCountedOffer: CandidateOffer.Source?

    /// Invoked when the list opens or closes so `InlineCommandCoordinator` can keep the input
    /// monitor's shared capture interception in sync.
    var onCaptureStateChanged: (() -> Void)?
    /// Invoked after a committed choice has been typed, so the suggestion pipeline re-reads the field.
    var onCommitted: (() -> Void)?
    /// Invoked when the writer closes the spelling bar with Escape, which means "leave this word alone".
    var onDismissedByEscape: (() -> Void)?
    /// Records picks and kept words for tuning (see `CorrectionJournal`). Nil in tests.
    var journal: CorrectionJournal?
    /// Told the text a pick leaves before the caret, and whether the pick typed the word's space
    /// itself. The word strip keeps its record of the keys in step with it (the pick's own keys
    /// are hidden from it), and after a typed space keeps a following period or Space from
    /// fighting it.
    ///
    /// It used to be told only when the pick typed a space. A bar answered after the word's own
    /// Space (the usual case) types none, so the strip's record still held the slip while the
    /// field held the fix: the next word was not checked from the keys, and a letter typed
    /// before the next read was dropped from the record when that read settled it.
    ///
    /// `edit`: what the pick deleted and typed, when it replaced letters, so the strip can check
    /// that it landed like its own picks and the automatic fixes. Unchecked, a pick the app never
    /// applied left the strip's record on the fix while the field still held the slip, and a
    /// Tab on the next strip then typed only a space after the slip.
    var onPickTyped: ((_ expectedText: String, _ addedSpace: Bool, _ edit: PickLeftover.Pick?) -> Void)?
    /// Whether the word before the caret is a new one typed in front of other text (`my wrdo|name`),
    /// from the strip's count of keys (`WordPredictionPresenting.isNewWordTyped`). A pick there
    /// ends in a space, so the two words do not run together. Default: never.
    var isNewWordTyped: (_ precedingText: String) -> Bool = { _ in false }
    /// Whether a read of the field lacks keys the writer has typed since (the strip's view,
    /// `WordPredictionController.isBehindTheKeys`). Default: every read is current.
    var isBehindTheKeys: (_ read: String) -> Bool = { _ in false }
    /// The text those keys left, or nil when they do not tell it
    /// (`WordPredictionController.textTheKeysLeft(behind:)`).
    var textTheKeysLeft: (_ read: String) -> String? = { _ in nil }
    /// A pick from the bar that typed nothing, for the training record (`pickMiss`, like the
    /// word strip's).
    var onNote: ((TrainingNote) -> Void)?

    /// How long a pick waits before each further look at the field, until it gives up.
    ///
    /// The bar is offered from the keys the moment a word is finished, so in an app that is
    /// slow to report text it can be up, and Tab pressed on it, before the field shows the
    /// word. Three looks 60 ms apart gave up after 180 ms where such an app takes up to 400:
    /// Tab was taken, the bar closed, and nothing was typed. The waits now reach as far as a
    /// slow app is believed to be behind at all (about 1.2 s, the strip's own allowance). A
    /// pick still stops at the first look that shows the word, so a quick app waits no longer
    /// than before, and at the first key the writer types meanwhile.
    /// Settable so tests need not wait a second for a pick to give up.
    var pickRereadWaits: [TimeInterval] = [0.06, 0.12, 0.25, 0.4, 0.4]

    init(
        panel: any CandidateListPanelPresenting,
        focusModel: any SuggestionFocusProviding,
        inserter: any SuggestionInserting,
        isWordAcceptKey: @escaping (InputMonitorKeyEvent) -> Bool,
        acceptKeyLabel: @escaping () -> String,
        correctionMemory: PersonalCorrectionMemory,
        qualityMetricsStore: SuggestionQualityMetricsStore,
        idle: InlinePanelIdleTimer? = nil
    ) {
        // Built here and not as a default argument: a default is evaluated outside the main actor.
        self.idle = idle ?? InlinePanelIdleTimer()
        self.panel = panel
        self.focusModel = focusModel
        self.inserter = inserter
        self.isWordAcceptKey = isWordAcceptKey
        self.acceptKeyLabel = acceptKeyLabel
        self.correctionMemory = correctionMemory
        self.qualityMetricsStore = qualityMetricsStore
    }

    private var shownSource: CandidateOffer.Source? {
        if case .showing(let offer) = phase { return offer.source }
        return nil
    }

    var isCapturing: Bool {
        if case .showing = phase { return true }
        return false
    }

    var isShowingChoices: Bool { isCapturing }

    func start() {
        panel.onSelectIndex = { [weak self] index in
            guard let self, case .showing(let offer) = self.phase, offer.candidates.indices.contains(index) else { return }
            self.idle.noteActivity()
            self.selectedIndex = index
            self.commitSelection()
        }
        idle.whenRunOut { [weak self] in
            guard let self, self.isCapturing else { return }
            CotabbyLogger.suggestion.debug("Spelling bar closed: left alone too long")
            self.dismissChoices()
        }
        panel.onClickOutside = { [weak self] in
            self?.dismissChoices()
        }
        focusModel.snapshotPublisher
            .sink { [weak self] snapshot in self?.handleFocusSnapshot(snapshot) }
            .store(in: &cancellables)
    }

    func stop() {
        dismissChoices()
        cancellables.removeAll()
    }

    // MARK: - CandidateOfferPresenting

    func presentChoices(_ offer: CandidateOffer) {
        // `idle.hasRunOut`: the spelling gate also runs when no key was pressed (screen text became
        // ready, a setting changed) and would put back the bar that just closed because the writer
        // had stopped. The next key brings it back if the word still needs it.
        guard offer.candidates.count > 1, !idle.hasRunOut else {
            dismissChoices()
            return
        }
        let wasCapturing = isCapturing
        // The same word offered again (a second opinion came in) is as far back as it was.
        if shownSource != offer.source { keysTypedPast = 0 }
        if case .showing(let current) = phase, current.source == offer.source, current.candidates == offer.candidates {
            selectedIndex = min(selectedIndex, offer.candidates.count - 1)
        } else if case .showing(let current) = phase, current.source == offer.source, hasNavigated,
                  current.candidates.indices.contains(selectedIndex),
                  let kept = offer.candidates.firstIndex(of: current.candidates[selectedIndex]) {
            // The same bar with its words in a new order (a second opinion on the word came in).
            // The writer had already moved to a word: the highlight goes with that word. Put
            // back on the first choice it also forgot that they had moved, and the Return that
            // was to pick their word sent the message.
            selectedIndex = kept
        } else {
            selectedIndex = min(max(offer.preferredIndex, 0), offer.candidates.count - 1)
            hasNavigated = false
        }
        phase = .showing(offer)
        let field = focusModel.snapshot.context
        shownElement = field?.focusChangeSequence == offer.focusChangeSequence ? field?.elementIdentifier : nil
        panel.show(offer: offer, selectedIndex: selectedIndex, acceptKeyLabel: acceptKeyLabel())
        countOfferIfNew(offer)
        if !wasCapturing {
            onCaptureStateChanged?()
        }
    }

    func armChoices(_ offer: CandidateOffer) {
        guard offer.candidates.count > 1, !isCapturing else { return }
        phase = .armed(offer)
    }

    func disarmChoices() {
        if case .armed = phase {
            phase = .idle
        }
    }

    func dismissChoices() {
        switch phase {
        case .idle:
            return
        case .armed:
            phase = .idle
        case .showing:
            teardown()
        }
    }

    func flashAutoCorrection(typo: String, correction: String, caretRect: CGRect) {
        guard !isCapturing else { return }
        panel.showFlash(typo: typo, correction: correction, caretRect: caretRect)
    }

    // MARK: - Keystroke observation

    /// Returns whether the list was involved with this key, so the suggestion coordinator stands down.
    @discardableResult
    func observe(_ event: CapturedInputEvent) -> Bool {
        pendingDecision = nil
        keysHeard &+= 1
        if !event.isRepeat {
            heldPickKey = nil
        } else if event.keyCode == heldPickKey {
            record(consume: true, for: event)
            return true
        }
        switch phase {
        case .idle:
            return false
        case .armed(let offer):
            guard event.keyCode == KeyCode.down, ShortcutModifierMask(eventFlags: event.flags).isEmpty, !isComposingIME() else {
                phase = .idle
                return false
            }
            presentChoices(offer)
            hasNavigated = true
            if case .continuation = offer.source {
                qualityMetricsStore.recordAlternatesOpened()
            }
            record(consume: true, for: event)
            return true
        case .showing(let offer):
            return observeWhileShowing(event, offer: offer)
        }
    }

    func decideCaptureKey(_ keyEvent: InputMonitorKeyEvent) -> InputMonitorAcceptTapDecision {
        guard let pending = pendingDecision, pending.keyCode == keyEvent.keyCode else {
            return .notHandled
        }
        pendingDecision = nil
        return pending.consume ? .consume : .passThrough
    }

    private func observeWhileShowing(_ event: CapturedInputEvent, offer: CandidateOffer) -> Bool {
        let modifiers = ShortcutModifierMask(eventFlags: event.flags)
        if Self.belongsToTheApp(keyCode: event.keyCode, modifiers: modifiers) || isComposingIME()
            || Self.deletesTheWord(event, of: offer) {
            teardown()
            return false
        }
        if modifiers == .option, KeyCode.digits.contains(event.keyCode) {
            return commitSlot(for: event, offer: offer)
        }
        if isWordAcceptKey(InputMonitorKeyEvent(keyCode: event.keyCode, flags: event.flags)) {
            return commit(with: event)
        }
        switch event.keyCode {
        case KeyCode.up:
            moveSelection(by: -1, in: offer)
            record(consume: true, for: event)
            return true
        case KeyCode.down:
            moveSelection(by: 1, in: offer)
            record(consume: true, for: event)
            return true
        case KeyCode.returnKey, KeyCode.keypadEnter:
            return handleReturn(event, offer: offer)
        case KeyCode.escape:
            if offer.isSpellingBar { onDismissedByEscape?() }
            teardown()
            record(consume: true, for: event)
            return true
        case KeyCode.left, KeyCode.right:
            return handleHorizontalArrow(event, offer: offer)
        default:
            noteTypedPast(event, offer: offer)
            return false
        }
    }

    /// Takes the bar down once the writer has typed further than a pick can reach back.
    ///
    /// The bar normally goes when the app has told of the next word. On a busy Mac, or in an app that
    /// is slow to tell, that can take longer than two more words, and the bar for the old word then
    /// still took Tab and could do nothing with it. Counted on the keys, so it needs no read.
    private func noteTypedPast(_ event: CapturedInputEvent, offer: CandidateOffer) {
        guard offer.isSpellingBar, event.kind == .textMutation else { return }
        keysTypedPast += 1
        if keysTypedPast >= TypoCorrectionReplacementPlanner.longestRunTypedSince { teardown() }
    }

    /// The writer is deleting the word the bar is about. The bar used to stay until the app
    /// published that key, up to a third of a second in a slow app, and for all that time it
    /// kept the word strip away, offered fixes for letters that were gone, and took a Tab that
    /// could then type nothing. Letters typed on leave the bar up: the word is still being
    /// written and the bar follows it.
    private static func deletesTheWord(_ event: CapturedInputEvent, of offer: CandidateOffer) -> Bool {
        offer.isSpellingBar && (event.keyCode == KeyCode.delete || event.keyCode == KeyCode.forwardDelete)
    }

    /// Keys the bar never takes: any shortcut with Command or Control, and Shift- or Option-arrows,
    /// which select text and jump by word.
    private static func belongsToTheApp(keyCode: CGKeyCode, modifiers: ShortcutModifierMask) -> Bool {
        if modifiers.contains(.command) || modifiers.contains(.control) { return true }
        let isArrow = [KeyCode.up, KeyCode.down, KeyCode.left, KeyCode.right].contains(keyCode)
        return isArrow && (modifiers.contains(.shift) || modifiers.contains(.option))
    }

    /// Only a plain Return picks. Shift+Return is a new line in a chat box, and the bar that took
    /// it chose a word and left the line unbroken, so the writer pressed it twice.
    private func handleReturn(_ event: CapturedInputEvent, offer: CandidateOffer) -> Bool {
        guard ShortcutModifierMask(eventFlags: event.flags).isEmpty, hasNavigated || !offer.isSpellingBar else {
            teardown()
            return false
        }
        return commit(with: event)
    }

    /// The spelling bar is horizontal, so Left/Right move along it; for the vertical list they are caret
    /// movement, which closes it.
    private func handleHorizontalArrow(_ event: CapturedInputEvent, offer: CandidateOffer) -> Bool {
        guard offer.isSpellingBar else {
            teardown()
            return false
        }
        moveSelection(by: event.keyCode == KeyCode.left ? -1 : 1, in: offer)
        record(consume: true, for: event)
        return true
    }

    /// Option+1…4: pick that slot without moving the highlight first.
    private func commitSlot(for event: CapturedInputEvent, offer: CandidateOffer) -> Bool {
        guard let slot = KeyCode.digits.firstIndex(of: event.keyCode), offer.candidates.indices.contains(slot) else {
            return false
        }
        selectedIndex = slot
        return commit(with: event)
    }

    /// A key picks the highlighted choice. The key is taken first, so the pick knows its
    /// number (`claimsMade`) when it is queued.
    private func commit(with event: CapturedInputEvent) -> Bool {
        heldPickKey = event.keyCode
        record(consume: true, for: event)
        commitSelection(takenWithClaim: claimsMade)
        return true
    }

    private func record(consume: Bool, for event: CapturedInputEvent) {
        pendingDecision = PendingDecision(keyCode: event.keyCode, consume: consume)
        guard consume else { return }
        claimsMade &+= 1
        keysHeardAtLastClaim = keysHeard
        lastClaimMovedTheHighlight = [KeyCode.up, KeyCode.down, KeyCode.left, KeyCode.right].contains(event.keyCode)
    }

    /// True when the key this bar last took was an arrow (see `noteClaimedKeyReachedTheApp`).
    private var lastClaimMovedTheHighlight = false

    /// The key monitor saw the key this bar just took go to the app as well: macOS had switched
    /// off the tap that keeps keys back (it does when the main thread was slow to answer it).
    /// A pick queued for that key is dropped. Typed after a Tab the app also acted on, the word
    /// landed in whichever control the Tab moved to. Said for the last key heard only: the same
    /// notice goes to every panel, and this one may not be the panel that took the key.
    ///
    /// An arrow the app acted on as well moved the caret, and nothing here knew: the highlight
    /// had moved too, the bar followed the caret to its new place, and the next Return (armed
    /// by the arrow) was taken for a pick against text that no longer ended in the word. The
    /// message was not sent and nothing was typed. The bar comes down instead, as the word
    /// strip does for an arrow it took in vain.
    func noteClaimedKeyReachedTheApp() {
        guard keysHeardAtLastClaim == keysHeard else { return }
        claimWhoseKeyReachedTheApp = claimsMade
        if lastClaimMovedTheHighlight, case .showing = phase { teardown() }
    }

    /// The list of alternates goes round. The spelling bar stops at its ends: its first slot is the
    /// word as typed, reached with Up or Left, and a second press out of caution went round to the
    /// last fix, which Tab then typed over a word the writer had just chosen to keep.
    private func moveSelection(by delta: Int, in offer: CandidateOffer) {
        let count = offer.candidates.count
        guard count > 0 else { return }
        selectedIndex = offer.isSpellingBar
            ? min(max(selectedIndex + delta, 0), count - 1)
            : (selectedIndex + delta + count) % count
        hasNavigated = true
        panel.setSelectedIndex(selectedIndex)
    }

    // MARK: - Commit

    /// `claim` numbers the key that picked, or is nil for a click on the bar.
    private func commitSelection(takenWithClaim claim: Int? = nil) {
        guard case .showing(let offer) = phase, offer.candidates.indices.contains(selectedIndex) else {
            teardown()
            return
        }
        let choice = offer.candidates[selectedIndex]
        let pickedRunnerUp = selectedIndex > 0
        teardown()
        // Posting synthetic keystrokes from inside the tap callback for the key being handled is what
        // made emoji commits flaky; defer one runloop turn exactly like `EmojiPickerController`.
        // Option+number picks must also wait for Option to be released, or the typed fix arrives as
        // Option+letters (see `ModifierRelease`).
        DispatchQueue.main.async { [weak self] in
            if let self, let claim, self.claimWhoseKeyReachedTheApp == claim {
                var note = TrainingNote(kind: "pickMiss", how: "keyReachedTheApp")
                note.what = "bar"
                note.word = choice
                self.onNote?(note)
                return
            }
            ModifierRelease.perform {
                self?.type(choice: choice, from: offer, pickedRunnerUp: pickedRunnerUp)
            }
        }
    }

    /// The key that picked has been taken from the app by now, so a pick that cannot be typed
    /// is a key that did nothing. The usual reason is not that the word changed: the bar is
    /// offered from the keys the moment a word is finished, and an app that publishes a key 30
    /// to 400 ms late (a chat or browser window) still reads as the text before the last letter.
    /// So the field is read again, a few times, before the pick is given up, and a pick that is
    /// given up is written to the training record. Every try plans against the live text, so a
    /// writer who typed on in the meantime gets nothing typed over their word.
    ///
    /// `miss` is what the record is told if this was the last try: `wordChanged` (the field never
    /// held the word) or `notTyped` (it did, and the keys could not be sent).
    private func typeAgainOrGiveUp(
        choice: String, from offer: CandidateOffer, pickedRunnerUp: Bool, attempt: Int, miss: String = "wordChanged"
    ) {
        guard attempt < pickRereadWaits.count else {
            CotabbyLogger.suggestion.debug("candidate commit skipped: \(miss)")
            var note = TrainingNote(kind: "pickMiss", how: miss)
            note.what = "bar"
            note.word = choice
            onNote?(note)
            return
        }
        let keysHeardAtThePick = keysHeard
        DispatchQueue.main.asyncAfter(deadline: .now() + pickRereadWaits[attempt]) { [weak self] in
            guard let self, case .idle = self.phase else { return }
            // The writer typed on. The field may show the word by now and not yet what they
            // typed after it, and a plan made from that read would delete their new letters.
            guard self.keysHeard == keysHeardAtThePick else {
                var note = TrainingNote(kind: "pickMiss", how: "keyFollowed")
                note.what = "bar"
                note.word = choice
                self.onNote?(note)
                return
            }
            self.focusModel.refreshNow()
            self.type(choice: choice, from: offer, pickedRunnerUp: pickedRunnerUp, attempt: attempt + 1)
        }
    }

    /// The text before the caret a spelling pick counts its Backspaces on, or nil when nobody
    /// can say what it is.
    ///
    /// The bar stays up while the writer types on, and an app that publishes a key 30 to 400 ms
    /// late still reads as the word without the Space typed after it. A plan made from that read
    /// deletes one character too few from the wrong end: three Backspaces for `teh` take the
    /// space and two letters, and `the ` typed after the `t` that is left gives `tthe `. So a
    /// read that is behind the keys is not planned against. The keys say what the field will
    /// hold, and the pick's Backspaces queue behind them, as the word strip's own pick does.
    private func textToPlanAgainst() -> String? {
        let read = focusModel.snapshot.context?.precedingText ?? ""
        guard isBehindTheKeys(read) else { return read }
        return textTheKeysLeft(read)
    }

    private func type(choice: String, from offer: CandidateOffer, pickedRunnerUp: Bool, attempt: Int = 0) {
        if case .continuation = offer.source {
            // With Option still down (a digit pick, held past the wait for its release) the
            // letters would be typed as Option symbols. Nothing typed, the alternates gone: the
            // writer sees that and picks again.
            guard !ModifierRelease.isChangingTypedText, inserter.insert(choice) else { return }
            if pickedRunnerUp {
                qualityMetricsStore.recordAlternatePicked()
            }
            focusModel.refreshNow()
            onCommitted?()
            return
        }
        guard let precedingText = textToPlanAgainst() else {
            typeAgainOrGiveUp(choice: choice, from: offer, pickedRunnerUp: pickedRunnerUp, attempt: attempt, miss: "fieldBehind")
            return
        }
        switch offer.source {
        case .spelling(let typo) where choice == typo:
            keep(typo: typo, offer: offer, precedingText: precedingText)
            return
        case .spelling(let typo):
            let atTheCaret = TypoCorrectionReplacementPlanner.plan(
                precedingText: precedingText,
                expectedTypo: typo,
                correctedWord: choice,
                requiresTrailingSpace: false
            ) ?? TypoCorrectionReplacementPlanner.planForTheGrownWord(
                precedingText: precedingText, expectedTypo: typo, correctedWord: choice
            )
            guard let plan = atTheCaret ?? TypoCorrectionReplacementPlanner.planBehindTheNextWord(
                precedingText: precedingText, expectedTypo: typo, correctedWord: choice
            ) else {
                typeAgainOrGiveUp(choice: choice, from: offer, pickedRunnerUp: pickedRunnerUp, attempt: attempt)
                return
            }
            // A word picked from the list is finished, so a mid-word pick also types the space the
            // writer would otherwise have to add. Not when the plan already ends in the space the
            // writer typed (which may be a non-breaking one), and not in front of text that is
            // already there.
            // Nor when the word ends in a mark that joins it to the next one (`receive/`, `the-`).
            // Nor when the next word is already begun: the space stands behind the picked word.
            let endsInJoiningMark = plan.replacementText.last.map(CurrentWordExtractor.marksThatContinueTheWord.contains) ?? false
            let addsSpace = atTheCaret != nil && plan.replacementText.last?.isWhitespace != true
                && !endsInJoiningMark && spaceIsNeededAfterPick(precedingText)
            let text = addsSpace ? plan.replacementText + " " : plan.replacementText
            // Refused, most often because an edit of Cotabby's own from a moment ago is still
            // landing. The key that picked is gone from the app either way, so the pick is
            // tried again shortly like one whose word could not be found, and written to the
            // record if it still cannot be typed.
            guard inserter.replace(deletingUTF16Count: plan.backspaceCount, with: text) else {
                typeAgainOrGiveUp(choice: choice, from: offer, pickedRunnerUp: pickedRunnerUp, attempt: attempt, miss: "notTyped")
                return
            }
            // The planner only plans runs that take one Backspace per character, so dropping
            // that many characters gives the text the keys leave behind.
            let stem = String(precedingText.dropLast(plan.backspaceCount))
            let edit = PickLeftover.Pick(stem: stem, prefix: String(precedingText.suffix(plan.backspaceCount)), typed: text)
            onPickTyped?(stem + text, addsSpace, edit)
            correctionMemory.recordAccepted(typo: typo, replacement: choice)
            qualityMetricsStore.recordCorrectionAccepted(fromList: true)
            journal?.record(.picked, typed: typo, final: choice, before: Self.textBefore(typo, in: precedingText))
        case .continuation:
            return
        }
        focusModel.refreshNow()
        onCommitted?()
    }

    /// The sentence so far in front of `word`, the last word of `precedingText` (with or without
    /// the space or mark that finished it), for the training record's rule about addresses.
    private static func textBefore(_ word: String, in precedingText: String) -> String {
        guard let range = precedingText.range(of: word, options: .backwards) else { return precedingText }
        return StripUseTracker.sentenceSoFar(String(precedingText[..<range.lowerBound]))
    }

    /// The quoted slot: leave the word alone, finish it with a space if the caret is still inside
    /// it and nothing follows, and stop flagging it.
    private func keep(typo: String, offer: CandidateOffer, precedingText: String) {
        correctionMemory.recordKept(offer.keepKey ?? typo)
        journal?.record(
            .keptAsTyped, typed: typo, final: typo,
            offered: offer.candidates.first { $0 != typo }, before: Self.textBefore(typo, in: precedingText)
        )
        if precedingText.hasSuffix(typo), spaceIsNeededAfterPick(precedingText), inserter.insert(" ") {
            // Like the space a pick types: the Space the writer presses next out of habit is
            // then not a second one.
            onPickTyped?(precedingText + " ", true, nil)
        }
        focusModel.refreshNow()
        onCommitted?()
    }

    /// Whether a pick may type a space after its word (see `CaretLinePosition.nothingFollowsOnLine`).
    /// Read from the same snapshot the pick plans against, so the word and what follows it agree.
    /// Whether a picked or kept word needs a space typed after it: at the end of its line, or as
    /// a new word typed straight in front of another (`my wrdo|name`). Not before a space,
    /// punctuation or a closing mark that is already there (`meet tomorrow.`, `meet tomorrow at`):
    /// a space there reads `tomorrow .` or doubles the one that follows.
    private func spaceIsNeededAfterPick(_ precedingText: String) -> Bool {
        if nothingFollowsTheCaret { return true }
        guard let next = focusModel.snapshot.context?.trailingText.first, next.isLetter || next.isNumber else { return false }
        return isNewWordTyped(precedingText)
    }

    private var nothingFollowsTheCaret: Bool {
        CaretLinePosition.nothingFollowsOnLine(trailingText: focusModel.snapshot.context?.trailingText ?? "")
    }

    // MARK: - Lifecycle

    ///
    /// The answer for the key being heard (`pendingDecision`) stays. A pick takes its key and closes
    /// the list in one go, and this used to forget the key was taken: Tab, Return or Option+digit
    /// on the bar typed the word and went on to the app as well. In a chat box that Return sent the
    /// message, and that Tab moved to the next control. `observe` starts every key with no answer,
    /// so one that nobody asked for cannot pass to a later key.
    private func teardown() {
        let wasCapturing = isCapturing
        phase = .idle
        selectedIndex = 0
        hasNavigated = false
        shownElement = nil
        panel.hide()
        if wasCapturing {
            onCaptureStateChanged?()
        }
    }

    private func countOfferIfNew(_ offer: CandidateOffer) {
        guard case .spelling = offer.source, lastCountedOffer != offer.source else { return }
        lastCountedOffer = offer.source
        qualityMetricsStore.recordCorrectionOffered()
    }

    private func handleFocusSnapshot(_ snapshot: FocusSnapshot) {
        switch phase {
        case .idle:
            return
        case .armed(let offer):
            if snapshot.context?.focusChangeSequence != offer.focusChangeSequence {
                phase = .idle
            }
        case .showing(let offer):
            // The field's number also moves on when the field only changes its frame (a message
            // box that grows a line). The same element under a new number is the same field, and
            // the bar stays on it, as the word strip does (`WordPredictionController.enterField`).
            guard let context = snapshot.context, !context.isSecure,
                  context.focusChangeSequence == offer.focusChangeSequence
                    || (shownElement != nil && context.elementIdentifier == shownElement) else {
                teardown()
                return
            }
            // Most focus updates repeat the caret position; only a move needs the panel placed again.
            guard context.caretRect != offer.caretRect || context.focusChangeSequence != offer.focusChangeSequence else { return }
            var moved = offer
            moved.focusChangeSequence = context.focusChangeSequence
            moved.caretRect = context.caretRect
            phase = .showing(moved)
            panel.show(offer: moved, selectedIndex: selectedIndex, acceptKeyLabel: acceptKeyLabel())
        }
    }
}
