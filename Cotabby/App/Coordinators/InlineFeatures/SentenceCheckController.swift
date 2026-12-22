import Combine
import CoreGraphics
import Foundation
import Logging

/// File overview:
/// Proofreads each sentence right after the writer finishes it, in up to three stages:
///
/// - **Local, instant** (`LocalSentenceProofreader`): certain fixes (doubled words, punctuation
///   spacing, leftover typos with an unambiguous fix) are applied at once with a brief green flash;
///   likely wrong words are shown on a card with a dotted underline for the writer to review.
/// - **Sentence model, on-device, when installed** (`SentenceModelService`): a small language model
///   rereads the sentence (about 30 to 90 ms) and its answer goes through the same two outcomes.
///   Words it is sure of are typed in place, words it is less sure of go on the review card. It
///   catches what the local rules cannot: misspelled names and terms, and wrong real words.
/// - **Groq, optional**: when a cloud endpoint is selected, the (locally fixed) sentence is then sent
///   for a grammar check and any fix is offered as the same card.
///
/// Word-level correction (`TypoGate`) only sees non-words. Real-word mistakes (`their`/`there`,
/// `form`/`from`), dropped words, and agreement errors need the whole sentence, which is exactly
/// what a fast hosted model can check in about 150 ms. The flow is deliberately quiet:
///
/// 1. `noteTypedText` runs on every prediction cycle that a key of the writer started (the
///    coordinator keeps it away from text nobody just typed). When the text before the caret ends
///    with a finished sentence plus the Space or Return that finished it, a check is scheduled
///    after a short pause so it never fires mid-burst. A line with no closing mark is checked
///    too, as far as it has got, when the writer stops typing in it (`schedulePauseCheck`).
/// 2. The response is shown only if every edit is confident and the field still ends with that exact
///    sentence. Otherwise nothing appears.
/// 3. While the card is up, Tab applies the fix and Escape dismisses it. Any other key dismisses it and
///    reaches the field normally, so the writer is never blocked.
///
/// `CotabbyAppEnvironment` owns one instance. It shares the input monitor's capture slot through
/// `InlineCommandCoordinator` and the rate budget with the autocomplete engine.
@MainActor
final class SentenceCheckController: SentenceFixPresenting, InlineCaptureParticipant {
    private enum Phase {
        case idle
        case waiting(sentence: String, task: Task<Void, Never>)
        case showing(FinishedSentence, corrected: String, focusChangeSequence: UInt64)
        case reviewing(Review)
    }

    /// Stepping through a sentence's unsure words one at a time. `choices[i]` is what flag `i` becomes.
    /// One decided flag of a review: the word, the word before it, and what the writer chose.
    private struct Decision {
        let typed: String
        let previous: String?
        let chosen: String
    }

    private struct Review {
        let finished: FinishedSentence
        let flags: [SentenceFlag]
        let focusChangeSequence: UInt64
        let caretRect: CGRect
        var current = 0
        var choices: [String] = []
        /// What was decided for each flag so far, told to `onReviewChoice` only once the last flag
        /// is decided. A review the writer types away from halfway changes nothing in the text, so
        /// it must not teach anything either: before, the words kept or picked up to that point
        /// were remembered although the sentence stayed as it was.
        var decisions: [Decision] = []
        var selected = 1
        /// When a card that brings a passed offer back went up (`askAboutPassedOffers`), else nil.
        var cameBackAt: UInt64?

        var presentation: SentenceReviewPresentation {
            SentenceReviewPresentation(sentence: finished.sentence, flags: flags, current: current, selectedIndex: selected)
        }
    }

    private enum KeyCode {
        static let left: CGKeyCode = 123
        static let right: CGKeyCode = 124
        static let digits: [CGKeyCode] = [18, 19, 20]
    }

    private struct PendingDecision {
        let keyCode: CGKeyCode
        let consume: Bool
    }

    /// Long enough to skip a sentence the writer is still revising, short enough to land before the
    /// next sentence is well underway.
    static let idleDelayNanoseconds: UInt64 = 600_000_000
    /// How long the writer must have stopped, at the end of a word, before an unfinished line is
    /// looked at. A fix is typed in place of what stands before the caret, so it must not start
    /// while keys are arriving: gaps between this fork's writer's keys inside a line are almost
    /// all under a quarter second, and a pause to think or read is a second or more.
    static let pauseDelayNanoseconds: UInt64 = 700_000_000
    static let minimumEditConfidence = 0.5
    /// How long the writer must have stopped before an offer they typed past is brought back. A
    /// little longer than for the line itself: the strip gives up its place to the card.
    static let passedOfferDelaySeconds = 1.0
    /// A Tab, Escape or Option+number this soon after such a card went up was meant for the strip
    /// that stood there. It picks nothing and stays from the app, where Tab would move the focus and
    /// Option+number would type a symbol.
    static let tabBelongsToTheStripNanoseconds: UInt64 = 350_000_000
    private static let escapeKeyCode: CGKeyCode = 53

