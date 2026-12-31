import Foundation
import Logging

/// File overview:
/// Debounce, generation, stale-result handling, and visual-context-triggered rescheduling.
/// This is the async half of the coordinator's state machine.
extension SuggestionCoordinator {
    // MARK: - Prediction Pipeline

    /// How recent a focus capture must be for the pipeline to trust it instead of paying another
    /// synchronous AX walk. Chosen to cover the debounce window plus scheduling jitter: a capture
    /// younger than this was taken after the keystroke that scheduled the current work, so a fresh
    /// read cannot observe a different editing context without the downstream generation guards
    /// also tripping.
    static let freshSnapshotReuseWindowMilliseconds = 30

    func schedulePrediction(consumedDelayMilliseconds: Int = 0) {
        // Any normal reschedule supersedes an outstanding speculative bet (its work id retires the
        // in-flight task; this retires the signature exemption so a late result cannot sneak in).
        pendingSpeculativeSignature = nil
        if let disabledReason = currentDisabledReason(focusSnapshot: focusModel.snapshot) {
            disablePredictions(reason: disabledReason)
            return
        }

        // The debounce window adapts to the last generation latency: snappier when the model is
        // fast, calmer when it is slow (fewer doomed generations to cancel). The configured value
        // is the fallback until a first latency exists.
        // With the word strip on there is no model request to protect: the typo gate and the strip
        // are local and take well under a millisecond, so they run as soon as the host publishes.
        let debounceMilliseconds = wordPredictionPresenter?.replacesGhostText == true ? 0 : DebouncePolicy.milliseconds(
            lastGenerationLatencyMilliseconds:
                lastLatencyByEngine[settingsSnapshot.selectedEngine],
            fallback: settingsSnapshot.debounceMilliseconds,
            engine: settingsSnapshot.selectedEngine,
            isCloudEndpoint: settingsSnapshot.usesCloudEndpoint
        )
        // The debounce clock starts at the keystroke, not here. The host-publish poll has already
        // consumed real wall time waiting for the host to publish the keystroke to AX, and that
        // wait collapses bursts just as well as sleeping does. Stacking the full debounce on top
        // of the publish wait was pure added latency, so only the unconsumed remainder is slept.
        let remainingDelay = max(0, debounceMilliseconds - consumedDelayMilliseconds)

        // Task cancellation in Swift is cooperative, so we also use an explicit work id.
        // That gives us strict "latest request wins" semantics even if an old task wakes up late.
        let workID = workController.replaceDebouncedWork(
            delayMilliseconds: remainingDelay
        ) { [weak self] workID in
            await self?.generateFromCurrentFocus(workID: workID)
        }

        // Equality guards keep repeated keystrokes from republishing identical state: every
        // @Published write re-renders every coordinator observer (menu bar label included).
        if state != .debouncing {
            state = .debouncing
        }
        logStage(
            "debouncing",
            workID: workID,
            message: "Debouncing (\(debounceMilliseconds)ms window, \(remainingDelay)ms remaining) before generating."
        )
    }

    /// Cotabby's own paced keystrokes may still be landing: the field is mid-edit, and planning from it
    /// would stack a second edit on a half-applied one. Returns false when newer work superseded this.
    private func waitForSyntheticInputToSettle(workID: UInt64) async -> Bool {
        let pending = SyntheticEventPoster.secondsUntilSettled
        guard pending > 0 else { return true }
        try? await Task.sleep(nanoseconds: UInt64((pending + 0.01) * 1_000_000_000))
        return workController.isCurrent(workID)
    }

    /// One line of the typing hot path's timeline, measured from the last typed key. Trace level,
    /// so the message is only built under `-cotabby-debug`; the live test reads these to show where
    /// the time between a key and its fix goes.
    func traceTyping(_ step: @autoclosure () -> String) {
        CotabbyLogger.suggestion.trace(
            "typing +\(Self.elapsedMilliseconds(since: lastTypingKeystrokeUptimeNanoseconds)) ms: \(step())"
        )
    }

    /// Refreshes focus after debounce, materializes a stable context, and starts generation.
    func generateFromCurrentFocus(workID: UInt64) async {
        guard workController.isCurrent(workID) else {
            return
        }
        traceTyping("work started")
        guard await waitForSyntheticInputToSettle(workID: workID) else {
            return
        }

        await awaitCachedGenerationContextResetIfNeeded()
        guard workController.isCurrent(workID) else {
            return
        }
        traceTyping("settled")

        // We intentionally re-read the latest focus snapshot here instead of trusting the earlier
        // key event, because the user may have switched apps or fields during the debounce window.
        // The host-publish poll usually captured one milliseconds ago, though, so a fresh-enough
        // capture is reused instead of paying another synchronous AX walk back to back.
        focusModel.refreshIfStale(maxAgeMilliseconds: Self.freshSnapshotReuseWindowMilliseconds)
        let snapshot = focusModel.snapshot

        if let disabledReason = currentDisabledReason(focusSnapshot: snapshot) {
            disablePredictions(reason: disabledReason)
            return
        }

        guard let rawContext = snapshot.context else {
            disablePredictions(reason: snapshot.capability.summary)
            return
        }

        guard SuggestionRequestFactory.shouldGenerateSuggestion(for: rawContext.precedingText) else {
            standDownForFieldWithNoText(rawContext)
            return
        }

        refreshScreenTextWhileTyping(for: rawContext)
        // Typo gate: before building a normal continuation, check the current word with
        // NSSpellChecker. A misspelled word either suppresses the continuation (so completions never
        // pile onto a broken word), presents a green correction, or automatically fixes a completed
        // word after Space. Native correction is instant and needs no model generation, so it is
        // handled synchronously and returns before any request runs.
        // First of all: is this read the result of an edit Cotabby typed that lost a Backspace
        // (`tthe` after `teh` was fixed)? Then it is repaired, and nothing below may judge the
        // leftover as a word the writer typed or take it for a fix they undid.
        if wordPredictionPresenter?.checksLastEdit(in: rawContext.precedingText) == true {
            schedulePredictionAfterHostPublishDelay()
            return
        }
        // Before the gate, so a just-reverted fix is already "kept" when the gate sees the word again.
        settleAutoFixOutcomes(precedingText: rawContext.precedingText)
        noticeSelfCorrections(precedingText: rawContext.precedingText)
        traceTyping("typo gate")
        if runSpellingStages(rawContext: rawContext, workID: workID) {
            return
        }
        if let pauseReason = ghostTextPauseReason() {
            clearSuggestion()
            hideOverlay(reason: pauseReason)
            state = .idle
            logStage("ghost-paused", workID: workID, message: pauseReason)
            return
        }

        let context = interactionState.materializeContext(from: rawContext)
        // A cached suggestion consistent with the live text re-shows instantly: no debounce paid,
        // no model run. Covers backspace rollback, type-through re-entry, and field return.
        if restoreSuggestionFromAnchorCache(context: context, workID: workID) {
            return
        }
        // Screen Recording is optional. Re-check it live so a cached excerpt captured before the user
        // revoked the permission can never be injected during the 2s permission-poll window.
        let visualContextSummary = permissionManager.screenRecordingGranted
            ? visualContextCoordinator.excerpt(for: context)
            : nil
        let clipboardContext = pinnedClipboardContext(rawContext: rawContext)
        let requestBuildResult = SuggestionRequestFactory.buildRequest(
            context: context,
            settings: settingsSnapshot,
            configuration: configuration,
            clipboardContext: clipboardContext,
            visualContextSummary: visualContextSummary
        )
        latestGenerationNumber = context.generation
        let request = requestBuildResult.request
        latestRequestID = request.requestID

        state = .generating
        logStage(
            "generating",
            workID: workID,
            generation: context.generation,
            message: "Requesting a completion for \(context.elementIdentifier).",
            prompt: requestBuildResult.promptPreview
        )

        dispatchGeneration(request: request, workID: workID)
    }

    /// Why ghost text should not be generated right now, even though the field is eligible: the word
    /// strip owns Tab while it is on (ghost text would give Tab two meanings), or Low Power Mode
    /// pauses the on-device model.
    /// Starts reading the screen around a newly focused field, unless nothing would read the
    /// result. Screen text only ever goes into a ghost-text prompt, and while ghost text is paused
    /// (the word strip has taken its place, or Low Power Mode) a capture is a screenshot and a
    /// text-recognition pass for nothing. A chat app changes its focused element many times a
    /// minute, and each change used to pay for one.
    func startVisualContextSessionIfUsed(for context: FocusedInputSnapshot) {
        guard ghostTextPauseReason() == nil else { return }
        visualContextCoordinator.startSessionIfNeeded(for: context)
    }

    /// True while ghost text cannot be generated, so warming its model up would be work for
    /// nothing (and, with the model not loaded for the word strip's sake, would load it).
    var isGhostTextPaused: Bool {
        ghostTextPauseReason() != nil
    }

    private func ghostTextPauseReason() -> String? {
        if wordPredictionPresenter?.replacesGhostText == true {
            return "Overlay hidden because word predictions replace ghost text."
        }
        return SuggestionAvailabilityEvaluator.generationPauseReason(
            isLowPowerModeActive: lowPowerModeProvider.isLowPowerModeEnabled,
            isLowPowerModeAutoDisableEnabled: settingsSnapshot.isLowPowerModeAutoDisableEnabled,
            usesOnDeviceModel: !settingsSnapshot.usesCloudEndpoint
        )
    }

    /// Re-shows the freshest cached suggestion consistent with the live text, if any survives the
    /// same display guards a fresh generation passes. Returns true when a suggestion was restored
    /// (the caller skips generation entirely). The win is exactly the common editing moments:
    /// deleting a typo, retyping suggested words after an invalidation, returning to a field.
    private func restoreSuggestionFromAnchorCache(context: FocusedInputContext, workID: UInt64) -> Bool {
        guard !userDefaults.bool(forKey: Self.anchorReuseDisabledDefaultsKey) else { return false }
        guard context.selection.length == 0, !context.isSecure else { return false }
        guard let remainder = suggestionAnchorCache.remainder(
            identityKey: context.focusedInputIdentityKey,
            precedingText: context.precedingText
        ), !remainder.isEmpty else { return false }

        // Same display guards `apply` enforces on a fresh result. The remainder is a suffix of a
        // suggestion that already passed the normalizer and seam guard for this exact text path,
        // so only the guards that depend on CURRENT field state need re-checking.
        if TrailingDuplicationFilter.duplicatesTrailingText(remainder, trailingText: context.trailingText) {
            return false
        }
        if let pendingAcceptedTail = lastAcceptedTail,
           SuggestionSessionReconciler.isStaleAcceptanceEcho(
               resultText: remainder,
               acceptedChunk: pendingAcceptedTail.text,
               currentPrecedingText: context.precedingText,
               acceptedPrecedingText: pendingAcceptedTail.precedingText
           ) {
            return false
        }

        lastAcceptedTail = nil
        latestGenerationNumber = context.generation
        let session = interactionState.startSession(
            fullText: remainder,
            liveContext: context,
            latency: 0
        )
        state = .ready(text: session.remainingText, latency: session.latency)
        presentOverlay(
            text: session.remainingText,
            at: context.caretRect,
            context: context,
            isRightToLeft: TextDirectionDetector.isRightToLeft(context.precedingText)
        )
        logStage(
            "anchor-restore",
            workID: workID,
            generation: context.generation,
            message: "Re-showed a cached suggestion without regenerating.",
            normalizedOutput: remainder
        )
        return true
    }