    private let panel: any CandidateListPanelPresenting
    private let focusModel: any SuggestionFocusProviding
    private let inserter: any SuggestionInserting
    private let client: OpenAICompatibleAPIClient
    private let configurationProvider: () throws -> OpenAICompatibleEndpointConfiguration
    private let apiKeyProvider: () throws -> String?
    private let rateGovernor: EndpointRateGovernor?
    private let isEnabled: () -> Bool
    private let knownTerms: () -> String?
    private let acceptKeyLabel: () -> String
    private let isWordAcceptKey: (InputMonitorKeyEvent) -> Bool
    private let qualityMetricsStore: SuggestionQualityMetricsStore
    private let localProofread: (FinishedSentence) -> LocalProofreadResult?
    /// The sentence model's verdict on a sentence, already gated into "apply" and "review"; nil
    /// when no model is installed. `async` because the model runs off the main thread.
    private let modelProofread: (@MainActor (FinishedSentence) async -> LocalProofreadResult?)?
    private let isLocalEnabled: () -> Bool
    private let appliesLocalFixes: () -> Bool

    private var phase: Phase = .idle
    /// Identity of the cloud check that is waiting or on the wire, like the suggestion pipeline's
    /// work ids. The check's task keeps running after `phase` has moved on: Swift cancellation is
    /// cooperative, and a request already sent comes back whenever it comes back. A check started
    /// with an older number has been retired (`cancelWaiting`) and may neither show its result nor
    /// write `phase`. Before this, a retired check set `phase` to idle under the review card that
    /// had overtaken it, and the card stayed on screen with no key or click able to close it.
    ///
    /// Invariant: while a check's number is current, `phase` is that check's `.waiting`, because
    /// everything that replaces a waiting phase retires the check first.
    private var cloudCheckID: UInt64 = 0
    private var pendingDecision: PendingDecision?
    private var checkedSentences: Set<String> = []
    private var locallyCheckedSentences: Set<String> = []
    private var modelCheckedSentences: Set<String> = []
    /// The model's check of the sentence that was finished last. A newer sentence cancels it: its
    /// fixes could no longer be typed in place once the writer has moved on.
    private var modelTask: Task<Void, Never>?
    /// Sentences whose local fixes the writer undid; never fixed again in this field.
    private var rejectedSentences: Set<String> = []
    /// Word fixes the writer undid (`typed→fixed`, lowercase). An unfinished line is checked again
    /// each time it has grown, as a longer text every time, so "this sentence was rejected" would
    /// not stop the same fix from being made again three words later.
    private var rejectedWordFixes: Set<String> = []
    /// Words the review card asked about and the writer typed past (the word and the one before
    /// it, lowercase). Asked once: the same card must not come back at every pause in the line.
    private var passedOverFlags: Set<String> = []
    /// The look at an unfinished line that is waiting for the writer to stop.
    private var pauseCheck: Task<Void, Never>?
    private var fixOutcomes = SentenceFixOutcomeTracker()
    private var passedOffers = PassedOffers()
    private var passedOfferTimer: DispatchWorkItem?
    private var checkedFocusChangeSequence: UInt64?

    var onCaptureStateChanged: (() -> Void)?
    /// Lets the suggestion coordinator clear ghost text so Tab has exactly one meaning.
    var onWillShowFix: (() -> Void)?
    var onCommitted: (() -> Void)?

    /// What bringing passed offers back needs to know about the rest of the app. Nil leaves it off.
    struct PassedOfferRules {
        /// Spelling offers are on for the app in front.
        var isEnabled: () -> Bool
        /// Still a misspelling the writer has not chosen to keep.
        var isStillASlip: (String) -> Bool
        /// The read is from before the latest keys, so nothing may be typed over it.
        var isBehindTheKeys: (String) -> Bool = { _ in false }
        var isAnotherPanelUp: () -> Bool = { false }
        /// Told how many words a card that went up asks about, for the training record.
        var onAsked: (Int) -> Void = { _ in }
    }
    var passedOfferRules: PassedOfferRules?
    /// A sentence fix the writer kept (`true`, they typed on) or undid (`false`), with the sentence
    /// before and after it.
    var onLocalFixOutcome: ((_ original: String, _ corrected: String, _ kept: Bool) -> Void)?
    /// One decision on the review card: the flagged word, the word before it, and what the writer
    /// chose (the typed word itself when they kept it). Lets a kept word stop being flagged.
    var onReviewChoice: ((_ typed: String, _ previous: String?, _ chosen: String) -> Void)?

    init(
        panel: any CandidateListPanelPresenting,
        focusModel: any SuggestionFocusProviding,
        inserter: any SuggestionInserting,
        client: OpenAICompatibleAPIClient,
        configurationProvider: @escaping () throws -> OpenAICompatibleEndpointConfiguration,
        apiKeyProvider: @escaping () throws -> String?,
        rateGovernor: EndpointRateGovernor?,
        isEnabled: @escaping () -> Bool,
        knownTerms: @escaping () -> String?,
        acceptKeyLabel: @escaping () -> String,
        isWordAcceptKey: @escaping (InputMonitorKeyEvent) -> Bool,
        qualityMetricsStore: SuggestionQualityMetricsStore,
        localProofread: @escaping (FinishedSentence) -> LocalProofreadResult? = { _ in nil },
        modelProofread: (@MainActor (FinishedSentence) async -> LocalProofreadResult?)? = nil,
        isLocalEnabled: @escaping () -> Bool = { false },
        appliesLocalFixes: @escaping () -> Bool = { false }
    ) {
        self.localProofread = localProofread
        self.modelProofread = modelProofread
        self.isLocalEnabled = isLocalEnabled
        self.appliesLocalFixes = appliesLocalFixes
        self.panel = panel
        self.focusModel = focusModel
        self.inserter = inserter
        self.client = client
        self.configurationProvider = configurationProvider
        self.apiKeyProvider = apiKeyProvider
        self.rateGovernor = rateGovernor
        self.isEnabled = isEnabled
        self.knownTerms = knownTerms
        self.acceptKeyLabel = acceptKeyLabel
        self.isWordAcceptKey = isWordAcceptKey
        self.qualityMetricsStore = qualityMetricsStore
    }

    var isShowingFix: Bool {
        switch phase {
        case .showing, .reviewing: return true
        case .idle, .waiting: return false
        }
    }

    private var shownSentence: (FinishedSentence, UInt64)? {
        switch phase {
        case let .showing(finished, _, sequence): return (finished, sequence)
        case let .reviewing(review): return (review.finished, review.focusChangeSequence)
        case .idle, .waiting: return nil
        }
    }

    var isCapturing: Bool { isShowingFix }

    func start() {
        panel.onSelectIndex = { [weak self] index in
            guard let self else { return }
            if case .reviewing = self.phase {
                self.choose(index)
            } else {
                self.applyFix()
            }
        }
        panel.onClickOutside = { [weak self] in self?.hideCard() }
    }

    func stop() {
        standDown()
    }

    /// Drops whatever is waiting, running, or on screen. Called when Cotabby is switched off, where
    /// a card left up would keep offering a fix the writer just asked not to get.
    func standDown() {
        cancelWaiting()
        pauseCheck?.cancel()
        pauseCheck = nil
        modelTask?.cancel()
        passedOfferTimer?.cancel()
        hideCard()
    }

    // MARK: - Offers the writer typed past

    func noteOffer(typed: String, options: [String], textBefore: String) {
        passedOffers.note(typed: typed, options: options, textBefore: textBefore)
    }

    func noteOfferDismissed(typed: String) {
        passedOffers.settle(typed)
    }

    /// Told of every key by the suggestion coordinator, also of one a panel in front of this card takes
    /// (a pick on the spelling bar): that key is the writer's last, and the wait counts from it.
    func noteKey(_ event: CapturedInputEvent) {
        // The card types again everything from the slip to the caret, so all of it has to be text the
        // writer typed. An `@` can end in a mention chip and a paste in a link, and an app may report
        // either as plain words: typed again as such, the chip or the link is gone.
        if event.kind == .shortcutMutation || event.characters.contains("@") { passedOffers.removeAll() }
        waitForAPause(after: event)
    }