    /// Starts the next generation immediately after a final-chunk accept, against the snapshot
    /// the host is expected to publish, instead of idling through the publish poll first. The
    /// poll keeps running as the validator: a matching publish lets this result through
    /// (`pendingSpeculativeSignature` in `apply`), a mismatch schedules a normal regeneration
    /// whose newer work id retires this one automatically.
    func dispatchSpeculativePostAcceptanceGeneration(
        rawContext: FocusedInputSnapshot,
        insertionChunk: String
    ) {
        guard !userDefaults.bool(forKey: Self.speculativePrefetchDisabledDefaultsKey) else { return }
        guard !insertionChunk.isEmpty else { return }

        let optimistic = SpeculativeAcceptanceContext.optimisticSnapshot(
            after: rawContext,
            inserting: insertionChunk
        )

        // Same pre-generation gates the ordinary cycle applies, minus their UI side effects: a
        // speculative request must not spend a decode on text the normal path would refuse (too
        // little text) or suppress (typo gate). The post-publish regeneration still runs the full
        // gate with its correction semantics; declining here only skips the speculation.
        guard SuggestionRequestFactory.shouldGenerateSuggestion(for: optimistic.precedingText) else {
            return
        }
        if settingsSnapshot.suppressCompletionsOnTypo,
           let trailingWord = CurrentWordExtractor.extractTrailingWord(from: optimistic.precedingText)?.result.word,
           spellChecker.isTypo(trailingWord) {
            return
        }

        let context = interactionState.materializeContext(from: optimistic)
        pendingSpeculativeSignature = context.contentSignature

        let visualContextSummary = permissionManager.screenRecordingGranted
            ? visualContextCoordinator.excerpt(for: context)
            : nil
        // The pinned clipboard verdict, not a fresh filter pass: a speculative request that
        // re-evaluated relevance against the optimistic prefix could flip the verdict and rewrite
        // the prompt head mid-session, breaking prompt-byte continuity with the ordinary cycle
        // (and the llama KV prefix reuse that depends on it).
        let clipboardContext = pinnedClipboardContext(rawContext: optimistic)
        let requestBuildResult = SuggestionRequestFactory.buildRequest(
            context: context,
            settings: settingsSnapshot,
            configuration: configuration,
            clipboardContext: clipboardContext,
            visualContextSummary: visualContextSummary
        )
        latestGenerationNumber = context.generation
        let request = requestBuildResult.request
        latestRequestID = request.requestID

        let workID = workController.replaceDebouncedWork(delayMilliseconds: 0) { [weak self] workID in
            guard let self else { return }
            self.dispatchGeneration(request: request, workID: workID)
        }
        state = .generating
        logStage(
            "speculative-generating",
            workID: workID,
            generation: context.generation,
            message: "Started the post-acceptance generation against the expected post-insert text.",
            prompt: requestBuildResult.promptPreview
        )
    }

    /// Runs the engine generation for `request` as the replaceable work for `workID`, applying the
    /// result (or failure) only while it is still the current work. Extracted from
    /// `generateFromCurrentFocus` so that function stays within the project's complexity budget.
    private func dispatchGeneration(request: SuggestionRequest, workID: UInt64) {
        // A new generation starts a new stream. The state value deliberately preserves an already
        // scheduled drain callback while dropping the old request's partial and rendered text.
        suggestionStreamingState.beginGeneration()
        // Streaming the ghost text token-by-token is opt-in. Read the flag here on the main actor so
        // the work closure captures a plain Bool. When off, the closure passes no `onPartial`, so the
        // engine skips its per-token main-actor hops entirely and the suggestion appears once, fully
        // formed, through `apply` below; when on, each partial renders as an acceptable session the
        // user can Tab into early.
        let shouldStreamPartials = settingsSnapshot.streamSuggestionsWhileGenerating
        workController.replaceGenerationWork(for: workID) { [weak self] in
            guard let self else {
                return
            }

            do {
                let onPartial: (@MainActor (SuggestionResult) -> Void)?
                if shouldStreamPartials {
                    onPartial = { [weak self] partial in self?.queueStreamedPartial(partial, workID: workID) }
                } else {
                    onPartial = nil
                }
                let result = try await suggestionEngine.generateSuggestion(
                    for: request,
                    onPartial: onPartial
                )
                guard !Task.isCancelled, self.workController.isCurrent(workID) else {
                    return
                }

                await apply(result: result, workID: workID)
            } catch SuggestionClientError.cancelled {
                return
            } catch {
                guard self.workController.isCurrent(workID) else {
                    return
                }

                await applyFailure(error.localizedDescription, workID: workID)
            }
        }
    }

    /// Resolves the clipboard prompt section under the pinning policy documented on
    /// `clipboardPrefaceMemo`: an accepted (non-nil) verdict is reused for the rest of the field
    /// session so the prompt head stays stable and the engine's KV common prefix survives; a nil
    /// verdict re-evaluates per request because it adds nothing to the prompt and the clipboard
    /// may only become relevant once more text is typed. A new copy or a field switch always
    /// re-evaluates.
    private func pinnedClipboardContext(rawContext: FocusedInputSnapshot) -> String? {
        guard settingsSnapshot.isClipboardContextEnabled else {
            return nil
        }

        let changeCount = clipboardContextProvider.currentChangeCount
        if let memo = clipboardPrefaceMemo,
           memo.focusSequence == rawContext.focusChangeSequence,
           memo.changeCount == changeCount,
           memo.value != nil {
            return memo.value
        }

        // Same bounded window the downstream distiller sees, so the relevance gate and the
        // per-line filter can't disagree about what "shares tokens with the prefix" means.
        let truncatedPrefix = SuggestionRequestFactory.truncatedPromptPrefix(
            from: rawContext.precedingText,
            configuration: configuration,
            engine: settingsSnapshot.selectedEngine,
            cloudWindow: SuggestionRequestFactory.cloudContextWindow(for: settingsSnapshot)
        )
        let value = clipboardRelevanceFilter.filter(
            clipboard: clipboardContextProvider.currentContext(),
            pasteboardChangeCount: changeCount,
            precedingText: truncatedPrefix
        )
        clipboardPrefaceMemo = ClipboardPrefaceMemo(
            focusSequence: rawContext.focusChangeSequence,
            changeCount: changeCount,
            value: value
        )
        return value
    }

    // MARK: - Streamed partial rendering

    /// Coalesces streamed partials to at most one render per runloop turn. Tokens arrive every
    /// 10-50ms from the engine, and rendering each one would stack session updates and overlay
    /// layout on the main actor; latest-wins coalescing bounds that work while the authoritative
    /// final result still arrives through `apply`.
    private func queueStreamedPartial(_ partial: SuggestionResult, workID: UInt64) {
        guard workController.isCurrent(workID) else {
            return
        }
        guard suggestionStreamingState.enqueue(partial, workID: workID) else {
            return
        }
        DispatchQueue.main.async { [weak self] in
            self?.drainStreamedPartial()
        }
    }

    private func drainStreamedPartial() {
        guard let pending = suggestionStreamingState.drain() else {
            return
        }
        applyStreamedPartial(pending.result, workID: pending.workID)
    }

    /// Renders one streamed partial as a real, acceptable session.
    ///
    /// A real session rather than a cosmetic overlay because acceptance gates on the live session
    /// (never on `state`), so the user can Tab into a stream the moment the first words appear;
    /// accepting cancels the in-flight work (work id bump), freezing the suggestion at what was
    /// streamed. Renders are monotonic (`StreamedGhostTextPolicy`) so reordered hops and
    /// normalizer rewrites never shrink visible ghost text, and the materialize check stops
    /// partials the moment the field text moves on without a keystroke (a keystroke already
    /// bumped the work id before this runs).
    private func applyStreamedPartial(_ partial: SuggestionResult, workID: UInt64) {
        guard workController.isCurrent(workID) else {
            return
        }
        guard suggestionStreamingState.canRender(partial.text) else {
            return
        }
        guard let rawContext = focusModel.snapshot.context else {
            return
        }

        let liveContext = interactionState.materializeContext(from: rawContext)
        guard liveContext.generation == partial.generation else {
            return
        }

        // Junk checks remain cheap enough for every partial. The first generated word is buffered
        // until its boundary arrives, then its spelling decision is cached for the generation so
        // the AppKit/XPC lookup never runs at token cadence.
        guard CompletionSeamGuard.allowsStreamedPartial(
            precedingText: liveContext.precedingText,
            completion: partial.text
        ) else {
            return
        }
        guard passesStreamedLeadingWordGate(
            precedingText: liveContext.precedingText,
            completion: partial.text
        ) else {
            return
        }

        _ = interactionState.startSession(
            fullText: partial.text,
            liveContext: liveContext,
            latency: partial.latency
        )
        suggestionStreamingState.recordRendered(partial.text)
        presentOverlay(
            text: partial.text,
            at: liveContext.caretRect,
            context: liveContext,
            isRightToLeft: TextDirectionDetector.isRightToLeft(liveContext.precedingText)
        )
    }

    /// Resolves the generation-scoped leading-word gate for one streamed partial and returns whether
    /// the partial may render. A pending gate consults the seam guard, which either keeps buffering
    /// (`wait`) or settles the gate for the rest of this generation; a settled gate answers without
    /// touching the spell checker again. Kept separate so `applyStreamedPartial` stays within the
    /// project's cyclomatic-complexity budget.
    private func passesStreamedLeadingWordGate(precedingText: String, completion: String) -> Bool {
        switch suggestionStreamingState.leadingWordGateState {
        case .allowed:
            return true
        case .suppressed:
            return false
        case .pending:
            switch CompletionSeamGuard.streamedLeadingWordVerdict(
                precedingText: precedingText,
                completion: completion,
                spellingAssessment: { self.completionSpellingAssessment(for: $0) }
            ) {
            case .wait:
                return false
            case .allow:
                suggestionStreamingState.resolveLeadingWordGate(.allowed)
                return true
            case .suppress:
                suggestionStreamingState.resolveLeadingWordGate(.suppressed)
                return false
            }
        }
    }

    /// The gate's thresholds for this writer right now: the auto-fix bar rises with their undo rate.
    /// `precedingText`: the text the decision is for, to ask the strip whether its last letters
    /// are a new word typed in front of other text. Asked when the decision is made, not when
    /// its inputs were prepared: those are made at the key, before the strip has heard it.
    private func typoGateSettings(before precedingText: String? = nil) -> TypoGate.Settings {
        var gateSettings = TypoGate.Settings(
            suppressCompletionsOnTypo: settingsSnapshot.suppressCompletionsOnTypo,
            offerTypoCorrections: settingsSnapshot.offerTypoCorrections,
            automaticallyFixTypos: settingsSnapshot.automaticallyFixTypos
        )
        gateSettings.autoApplyMinimumScore = TypoGate.Settings.adaptedAutoApplyMinimumScore(
            autoApplied: qualityMetricsStore.counters.correctionsAutoApplied,
            reverted: qualityMetricsStore.counters.correctionsAutoReverted
        )
        gateSettings.autoApplyMinimumConfidence = autoFixModel.map {
            TypoGate.Settings.adaptedAutoApplyMinimumConfidence(
                base: $0.threshold,
                autoApplied: qualityMetricsStore.counters.correctionsAutoApplied,
                reverted: qualityMetricsStore.counters.correctionsAutoReverted
            )
        }
        gateSettings.holdsUnfinishedWords = wordPredictionPresenter?.replacesGhostText == true
        if let precedingText {
            gateSettings.newWordInFrontOfText = wordPredictionPresenter?.isNewWordTyped(before: precedingText) ?? false
        }
        return gateSettings
    }

    /// The writer pressed Escape on the spelling bar: leave the word at the caret alone (see `DismissedTypo`).
    ///
    /// The word strip gave way to the bar, and Escape changes no text, so nothing else would feed
    /// the strip again until the next key: the writer who waved the bar away to carry on with
    /// their own word got no strip for it. The strip is fed here from the text already in hand,
    /// one turn later, once the bar has let go of the keys.
    func noteSpellingBarDismissed() {
        guard let context = focusModel.snapshot.context else {
            dismissedTypo = nil
            return
        }
        dismissedTypo = DismissedTypo(precedingText: context.precedingText)
        if let word = CurrentWordExtractor.extractTrailingWord(from: context.precedingText)?.result.word {
            sentenceFixPresenter?.noteOfferDismissed(typed: word)
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.focusModel.snapshot.context?.focusChangeSequence == context.focusChangeSequence else { return }
            self.noteTextForWordStrip(context)
        }
    }

    /// The field reads as empty (or as white space only): nothing to suggest for, and whatever
    /// was up for the text that was here goes.
    private func standDownForFieldWithNoText(_ rawContext: FocusedInputSnapshot) {
        // Not while the writer has typed since and this read is only behind them: after
        // Return the first letter's strip is drawn from the key, and an app that still
        // read as empty took it down again until it had published the letter.
        let isBehindTheKeys = wordPredictionPresenter?.isBehindTheKeys(rawContext.precedingText) == true
        if !isBehindTheKeys {
            wordPredictionPresenter?.hidePredictions(because: "the field reads as empty")
        } else {
            CotabbyLogger.suggestion.debug("Empty read taken as behind the keys")
        }
        // Asked before the presenter is told of the empty field, which is when it lets the
        // line go.
        let sentLine = wordPredictionPresenter?.lineSentByReturn
        wordPredictionPresenter?.noteFieldHasNoText()
        // The word the spelling bar was offered for is gone with the rest of the text. Left
        // up, the bar went on taking Tab and the arrows for five seconds with nothing to fix.
        candidateOfferPresenter?.dismissChoices()
        // The two below let go of what they remember about the text, so not on a read that
        // is only behind the keys. A fix typed from the keys into an empty field was
        // forgotten by the app's late empty read, and with it the knowledge that the slip
        // the app shows next already has its fix on the way.
        if !isBehindTheKeys {
            // Fixes waiting for their verdict were made in text that is gone. One that was
            // standing in a line the writer sent is confirmed by that (`observe`).
            settleAutoFixOutcomes(precedingText: rawContext.precedingText, sentLine: sentLine)
            // So is the word watched for a correction by hand. A one-word message (`thx `) has
            // nothing before it, so the first word of the next message read as that word retyped,
            // and three such starts made `thx` a slip that is fixed without a question.
            selfCorrections.reset()
        }
        clearSuggestion()
        hideOverlay(reason: "Overlay hidden because the field has no typed text yet.")
        state = .idle
    }

    /// Every decision of the spelling engine is made through here, so the inference profile knows how
    /// long the slowest one of each word held the main thread.
    ///
    /// `ahead`: made in the pause before the Space it is for, where it holds up nothing but a quick next key.
    private func timedDecision(ahead: Bool = false, _ decide: () -> TypoGateDecision) -> TypoGateDecision {
        profiler?.timed(ahead ? .spellingAhead : .spelling, decide) ?? decide()
    }

    /// Does the spelling work for the word at the caret the moment a character is typed, instead of
    /// after the host has published that key. The field will read `precedingText` a few milliseconds
    /// from now; until then the main thread is only waiting, so the dictionary lookups and the system
    /// checker's guesses (up to 15 ms together) run in that gap. `handleTypoGate` picks the prepared
    /// work up if the field then reads exactly this text, and ignores it otherwise, so a wrong guess
    /// about what the key did costs nothing but the wasted lookup.
    @discardableResult
    func prepareTypoGate(precedingText: String, textAfter: String) -> TypoGateDecision? {
        guard settingsSnapshot.suppressCompletionsOnTypo else { return nil }
        let ready = typoGateAfterTheSpace.flatMap { $0.precedingText == precedingText && $0.textAfter == textAfter ? $0.inputs : nil }
        typoGateAfterTheSpace = nil
        let inputs = ready
            ?? TypoGateInputs(dependencies: spellingEngineDependencies, precedingText: precedingText, textAfter: textAfter)
        // A bar that is held back takes nothing from the strip, so the strip draws for this key.
        let decision = timedDecision { inputs.decide(settings: typoGateSettings(before: precedingText)) }
        isSpellingPendingForLastKey = decision != .proceed && !holdsBack(decision, precedingText: precedingText)
        preparedTypoGate = PreparedTypoGate(precedingText: precedingText, textAfter: textAfter, inputs: inputs)
        rememberOffer(decision, precedingText: precedingText)
        traceTyping("prepared")
        return decision
    }