    /// Waits for the writer to stop. Started by the key and not by a read of the field, so it also
    /// works in an app that shows keys so late that the spelling stages never saw the word. A word
    /// taken with the accept key ends a word as much as a typed Space does.
    private func waitForAPause(after event: CapturedInputEvent) {
        passedOfferTimer?.cancel()
        passedOfferTimer = nil
        let endsAWord = event.kind == .textMutation || event.kind == .acceptance
            || isWordAcceptKey(InputMonitorKeyEvent(keyCode: event.keyCode, flags: event.flags))
        guard passedOfferRules != nil, endsAWord else { return }
        let timer = DispatchWorkItem { [weak self] in self?.askAboutPassedOffers() }
        passedOfferTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.passedOfferDelaySeconds, execute: timer)
    }

    /// Puts the slips that were offered a fix and typed past on the review card, all at once. Typing
    /// on closes it like any card, and the same place is not asked about again.
    func askAboutPassedOffers() {
        // Nothing remembered, nothing to read the field for: that read is made on the main thread, and
        // in a slow app it would hold up the next key at every pause.
        guard let rules = passedOfferRules, !passedOffers.isEmpty, rules.isEnabled(), !isShowingFix,
              !rules.isAnotherPanelUp() else { return }
        focusModel.refreshNow()
        guard let context = focusModel.snapshot.context, !context.isSecure, context.selection.length == 0,
              !rules.isBehindTheKeys(context.precedingText),
              let question = passedOffers.question(in: context.precedingText, isStillASlip: rules.isStillASlip) else { return }
        let flags = question.flags.filter { !passedOverFlags.contains(Self.flagKey($0, in: question.line.sentence)) }
        passedOffers.noteAsked(question.flags)
        guard !flags.isEmpty else { return }
        startReview(
            of: question.line, flags: flags, caretRect: context.caretRect, focusChangeSequence: context.focusChangeSequence,
            cameBackAt: DispatchTime.now().uptimeNanoseconds
        )
        rules.onAsked(flags.count)
    }

    // MARK: - Scheduling

    func noteTypedText(_ precedingText: String, caretRect: CGRect, focusChangeSequence: UInt64) {
        if let (finished, sequence) = shownSentence,
           sequence != focusChangeSequence || !precedingText.hasSuffix(finished.sentence + finished.trailingWhitespace) {
            hideCard()
        }
        if checkedFocusChangeSequence != focusChangeSequence {
            checkedFocusChangeSequence = focusChangeSequence
            checkedSentences = []
            locallyCheckedSentences = []
            modelCheckedSentences = []
            rejectedSentences = []
        }
        forgetTurnedDownWords(notIn: precedingText)
        settleLocalFixOutcomes(precedingText)
        forgetCheckedSentences(notIn: precedingText)
        guard let finished = FinishedSentenceExtractor.extract(from: precedingText) else {
            cancelWaiting()
            schedulePauseCheck(precedingText, caretRect: caretRect, focusChangeSequence: focusChangeSequence)
            return
        }
        pauseCheck?.cancel()
        pauseCheck = nil
        if isShowingFix {
            CotabbyLogger.suggestion.debug("Sentence pass skipped: a card is already showing")
        }
        if !isShowingFix, runLocalPass(on: finished, caretRect: caretRect, focusChangeSequence: focusChangeSequence) {
            cancelWaiting()
            return
        }
        // The local pass had nothing (more) to do with this sentence; the model reads it next. When the
        // local pass just typed its fixes, this method runs again for the corrected sentence and the
        // model starts from that.
        startModelPass(on: finished, caretRect: caretRect, focusChangeSequence: focusChangeSequence)
        guard isEnabled() else {
            cancelWaiting()
            return
        }
        guard !checkedSentences.contains(finished.sentence), !isShowingFix else { return }
        if case .waiting(let sentence, _) = phase, sentence == finished.sentence { return }

        cancelWaiting()
        let checkID = cloudCheckID
        let task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.idleDelayNanoseconds)
            guard !Task.isCancelled else { return }
            await self?.check(finished, focusChangeSequence: focusChangeSequence, checkID: checkID)
        }
        phase = .waiting(sentence: finished.sentence, task: task)
    }

    /// What the writer turned down is kept across a field that only got a new number (a message box
    /// that grew a line), and dropped with the words themselves.
    private func forgetTurnedDownWords(notIn precedingText: String) {
        // Nearly always nothing was turned down, and lowercasing a long field on every key is not free.
        guard !rejectedWordFixes.isEmpty || !passedOverFlags.isEmpty else { return }
        let lowered = precedingText.lowercased()
        rejectedWordFixes = rejectedWordFixes.filter { lowered.contains($0.prefix { $0 != "→" }) }
        passedOverFlags = passedOverFlags.filter { lowered.contains($0.drop { $0 != "|" }.dropFirst()) }
    }

    /// A sentence that is no longer in the field (deleted, or the field was cleared after sending)
    /// may be typed again and deserves a fresh check.
    private func forgetCheckedSentences(notIn precedingText: String) {
        // The three sets hold mostly the same sentences, and each search reads the whole field.
        let present = checkedSentences.union(locallyCheckedSentences).union(modelCheckedSentences)
            .filter { precedingText.contains($0) }
        checkedSentences.formIntersection(present)
        locallyCheckedSentences.formIntersection(present)
        modelCheckedSentences.formIntersection(present)
    }

    // MARK: - A line the writer has not ended

    /// Looks at the line so far once the writer has stopped typing for `pauseDelayNanoseconds`
    /// with the caret one space after a word. Every key cancels it (`observe`), and so does the
    /// next text noted here, so it only ever runs in a real pause, on the text that pause left.
    ///
    /// The same two stages as for a finished sentence, in the same order: the local rules, then
    /// the sentence model if the rules had nothing. What they return is cut down first
    /// (`usable`), and the cloud check is left out: it is for whole sentences.
    private func schedulePauseCheck(_ precedingText: String, caretRect: CGRect, focusChangeSequence: UInt64) {
        pauseCheck?.cancel()
        pauseCheck = nil
        guard isLocalEnabled(), !isShowingFix,
              let line = FinishedSentenceExtractor.extractUnfinished(from: precedingText),
              !rejectedSentences.contains(line.sentence),
              !locallyCheckedSentences.contains(line.sentence) || !modelCheckedSentences.contains(line.sentence) else { return }
        pauseCheck = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.pauseDelayNanoseconds)
            guard let self, !Task.isCancelled else { return }
            self.pauseCheck = nil
            self.focusModel.refreshNow()
            guard !self.isShowingFix, self.isStillCurrent(line, focusChangeSequence: focusChangeSequence) else { return }
            let caret = self.focusModel.snapshot.context?.caretRect ?? caretRect
            CotabbyLogger.suggestion.debug("Sentence pass: looking at an unfinished line of \(line.sentence.count) characters")
            if self.runLocalPass(on: line, caretRect: caret, focusChangeSequence: focusChangeSequence) { return }
            self.startModelPass(on: line, caretRect: caret, focusChangeSequence: focusChangeSequence)
        }
    }

    /// What a stage's verdict comes to for this line: unchanged for a finished sentence, without
    /// the last word for an unfinished one, and in both cases without anything the writer has
    /// already turned down in this field. Nil when nothing is left.
    private func usable(_ result: LocalProofreadResult?, for finished: FinishedSentence) -> LocalProofreadResult? {
        guard var result = finished.isUnfinished ? result?.leavingTheLastWordAlone : result else { return nil }
        let undone = SentenceFixOutcomeTracker.wordChanges(original: result.original, corrected: result.autoCorrected)
            .contains { rejectedWordFixes.contains(Self.fixKey(typed: $0.typed, fixed: $0.fixed)) }
        guard !undone else { return nil }
        let flags = result.flags.filter { !passedOverFlags.contains(Self.flagKey($0, in: result.autoCorrected)) }
        if flags.count != result.flags.count {
            result = LocalProofreadResult(original: result.original, autoCorrected: result.autoCorrected, flags: flags)
        }
        return result.hasAutoFixes || result.hasSuggestions ? result : nil
    }

    private static func fixKey(typed: String, fixed: String) -> String {
        "\(typed.lowercased())→\(fixed.lowercased())"
    }

    /// The word before the flagged one and the word itself: the same word after another word is
    /// another question.
    private static func flagKey(_ flag: SentenceFlag, in sentence: String) -> String {
        let previous = WordToken.tokens(in: sentence).last { $0.range.upperBound <= flag.range.lowerBound }?.text ?? ""
        return "\(previous.lowercased())|\(flag.typed.lowercased())"
    }

    // MARK: - Local pass

    /// Runs the on-device pass once per sentence. Returns true when it acted (applied fixes or showed
    /// a card), in which case the cloud check waits for the corrected sentence.
    private func runLocalPass(on finished: FinishedSentence, caretRect: CGRect, focusChangeSequence: UInt64) -> Bool {
        guard isLocalEnabled(),
              !rejectedSentences.contains(finished.sentence),
              locallyCheckedSentences.insert(finished.sentence).inserted else { return false }
        guard let result = usable(localProofread(finished), for: finished) else {
            CotabbyLogger.suggestion.debug("Sentence pass: nothing to fix in \(finished.sentence.count)-character sentence")
            return false
        }
        CotabbyLogger.suggestion.debug(
            "Sentence pass: \(result.hasAutoFixes ? "auto-fixes" : "no auto-fixes"), \(result.flags.count) word(s) to review"
        )
        return act(on: result, for: finished, caretRect: caretRect, focusChangeSequence: focusChangeSequence)
    }

    /// Carries out one stage's verdict: certain fixes are typed in place (when automatic fixing is
    /// on) and flashed, unsure words open the review card. Shared by the local pass and the sentence
    /// model so a fix is applied, confirmed, and undone the same way whichever stage found it.
    /// Returns true when something was shown or queued to be typed.
    private func act(
        on result: LocalProofreadResult,
        for finished: FinishedSentence,
        caretRect: CGRect,
        focusChangeSequence: UInt64
    ) -> Bool {
        guard result.hasAutoFixes, appliesLocalFixes() else {
            if result.hasAutoFixes {
                // Automatic fixing is off: the certain fixes are offered too, as one card.
                showCard(
                    for: finished,
                    corrected: result.suggested,
                    asSuggestions: true,
                    caretRect: caretRect,
                    focusChangeSequence: focusChangeSequence
                )
            } else {
                startReview(of: finished, flags: result.flags, caretRect: caretRect, focusChangeSequence: focusChangeSequence)
            }
            return true
        }
        let precedingText = focusModel.snapshot.context?.precedingText ?? ""
        guard SentenceRewritePlanner.plan(
            precedingText: precedingText,
            finished: finished,
            corrected: result.autoCorrected
        ) != nil else {
            return false
        }
        let corrected = FinishedSentence(
            sentence: result.autoCorrected,
            trailingWhitespace: finished.trailingWhitespace,
            precedingContext: finished.precedingContext,
            isUnfinished: finished.isUnfinished
        )
        // The local rules have nothing to add to a sentence either stage just corrected.
        locallyCheckedSentences.insert(result.autoCorrected)
        // Deferred one turn, like every synthetic edit issued from inside a keystroke's handling.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // Re-plan against a fresh read: if the writer typed on, the plan no longer matches and nothing changes.
            self.focusModel.refreshNow()
            guard let livePrecedingText = self.focusModel.snapshot.context?.precedingText,
                  let plan = SentenceRewritePlanner.plan(
                      precedingText: livePrecedingText,
                      finished: finished,
                      corrected: result.autoCorrected
                  ),
                  self.inserter.replace(deletingUTF16Count: plan.backspaceCount, with: plan.replacementText) else {
                return
            }
            self.qualityMetricsStore.recordSentenceFixAccepted()
            self.fixOutcomes.noteApplied(original: finished.sentence, corrected: result.autoCorrected)
            self.focusModel.refreshNow()
            if result.hasSuggestions {
                self.startReview(
                    of: corrected,
                    flags: result.flags,
                    caretRect: self.focusModel.snapshot.context?.caretRect ?? caretRect,
                    focusChangeSequence: focusChangeSequence
                )
            } else {
                self.panel.showSentenceFlash(
                    segments: SentenceWordDiff.segments(original: finished.sentence, corrected: result.autoCorrected),
                    caretRect: self.focusModel.snapshot.context?.caretRect ?? caretRect
                )
            }
            self.onCommitted?()
        }
        return true
    }

    // MARK: - Sentence model

    /// Asks the sentence model about a sentence once, without waiting for a typing pause: its fixes
    /// are typed in place, which only works while the caret still sits right after the sentence.
    /// The answer is dropped when the writer has typed on, switched fields, or a card is showing.
    private func startModelPass(on finished: FinishedSentence, caretRect: CGRect, focusChangeSequence: UInt64) {
        guard let modelProofread, isLocalEnabled(), !isShowingFix,
              !rejectedSentences.contains(finished.sentence),
              modelCheckedSentences.insert(finished.sentence).inserted else { return }
        modelTask?.cancel()
        let started = DispatchTime.now().uptimeNanoseconds
        // `Task` starts work that can wait (`await`) without blocking the main thread; it inherits
        // this class's main-actor isolation, so everything after the `await` is back on the main thread.
        modelTask = Task { [weak self] in
            let answer = await modelProofread(finished)
            let milliseconds = (DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
            guard let self, !Task.isCancelled else { return }
            guard let result = self.usable(answer, for: finished) else {
                CotabbyLogger.suggestion.debug("Sentence model: nothing to fix (\(milliseconds) ms)")
                return
            }
            self.focusModel.refreshNow()
            guard !self.isShowingFix, self.isStillCurrent(finished, focusChangeSequence: focusChangeSequence) else {
                CotabbyLogger.suggestion.debug("Sentence model: answer came after the writer moved on (\(milliseconds) ms)")
                return
            }
            let verdict = result.hasAutoFixes ? "fixes to type" : "no certain fixes"
            CotabbyLogger.suggestion.debug(
                "Sentence model: \(verdict), \(result.flags.count) word(s) to review (\(milliseconds) ms)"
            )
            // The model does not reread its own answer. (It does read what the local pass corrected:
            // that pass cannot see a misspelled name or a wrong real word.)
            self.modelCheckedSentences.insert(result.autoCorrected)
            _ = self.act(
                on: result,
                for: finished,
                caretRect: self.focusModel.snapshot.context?.caretRect ?? caretRect,
                focusChangeSequence: focusChangeSequence
            )
        }
    }

    /// An undone local fix (the original sentence is back, e.g. after Cmd+Z) must not be applied
    /// again, or the writer could never undo it; its spelling changes teach the history either way.
    private func settleLocalFixOutcomes(_ precedingText: String) {
        for outcome in fixOutcomes.observe(precedingText) {
            switch outcome {
            case let .confirmed(original, corrected):
                onLocalFixOutcome?(original, corrected, true)
            case let .reverted(original, corrected):
                rejectedSentences.insert(original)
                SentenceFixOutcomeTracker.wordChanges(original: original, corrected: corrected)
                    .forEach { rejectedWordFixes.insert(Self.fixKey(typed: $0.typed, fixed: $0.fixed)) }
                qualityMetricsStore.recordCorrectionReverted()
                onLocalFixOutcome?(original, corrected, false)
                CotabbyLogger.suggestion.debug("Sentence pass: fixes undone, leaving the sentence as written")
            }
        }
    }

    // MARK: - Review

    private func startReview(
        of finished: FinishedSentence, flags: [SentenceFlag], caretRect: CGRect, focusChangeSequence: UInt64, cameBackAt: UInt64? = nil
    ) {
        guard !flags.isEmpty else { return }
        // This card takes the sentence over from a cloud check that is still in its pause.
        cancelWaiting()
        onWillShowFix?()
        var review = Review(finished: finished, flags: flags, focusChangeSequence: focusChangeSequence, caretRect: caretRect)
        review.cameBackAt = cameBackAt
        phase = .reviewing(review)
        panel.showSentenceReview(review.presentation, caretRect: caretRect, acceptKeyLabel: acceptKeyLabel())
        qualityMetricsStore.recordSentenceFixOffered()
        onCaptureStateChanged?()
    }

    /// Keys while reviewing: Tab takes the highlighted option, Left/Right (no modifier held) move,
    /// Option-1/2/3 pick, Escape keeps the typed word. Each decision moves to the next word;
    /// anything else closes the card and leaves the sentence as it is.
    ///
    /// A card that came back by itself takes no arrows: nobody opened it, and the writer who stops
    /// to think is as likely to walk back along the line, where a key that moves a highlight
    /// instead of the caret looks like a broken keyboard.
    private func observeReview(_ event: CapturedInputEvent, review: Review) -> Bool {
        let optionCount = review.flags[review.current].options.count + 1
        let modifiers = ShortcutModifierMask(eventFlags: event.flags)
        let wasForTheStrip = review.cameBackAt.map {
            DispatchTime.now().uptimeNanoseconds &- $0 < Self.tabBelongsToTheStripNanoseconds
        } ?? false
        if modifiers == .option, let slot = KeyCode.digits.firstIndex(of: event.keyCode), slot < optionCount {
            if !wasForTheStrip { choose(slot) }
        } else if isWordAcceptKey(InputMonitorKeyEvent(keyCode: event.keyCode, flags: event.flags)) {
            if !wasForTheStrip { choose(review.selected) }
        } else if event.keyCode == Self.escapeKeyCode {
            if !wasForTheStrip { choose(0) }
        } else if review.cameBackAt == nil, modifiers.isEmpty, event.keyCode == KeyCode.left || event.keyCode == KeyCode.right {
            // Only a bare arrow moves the highlight. With Shift, Option, Command or Control held it
            // is the writer selecting or jumping in their own text, so it falls through to "any
            // other key": the card closes and the field gets the key.
            var moved = review
            moved.selected = (review.selected + (event.keyCode == KeyCode.left ? -1 : 1) + optionCount) % optionCount
            phase = .reviewing(moved)
            panel.showSentenceReview(moved.presentation, caretRect: moved.caretRect, acceptKeyLabel: acceptKeyLabel())
        } else {
            hideCard()
            return false
        }
        pendingDecision = PendingDecision(keyCode: event.keyCode, consume: true)
        return true
    }

    /// Records option `index` for the current word (0 keeps what was typed) and moves on, applying
    /// the whole sentence once the last word is decided.
    private func choose(_ index: Int) {
        guard case .reviewing(var review) = phase else { return }
        let flag = review.flags[review.current]
        let options = [flag.typed] + flag.options
        let chosen = options[min(max(index, 0), options.count - 1)]
        review.choices.append(chosen)
        let previous = WordToken.tokens(in: review.finished.sentence)
            .last { $0.range.upperBound <= flag.range.lowerBound }?.text
        review.decisions.append(Decision(typed: flag.typed, previous: previous, chosen: chosen))
        review.current += 1
        review.selected = 1
        guard review.current == review.flags.count else {
            phase = .reviewing(review)
            panel.showSentenceReview(review.presentation, caretRect: review.caretRect, acceptKeyLabel: acceptKeyLabel())
            return
        }
        review.decisions.forEach { onReviewChoice?($0.typed, $0.previous, $0.chosen) }
        if review.cameBackAt != nil {
            review.decisions.filter { $0.chosen != $0.typed }.forEach { passedOffers.noteFixed($0.typed) }
        }
        hideCard()
        let finished = review.finished
        let corrected = review.flags.applying(choices: review.choices, to: finished.sentence)
        guard corrected != finished.sentence else { return }
        // The last choice may have been Option+digit; wait for Option to lift (see `ModifierRelease`).
        DispatchQueue.main.async {
            ModifierRelease.perform { [weak self] in
                guard let self else { return }
                self.focusModel.refreshNow()
                guard let precedingText = self.focusModel.snapshot.context?.precedingText,
                      self.passedOfferRules?.isBehindTheKeys(precedingText) != true,
                      let plan = SentenceRewritePlanner.plan(precedingText: precedingText, finished: finished, corrected: corrected),
                      self.inserter.replace(deletingUTF16Count: plan.backspaceCount, with: plan.replacementText) else {
                    return
                }
                self.qualityMetricsStore.recordSentenceFixAccepted()
                self.focusModel.refreshNow()
                self.onCommitted?()
            }
        }
    }

    private func showCard(
        for finished: FinishedSentence,
        corrected: String,
        asSuggestions: Bool,
        caretRect: CGRect,
        focusChangeSequence: UInt64
    ) {
        // Shown by the local pass or the sentence model, this card overtakes a cloud check that
        // is still in its pause. Shown by the cloud check itself, this ends that check.
        cancelWaiting()
        onWillShowFix?()
        phase = .showing(finished, corrected: corrected, focusChangeSequence: focusChangeSequence)
        panel.showSentenceFix(
            segments: SentenceWordDiff.segments(original: finished.sentence, corrected: corrected, asSuggestions: asSuggestions),
            caretRect: caretRect,
            acceptKeyLabel: acceptKeyLabel()
        )
        qualityMetricsStore.recordSentenceFixOffered()
        onCaptureStateChanged?()
    }

    // MARK: - Cloud check

    private func check(_ finished: FinishedSentence, focusChangeSequence: UInt64, checkID: UInt64) async {
        guard checkID == cloudCheckID else { return }
        guard isStillCurrent(finished, focusChangeSequence: focusChangeSequence) else {
            endCloudCheck(checkID)
            return
        }
        checkedSentences.insert(finished.sentence)

        let result: SentenceCheckResult?
        do {
            guard try await admit() else {
                endCloudCheck(checkID)
                return
            }
            result = try await client.checkSentence(
                configuration: configurationProvider(),
                apiKey: apiKeyProvider(),
                sentence: finished.sentence,
                precedingContext: finished.precedingContext,
                knownTerms: knownTerms()
            )
            rateGovernor?.noteSuccess()
        } catch OpenAICompatibleClientError.rateLimited(let retryAfter, _) {
            rateGovernor?.noteRateLimited(retryAfterSeconds: retryAfter)
            endCloudCheck(checkID)
            return
        } catch {
            if !(error is CancellationError) {
                CotabbyLogger.suggestion.debug("Sentence check failed: \(error.localizedDescription)")
            }
            endCloudCheck(checkID)
            return
        }

        // The answer is for this check only: during the `await`s above a card of another stage may
        // have come up, or a newer check may have started waiting for the sentence after this one.
        guard checkID == cloudCheckID,
              !Task.isCancelled,
              !isShowingFix,
              let result,
              result.edits.allSatisfy({ $0.confidence >= Self.minimumEditConfidence }),
              isStillCurrent(finished, focusChangeSequence: focusChangeSequence),
              let context = focusModel.snapshot.context,
              SentenceRewritePlanner.plan(precedingText: context.precedingText, finished: finished, corrected: result.corrected) != nil
        else {
            endCloudCheck(checkID)
            return
        }

        showCard(
            for: finished,
            corrected: result.corrected,
            asSuggestions: false,
            caretRect: context.caretRect,
            focusChangeSequence: focusChangeSequence
        )
        CotabbyLogger.llmIO.debug(
            "Sentence fix offered",
            metadata: [
                "original": .string(finished.sentence),
                "corrected": .string(result.corrected),
                "edits": .stringConvertible(result.edits.count)
            ]
        )
    }

    private func admit() async throws -> Bool {
        guard let rateGovernor else { return true }
        while true {
            switch rateGovernor.decide(estimatedTokens: 450, isAtWordBoundary: true) {
            case .send:
                return true
            case .wait(let seconds):
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            case .skip:
                return false
            }
        }
    }

    private func isStillCurrent(_ finished: FinishedSentence, focusChangeSequence: UInt64) -> Bool {
        guard let context = focusModel.snapshot.context,
              context.focusChangeSequence == focusChangeSequence,
              !context.isSecure else { return false }
        return context.precedingText.hasSuffix(finished.sentence + finished.trailingWhitespace)
    }

    /// Retires the cloud check that is waiting or on the wire, if there is one: its task is
    /// cancelled, and advancing the number makes whatever that task still does a no-op (see
    /// `cloudCheckID`). Called whenever the sentence is no longer the cloud check's to judge: the
    /// writer moved on, another stage acted on it or shows a card for it, or Cotabby stood down.
    private func cancelWaiting() {
        cloudCheckID &+= 1
        if case .waiting(_, let task) = phase {
            task.cancel()
            phase = .idle
        }
    }

    /// A cloud check that ends without a card gives `phase` back, unless it was retired meanwhile:
    /// then `phase` belongs to a card or to a newer check, and is left alone.
    private func endCloudCheck(_ checkID: UInt64) {
        guard checkID == cloudCheckID else { return }
        phase = .idle
    }

    // MARK: - Keys

    @discardableResult
    func observe(_ event: CapturedInputEvent) -> Bool {
        pendingDecision = nil
        // The writer is typing: the look at the unfinished line waits for the next pause.
        pauseCheck?.cancel()
        pauseCheck = nil
        waitForAPause(after: event)
        if case .reviewing(let review) = phase {
            return observeReview(event, review: review)
        }
        guard isShowingFix else { return false }
        if isWordAcceptKey(InputMonitorKeyEvent(keyCode: event.keyCode, flags: event.flags)) {
            applyFix()
            pendingDecision = PendingDecision(keyCode: event.keyCode, consume: true)
            return true
        }
        if event.keyCode == Self.escapeKeyCode {
            hideCard()
            pendingDecision = PendingDecision(keyCode: event.keyCode, consume: true)
            return true
        }
        hideCard()
        return false
    }

    func decideCaptureKey(_ keyEvent: InputMonitorKeyEvent) -> InputMonitorAcceptTapDecision {
        guard let pending = pendingDecision, pending.keyCode == keyEvent.keyCode else { return .notHandled }
        pendingDecision = nil
        return pending.consume ? .consume : .passThrough
    }

    // MARK: - Apply

    private func applyFix() {
        guard case .showing(let finished, let corrected, _) = phase else { return }
        hideCard()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let precedingText = self.focusModel.snapshot.context?.precedingText ?? ""
            guard let plan = SentenceRewritePlanner.plan(precedingText: precedingText, finished: finished, corrected: corrected) else {
                CotabbyLogger.suggestion.debug("Sentence fix skipped: the sentence changed before it was applied")
                return
            }
            guard self.inserter.replace(deletingUTF16Count: plan.backspaceCount, with: plan.replacementText) else { return }
            self.qualityMetricsStore.recordSentenceFixAccepted()
            self.focusModel.refreshNow()
            self.onCommitted?()
        }
    }

    private func hideCard() {
        guard isShowingFix else { return }
        // Whatever this card asked about has been asked: decided words are remembered by the
        // caller (`onReviewChoice`), and the rest the writer typed past.
        if case .reviewing(let review) = phase {
            review.flags.forEach { passedOverFlags.insert(Self.flagKey($0, in: review.finished.sentence)) }
        }
        phase = .idle
        pendingDecision = nil
        panel.hide()
        onCaptureStateChanged?()
    }
}