    /// Works out the fix for the word being typed before its Space is, once these letters can no longer
    /// become a word.
    ///
    /// Finding a slip's fix asks the system checker for its guesses and the dictionary for every word a
    /// slip away: 5 ms at best, 15 to 45 ms at one Space in ten on the writer's Mac, on the main thread,
    /// with the fix and the next strip waiting behind it. In the pause after the last letter nobody
    /// waits. What is kept is what the decision is made from, not the decision: at the Space it is made
    /// as always, with the settings and the habits of that moment.
    func getReadyForTheSpace(after text: String, textAfter: String) {
        pauseBeforeTheSpace?.cancel()
        typoGateAfterTheSpace = nil
        guard settingsSnapshot.suppressCompletionsOnTypo, text.last?.isLetter == true else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pauseBeforeTheSpace = nil
            guard let word = CurrentWordExtractor.extractTrailingWord(from: text)?.result.word, word.count > 1 else { return }
            let finished = text + " "
            let inputs = TypoGateInputs(dependencies: self.spellingEngineDependencies, precedingText: finished, textAfter: textAfter)
            // Letters on their way to a word are left alone. Nearly every beginning of a word is a
            // misspelling to the checker, and this would run at each of them.
            guard inputs.isTypo(word), KnownMisspellings.fix(for: word) != nil || !inputs.isWordInProgress(word) else { return }
            let decision = self.timedDecision(ahead: true) { inputs.decide(settings: self.typoGateSettings(before: finished)) }
            self.typoGateAfterTheSpace = PreparedTypoGate(precedingText: finished, textAfter: textAfter, inputs: inputs)
            guard case let .applyCorrection(typed, fix) = decision, text.hasSuffix(typed) else { return }
            self.onFixForeseen?(text.dropLast(typed.count) + fix + " ")
        }
        pauseBeforeTheSpace = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.pauseBeforeWorkingAhead, execute: work)
    }

    /// Longer than the strip takes to be drawn for a letter, shorter than the gap to the next key.
    private static let pauseBeforeWorkingAhead: TimeInterval = 0.045

    /// Screen text is only kept fresh while typing for the cloud endpoint outside fast mode, and
    /// only with Screen Recording granted. Its own function so `generateFromCurrentFocus` stays
    /// within the project's cyclomatic-complexity budget.
    private func refreshScreenTextWhileTyping(for rawContext: FocusedInputSnapshot) {
        guard settingsSnapshot.usesCloudEndpoint, !settingsSnapshot.isFastModeEnabled,
              permissionManager.screenRecordingGranted else { return }
        visualContextCoordinator.refreshWhileTyping(for: rawContext)
    }

    /// Types the automatic fix for the word the last key finished from the keys alone, without
    /// waiting for the app to show that key. Called one run-loop turn after the key, and only
    /// for an app that has been slow to show keys (`HostLateness`).
    ///
    /// Why: the other route makes the fix when the field reads the finished word, and a chat app
    /// that is busy takes 150 to 400 ms to show a key, or does not show it before the wait gives
    /// up. The fix then came late, or on top of the writer's next word, or not at all, and to the
    /// writer the spelling check had stopped working because another app was slow.
    ///
    /// Why it is safe to type without that read: the fix is a number of backspaces and the word,
    /// posted as keys after the writer's own, so the app applies it to the text those keys made.
    /// What has to be true is that the keys made the text Cotabby thinks they made, and that is
    /// asked of the word strip's record of the keys, twice: when the work was prepared and again
    /// here, after the key itself was applied. Everything the read-based route checks that does
    /// not need the new text is checked here too.
    @discardableResult
    func typeFixFromKeys(_ fix: FixFromKeys) -> Bool {
        let text = fix.text
        let field = fix.field
        guard let prepared = preparedTypoGate, prepared.precedingText == text,
              let context = focusModel.snapshot.context, context.focusChangeSequence == field,
              prepared.textAfter == context.trailingText,
              wordPredictionPresenter?.textAfterKeys(typing: "") == text,
              dismissedTypo == nil, pendingCacheReset == nil, SyntheticEventPoster.secondsUntilSettled <= 0,
              interactionState.activeSession == nil,
              currentDisabledReason(focusSnapshot: focusModel.snapshot) == nil else {
            CotabbyLogger.suggestion.debug("Fix from the keys not typed: \(whyFixFromKeysWaits(fix))")
            return false
        }
        // Same order as the other routes: a fix the writer just undid counts as kept before the
        // gate decides about the word again.
        settleAutoFixOutcomes(precedingText: text)
        noticeSelfCorrections(precedingText: text)
        // Settling may just have found that the writer undid this very fix (`dismissedTypo`).
        guard dismissedTypo == nil else { return false }
        // This word in this place was fixed a moment ago and no read has shown the fix yet. It
        // is back as typed, so the writer deleted the fix and wrote their word again, faster
        // than the app reports. Fixing it a second time is the loop they were getting out of.
        // The read route has always stood down here (`carryOut`); the keys routes did not.
        let element = focusModel.snapshot.context?.elementIdentifier
        guard !autoFixOutcomes.isAwaitingFix(in: text, field: field, element: element) else {
            CotabbyLogger.suggestion.debug("Fix from the keys not typed: this word's fix is still awaited")
            return false
        }
        let decision = timedDecision { prepared.inputs.decide(settings: typoGateSettings(before: prepared.precedingText)) }
        guard case let .applyCorrection(word, correctedWord) = decision else { return false }
        // This text has been looked at; the read that shows it later must not start over.
        typedTextCheck = TypedTextCheck(field: field, pollGeneration: hostPublishPollGeneration, checkedPrecedingText: text)
        lastGatedPrecedingText = text
        preparedTypoGate = nil
        heldSpellingBar?.cancel()
        heldSpellingBar = nil
        traceTyping(fix.inPlaceOfLastKey ? "decided (in place of the space)" : "decided (from the keys)")
        let wasTyped = applyAutomaticCorrection(
            typoWord: word, correctedWord: correctedWord, rawContext: context, workID: currentWorkID, fromKeys: fix
        )
        reportDecision(decision, inputs: prepared.inputs, precedingText: text)
        return wasTyped
    }

    /// Which of `typeFixFromKeys`'s conditions stopped a fix, for the debug log: names only,
    /// never the text. The fix then waits for the read of the field.
    private func whyFixFromKeysWaits(_ fix: FixFromKeys) -> String {
        guard let prepared = preparedTypoGate else { return "nothing prepared" }
        guard prepared.precedingText == fix.text else { return "prepared for other text" }
        guard let context = focusModel.snapshot.context, context.focusChangeSequence == fix.field else { return "another field" }
        guard prepared.textAfter == context.trailingText else { return "the text after the caret changed" }
        guard wordPredictionPresenter?.textAfterKeys(typing: "") == fix.text else { return "the keys since tell another text" }
        guard SyntheticEventPoster.secondsUntilSettled <= 0 else { return "Cotabby's own keys are still going out" }
        guard dismissedTypo == nil else { return "a word was waved away" }
        guard pendingCacheReset == nil else { return "a reset is due" }
        guard interactionState.activeSession == nil else { return "ghost text is up" }
        return "Cotabby is off here"
    }

    /// Types the fix for the word the last key finished and reports whether that key, a Space,
    /// is now Cotabby's: true means the fix went out with the space in it and the caller must
    /// keep the key from the app. Called by the consuming tap, for the very key the fix was
    /// prepared for (`InputMonitor.typeFixInPlaceOfKey`), and nowhere else: taking the key and
    /// typing the fix have to be one decision, or a Space is lost or typed twice.
    ///
    /// False for anything that is not exactly "the fix prepared at this key is still the right
    /// thing to type". The Space then goes to the app and the word takes the route it always
    /// took, when the field reads it.
    func typeFixInPlaceOfKey() -> Bool {
        guard var fix = fixInPlaceOfLastKey else { return false }
        fixInPlaceOfLastKey = nil
        fix.inPlaceOfLastKey = true
        return typeFixFromKeys(fix)
    }

    /// The fast lane for spelling work that was already done at the keypress. Called the moment the
    /// host publishes the key, in the same main-thread turn: a fix is typed, or the bar is shown,
    /// there and then.
    ///
    /// The normal route hands the work to a task, and a task only runs after everything already
    /// queued on the main thread, including the redraw of whatever panel the previous key changed.
    /// Measured live, that queue is usually empty but sometimes holds 30-100 ms of window work,
    /// which is the difference between a fix that lands before the writer's next key and one that
    /// lands on top of it. Anything that is not exactly "the field reads the prepared text and the
    /// word needs a fix or a bar" returns false and takes the normal route, which repeats the checks.
    func handlePreparedTypoGateWithoutQueueing(context: FocusedInputSnapshot?) -> Bool {
        guard let context, let prepared = preparedTypoGate,
              prepared.precedingText == context.precedingText, prepared.textAfter == context.trailingText,
              dismissedTypo == nil, pendingCacheReset == nil, SyntheticEventPoster.secondsUntilSettled <= 0,
              currentDisabledReason(focusSnapshot: focusModel.snapshot) == nil else { return false }
        // A read that is the leftover of an edit of Cotabby's own is repaired, and the wait for
        // the field starts over, as after any edit (see `generateFromCurrentFocus`).
        if wordPredictionPresenter?.checksLastEdit(in: context.precedingText) == true {
            schedulePredictionAfterHostPublishDelay()
            return true
        }
        // Same order as `generateFromCurrentFocus`: a fix the writer just undid must count as kept
        // before the gate looks at the word again. Both calls are no-ops when repeated for the
        // same text, which is what the normal route does if this returns false.
        settleAutoFixOutcomes(precedingText: context.precedingText)
        noticeSelfCorrections(precedingText: context.precedingText)
        // Settling may just have found that the writer undid this very fix (`dismissedTypo`).
        guard dismissedTypo == nil else { return false }
        let decision = timedDecision { prepared.inputs.decide(settings: typoGateSettings(before: prepared.precedingText)) }
        // Asked last, because asking records this text as looked at. The normal route asks again
        // for the same text when this lane stands down, and gets the same answer. A bar that is
        // held back is nothing to hurry: it goes the normal route, which takes the prepared work.
        guard decision != .proceed, !holdsBack(decision, precedingText: context.precedingText),
              claimTypedText(in: context) else { return false }
        lastGatedPrecedingText = context.precedingText
        preparedTypoGate = nil
        traceTyping("decided (fast lane)")
        return carryOut(decision, inputs: prepared.inputs, rawContext: context, workID: currentWorkID)
    }

    private func takePreparedTypoGate(precedingText: String, textAfter: String) -> TypoGateInputs? {
        defer { preparedTypoGate = nil }
        guard let prepared = preparedTypoGate, prepared.precedingText == precedingText, prepared.textAfter == textAfter else {
            traceTyping(preparedTypoGate == nil ? "nothing prepared" : "prepared for other text")
            return nil
        }
        return prepared.inputs
    }

    /// Runs the typo gate for the current word. Returns `true` when it handled the cycle by suppressing,
    /// offering, or applying a correction; `false` proceeds with a normal continuation. Kept separate
    /// so `generateFromCurrentFocus` stays within the project's cyclomatic-complexity budget.
    private func handleTypoGate(rawContext: FocusedInputSnapshot, workID: UInt64) -> Bool {
        let lastGated = lastGatedPrecedingText
        lastGatedPrecedingText = rawContext.precedingText
        // The writer deleted back to a word they finished earlier. That word was judged at its
        // own space; judged again as "just finished" its bar came back (or its fix was typed)
        // in the middle of a rewrite, and the bar took the word strip down with it.
        if let lastGated, Self.isDeletedBackToAFinishedWord(rawContext.precedingText, from: lastGated) {
            preparedTypoGate = nil
            candidateOfferPresenter?.dismissChoices()
            noteTextForWordStrip(rawContext)
            return false
        }
        if let dismissed = dismissedTypo {
            if dismissed.covers(precedingText: rawContext.precedingText) {
                // Escape on the bar: no bar and no fix for this word, as if it were spelled right.
                preparedTypoGate = nil
                candidateOfferPresenter?.dismissChoices()
                noteTextForWordStrip(rawContext)
                return false
            }
            dismissedTypo = nil
        }
        let inputs = takePreparedTypoGate(precedingText: rawContext.precedingText, textAfter: rawContext.trailingText)
            ?? TypoGateInputs(
                dependencies: spellingEngineDependencies,
                precedingText: rawContext.precedingText,
                textAfter: rawContext.trailingText
            )
        let decision = timedDecision { inputs.decide(settings: typoGateSettings(before: rawContext.precedingText)) }
        traceTyping("decided")
        return carryOut(decision, inputs: inputs, rawContext: rawContext, workID: workID)
    }

    /// Acts on the gate's decision; returns true when the word is now owned by a fix, the bar, or a
    /// suppression, so no continuation is generated for it.
    private func carryOut(
        _ decision: TypoGateDecision,
        inputs: TypoGateInputs,
        rawContext: FocusedInputSnapshot,
        workID: UInt64
    ) -> Bool {
        // Whatever was decided for the text before this one is out of date.
        heldSpellingBar?.cancel()
        heldSpellingBar = nil
        if case let .applyCorrection(word, correctedWord) = decision {
            // The fix for this word in this place was already typed and the app has not shown
            // it yet: this read is the text from before it (`AutoFixOutcomeTracker.isAwaitingFix`).
            guard !autoFixOutcomes.isAwaitingFix(
                in: rawContext.precedingText, field: rawContext.focusChangeSequence, element: rawContext.elementIdentifier
            ) else {
                return true
            }
            defer { reportDecision(decision, inputs: inputs, precedingText: rawContext.precedingText) }
            // Nothing may sit between the decision and the keys that type the fix: closing the word
            // strip or the spelling bar is panel work that has measured 50-140 ms on a busy main
            // thread, long enough for the writer's next key to land first. The fix goes out, then
            // `applyAutomaticCorrection` closes the panels.
            applyAutomaticCorrection(typoWord: word, correctedWord: correctedWord, rawContext: rawContext, workID: workID)
            return true
        }
        if holdsBack(decision, precedingText: rawContext.precedingText) {
            // The word is unfinished and the writer may be in the middle of typing it: the strip
            // keeps the word, and the bar comes only if they stop (`holdSpellingBar`).
            candidateOfferPresenter?.dismissChoices()
            noteTextForWordStrip(rawContext)
            holdSpellingBar(inputs: inputs, rawContext: rawContext)
            return false
        }
        if decision == .proceed {
            candidateOfferPresenter?.dismissChoices()
            noteTextForWordStrip(rawContext)
            return false
        }
        return present(decision, inputs: inputs, rawContext: rawContext, workID: workID)
    }

    /// True for a decision about an unfinished word that puts the spelling bar up (or flags the
    /// word with nothing to offer) while the word strip is on. Such a bar is not shown at once.
    ///
    /// Why: the gate judges the word on every key, so from the first slipped letter each key drew
    /// a bar, and each bar took the strip down. On one recorded day of real typing that was 1,173
    /// bars, two in three with another first word than the one before, seven in ten replaced
    /// within 200 ms, and in 88 of 201 automatic fixes a bar stood for 76 ms on the last letter
    /// before the fix at the space removed it. Nobody reads a panel that fast (a bar was acted on
    /// after a second, never under 200 ms), and to the writer it was the strip vanishing as they
    /// typed. Meanwhile the strip, which forgives a slip in the letters typed, held the intended
    /// word more often than those bars did.
    ///
    /// So inside a word the strip stays, and the bar waits for a pause. A finished word is
    /// decided at once, as before: that is where fixes are made.
    ///
    /// Only with the strip on. Without it the old rule stands, because there the bar is all the
    /// help there is, and ghost text must not continue a misspelled word.
    private func holdsBack(_ decision: TypoGateDecision, precedingText: String) -> Bool {
        guard wordPredictionPresenter?.replacesGhostText == true else { return false }
        switch decision {
        case .proceed, .applyCorrection, .offerRealWordFix:
            return false
        case .suppress, .offerCorrection, .offerRankedCorrection, .offerChoices:
            return TypoGate.isMidWord(precedingText)
        }
    }

    /// Shows the bar for an unfinished word once the writer has stopped for `midWordBarHoldSeconds`
    /// with the field still as it was judged. The next key cancels it (`handleInputEvent`), and
    /// so does any newer decision (`carryOut`). The fixes are ranked only now: nearly every one of
    /// these waits is cancelled by the next key. A word with nothing to offer shows nothing later
    /// either; it only no longer costs the strip.
    private func holdSpellingBar(inputs: TypoGateInputs, rawContext: FocusedInputSnapshot) {
        let held = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.heldSpellingBar = nil
            guard let context = self.focusModel.snapshot.context,
                  context.precedingText == rawContext.precedingText, context.trailingText == rawContext.trailingText,
                  self.dismissedTypo == nil, SyntheticEventPoster.secondsUntilSettled <= 0,
                  self.currentDisabledReason(focusSnapshot: self.focusModel.snapshot) == nil else { return }
            let decision = self.timedDecision { inputs.decideHeldWord() }
            guard decision != .proceed, decision != .suppress else { return }
            // The strip already lists this fix, one Tab or Option+digit away. Swapping it for a
            // bar that says the same, and back again at the next letter, is the flicker a
            // writer who pauses inside a word used to get on every pause.
            if let fix = Self.firstFix(in: decision), self.wordPredictionPresenter?.isOffering(fix) == true { return }
            // Escape on the strip said "not for this word". A bar for the same word at the
            // next pause was the thing they had just dismissed coming back in another shape.
            if self.wordPredictionPresenter?.isSilencedForThisWord == true { return }
            _ = self.present(decision, inputs: inputs, rawContext: context, workID: self.currentWorkID)
        }
        heldSpellingBar = held
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.midWordBarHoldSeconds, execute: held)
    }

    /// Keeps an offer for a finished word in case the writer types past it (`PassedOffers`). Noted at
    /// the key and again when the bar is drawn: in an app that is slow to show keys the bar for a
    /// word is often never drawn, the next letter being there already when the word is first read.
    private func rememberOffer(_ decision: TypoGateDecision, precedingText: String) {
        guard let sentenceFixPresenter, !TypoGate.isMidWord(precedingText),
              dismissedTypo?.covers(precedingText: precedingText) != true else { return }
        let typed: String, options: [String]
        switch decision {
        case let .offerCorrection(word, correctedWord):
            (typed, options) = (word, [correctedWord])
        case let .offerRankedCorrection(word, candidates), let .offerChoices(word, candidates):
            (typed, options) = (word, candidates.map(\.term).filter { $0 != word })
        // A real word that looks wrong here is a guess about meaning, not a slip: asked once, by the bar.
        case .offerRealWordFix, .applyCorrection, .proceed, .suppress:
            return
        }
        sentenceFixPresenter.noteOffer(
            typed: typed, options: Array(options.prefix(2)),
            textBefore: CurrentWordExtractor.textBeforeTrailingWord(in: precedingText) ?? ""
        )
    }

    /// The word a decision would put first in the spelling bar, when it offers one.
    private static func firstFix(in decision: TypoGateDecision) -> String? {
        switch decision {
        case let .offerCorrection(_, correctedWord):
            return correctedWord
        case let .offerRankedCorrection(_, candidates), let .offerChoices(_, candidates), let .offerRealWordFix(_, candidates):
            return candidates.first?.term
        case .proceed, .suppress, .applyCorrection:
            return nil
        }
    }

    /// Hands the word to the spelling bar (or holds a flagged word with nothing to offer): the
    /// strip steps aside, the record is told, and the bar is drawn. True, because the word is now
    /// owned and no continuation is generated for it.
    private func present(
        _ decision: TypoGateDecision,
        inputs: TypoGateInputs,
        rawContext: FocusedInputSnapshot,
        workID: UInt64
    ) -> Bool {
        // The spelling bar or a suppressed typo owns this word; predictions wait.
        wordPredictionPresenter?.hidePredictions(because: "the spelling bar or a held slip has this word")
        rememberOffer(decision, precedingText: rawContext.precedingText)
        reportDecision(decision, inputs: inputs, precedingText: rawContext.precedingText)

        switch decision {
        case .proceed:
            return false
        case .suppress:
            candidateOfferPresenter?.dismissChoices()
            clearSuggestion()
            hideOverlay(reason: "Overlay hidden because the current word looks misspelled.")
            state = .idle
            logStage(
                "typo-suppressed",
                workID: workID,
                message: "Skipped generation because the current word looks misspelled."
            )
            return true
        case let .offerCorrection(word, correctedWord):
            presentSpellingBar(
                typo: word,
                candidates: [SpellingCandidate(term: correctedWord, score: 1)],
                inputs: inputs,
                rawContext: rawContext,
                workID: workID
            )
            return true
        case let .offerRankedCorrection(word, candidates), let .offerChoices(word, candidates):
            presentSpellingBar(typo: word, candidates: candidates, inputs: inputs, rawContext: rawContext, workID: workID)
            return true
        case let .offerRealWordFix(word, candidates):
            presentSpellingBar(
                typo: word,
                candidates: candidates,
                inputs: inputs,
                rawContext: rawContext,
                workID: workID,
                keepKey: inputs.realWordKeepKey(for: word)
            )
            return true
        case .applyCorrection:
            // Handled above, before any panel work.
            return true
        }
    }

    /// Tells the training record what was decided about the word and on what evidence. Does nothing
    /// (not even the lookups) when nobody listens. For a fix typed without asking it runs after the
    /// fix's keys have gone out (see `carryOut`), so the record never delays a fix.
    private func reportDecision(_ decision: TypoGateDecision, inputs: TypoGateInputs, precedingText: String) {
        guard let onSpellingDecision else { return }
        let typed: String
        let action: String
        var offered: [SpellingCandidate] = []
        switch decision {
        case .proceed:
            return
        case .suppress:
            guard let word = CurrentWordExtractor.extractTrailingWord(from: precedingText)?.result.word else { return }
            (typed, action) = (word, "held")
        case let .applyCorrection(word, correctedWord):
            (typed, action) = (word, "fixed")
            offered = [SpellingCandidate(term: correctedWord, score: 1)]
        case let .offerCorrection(word, correctedWord):
            (typed, action) = (word, "offered")
            offered = [SpellingCandidate(term: correctedWord, score: 1)]
        case let .offerRankedCorrection(word, candidates):
            (typed, action, offered) = (word, "offered", candidates)
        case let .offerChoices(word, candidates):
            (typed, action, offered) = (word, "offeredChoices", candidates)
        case let .offerRealWordFix(word, candidates):
            (typed, action, offered) = (word, "offeredWrongWord", candidates)
        }
        // The ranked list behind the decision says more than the decision: the runners-up and
        // their scores. It is there for a finished word; mid-word only the offer itself is.
        let ranked = inputs.rankedCandidates(forFinishedWord: typed).map(\.candidate)
        let candidates = (ranked.isEmpty ? offered : ranked).prefix(SpellingDecisionRecord.maximumCandidates)
        let before = CurrentWordExtractor.textBeforeTrailingWord(in: precedingText) ?? ""
        var record = SpellingDecisionRecord(
            typed: typed, action: action,
            candidates: candidates.map { .init(term: $0.term, score: ($0.score * 1000).rounded() / 1000) },
            confidence: inputs.autoFixConfidence(typed).map { ($0 * 1000).rounded() / 1000 },
            before: StripUseTracker.sentenceSoFar(before)
        )
        record.fit = inputs.fitInSentence(typed).map { ($0 * 1000).rounded() / 1000 }
        if let habit = inputs.habit(for: typed) {
            record.habit = habit.how
            record.uses = habit.uses
            record.rival = habit.rival
        }
        record.midWord = TypoGate.isMidWord(precedingText)
        onSpellingDecision(record)
    }

    /// Called by the host-publish wait when the field shows what a key did: from here the spelling
    /// stages may take one look at this field (see `TypedTextCheck`). No field at the key (`nil`)
    /// means there is no telling where the key went, so nothing is handed over.
    func noteTypedTextPublished(inField field: UInt64?, pollGeneration: UInt64) {
        typedTextCheck = field.map { TypedTextCheck(field: $0, pollGeneration: pollGeneration) }
    }

    /// Whether the spelling stages may look at `context`, asked by both routes into them (the fast
    /// lane and `runSpellingStages`). Yes in two cases, both in the field the key went to:
    /// a key's text was published and has not been looked at yet, or the field still reads
    /// exactly the text that was looked at after a key. Every other prediction (screen text
    /// became ready, a setting changed, the caret was clicked somewhere else) finds text nobody
    /// just typed and gets no.
    ///
    /// A yes for a first look records the text, so the question can be asked again for it.
    private func claimTypedText(in context: FocusedInputSnapshot) -> Bool {
        guard var check = typedTextCheck else {
            CotabbyLogger.suggestion.debug("Spelling skipped: no key was published into a known field")
            return false
        }
        guard check.field == context.focusChangeSequence else {
            CotabbyLogger.suggestion.debug(
                "Spelling skipped: the key went to field \(check.field), the read is of field \(context.focusChangeSequence)"
            )
            return false
        }
        if let checkedPrecedingText = check.checkedPrecedingText {
            let isTheSameText = checkedPrecedingText == context.precedingText
            if !isTheSameText { CotabbyLogger.suggestion.debug("Spelling skipped: the text changed since its look") }
            return isTheSameText
        }
        // A first look belongs to the wait that published the key. If that wait's work was
        // cancelled since (the field got disabled, a panel took over, focus left the app), the
        // caret may be anywhere by now.
        guard check.pollGeneration == hostPublishPollGeneration else {
            CotabbyLogger.suggestion.debug("Spelling skipped: the wait that published the key was cancelled")
            return false
        }
        check.checkedPrecedingText = context.precedingText
        typedTextCheck = check
        return true
    }

    /// The typo gate for the word at the caret, then the sentence pass. True when the gate took
    /// the turn (it fixed or offered something), so no continuation is generated. Skipped
    /// entirely unless a key of the writer put this text in this field (see `TypedTextCheck`).
    private func runSpellingStages(rawContext: FocusedInputSnapshot, workID: UInt64) -> Bool {
        guard claimTypedText(in: rawContext) else { return false }
        if handleTypoGate(rawContext: rawContext, workID: workID) {
            return true
        }
        // After the gate, so a sentence rewrite never races an edit the gate just made to the last word.
        sentenceFixPresenter?.noteTypedText(
            rawContext.precedingText,
            caretRect: rawContext.caretRect,
            focusChangeSequence: rawContext.focusChangeSequence
        )
        return false
    }

    /// Learns from the writer going back and retyping a misspelled word: the pair is recorded as an
    /// accepted fix, so after a couple of times Cotabby makes it on its own. Edits Cotabby itself
    /// just made are excluded by resetting the detector while its own keys are landing.
    private func noticeSelfCorrections(precedingText: String) {
        if SyntheticEventPoster.secondsSinceDrained < Self.ownEditQuietSeconds {
            selfCorrections.reset()
        }
        let corrector = symSpellCorrector
        guard let correction = selfCorrections.observe(precedingText, isPlausible: { typed, corrected in
            SelfCorrectionDetector.isPlausibleFix(typed: typed, corrected: corrected) { corrector.isDictionaryWord($0) }
        }) else { return }
        personalCorrectionMemory?.recordAccepted(typo: correction.typed, replacement: correction.corrected)
        correctionJournal?.record(.selfCorrected, typed: correction.typed, final: correction.corrected)
        CotabbyLogger.suggestion.debug("Learned a self-correction: \(correction.typed) -> \(correction.corrected)")
    }

    /// Feeds the word strip unless another Cotabby card owns the caret; two panels would stack.
    /// True when `text` is `earlier` with its end deleted and stops right after a finished word.
    static func isDeletedBackToAFinishedWord(_ text: String, from earlier: String) -> Bool {
        guard let earlier = CaretWindowStart.realigned(earlier, to: text), text.count < earlier.count, earlier.hasPrefix(text),
              let last = text.last else { return false }
        return last.isWhitespace || last.isPunctuation
    }

    /// A key that was held down has been let go. In an app that keeps up, the field already held
    /// its final text by then, so the wait for the app to publish saw no change and drew nothing:
    /// after holding Backspace over a few words the writer had no strip until they typed again.
    func feedWordStripAfterHeldKey() {
        focusModel.refreshNow()
        guard let context = focusModel.snapshot.context, !context.isSecure,
              SuggestionRequestFactory.shouldGenerateSuggestion(for: context.precedingText) else { return }
        noteTextForWordStrip(context)
    }

    func noteTextForWordStrip(_ context: FocusedInputSnapshot) {
        guard !isInlinePanelOwningKeys else {
            wordPredictionPresenter?.hidePredictions(because: "another panel has the keys")
            return
        }
        wordPredictionPresenter?.noteTypedText(
            context.precedingText,
            caretRect: context.caretRect,
            focusChangeSequence: context.focusChangeSequence
        )
    }

    /// Teaches the personal history from how the writer reacted to earlier auto-fixes: a fix they
    /// typed past is recorded as accepted, one they undid marks the typed word as intended so it is
    /// never auto-fixed again.
    private func settleAutoFixOutcomes(precedingText: String, sentLine: String? = nil) {
        let context = focusModel.snapshot.context
        let outcomes = autoFixOutcomes.observe(
            precedingText, field: context?.focusChangeSequence ?? 0, trailingText: context?.trailingText ?? "",
            element: context?.elementIdentifier, sentLine: sentLine
        )
        for outcome in outcomes {
            // A capital added to a word spelled right: no spelling was fixed, so nothing counts for
            // or against a habit or the thresholds. The capital taken back is the writer saying the
            // word is meant in lowercase: here at once, and everywhere once they have said it twice.
            if outcome.typo == outcome.fix {
                if outcome.kind == .reverted {
                    personalCorrectionMemory?.recordCapitalTakenBack(outcome.typo)
                    dismissedTypo = DismissedTypo(precedingText: precedingText)
                }
                continue
            }
            switch outcome.kind {
            case .confirmed:
                personalCorrectionMemory?.recordAccepted(typo: outcome.typo, replacement: outcome.fix)
                correctionJournal?.record(.autoFixKept, typed: outcome.typo, final: outcome.fix)
            case .reverted:
                // A habit is taken down a step; anything else was a guess, and the word is kept.
                if personalCorrectionMemory?.demoteHabit(typo: outcome.typo, fix: outcome.fix) != true {
                    personalCorrectionMemory?.recordKept(outcome.typo)
                }
                qualityMetricsStore.recordCorrectionReverted()
                correctionJournal?.record(.autoFixUndone, typed: outcome.typo, final: outcome.typo, offered: outcome.fix)
                // The writer deleted the fix and typed their word again, here. A habit of
                // twenty uses is only halved by that and stays automatic, so the gate, asked
                // about the same word in the same place a moment later, typed the fix a second
                // time, and a third: only three refusals in a row stopped it. This word in
                // this place is left alone, like one waved off with Escape on the bar.
                dismissedTypo = DismissedTypo(precedingText: precedingText)
            case .replaced:
                noteReplacedAutoFix(outcome)
            }
            CotabbyLogger.suggestion.debug("Auto-fix \(outcome.typo) -> \(outcome.fix) \(outcome.kind)")
        }
    }

    /// The writer changed an automatic fix into a third word. That says the fix was wrong only
    /// when the third word could be what the slip was meant as (the same test as for a word
    /// the writer retypes themselves). Then it counts against the fix and teaches the word.
    ///
    /// It used to count against the fix whatever the third word was. Two everyday edits are
    /// not that. Building on the fix: `teh ` becomes `the `, the writer takes the space back
    /// and types `y`; `they` starts with the fix, which was right as far as it went. And
    /// rewording: `the` deleted to write `however`. Each of those took a habit down a step
    /// (a slip fixed sixty times went back to asking) and raised the bar every automatic fix
    /// has to clear, so the writer was asked more often everywhere for having changed their mind.
    private func noteReplacedAutoFix(_ outcome: AutoFixOutcome) {
        let corrector = symSpellCorrector
        let isDictionaryWord: (String) -> Bool = { corrector.isDictionaryWord($0) }
        guard let meant = outcome.replacement,
              Self.saysTheFixWasWrong(replacement: meant, typo: outcome.typo, fix: outcome.fix, isDictionaryWord: isDictionaryWord)
        else { return }
        qualityMetricsStore.recordCorrectionReverted()
        personalCorrectionMemory?.recordReplacedFix(typo: outcome.typo, fix: outcome.fix, meant: meant)
        correctionJournal?.record(.autoFixReplaced, typed: outcome.typo, final: meant, offered: outcome.fix)
    }

    /// True when the word the writer put where an automatic fix stood is another reading of
    /// the slip: not the fix with more letters on it, and close enough to what they typed.
    static func saysTheFixWasWrong(replacement: String, typo: String, fix: String, isDictionaryWord: (String) -> Bool) -> Bool {
        guard !replacement.lowercased().hasPrefix(fix.lowercased()) else { return false }
        return SelfCorrectionDetector.isPlausibleFix(typed: typo, corrected: replacement, isWord: isDictionaryWord)
    }

    var spellingEngineDependencies: SpellingEngineDependencies {
        SpellingEngineDependencies(
            spellChecker: spellChecker,
            symSpellCorrector: symSpellCorrector,
            languageResolver: spellingLanguageResolver,
            enabledLanguages: { [settingsSnapshot] in
                SpellingDictionaryCatalog.languages(for: settingsSnapshot.enabledSpellingDictionaryCodes)
            },
            memory: personalCorrectionMemory,
            bigrams: bigramContextModel,
            refiner: wordIntentRefiner,
            textBeginsMidField: focusModel.snapshot.context?.textBeginsMidField ?? false,
            isCaretInDrawnCode: { [focusModel] in
                // A native text view draws no code blocks, and asking one is a wasted round trip.
                guard let context = focusModel.snapshot.context, context.isWebContentField else { return false }
                let word = context.precedingText.split(whereSeparator: \.isWhitespace).last.map(String.init) ?? ""
                return AXHelper.isDrawnAsCode(
                    beforeCaret: context.caretRect, word: word, processIdentifier: context.processIdentifier
                )
            },
            personalPairCount: personalPhraseModel.map { phrases in
                { phrases.pairCount(first: $0, second: $1) }
            },
            personalWordUses: personalPhraseModel.map { phrases in { phrases.uses(of: $0) } },
            sentenceContextScore: nextWordModel.map { model in
                { NextWordPredictor.contextScore(of: $1, after: $0, model: model) }
            },
            sentenceContextScorer: nextWordModel.map { model in
                { NextWordPredictor.contextScorer(after: $0, model: model) }
            },
            personalWords: personalVocabulary.map { vocabulary in { vocabulary.matches(for: $0) } },
            autoFixModel: autoFixModel,
            keyboardFixModel: keyboardFixModel,
            wordLikelihoods: wordLikelihoods,
            wrongWordModel: wrongWordModel,
            americanSpellings: americanSpellings,
            technicalTerms: technicalTerms,
            isListedWord: myWords.map { list in { list.contains($0) } },
            isStartOfListedWord: myWords.map { list in { list.hasWord(startingWith: $0) } },
            isSystemShortcut: { [systemTextShortcuts] in systemTextShortcuts.contains($0) },
            // The strip's own lookup: a listed term's capitals (`api` is API), else the writer's.
            usualCasing: { [technicalCapitals, personalVocabulary] word in
                technicalCapitals[word] ?? personalVocabulary?.preferredCasing(of: word)
            }
        )
    }

    /// The words of `sentence` (lowercased) that must not be learned as the writer's, because the
    /// local proofreader would offer to change them; nil when it would change the sentence on its
    /// own, which means this is not the text the writer ends up with.
    func wordsNotToLearn(in sentence: String) -> Set<String>? {
        let result = proofreadLocally(FinishedSentence(sentence: sentence + ".", trailingWhitespace: " ", precedingContext: ""))
        guard !result.hasAutoFixes else { return nil }
        return Set(result.flags.map { $0.typed.lowercased() })
    }

    /// The words of a line the writer finished that Cotabby flags as misspelled and is not sure
    /// how to fix: candidates for being the writer's own words (`PersonalCorrectionMemory
    /// .recordLeftStanding`). Each word once, as written.
    ///
    /// Left out: words inside paths, identifiers and other joined tokens, the certain
    /// misspellings (`teh`, `dont`), and a word the engine has a confident fix for. Such a word
    /// standing in a finished line is a slip that got through, not a word to learn; only where
    /// the engine itself has no good answer does "the writer keeps writing it" count for more.
    func wordsLeftStanding(in sentence: String) -> [String] {
        TypoGateInputs.wordsLeftStanding(in: sentence, dependencies: spellingEngineDependencies, settings: typoGateSettings())
    }

    /// The instant on-device proofread of a finished sentence (see `LocalSentenceProofreader`).
    func proofreadLocally(_ finished: FinishedSentence) -> LocalProofreadResult {
        LocalSentenceProofreader.proofread(finished.sentence, checks: sentenceChecks)
    }

    /// What the sentence model's answer means for a finished sentence: which of its changed words to
    /// type in place and which to offer for review (see `SentenceModelGate`). A word the dictionary
    /// or the writer's own vocabulary knows needs a surer model before it is replaced.
    func proofread(_ finished: FinishedSentence, modelOutput: SentenceModelOutput) -> LocalProofreadResult? {
        let isTypo = sentenceChecks.isTypo
        // Left as typed: a word the writer kept when a fix was offered or undid a fix of (their
        // explicit answer), and a term of the bundled technical vocabulary, which is spelled right
        // by definition and which a model trained on general text likes to turn into an everyday
        // word. The learned vocabulary is not on this list: it can hold a misspelling the writer
        // never noticed, and that must stay fixable.
        let memory = personalCorrectionMemory, vocabulary = personalVocabulary, corrector = symSpellCorrector
        let technical = technicalTerms
        let listed = myWords
        let isWritersOwn: (String) -> Bool = {
            memory?.isKept($0) == true || technical.contains($0.lowercased()) || listed?.contains($0) == true
        }
        let words = SentenceModelGate.WordChecks(
            isInDictionary: { corrector.isDictionaryWord($0.lowercased()) || vocabulary?.preferredCasing(of: $0) != nil },
            isWritersOwn: isWritersOwn
        )
        if let onSentencePass {
            onSentencePass(
                finished.sentence,
                SentenceModelGate.judgments(typed: finished.sentence, output: modelOutput, isKnownWord: { !isTypo($0) }, words: words)
            )
        }
        return SentenceModelGate.result(typed: finished.sentence, output: modelOutput, isKnownWord: { !isTypo($0) }, words: words)
    }

    private var sentenceChecks: LocalSentenceProofreader.Checks {
        TypoGateInputs.sentenceChecks(
            dependencies: spellingEngineDependencies,
            settings: TypoGate.Settings(
                suppressCompletionsOnTypo: true,
                offerTypoCorrections: settingsSnapshot.offerTypoCorrections,
                automaticallyFixTypos: settingsSnapshot.automaticallyFixTypos,
                autoApplyMinimumConfidence: autoFixModel?.threshold
            )
        )
    }

    /// Shows the iPhone-style bar (`"typed"` | best | runner-up) and, when the local evidence was
    /// not decisive, asks Jev to reorder it from the sentence's meaning.
    private func presentSpellingBar(
        typo: String,
        candidates: [SpellingCandidate],
        inputs: TypoGateInputs,
        rawContext: FocusedInputSnapshot,
        workID: UInt64,
        keepKey: String? = nil
    ) {
        cancelPredictionWork()
        clearSuggestion()
        hideOverlay(reason: "Overlay hidden while the spelling bar is open.")
        state = .idle
        // Three fixes: in the end-to-end writer simulation (`cotabby-spell --writer`) a third slot left
        // 8% fewer misspellings in the text than two, and a fourth added almost nothing.
        let fixes = candidates.filter { $0.term != typo }.prefix(3)
        var offer = CandidateOffer(
            source: .spelling(typo: typo),
            candidates: [typo] + fixes.map(\.term),
            scores: [0] + fixes.map { min(max($0.score, 0), 1) },
            caretRect: rawContext.caretRect,
            focusChangeSequence: rawContext.focusChangeSequence
        )
        offer.preferredIndex = fixes.isEmpty ? 0 : 1
        offer.keepKey = keepKey
        offer.isContextRefined = inputs.usedJevVerdict
        candidateOfferPresenter?.presentChoices(offer)
        traceTyping("bar shown")
        if !inputs.usedJevVerdict {
            inputs.requestJevVerdict(typo: typo, candidates: candidates, includesTypedWord: keepKey != nil)
        }
        logStage(
            "typo-bar-ready",
            workID: workID,
            message: "Offered \(fixes.count) spelling fixes\(inputs.usedJevVerdict ? " ordered by Jev" : "") "
                + "\(Self.elapsedMilliseconds(since: lastTypingKeystrokeUptimeNanoseconds)) ms after the key.",
            normalizedOutput: fixes.map(\.term).joined(separator: " | ")
        )
    }

    /// Collapses native typo detection and correction availability into the seam guard's single
    /// spelling contract. Keeping this adapter at the orchestration boundary lets the pure guard
    /// express its policy without knowing about `NSSpellChecker` or accepting contradictory hooks.
    private func completionSpellingAssessment(
        for word: String
    ) -> CompletionSeamGuard.SpellingAssessment {
        // A word on the writer's own list is spelled right whatever the system checker says. The
        // language model is told those words and completes them, and the completion was then
        // thrown away here as a misspelling. A word the writer chose to keep is the same.
        guard myWords?.contains(word) != true, personalCorrectionMemory?.isKept(word) != true,
              spellChecker.isTypo(word) else {
            return .known
        }
        return spellChecker.bestCorrection(for: word) == nil
            ? .uncorrectableTypo
            : .correctableTypo
    }

    /// Whether a word offered a fix a moment ago still needs one: not since kept or put on the list.
    func isStillASlip(_ word: String) -> Bool {
        completionSpellingAssessment(for: word) != .known
    }

    /// Replaces a completed typo after Space without creating a visible correction session.
    ///
    /// Automatic mutation is intentionally limited to a committed word boundary. The shared planner
    /// revalidates the exact trailing word and requires that Space to still be present, so a stale AX
    /// snapshot or a user who resumed typing cannot make Cotabby delete an unrelated suffix.
    /// An automatic fix owns the word, so the word strip and any spelling bar for it go away.
    private func closePanelsForAutomaticCorrection() {
        wordPredictionPresenter?.hidePredictions(because: "an automatic fix is being typed")
        candidateOfferPresenter?.dismissChoices()
        traceTyping("panels closed")
    }

    /// - Returns: whether the fix was typed.
    @discardableResult
    private func applyAutomaticCorrection(
        typoWord: String,
        correctedWord: String,
        rawContext: FocusedInputSnapshot,
        workID: UInt64,
        fromKeys: FixFromKeys? = nil
    ) -> Bool {
        let liveContext = interactionState.materializeContext(from: rawContext)
        latestGenerationNumber = liveContext.generation
        // Re-read before editing when the capture is not fresh: the host (or macOS's own autocorrect)
        // may have changed the word since a debounced snapshot, and backspacing over a different word
        // would garble the text. A capture taken milliseconds ago for this same cycle is reused; a
        // second walk would only delay the fix past the writer's next key.
        // A fix made from the keys (`typeFixFromKeys`) has no read to wait for: the field is
        // behind, and the text is the one the keys left.
        traceTyping("fix chosen")
        let livePrecedingText: String
        if let fromKeys {
            livePrecedingText = fromKeys.text
        } else {
            focusModel.refreshIfStale(maxAgeMilliseconds: Self.freshSnapshotReuseWindowMilliseconds)
            livePrecedingText = focusModel.snapshot.context.map { current in
                current.focusChangeSequence == rawContext.focusChangeSequence ? current.precedingText : ""
            } ?? rawContext.precedingText
            // The writer has typed on and the field does not show it yet. The fix's Backspaces
            // would be counted on this read and land after those keys, on other characters.
            guard wordPredictionPresenter?.canPlaceAnEdit(on: livePrecedingText) != false else {
                noteFixNotTyped("writerTypedOn", typoWord: typoWord, precedingText: livePrecedingText)
                return false
            }
        }
        guard let replacement = TypoCorrectionReplacementPlanner.plan(
            precedingText: livePrecedingText,
            expectedTypo: typoWord,
            correctedWord: correctedWord,
            requiresTrailingSpace: true
        ) else {
            noteFixNotTyped("targetChanged", typoWord: typoWord, precedingText: rawContext.precedingText)
            closePanelsForAutomaticCorrection()
            clearSuggestion()
            hideOverlay(reason: "Overlay hidden because the automatic correction target changed.")
            state = .idle
            logStage(
                "typo-auto-correction-stale",
                workID: workID,
                generation: liveContext.generation,
                message: "Skipped automatic correction because the completed word no longer matched."
            )
            return false
        }

        // The plan counts the Space that finished the word. When that Space is being kept from
        // the app it was never typed there, and it is one key press: one Backspace fewer.
        let spaceWithheld = fromKeys?.inPlaceOfLastKey == true
        guard suggestionInserter.replace(
            deletingUTF16Count: replacement.backspaceCount - (spaceWithheld ? 1 : 0),
            with: replacement.replacementText
        ) else {
            let message = suggestionInserter.lastErrorMessage ?? "Automatic correction insertion failed."
            noteFixNotTyped("notTyped", typoWord: typoWord, precedingText: livePrecedingText)
            closePanelsForAutomaticCorrection()
            cancelPredictionWork()
            clearSuggestion(clearDiagnostics: true)
            hideOverlay(reason: "Overlay hidden because automatic correction insertion failed.")
            state = .idle
            logStage(
                "typo-auto-correction-failed",
                workID: workID,
                generation: liveContext.generation,
                message: message,
                normalizedOutput: correctedWord
            )
            return false
        }

        noteFixRoute(spaceWithheld ? "atKey" : fromKeys == nil ? "afterRead" : "fromKeys", typoWord: typoWord, in: livePrecedingText)
        let fixedAfterMilliseconds = Self.elapsedMilliseconds(since: lastTypingKeystrokeUptimeNanoseconds)
        traceTyping("fix typed")
        // The strip's record of the keys moves on to the fixed text, so the word from before
        // the fix, when a slow app reports it afterwards, is known for what it is.
        let units = Array(livePrecedingText.utf16)
        let kept = String(decoding: units.dropLast(replacement.backspaceCount), as: UTF16.self)
        let replaced = String(decoding: units.suffix(replacement.backspaceCount), as: UTF16.self)
        // After the keys, and before the flash below: the flash is skipped while the bar is up.
        // Before the strip hears of the fix: it draws the next word's strip then, and closing
        // the panels afterwards took that strip down again.
        closePanelsForAutomaticCorrection()
        wordPredictionPresenter?.noteFixTyped(replacement.replacementText, replacing: replaced, after: kept)
        focusModel.invalidateTransientCaretCaches()
        cancelPredictionWork()
        clearSuggestion(clearDiagnostics: false)
        hideOverlay(reason: "Overlay hidden because Cotabby automatically fixed a typo.")
        state = .idle
        autoFixOutcomes.noteAutoFix(
            typo: typoWord, fix: correctedWord, precedingText: livePrecedingText,
            field: focusModel.snapshot.context?.focusChangeSequence ?? 0,
            element: focusModel.snapshot.context?.elementIdentifier
        )
        qualityMetricsStore.recordCorrectionAutoApplied()
        candidateOfferPresenter?.flashAutoCorrection(
            typo: typoWord,
            correction: correctedWord,
            caretRect: liveContext.caretRect
        )
        logStage(
            "typo-auto-corrected",
            workID: workID,
            generation: liveContext.generation,
            message: "Automatically replaced the completed misspelled word \(fixedAfterMilliseconds) ms after the key.",
            normalizedOutput: correctedWord
        )
        // Synthetic replacement is asynchronous from the host editor's perspective. Poll until AX
        // publishes the corrected text before asking for the next continuation.
        schedulePredictionAfterHostPublishDelay()
        return true
    }

    /// macOS switched a keyboard tap off (`how`: `timeout` or `userInput`); keys pass Cotabby by
    /// until it is back on, which is one way a Tab on the strip reaches the app instead. Also the
    /// hold on typing during one of Cotabby's edits running its full length (`holdOverdue`), which
    /// the writer sees as a second and a half in which nothing they type appears. Noted
    /// for the training record only while Cotabby is at work in the field in front: paused,
    /// switched off for the app or in a password field, the record holds nothing, not even that
    /// a tap went off there.
    func noteTapSwitchedOff(_ how: String, tap: String) {
        guard currentDisabledReason(focusSnapshot: focusModel.snapshot) == nil else { return }
        var note = TrainingNote(kind: "tap", how: how)
        note.what = tap
        onTrainingNote?(note)
    }

    /// A fix was decided and not typed; the training record hears why (`TrainingNote`). Without
    /// this the record shows a decision `fixed` and a word that stayed as typed, which reads as
    /// a fix the writer undid.
    private func noteFixNotTyped(_ reason: String, typoWord: String, precedingText: String) {
        note(kind: "fixMiss", how: reason, typoWord: typoWord, precedingText: precedingText)
    }

    /// Which of the three routes typed a fix. They differ in what the app had seen of the word
    /// by then, and that is what decides whether an autocorrect of the app's own could have got
    /// to the word first: `atKey` (the Space that finished the word was kept from the app and
    /// the fix typed in its place, so the app never saw the slip finished), `fromKeys` (typed
    /// from the keys after the Space had gone to the app) or `afterRead` (typed once the app
    /// had reported the word). With the `edit` note that follows it, the record says how each
    /// route's fixes landed, app by app.
    private func noteFixRoute(_ route: String, typoWord: String, in precedingText: String) {
        note(kind: "fixRoute", how: route, typoWord: typoWord, precedingText: precedingText)
    }

    private func note(kind: String, how: String, typoWord: String, precedingText: String) {
        var note = TrainingNote(kind: kind, how: how)
        note.word = typoWord
        note.before = StripUseTracker.sentenceSoFar(CurrentWordExtractor.textBeforeTrailingWord(in: precedingText) ?? "")
        onTrainingNote?(note)
    }

    /// Presents a native spell-checker correction as a replace-the-word suggestion, with no model
    /// generation. The session carries `.correction(typoWord:)` so the acceptance
    /// path swaps the typo for the fix, and the overlay renders green so the user can tell at a
    /// glance that accepting replaces their last word rather than extending it.
    private func presentCorrection(
        typoWord: String,
        correctedWord: String,
        rawContext: FocusedInputSnapshot,
        workID: UInt64
    ) {
        let liveContext = interactionState.materializeContext(from: rawContext)
        latestGenerationNumber = liveContext.generation
        let session = interactionState.startSession(
            fullText: correctedWord,
            liveContext: liveContext,
            latency: 0,
            kind: .correction(typoWord: typoWord)
        )
        state = .ready(text: session.remainingText, latency: 0)
        presentOverlay(
            text: session.remainingText,
            at: liveContext.caretRect,
            context: liveContext,
            isRightToLeft: TextDirectionDetector.isRightToLeft(liveContext.precedingText),
            isCorrection: true
        )
        logStage(
            "typo-correction-ready",
            workID: workID,
            generation: liveContext.generation,
            message: "Offered a native spell-checker correction for the current word.",
            normalizedOutput: correctedWord
        )
    }

    /// Empty-result bookkeeping for `apply`, extracted to keep that function inside the
    /// complexity budget as its guard chain grew.
    private func discardEmptyResult(_ result: SuggestionResult, workID: UInt64) {
        clearSuggestion()
        hideOverlay(reason: "Overlay hidden because the model returned an empty continuation.")
        state = .idle
        // The router already counted engine-attributed suppressions (normalizer, confidence
        // floor); only the unattributed "model produced nothing" case needs a ledger entry.
        if result.suppressionReason == nil {
            qualityMetricsStore.recordSuppressed(reason: "emptyUnattributed")
        }
        logStage(
            "empty-result",
            workID: workID,
            generation: result.generation,
            message: "Model returned an empty or whitespace-only continuation after normalization.",
            rawOutput: result.rawText,
            normalizedOutput: result.text
        )
    }

    private static func seamSuppressionReason(for verdict: CompletionSeamGuard.Verdict) -> String {
        switch verdict {
        case .seamMisspelling:
            return "seamMisspelling"
        case .leadingWordMisspelling:
            return "leadingWordMisspelling"
        case .junkPunctuationRun:
            return "seamJunkPunctuationRun"
        case .allow:
            return "unknownSeamGuardSuppression"
        }
    }

    /// Promotes a generated result to `ready` only when it is still fresh for the current field.
    func apply(result: SuggestionResult, workID: UInt64) async {

        // A suggestion that lands while a Cotabby panel owns Tab would give Tab two meanings.
        guard workController.isCurrent(workID), !isInlinePanelOwningKeys else {

            return
        }

        // Record every completed result, including output later suppressed by normalization or seam
        // checks. Those requests still consumed backend time and are exactly the evidence the next
        // debounce needs to avoid another burst of doomed HTTP work.
        lastLatencyByEngine[settingsSnapshot.selectedEngine] =
            Int((result.latency * 1_000).rounded())

        // The free-running focus poll keeps capturing while the engine generates, so a fresh
        // capture often already exists here; only pay a synchronous AX walk when it does not.
        // Any keystroke during generation bumped the work id (checked above), and non-keyboard
        // edits are caught by the generation guard below on the materialized context.
        focusModel.refreshIfStale(maxAgeMilliseconds: Self.freshSnapshotReuseWindowMilliseconds)
        let snapshot = focusModel.snapshot

        if let disabledReason = currentDisabledReason(focusSnapshot: snapshot) {

            disablePredictions(reason: disabledReason)
            return
        }

        guard let rawContext = snapshot.context else {

            disablePredictions(reason: snapshot.capability.summary)
            return
        }

        let liveContext = interactionState.materializeContext(from: rawContext)

        // Consume the tail recorded by a final-chunk accept. It gets exactly one shot to be
        // recognized as a stale echo on the regeneration scheduled right after acceptance.
        let pendingAcceptedTail = lastAcceptedTail
        lastAcceptedTail = nil

        // Generation numbers are our stale-result guard. If the text changed while the model was
        // thinking, we drop the answer instead of showing a suggestion for old content. One
        // exception: a speculative post-acceptance generation was built against text the host had
        // not published yet, so its generation predates the live one by construction. When the
        // live content now matches the signature the speculation was built against, the bet paid
        // off and the result is exactly current.
        let isPaidOffSpeculation = pendingSpeculativeSignature != nil
            && pendingSpeculativeSignature == liveContext.contentSignature
        if isPaidOffSpeculation {
            pendingSpeculativeSignature = nil
        }

        guard isPaidOffSpeculation || liveContext.generation == result.generation else {

            // Lifecycle discards are counted under their own reasons so `generated` always equals
            // `shown` plus the suppression histogram; without this, every drop here silently
            // inflated the generated count against the others.
            qualityMetricsStore.recordSuppressed(reason: "discardedStaleContext")
            logStage(
                "stale-drop",
                workID: workID,
                generation: result.generation,
                message: "Dropped stale result because live generation is \(liveContext.generation).",
                rawOutput: result.rawText,
                normalizedOutput: result.text
            )
            hideOverlay(reason: "Overlay hidden because a stale result was dropped.")
            return
        }

        guard !result.text.isEmpty else {
            discardEmptyResult(result, workID: workID)
            return
        }

        guard liveContext.selection.length == 0 else {
            clearSuggestion(clearDiagnostics: true)
            hideOverlay(reason: "Overlay hidden because text is selected.")
            state = .idle
            qualityMetricsStore.recordSuppressed(reason: "discardedSelection")
            logStage(
                "selected-text",
                workID: workID,
                generation: result.generation,
                message: "Ignored the suggestion because the current field has selected text.",
                rawOutput: result.rawText,
                normalizedOutput: result.text
            )
            return
        }

        // A regeneration that only re-proposes the just-accepted tail while the field still shows the
        // pre-acceptance text means our insert has not published yet. Drop it so the next accept can't
        // re-insert the same word and spin the final-word loop.
        if let pendingAcceptedTail,
           SuggestionSessionReconciler.isStaleAcceptanceEcho(
               resultText: result.text,
               acceptedChunk: pendingAcceptedTail.text,
               currentPrecedingText: liveContext.precedingText,
               acceptedPrecedingText: pendingAcceptedTail.precedingText
           ) {
            clearSuggestion(clearDiagnostics: false)
            hideOverlay(reason: "Overlay hidden because the regeneration only echoed the just-accepted text before the host published it.")
            state = .idle
            qualityMetricsStore.recordSuppressed(reason: "discardedAcceptEcho")
            logStage(
                "stale-accept-echo",
                workID: workID,
                generation: result.generation,
                message: "Dropped a regeneration that re-proposed the just-accepted tail before the host published the insert.",
                rawOutput: result.rawText,
                normalizedOutput: result.text
            )
            return
        }

        // Last line of defense before display: junk punctuation runs, mid-word splices, and newly
        // started words that the native checker can actually correct read as glitches, so showing
        // nothing beats showing them. The leading-word check is intentionally fail-open for names
        // and jargon with no correction candidate.
        let seamVerdict = CompletionSeamGuard.verdict(
            precedingText: liveContext.precedingText,
            completion: result.text,
            spellingAssessment: { self.completionSpellingAssessment(for: $0) }
        )
        if seamVerdict != .allow {
            clearSuggestion()
            hideOverlay(reason: "Overlay hidden because the completion failed the seam guard.")
            state = .idle
            qualityMetricsStore.recordSuppressed(reason: Self.seamSuppressionReason(for: seamVerdict))
            logStage(
                "seam-suppressed",
                workID: workID,
                generation: result.generation,
                message: "Suppressed completion at the caret seam: \(seamVerdict).",
                rawOutput: result.rawText,
                normalizedOutput: result.text
            )
            return
        }

        latestGenerationNumber = liveContext.generation
        // One shown event per suggestion: this is the only place a fresh generation becomes
        // visible (re-presentations after partial accepts reuse the same session).
        qualityMetricsStore.recordShown()
        suggestionAnchorCache.record(
            identityKey: liveContext.focusedInputIdentityKey,
            precedingText: liveContext.precedingText,
            fullText: result.text
        )
        let session = interactionState.startSession(
            fullText: result.text,
            liveContext: liveContext,
            latency: result.latency
        )
        state = .ready(text: session.remainingText, latency: session.latency)

        presentOverlay(
            text: session.remainingText,
            at: liveContext.caretRect,
            context: liveContext,
            isRightToLeft: TextDirectionDetector.isRightToLeft(liveContext.precedingText)
        )
        if !result.alternates.isEmpty {
            candidateOfferPresenter?.armChoices(CandidateOffer(
                source: .continuation,
                candidates: [result.text] + result.alternates,
                scores: [],
                caretRect: liveContext.caretRect,
                focusChangeSequence: liveContext.focusChangeSequence
            ))
        }
        logStage(
            "ready",
            workID: workID,
            generation: result.generation,
            message: "Accepted a non-empty normalized suggestion.",
            rawOutput: result.rawText,
            normalizedOutput: result.text
        )

        // If the user pressed Tab while this continuation was still regenerating, accept its first
        // word now so rapid Tabbing keeps inserting words across the exhaustion boundary instead of
        // stalling once the previous suggestion ran out. No-op when nothing was queued.
        flushQueuedPostExhaustionAcceptIfNeeded()
    }

    /// Converts a runtime or engine failure into visible coordinator state and clears stale UI.
    func applyFailure(_ message: String, workID: UInt64) async {
        guard workController.isCurrent(workID) else {
            return
        }

        clearSuggestion()
        hideOverlay(reason: "Overlay hidden because generation failed.")
        state = .failed(message)
        logStage("failed", workID: workID, generation: latestGenerationNumber, message: message)
    }

    // MARK: - Coordinator State Reset

    /// Recomputes whether prediction should be enabled based on current permissions and focus support.
    func reconcileWithCurrentEnvironment() {
        let disabledReason = currentDisabledReason(focusSnapshot: focusModel.snapshot)

        if disabledReason == nil {
            if case .disabled = state {
                state = .idle
            }
        } else if let disabledReason {
            disablePredictions(reason: disabledReason)
        }
    }

    /// Reconciles the active suggestion session with the latest live AX context.
    /// This is the heart of partial acceptance: a text change is not automatically "stale" anymore.
    /// It may instead mean "the user consumed the next expected part of the suggestion."
    func reconcileActiveSession(with snapshot: FocusSnapshot) {
        guard let activeSession = interactionState.activeSession else {
            if overlayState.isVisible {
                hideOverlay(reason: "Overlay hidden because no ready suggestion remains.")
            }
            return
        }

        // Corrections are accept-or-dismiss, never partially consumed: the corrected word is not a
        // continuation of the preceding text, so the normal reconciler would mis-advance it the
        // moment the user types a character that happens to match the fix. Keep the offer only while
        // the field is unchanged; any edit drops it and the next prediction re-evaluates the new word.
        if activeSession.kind.isCorrection {
            reconcileCorrectionSession(activeSession, with: snapshot)
            return
        }

        guard case .supported = snapshot.capability, let rawContext = snapshot.context else {
            // Browser-based editors can transiently report "no usable text field" for a single AX
            // poll right after we synthesize accepted text. During that narrow post-insertion sync
            // window, keep the active session alive and wait for the next settled snapshot.
            if interactionState.isAwaitingPostInsertionSync {
                return
            }
            invalidateActiveSuggestion(reason: snapshot.capability.summary)
            return
        }

        guard let reconciliation = interactionState.reconcileActiveSession(with: rawContext) else {
            invalidateActiveSuggestion(reason: "Overlay hidden because no ready suggestion remains.")
            return
        }

        switch reconciliation {
        case let .valid(liveContext, reconciledSession, advancement):
            applyValidReconciliation(
                liveContext: liveContext,
                reconciledSession: reconciledSession,
                advancement: advancement
            )

        case let .invalid(reason):
            invalidateActiveSuggestion(reason: reason)
        }
    }

    /// Applies a `.valid` reconciliation result: completes an exhausted session, or re-renders the
    /// remaining tail (subject to the stability gate). Extracted from `reconcileActiveSession` so that
    /// function stays within the project's cyclomatic-complexity budget after the correction branch.
    private func applyValidReconciliation(
        liveContext: FocusedInputContext,
        reconciledSession: ActiveSuggestionSession,
        advancement: SuggestionSessionAdvancement?
    ) {
        latestGenerationNumber = liveContext.generation

        if reconciledSession.isExhausted {
            completeActiveSuggestion(
                reason: "Overlay hidden because the active suggestion was fully consumed.",
                scheduleNextPrediction: true,
                stage: advancement?.exhaustionStage ?? "session-exhausted",
                message: advancement?.exhaustionMessage ?? "The active suggestion was fully consumed."
            )
            return
        }

        state = .ready(text: reconciledSession.remainingText, latency: reconciledSession.latency)
        // Reconciliation runs both for legitimate context changes (window drag, field switch,
        // user typing through the tail) and for the +30ms post-insertion AX refresh that fires
        // after every Tab accept. In the post-insertion case the underlying state has not
        // meaningfully changed (the overlay already shows the right tail at the predicted
        // caret), but AX commonly returns a slightly different `caretRect` / `observedCharWidth`
        // than the predicted pair. Re-rendering against those drifted measurements is what
        // causes the visible one-frame "shift left and down then snap back" on accept. Hold the
        // existing geometry whenever the field, text, and on-screen field bounds have not
        // materially moved; the gate below still re-anchors on legitimate context changes.
        if SuggestionOverlayStabilityGate.shouldRePresent(
            currentOverlay: overlayState,
            newText: reconciledSession.remainingText,
            newCaretRect: liveContext.caretRect,
            newInputFrameRect: liveContext.inputFrameRect,
            newFocusChangeSequence: liveContext.focusChangeSequence,
            // While the host has not published our own synthetic insert, this snapshot's caret is
            // the pre-insertion one; re-anchoring to it is the left-then-right accept jitter.
            isAwaitingPostInsertionSync: interactionState.isAwaitingPostInsertionSync,
            millisecondsSinceLastAcceptance: lastAcceptanceAt.map {
                Int(Date().timeIntervalSince($0) * 1000)
            }
        ) {
            presentOverlay(
                text: reconciledSession.remainingText,
                at: liveContext.caretRect,
                context: liveContext,
                isRightToLeft: TextDirectionDetector.isRightToLeft(liveContext.precedingText)
            )
        }
        if let advancement {
            logStage(
                advancement.stage,
                workID: currentWorkID,
                generation: liveContext.generation,
                message: advancement.message,
                normalizedOutput: reconciledSession.remainingText
            )
        }
    }

    /// Keeps a native correction offer on screen only while the field is unchanged. A correction is
    /// a snapshot in time: the instant the user edits (or switches apps/fields), the offer is stale,
    /// so we drop it and let the next prediction re-run the typo gate against the new current word.
    /// We deliberately do not advance or re-anchor it, because a corrected word is not a continuation
    /// of the preceding text.
    private func reconcileCorrectionSession(_ session: ActiveSuggestionSession, with snapshot: FocusSnapshot) {
        guard case .supported = snapshot.capability, let rawContext = snapshot.context else {
            // Tolerate the transient post-insertion AX-sync gap the same way the continuation path
            // does, so a single empty poll right after our own edit does not flap the overlay.
            if interactionState.isAwaitingPostInsertionSync {
                return
            }
            invalidateActiveSuggestion(reason: snapshot.capability.summary)
            return
        }

        guard case let .correction(typoWord) = session.kind else {
            invalidateActiveSuggestion(reason: "Overlay hidden because the correction session was invalid.")
            return
        }

        // Keep the offer while the live trailing word (tolerating one trailing space the user just
        // typed) is still the exact typo we offered to fix, in the same app. This is what makes the
        // green correction survive a space: the word is unchanged, so we keep showing it as
        // Tab-acceptable. Any other edit — typing more, a second space, deleting, switching apps —
        // drops it, and the next prediction re-runs the gate for the new current word.
        let liveWord = CurrentWordExtractor.extractTrailingWord(from: rawContext.precedingText)?.result.word
        if liveWord == typoWord, rawContext.processIdentifier == session.baseContext.processIdentifier {
            return
        }
        invalidateActiveSuggestion(
            reason: "Overlay hidden because the field changed after a correction was offered."
        )
    }

    /// The single marshalling point for `SuggestionAvailabilityEvaluator.disabledReason`: every gate
    /// in the input and prediction paths shares the same settings, permission, and per-domain inputs,
    /// and varies only by which focus snapshot it is checking. Returns the user-facing disable reason,
    /// or nil when predictions are allowed for `focusSnapshot`.
    func currentDisabledReason(focusSnapshot: FocusSnapshot) -> String? {
        SuggestionAvailabilityEvaluator.disabledReason(
            globallyEnabled: settingsSnapshot.isGloballyEnabled,
            temporarilyPaused: settingsSnapshot.isTemporarilyPaused,
            disabledAppBundleIdentifiers: settingsSnapshot.disabledAppBundleIdentifiers,
            disabledDomains: PerDomainDisableSettings.disabledDomains(),
            suggestInIntegratedTerminals: settingsSnapshot.suggestInIntegratedTerminals,
            inputMonitoringGranted: permissionManager.inputMonitoringGranted,
            focusSnapshot: focusSnapshot
        )
    }

    /// Fully disables prediction, clears cached context, and updates UI messaging with the cause.
    func disablePredictions(reason: String) {
        // In a field that stays blocked (capability, per-app, per-domain), every keystroke routes
        // here. Once the pipeline is already torn down for this exact reason there is nothing
        // left to cancel or hide; re-running the teardown only spawns a redundant engine-reset
        // task and republishes identical UI state on each key.
        if isAlreadyDisabled(for: reason) {
            return
        }

        CotabbyLogger.suggestion.debug("Predictions disabled: \(reason)")
        // A fixed label, not `reason`: the strip's reason goes to the training record, and
        // this one can name the app or the field.
        wordPredictionPresenter?.hidePredictions(because: "suggestions are off for this field")
        cancelPredictionWork()
        resetCachedGenerationContext()
        visualContextCoordinator.cancel(resetState: true)
        interactionState.resetAll()
        clearSuggestion(clearDiagnostics: true)
        hideOverlay(reason: reason)
        state = .disabled(reason)
    }

    /// Disables predictions without tearing down the visual context session.
    ///
    /// Transient disabled states — "text is selected", "secure field", brief "no focused element"
    /// between field switches — should not cancel an in-progress OCR pipeline. The visual context
    /// session is field-scoped and outlives individual prediction cycles; destroying it here would
    /// force a redundant re-capture when the user starts typing again.
    func disablePredictionsPreservingVisualContext(reason: String) {
        if isAlreadyDisabled(for: reason) {
            return
        }

        // Like `disablePredictions`: a strip left up over a field that no longer takes
        // suggestions (its text became selected, say) still took Tab.
        wordPredictionPresenter?.hidePredictions(because: "suggestions are off for this field as it stands")
        cancelPredictionWork()
        resetCachedGenerationContext()
        interactionState.resetAll()
        clearSuggestion(clearDiagnostics: true)
        hideOverlay(reason: reason)
        state = .disabled(reason)
    }

    /// True when a previous teardown already disabled the pipeline for this exact reason and
    /// nothing visible or session-shaped has appeared since. The overlay and session checks are
    /// defensive: any path that shows ghost text or starts a session also moves `state` away from
    /// `.disabled`, but re-running the teardown is cheap insurance if that invariant ever slips.
    private func isAlreadyDisabled(for reason: String) -> Bool {
        guard case .disabled(let currentReason) = state, currentReason == reason else {
            return false
        }

        return !overlayState.isVisible && interactionState.activeSession == nil
    }

    /// True when the no-session clear path still has anything to tear down. With no active
    /// session, most keystrokes arrive with the overlay already hidden and the state already idle.
    /// `.disabled` counts as nothing-to-clear because entering it already ran the full teardown.
    var hasSuggestionArtifactsToClear: Bool {
        if overlayState.isVisible || interactionState.activeSession != nil {
            return true
        }

        switch state {
        case .idle, .disabled:
            return false
        default:
            return true
        }
    }

    /// Clears the active suggestion and optionally preserves or drops diagnostic breadcrumbs.
    func clearSuggestion(clearDiagnostics: Bool = false) {
        // Drop any pending accepted-tail guard whenever the suggestion state is torn down (user
        // typed, focus changed, predictions disabled). The final-chunk accept re-sets it afterward.
        lastAcceptedTail = nil
        // Stream bookkeeping follows the session it was rendering for.
        suggestionStreamingState.clearSession()
        interactionState.clearSuggestion()

        if clearDiagnostics {
            latestGenerationNumber = nil
            // Clear so the next session's terminal logStage doesn't carry the previous
            // request_id forward. `+Acceptance.logStage` falls back to "req_none" on nil,
            // preserving the join-key contract documented on `latestRequestID`.
            latestRequestID = nil
        }
    }

    /// Cancels debounce/generation tasks and advances the work id so late completions are ignored.
    func cancelPredictionWork() {
        pauseBeforeTheSpace?.cancel()
        pauseBeforeTheSpace = nil
        heldSpellingBar?.cancel()
        heldSpellingBar = nil
        pendingSpeculativeSignature = nil
        hostPublishPollGeneration &+= 1
        workController.cancelAll()
    }

    /// Starts an ordered backend context reset without forcing synchronous input handlers to become
    /// async. `generateFromCurrentFocus` awaits this barrier before it builds the next request, so a
    /// reset caused by focus/settings changes cannot race with the following generation.
    func resetCachedGenerationContext() {
        pendingCacheReset?.task.cancel()
        cacheResetSequence &+= 1
        let sequence = cacheResetSequence
        let suggestionEngine = suggestionEngine
        let resetTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled else {
                return
            }

            await suggestionEngine.resetCachedGenerationContext()
            // Done is no longer due. Left to the generation that waits on it, the mark outlived the
            // reset whenever the writer typed faster than a generation could start, and the fixes
            // typed from the keys, which stand down while a reset is due, stood down for the whole
            // burst: a chat box cleared, the next message typed quickly, and none of its slips fixed.
            if self?.pendingCacheReset?.sequence == sequence { self?.pendingCacheReset = nil }
        }
        pendingCacheReset = (sequence, resetTask)
    }

    func awaitCachedGenerationContextResetIfNeeded() async {
        guard let pendingCacheReset else {
            return
        }

        await pendingCacheReset.task.value

        if self.pendingCacheReset?.sequence == pendingCacheReset.sequence {
            self.pendingCacheReset = nil
        }
    }

    // MARK: - Visual Context

    /// Once screenshot context becomes ready, regenerate only if the user is still in the same
    /// field and there is enough typed text for a real inline completion request.
    func schedulePredictionForCurrentFocusIfPossible(matching identity: FocusedInputIdentity) {
        focusModel.refreshNow()
        let snapshot = focusModel.snapshot

        guard SuggestionAvailabilityEvaluator.shouldSchedulePredictionWhenVisualContextBecomesReady(
            focusSnapshot: snapshot,
            matching: identity
        ) else {
            return
        }

        schedulePrediction()
    }
}
