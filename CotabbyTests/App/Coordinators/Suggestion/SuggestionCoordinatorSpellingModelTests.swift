import XCTest
@testable import Cotabby

/// The spelling pipeline end to end inside the process: the real coordinator, the bundled
/// dictionary, pair counts and n-gram table, and both trained models, with only the text field and
/// the keystroke injector replaced by recording stand-ins. This is the check that the pieces are
/// wired together (the model's verdict reaches the inserter, the work prepared at the keystroke is
/// the work that gets used, Escape really holds a fix back); `cotabby-spell` measures how good the
/// verdicts are, and `Tools/e2e/live-smoke.sh` checks real apps.
@MainActor
final class SuggestionCoordinatorSpellingModelTests: XCTestCase {
    private var rigs: [CoordinatorRig] = []
    /// UserDefaults suites made for a test's own correction memory, removed in `tearDown`.
    private var defaultsSuites: [String] = []
    private static var resources: [String: String] = [:]
    /// Building the 82k-word index takes a few seconds, so every test shares one.
    private static var sharedCorrector: SymSpellCorrector?
    private static var sharedBigrams: BigramContextModel?

    private static func corrector() throws -> SymSpellCorrector {
        if let sharedCorrector { return sharedCorrector }
        let corrector = SymSpellCorrector(preloadLanguage: nil)
        corrector.loadForTesting(contents: try resource("frequency_dictionary_en_82_765"))
        sharedCorrector = corrector
        return corrector
    }

    private static func bigrams() throws -> BigramContextModel {
        if let sharedBigrams { return sharedBigrams }
        let model = BigramContextModel(contents: try resource("frequency_bigramdictionary_en_243_342"))
        sharedBigrams = model
        return model
    }

    override func tearDown() {
        rigs.forEach { $0.coordinator.cancelPredictionWork() }
        rigs.removeAll()
        defaultsSuites.forEach { UserDefaults.standard.removePersistentDomain(forName: $0) }
        defaultsSuites.removeAll()
        super.tearDown()
    }

    private static func resource(_ name: String) throws -> String {
        if let cached = resources[name] { return cached }
        let url = Bundle.main.url(forResource: name, withExtension: "txt")
            ?? Bundle.main.url(forResource: name, withExtension: "txt", subdirectory: "Resources")
        let contents = try String(contentsOf: try XCTUnwrap(url, "\(name).txt is not in the app bundle"), encoding: .utf8)
        resources[name] = contents
        return contents
    }

    func makeRig(
        text: String, focusModel: (any SuggestionFocusProviding)? = nil, inserter: (any SuggestionInserting)? = nil
    ) throws -> CoordinatorRig {
        let rig = makeCoordinatorRig(
            snapshot: CotabbyTestFixtures.focusedInputSnapshot(precedingText: text),
            settingsSnapshot: CotabbyTestFixtures.settingsSnapshot(
                debounceMilliseconds: 1,
                suppressCompletionsOnTypo: true,
                offerTypoCorrections: true,
                automaticallyFixTypos: true
            ),
            symSpellCorrector: try Self.corrector(),
            focusModel: focusModel,
            suggestionInserter: inserter
        )
        rig.coordinator.bigramContextModel = try Self.bigrams()
        rig.coordinator.nextWordModel = try XCTUnwrap(NextWordModel.bundled())
        rig.coordinator.autoFixModel = try XCTUnwrap(AutoFixFeatures.bundledModel())
        rig.coordinator.wrongWordModel = try XCTUnwrap(WrongWordDetector.bundledModel())
        rigs.append(rig)
        return rig
    }

    private func setText(_ text: String, in rig: CoordinatorRig) {
        let snapshot = CotabbyTestFixtures.focusedInputSnapshot(precedingText: text)
        rig.focusProvider.snapshot = FocusSnapshot(
            applicationName: snapshot.applicationName,
            bundleIdentifier: snapshot.bundleIdentifier,
            capability: .supported,
            context: snapshot
        )
    }

    /// What the host-publish wait does when the field shows a key of the writer: it hands the text
    /// to the spelling stages, which look at nothing a key did not put in the field.
    private func noteKeyPublished(in rig: CoordinatorRig) {
        rig.coordinator.noteTypedTextPublished(
            inField: rig.focusProvider.snapshot.context?.focusChangeSequence,
            pollGeneration: rig.coordinator.hostPublishPollGeneration
        )
    }

    /// A prediction cycle as a key of the writer starts it, minus the wait for the host. A bare
    /// `schedulePrediction()` is what a settings change or arriving screen text calls, and that
    /// leaves the text in the field alone.
    private func scheduleCycleForTypedText(in rig: CoordinatorRig) {
        noteKeyPublished(in: rig)
        rig.coordinator.schedulePrediction()
    }

    /// What the engine alone decides for `text`, and the model's probability for the trailing word.
    private func engineDecision(for text: String, in rig: CoordinatorRig, word: String) -> (TypoGateDecision, Double?) {
        let inputs = TypoGateInputs(dependencies: rig.coordinator.spellingEngineDependencies, precedingText: text, textAfter: "")
        var settings = TypoGate.Settings(suppressCompletionsOnTypo: true, offerTypoCorrections: true, automaticallyFixTypos: true)
        settings.autoApplyMinimumConfidence = rig.coordinator.autoFixModel?.threshold
        let decision = inputs.decide(settings: settings)
        return (decision, inputs.autoFixConfidence(word))
    }

    func test_confidentModel_fixIsTypedIntoTheField() async throws {
        let text = "We met at the restarant "
        let rig = try makeRig(text: text)
        let (decision, confidence) = engineDecision(for: text, in: rig, word: "restarant")
        guard case let .applyCorrection(word, fix) = decision else {
            return XCTFail("Expected the model to apply a fix, got \(decision)")
        }
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(confidence), try XCTUnwrap(rig.coordinator.autoFixModel).threshold)

        scheduleCycleForTypedText(in: rig)
        await waitUntil("The fix never reached the field") { !rig.inserter.replacements.isEmpty }

        XCTAssertEqual(fix, "restaurant")
        XCTAssertEqual(rig.inserter.replacements.count, 1)
        XCTAssertEqual(rig.inserter.replacements.first?.text, "restaurant ")
        XCTAssertEqual(rig.inserter.replacements.first?.deleteCount, (word + " ").utf16.count)
        XCTAssertTrue(rig.engine.requests.isEmpty, "A fixed word must not also start a completion")
    }

    // MARK: - The second judge

    func test_fingerSlipTheFirstJudgeOnlyOffers_isFixedWithTheSecondJudge() throws {
        // #given a swapped pair of letters in a long word, which the first judge alone offers
        let text = "please revirw "
        let rig = try makeRig(text: text)
        let (alone, _) = engineDecision(for: text, in: rig, word: "revirw")
        if case .applyCorrection = alone {
            return XCTFail("The first judge fixes this alone now; pick a slip it only offers")
        }

        // #when the second judge is there as well
        rig.coordinator.keyboardFixModel = try XCTUnwrap(AutoFixFeatures.bundledKeyboardModel())
        let (together, confidence) = engineDecision(for: text, in: rig, word: "revirw")

        // #then the fix is made, with a confidence the gate's one threshold accepts
        XCTAssertEqual(together, .applyCorrection(word: "revirw", correctedWord: "review"))
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(confidence), try XCTUnwrap(rig.coordinator.autoFixModel).threshold)
    }

    func test_formWithTwoCloseReadings_staysOnTheBarWithTheSecondJudge() throws {
        // #given a word spelled by ear that is also one dropped letter from another word
        let text = "we sayed "
        let rig = try makeRig(text: text)
        rig.coordinator.keyboardFixModel = try XCTUnwrap(AutoFixFeatures.bundledKeyboardModel())

        // #when the engine decides
        let (decision, _) = engineDecision(for: text, in: rig, word: "sayed")

        // #then both readings are offered and nothing is typed for the writer
        guard case let .offerChoices(_, items) = decision else {
            return XCTFail("Expected a list, got \(decision)")
        }
        XCTAssertTrue(items.map(\.term).contains("said"))
    }

    func test_secondJudge_leavesTheOrderOfTheBarAlone() throws {
        // #given a slip whose candidates the two judges could order differently
        let text = "I will try agen "
        let rig = try makeRig(text: text)
        let (alone, _) = engineDecision(for: text, in: rig, word: "agen")

        // #when the second judge is added
        rig.coordinator.keyboardFixModel = try XCTUnwrap(AutoFixFeatures.bundledKeyboardModel())
        let (together, _) = engineDecision(for: text, in: rig, word: "agen")

        // #then the decision, and the order in it, is the first judge's
        XCTAssertEqual(together, alone)
    }

    func test_fixTheFirstJudgeMakesAlone_isStillMadeWithTheSecondJudge() throws {
        // #given a misspelling the first judge fixes unasked
        let text = "We met at the restarant "
        let rig = try makeRig(text: text)
        let (alone, _) = engineDecision(for: text, in: rig, word: "restarant")

        // #when the second judge is added
        rig.coordinator.keyboardFixModel = try XCTUnwrap(AutoFixFeatures.bundledKeyboardModel())
        let (together, _) = engineDecision(for: text, in: rig, word: "restarant")

        // #then nothing changes
        XCTAssertEqual(alone, .applyCorrection(word: "restarant", correctedWord: "restaurant"))
        XCTAssertEqual(together, alone)
    }

    // MARK: - What the sentence adds

    /// Answers like the strip's language model: `fitting` likely, every other word not.
    private func likely(_ fitting: String) -> (_ textBefore: String, _ words: [String]) -> [Double?]? {
        { _, words in words.map { $0.lowercased() == fitting ? -2 : -12 } }
    }

    func test_slipTheJudgeOnlyOffers_isFixedWhereTheSentenceLeavesOneReading() throws {
        // #given a slip the trained judge finds likely and not certain
        let text = "please revirw "
        let rig = try makeRig(text: text)
        let (alone, confidence) = engineDecision(for: text, in: rig, word: "revirw")
        let threshold = try XCTUnwrap(rig.coordinator.autoFixModel).threshold
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(confidence), AutoFixInContext.leastConfidence)
        XCTAssertLessThan(try XCTUnwrap(confidence), threshold)
        if case .applyCorrection = alone { return XCTFail("The judge fixes this alone now; pick a slip it only offers") }

        // #when the strip's model finds that word likely there, and no other candidate
        rig.coordinator.wordLikelihoods = likely("review")
        let (together, _) = engineDecision(for: text, in: rig, word: "revirw")

        // #then it is fixed, like a slip the judge is certain of
        XCTAssertEqual(together, .applyCorrection(word: "revirw", correctedWord: "review"))
    }

    func test_slipTheSentenceReadsAnotherWay_staysOnTheBar_inTheSameOrder() throws {
        // #given the same slip
        let text = "please revirw "
        let rig = try makeRig(text: text)
        let (alone, _) = engineDecision(for: text, in: rig, word: "revirw")

        // #when the model finds none of the first candidate, or has no answer ready
        rig.coordinator.wordLikelihoods = { _, words in words.indices.map { $0 == 0 ? -14 : -3 } }
        let (doubted, _) = engineDecision(for: text, in: rig, word: "revirw")
        rig.coordinator.wordLikelihoods = { _, _ in nil }
        let (unanswered, _) = engineDecision(for: text, in: rig, word: "revirw")

        // #then the bar is the one it was
        XCTAssertEqual(doubted, alone)
        XCTAssertEqual(unanswered, alone)
    }

    func test_theSentence_neverSettlesAShortSlip_orOneThatLooksLikeAName() throws {
        // #given a slip of three letters, and a capitalized word in the middle of a sentence
        for (text, word) in [("I see tle ", "tle"), ("we asked Revirw ", "Revirw")] {
            let rig = try makeRig(text: text)
            let (alone, _) = engineDecision(for: text, in: rig, word: word)

            // #when the model finds the first candidate likely
            rig.coordinator.wordLikelihoods = { _, words in words.indices.map { $0 == 0 ? -1 : -12 } }
            let (together, _) = engineDecision(for: text, in: rig, word: word)

            // #then nothing changes
            XCTAssertEqual(together, alone, word)
        }
    }

    func test_theSentence_isAskedAboutTheTextBeforeTheSlip() throws {
        // #given a slip at the end of a sentence
        let text = "please revirw "
        let rig = try makeRig(text: text)
        var asked: [String] = []
        rig.coordinator.wordLikelihoods = { before, _ in asked.append(before); return nil }

        // #when it is judged
        _ = engineDecision(for: text, in: rig, word: "revirw")

        // #then the model is asked for the place of the slip, which is what the strip asked before its first letter
        XCTAssertEqual(asked, ["please "])
    }

    func test_misspellingAfterADot_isOfferedAndNeverTypedUnasked() async throws {
        // #given a table name with a slip in its second word, finished with a space; the same slip
        // as a word of its own is one the engine fixes without asking
        let text = "The table name is users.nmae "
        let rig = try makeRig(text: text)
        let (decision, _) = engineDecision(for: text, in: rig, word: "nmae")
        let (alone, _) = engineDecision(for: "The table name is nmae ", in: rig, word: "nmae")

        // #when the coordinator sees it
        scheduleCycleForTypedText(in: rig)
        try await Task.sleep(nanoseconds: 300_000_000)

        // #then the fix is on offer and the field is untouched
        guard case .applyCorrection = alone else { return XCTFail("Expected the plain word to be fixed, got \(alone)") }
        switch decision {
        case let .offerCorrection(word, fix):
            XCTAssertEqual([word, fix], ["nmae", "name"])
        case let .offerChoices(word, candidates), let .offerRankedCorrection(word, candidates):
            XCTAssertEqual(word, "nmae")
            XCTAssertEqual(candidates.first?.term, "name")
        default:
            XCTFail("Expected an offer, got \(decision)")
        }
        XCTAssertEqual(rig.inserter.replacements.count, 0)
    }

    func test_wordAfterADot_isNotCapitalizedAsASentenceStart() throws {
        let text = "The table name is users.name "
        let rig = try makeRig(text: text)

        let (decision, _) = engineDecision(for: text, in: rig, word: "name")

        guard case .proceed = decision else { return XCTFail("Expected nothing to be done, got \(decision)") }
    }

    func test_textAlreadyInTheFieldWhenSwitchedBackOn_isLeftAloneUntilTheNextKey() async throws {
        // #given a slip the engine fixes without asking, typed while Cotabby was off
        let text = "We met at the restarant "
        let rig = try makeRig(text: text)
        let on = rig.coordinator.settingsSnapshot
        rig.coordinator.handleSuggestionSettingsChange(CotabbyTestFixtures.settingsSnapshot(isGloballyEnabled: false))

        // #when Cotabby is switched back on and reads the field
        rig.coordinator.handleSuggestionSettingsChange(on)
        rig.coordinator.schedulePrediction()
        try await Task.sleep(nanoseconds: 300_000_000)

        // #then nothing is typed into what was written without it
        XCTAssertNil(rig.coordinator.typedTextCheck)
        XCTAssertEqual(rig.inserter.replacements.count, 0)

        // #and from the writer's next key on, fixes are made as usual: they write on (the first
        // letter also dismisses the ghost text offered on switching on), slip again, and the host
        // shows the space that finishes the word
        _ = rig.coordinator.handleInputEvent(CapturedInputEvent(kind: .textMutation, keyCode: 0, characters: "a", flags: []))
        setText(text + "and teh", in: rig)
        _ = rig.coordinator.handleInputEvent(CapturedInputEvent(kind: .textMutation, keyCode: 49, characters: " ", flags: []))
        setText(text + "and teh ", in: rig)
        await waitUntil("The fix never reached the field") { !rig.inserter.replacements.isEmpty }
        XCTAssertEqual(rig.inserter.replacements.map(\.text), ["the "], "The word just typed is fixed, the old slip stays")
    }

    // MARK: - Only text a key just typed is checked

    func test_screenTextArrivingAfterAClickIntoAField_fixesNothing() async throws {
        // #given a field the writer clicked into, ending in a slip the engine fixes without asking
        let rig = try makeRig(text: "We met at the restarant ")
        let identity = try XCTUnwrap(rig.focusProvider.snapshot.context).identity

        // #when the screen text becomes ready and schedules a prediction, with no key pressed
        rig.visualContext.onInjectedContextReady?(identity)
        await waitUntil("The cycle never ran") { !rig.engine.requests.isEmpty }

        // #then the text nobody just typed is left as it is
        XCTAssertTrue(rig.inserter.replacements.isEmpty)
    }

    func test_settingChangedWhileOn_fixesNothing() async throws {
        // #given a field ending in a slip the engine fixes without asking, and Cotabby already on
        let rig = try makeRig(text: "We met at the restarant ")

        // #when a setting changes, which schedules a prediction no key asked for
        rig.coordinator.handleSuggestionSettingsChange(CotabbyTestFixtures.settingsSnapshot(
            debounceMilliseconds: 2,
            suppressCompletionsOnTypo: true,
            offerTypoCorrections: true,
            automaticallyFixTypos: true
        ))
        await waitUntil("The cycle never ran") { !rig.engine.requests.isEmpty }

        // #then the text is left as it is
        XCTAssertTrue(rig.inserter.replacements.isEmpty)
    }

    func test_keyThatTypesNothing_doesNotLetLaterScreenTextFixTheField() async throws {
        // #given a field ending in a slip, and an arrow key pressed in it
        let rig = try makeRig(text: "We met at the restarant ")
        let identity = try XCTUnwrap(rig.focusProvider.snapshot.context).identity
        _ = rig.coordinator.handleInputEvent(CapturedInputEvent(kind: .navigation, keyCode: 123, characters: "", flags: []))

        // #when the screen text becomes ready afterwards
        rig.visualContext.onInjectedContextReady?(identity)
        await waitUntil("The cycle never ran") { !rig.engine.requests.isEmpty }

        // #then the arrow key did not make the old text fair game
        XCTAssertTrue(rig.inserter.replacements.isEmpty)
    }

    func test_keyWhoseTextNeverShowsUp_fixesNothing() async throws {
        // #given the caret at the end of text ending in a slip, where forward-delete changes nothing
        let rig = try makeRig(text: "We met at the restarant ")

        // #when that key is pressed and the wait for the host gives up
        _ = rig.coordinator.handleInputEvent(CapturedInputEvent(kind: .textMutation, keyCode: 117, characters: "", flags: []))
        await waitUntil("The cycle never ran") { !rig.engine.requests.isEmpty }

        // #then nothing was typed by the key, so nothing is fixed
        XCTAssertTrue(rig.inserter.replacements.isEmpty)
    }

    func test_caretClickedElsewhereAfterTyping_fixesNothingThere() async throws {
        // #given a word the writer typed and the spelling stages looked at
        let rig = try makeRig(text: "We met at the restaurant ")
        scheduleCycleForTypedText(in: rig)
        await waitUntil("The typed word's cycle never ran") { rig.engine.requests.count == 1 }

        // #when the caret is clicked to after an old slip and screen text then schedules a prediction
        setText("We met at the restarant ", in: rig)
        rig.visualContext.onInjectedContextReady?(try XCTUnwrap(rig.focusProvider.snapshot.context).identity)
        await waitUntil("The second cycle never ran") { rig.engine.requests.count == 2 }

        // #then having typed in this field earlier does not license a fix at the new caret
        XCTAssertTrue(rig.inserter.replacements.isEmpty)
    }

    /// Puts another field (or the same one after its frame changed) under the caret.
    private func setField(_ snapshot: FocusedInputSnapshot, in rig: CoordinatorRig) {
        rig.focusProvider.snapshot = FocusSnapshot(
            applicationName: snapshot.applicationName,
            bundleIdentifier: snapshot.bundleIdentifier,
            capability: .supported,
            context: snapshot
        )
    }

    func test_keyThatMovesFocus_fixesNothingInTheFieldItLandsIn() async throws {
        // #given a key pressed in one field
        let rig = try makeRig(text: "Hello")
        _ = rig.coordinator.handleInputEvent(CapturedInputEvent(kind: .textMutation, keyCode: 49, characters: " ", flags: []))

        // #when focus is in another field, one that ends in a slip, by the time the host answers
        setField(CotabbyTestFixtures.focusedInputSnapshot(
            elementIdentifier: "another-field",
            precedingText: "We met at the restarant ",
            focusChangeSequence: 2
        ), in: rig)
        await waitUntil("The cycle never ran") { !rig.engine.requests.isEmpty }

        // #then that field's text is not what the key typed, and is left as it is
        XCTAssertTrue(rig.inserter.replacements.isEmpty)
    }

    func test_fieldThatGrowsAsTheKeyLands_stillGetsItsFix() async throws {
        // #given a text box that resizes as it fills, which gives it a new focus sequence
        let rig = try makeRig(text: "I saw teh")
        _ = rig.coordinator.handleInputEvent(CapturedInputEvent(kind: .textMutation, keyCode: 49, characters: " ", flags: []))

        // #when the host shows the space in the same element under the new sequence
        setField(CotabbyTestFixtures.focusedInputSnapshot(precedingText: "I saw teh ", focusChangeSequence: 2), in: rig)

        // #then the word just typed is fixed as in any other field
        await waitUntil("The fix never reached the field") { rig.inserter.replacements.map(\.text) == ["the "] }
    }

    func test_predictionRunningInAnotherFieldThanTheKeys_fixesNothingThere() async throws {
        // #given a key whose text was published in one field
        let rig = try makeRig(text: "We met at the restarant ")
        noteKeyPublished(in: rig)

        // #when the prediction it scheduled runs after the writer clicked into another field
        setField(CotabbyTestFixtures.focusedInputSnapshot(precedingText: "We met at the restarant ", focusChangeSequence: 2), in: rig)
        rig.coordinator.schedulePrediction()
        await waitUntil("The cycle never ran") { !rig.engine.requests.isEmpty }

        // #then the other field's text is left as it is
        XCTAssertTrue(rig.inserter.replacements.isEmpty)
    }

    func test_firstLookCancelledBeforeItRan_isNotTakenByALaterPrediction() async throws {
        // #given a published key whose prediction was cancelled before the spelling stages ran
        let rig = try makeRig(text: "We met at the restarant ")
        scheduleCycleForTypedText(in: rig)
        rig.coordinator.cancelPredictionWork()

        // #when a prediction no key asked for runs later
        rig.coordinator.schedulePrediction()
        await waitUntil("The cycle never ran") { !rig.engine.requests.isEmpty }

        // #then it does not inherit the cancelled look
        XCTAssertTrue(rig.inserter.replacements.isEmpty)
    }

    func test_predictionWithoutAKey_looksAgainAtTheWordJustTyped() async throws {
        // #given a word just typed that the engine is unsure about, so the bar was offered
        let rig = try makeRig(text: "I drive a tyoda ")
        let presenter = SpellingOfferRecorder()
        rig.coordinator.candidateOfferPresenter = presenter
        scheduleCycleForTypedText(in: rig)
        await waitUntil("The bar was never offered") { presenter.presented.count == 1 }

        // #when a prediction without a key follows while the field still reads the same, as a late
        // Jev verdict schedules one
        rig.coordinator.schedulePrediction()

        // #then the stages look at that word again
        await waitUntil("The typed word was not looked at again") { presenter.presented.count == 2 }
    }

    func test_unsureModel_opensTheBarAndTypesNothing() async throws {
        let text = "I drive a tyoda "
        let rig = try makeRig(text: text)
        let presenter = SpellingOfferRecorder()
        rig.coordinator.candidateOfferPresenter = presenter
        let (_, confidence) = engineDecision(for: text, in: rig, word: "tyoda")
        XCTAssertLessThan(try XCTUnwrap(confidence), try XCTUnwrap(rig.coordinator.autoFixModel).threshold)

        scheduleCycleForTypedText(in: rig)
        await waitUntil("The bar was never offered") { !presenter.presented.isEmpty }

        XCTAssertEqual(presenter.presented.first?.candidates.first, "tyoda")
        XCTAssertTrue(rig.inserter.replacements.isEmpty, "An unsure fix must be offered, never typed")
    }

    func test_runTogetherWordsAndShiftSlips_areFixedOnTheSpot() async throws {
        for (text, expected) in [("They live nextdoor ", "next door "), ("I saw THe ", "The "), ("ask the kKing ", "King ")] {
            let rig = try makeRig(text: text)

            scheduleCycleForTypedText(in: rig)
            await waitUntil("No fix for \(text)") { !rig.inserter.replacements.isEmpty }

            XCTAssertEqual(rig.inserter.replacements.first?.text, expected, text)
        }
    }

    // MARK: - American spelling, with the dictionary as the app loads it

    private static var sharedAppCorrector: SymSpellCorrector?

    /// The dictionary plus what the app adds to it: the overrides and the common words of the
    /// supplement (`neighbor`, `jewelry`, `dataset`).
    private static func appCorrector() throws -> SymSpellCorrector {
        if let sharedAppCorrector { return sharedAppCorrector }
        let corrector = SymSpellCorrector(preloadLanguage: nil)
        corrector.loadForTesting(
            contents: try resource("frequency_dictionary_en_82_765") + "\n" + SymSpellCorrector.englishOverrides()
                + "\n" + SymSpellCorrector.englishSupplement() + "\n" + TechnicalVocabulary.spellingLines()
        )
        sharedAppCorrector = corrector
        return corrector
    }

    /// A rig set up like the app on a Mac whose region is the United States.
    private func makeAmericanRig(text: String) throws -> CoordinatorRig {
        let rig = makeCoordinatorRig(
            snapshot: CotabbyTestFixtures.focusedInputSnapshot(precedingText: text),
            settingsSnapshot: CotabbyTestFixtures.settingsSnapshot(
                debounceMilliseconds: 1,
                suppressCompletionsOnTypo: true,
                offerTypoCorrections: true,
                automaticallyFixTypos: true
            ),
            symSpellCorrector: try Self.appCorrector()
        )
        rig.coordinator.bigramContextModel = try Self.bigrams()
        rig.coordinator.nextWordModel = try XCTUnwrap(NextWordModel.bundled())
        rig.coordinator.autoFixModel = try XCTUnwrap(AutoFixFeatures.bundledModel())
        rig.coordinator.wrongWordModel = try XCTUnwrap(WrongWordDetector.bundledModel())
        rig.coordinator.americanSpellings = try XCTUnwrap(AmericanSpellings.preferredOnThisMac(region: "US"))
        rigs.append(rig)
        return rig
    }

    // MARK: - Software-engineering terms

    /// The app's dictionary and the bundled technical terms, as on a Mac with that vocabulary on.
    private func makeEngineeringRig(text: String) throws -> CoordinatorRig {
        let rig = try makeAmericanRig(text: text)
        rig.coordinator.technicalTerms = TechnicalVocabulary.spellingTerms()
        return rig
    }

    func test_engineeringTerms_areNotFlagged() throws {
        // The system checker calls every one of these misspelled.
        for text in ["we store it as jsonb ", "run it with kubectl ", "we need an upsert ", "update the backend ", "edit the config "] {
            let rig = try makeEngineeringRig(text: text)
            let word = String(text.split(separator: " ").last ?? "")

            let (decision, _) = engineDecision(for: text, in: rig, word: word)

            guard case .proceed = decision else { return XCTFail("\(word) was flagged: \(decision)") }
        }
    }

    func test_slipsNearEngineeringTerms_areFixedTowardThem() throws {
        // #given slips whose intended word the general dictionary does not have
        for (text, meant) in [("the frontned ", "frontend"), ("parse the josn ", "json"), ("check the kuberntes ", "kubernetes"),
                              ("edit the confg ", "config"), ("add a webhok ", "webhook")] {
            let rig = try makeEngineeringRig(text: text)
            let word = String(text.split(separator: " ").last ?? "")

            let (decision, _) = engineDecision(for: text, in: rig, word: word)

            // #then the term is the fix made or the first one offered
            switch decision {
            case let .applyCorrection(_, fix), let .offerCorrection(_, fix):
                XCTAssertEqual(fix.lowercased(), meant)
            case let .offerChoices(_, list), let .offerRankedCorrection(_, list):
                XCTAssertEqual(list.first?.term.lowercased(), meant)
            default:
                XCTFail("\(word): expected \(meant), got \(decision)")
            }
        }
    }

    func test_shortTermThatIsACommonSlip_isStillFixed() throws {
        // `aws` is in the strip's list and not in the spelling dictionary, so `was` with two keys
        // swapped is still caught.
        let text = "I think it aws "
        let rig = try makeEngineeringRig(text: text)

        let (decision, _) = engineDecision(for: text, in: rig, word: "aws")

        guard case let .applyCorrection(_, fix) = decision else { return XCTFail("Expected a fix, got \(decision)") }
        XCTAssertEqual(fix, "was")
    }

    // MARK: - A word reached again by deleting

    func test_textDeletedBackToAFinishedWord_isNotAWordJustFinished() {
        // #then a read that is the last judged text with its end deleted, stopping after a word
        XCTAssertTrue(SuggestionCoordinator.isDeletedBackToAFinishedWord("helo ", from: "helo w"))
        XCTAssertTrue(SuggestionCoordinator.isDeletedBackToAFinishedWord("Sam is ", from: "Sam is out "))
        // and not a word the writer is still in, a space typed again, or another text
        XCTAssertFalse(SuggestionCoordinator.isDeletedBackToAFinishedWord("helo", from: "helo "))
        XCTAssertFalse(SuggestionCoordinator.isDeletedBackToAFinishedWord("helo ", from: "helo"))
        XCTAssertFalse(SuggestionCoordinator.isDeletedBackToAFinishedWord("hello ", from: "helo w"))
    }

    // MARK: - A fix the writer wrote over

    func test_wordBuiltOnTheFix_orAnotherWordAltogether_saysNothingAgainstTheFix() {
        let words: Set<String> = ["the", "they", "ten", "however"]
        let isWord: (String) -> Bool = { words.contains($0.lowercased()) }

        // #then `the` made into `they` is the fix with a letter more, and `however` is rewording
        XCTAssertFalse(SuggestionCoordinator.saysTheFixWasWrong(replacement: "they", typo: "teh", fix: "the", isDictionaryWord: isWord))
        XCTAssertFalse(SuggestionCoordinator.saysTheFixWasWrong(replacement: "however", typo: "teh", fix: "the", isDictionaryWord: isWord))
        // and another reading of the slip is the fix having been wrong
        XCTAssertTrue(SuggestionCoordinator.saysTheFixWasWrong(replacement: "ten", typo: "teh", fix: "the", isDictionaryWord: isWord))
    }

    func test_slipAfterAClosingCurlyQuote_isAtASentenceStart() throws {
        // #given `Dont` behind a sentence that ends inside curly quotes
        let decision = try engineeringDecision(for: "He said \u{201C}no.\u{201D} Dont ")

        // #then its capital is the sentence's, not a name's, and the slip is fixed
        XCTAssertEqual(appliedFix(decision), "Don't")
    }

    // MARK: - Capitals the writer typed on purpose

    /// The engine's decision for `text` on the engineering rig, optionally knowing how some words
    /// are usually written (the lookup the app builds from the technical list's capitals and the
    /// writer's own words).
    private func engineeringDecision(for text: String, usualCasing: [String: String]? = nil) throws -> TypoGateDecision {
        let rig = try makeEngineeringRig(text: text)
        return gateDecision(for: text, in: rig, usualCasing: usualCasing)
    }

    private func gateDecision(for text: String, in rig: CoordinatorRig, usualCasing: [String: String]? = nil) -> TypoGateDecision {
        var dependencies = rig.coordinator.spellingEngineDependencies
        if let usualCasing { dependencies.usualCasing = { usualCasing[$0] } }
        var settings = TypoGate.Settings(suppressCompletionsOnTypo: true, offerTypoCorrections: true, automaticallyFixTypos: true)
        settings.autoApplyMinimumConfidence = rig.coordinator.autoFixModel?.threshold
        return TypoGateInputs(dependencies: dependencies, precedingText: text, textAfter: "").decide(settings: settings)
    }

    /// The word typed for the writer, or nil when nothing is changed without asking.
    private func appliedFix(_ decision: TypoGateDecision) -> String? {
        if case let .applyCorrection(_, fix) = decision { return fix }
        return nil
    }

    /// The fix at the head of the bar, or nil when the decision is not an offer.
    private func firstOfferedFix(_ decision: TypoGateDecision) -> String? {
        switch decision {
        case let .offerCorrection(_, fix): return fix
        case let .offerRankedCorrection(_, candidates), let .offerChoices(_, candidates): return candidates.first?.term
        default: return nil
        }
    }

    func test_termTypedInItsOwnCapitals_isNotRecasedAsAShiftSlip() throws {
        // #given a software term whose capitals look like Shift held one letter too long

        // #when it is finished with a space, a comma or a period
        let decisions = try ["use the OAuth ", "use OAuth,", "we use JUnit "].map { try engineeringDecision(for: $0) }

        // #then nothing is done to it
        XCTAssertEqual(decisions, [.proceed, .proceed, .proceed])
    }

    func test_wordsWrittenWithTwoLeadingCapitals_areNeverRewrittenForTheWriter() throws {
        // #given a unit and a plural acronym: the dictionary holds `ghz` and `oses`, and nobody
        // writes `Ghz` or `Oses`

        // #when they are finished with a space
        let applied = try ["we use GHz ", "we use OSes "].map { appliedFix(try engineeringDecision(for: $0)) }

        // #then neither is changed without asking
        XCTAssertEqual(applied, [nil, nil])
    }

    func test_shiftSlipInABrandName_isNotFixedToACasingNobodyUses() throws {
        // #given Shift held one letter too long on a name the system checker writes as iPhone

        // #when it is finished with a space
        let applied = appliedFix(try engineeringDecision(for: "my IPhone "))

        // #then the plain capital, which is not how the name is written, is not typed in
        XCTAssertNotEqual(applied, "Iphone")
    }

    func test_shiftSlipInATermWithKnownCapitals_isFixedToThem() throws {
        // #given the usual capitals of a term, as the app knows them from its technical list

        // #when Shift was held one letter too long on it
        let applied = appliedFix(try engineeringDecision(for: "parse the JSon ", usualCasing: ["json": "JSON"]))

        // #then the fix is the term as it is written, not `Json`
        XCTAssertEqual(applied, "JSON")
    }

    func test_lowercaseTermOrCodeLikeToken_atSentenceStart_isLeftAsTyped() throws {
        // #given commands and terms whose real name is lowercase, first on a line or after a sentence
        let texts = ["kubectl ", "json ", "Done. mongodb ", "Run this:\nkubectl ", "It was fine. node-gyp ", "It was fine. k-means "]

        // #when each is finished with a space
        let decisions = try texts.map { try engineeringDecision(for: $0) }

        // #then none is given a capital
        XCTAssertEqual(decisions, Array(repeating: .proceed, count: texts.count))
    }

    func test_wordTheWriterKept_atSentenceStart_isLeftAsTyped() throws {
        // #given a command the writer chose to keep as typed
        let text = "git "
        let rig = try makeEngineeringRig(text: text)
        let memory = makeMemory()
        memory.recordKept("git")
        rig.coordinator.personalCorrectionMemory = memory

        // #when it starts a line
        let decision = gateDecision(for: text, in: rig)

        // #then it is not capitalized
        XCTAssertEqual(decision, .proceed)
    }

    func test_wordWithAKnownWayOfWritingIt_atSentenceStart_isLeftAsTyped() throws {
        // #given words the app knows how to write: two terms with capitals of their own and a
        // command the writer uses, which is lowercase
        let usualCasing = ["javascript": "JavaScript", "api": "API", "pwd": "pwd"]

        // #when each is typed in lowercase at the start of a sentence
        let decisions = try ["Done. javascript ", "api ", "pwd "].map { try engineeringDecision(for: $0, usualCasing: usualCasing) }

        // #then none is turned into a form nobody writes (`Javascript`, `Api`, `Pwd`)
        XCTAssertEqual(decisions, [.proceed, .proceed, .proceed])
    }

    func test_wordWhoseKnownFormIsItsCapital_atSentenceStart_isCapitalized() throws {
        // #given a name written with a plain first capital

        // #when it is typed in lowercase at the start of a sentence
        let applied = appliedFix(try engineeringDecision(for: "python ", usualCasing: ["python": "Python"]))

        // #then the capital is added, because that is the known form
        XCTAssertEqual(applied, "Python")
    }

    func test_ordinaryWordsAndThePronoun_areStillCapitalized() throws {
        // #given an ordinary word at the start of a sentence, a two-word fix there, and the pronoun
        // inside a sentence

        // #when each is finished with a space
        let applied = try ["hello ", "alot ", "so i "].map { appliedFix(try engineeringDecision(for: $0)) }

        // #then each gets its capital
        XCTAssertEqual(applied, ["Hello", "A lot", "I"])
    }

    func test_wordAfterAnAbbreviationWithoutInnerDots_isNotCapitalized() throws {
        // #given `eg.` and `ie.` typed without their inner dots, inside a sentence

        // #when a correct lowercase word follows
        let decisions = try ["Use fruit eg. apples ", "Bring items, ie. the "].map { try engineeringDecision(for: $0) }

        // #then it is left alone
        XCTAssertEqual(decisions, [.proceed, .proceed])
    }

    // MARK: - Fixes the writer keeps making

    /// A correction memory of its own, so nothing learned here reaches another test or the app.
    private func makeMemory() -> PersonalCorrectionMemory {
        let suite = "SuggestionCoordinatorSpellingModelTests.\(UUID().uuidString)"
        defaultsSuites.append(suite)
        return PersonalCorrectionMemory(userDefaults: UserDefaults(suiteName: suite) ?? .standard)
    }

    /// The decision for `text` from a writer who has already made `fix` for `typo` `times` times.
    private func gateDecision(for text: String, afterFixing typo: String, to fix: String, times: Int) throws -> TypoGateDecision {
        let rig = try makeEngineeringRig(text: text)
        let memory = makeMemory()
        for _ in 0..<times { memory.recordAccepted(typo: typo, replacement: fix) }
        rig.coordinator.personalCorrectionMemory = memory
        return gateDecision(for: text, in: rig)
    }

    func test_fixMadeExactlyTwice_leadsTheBar() throws {
        // #given a slip the engine reads as `which` here, and a writer who fixed it to `with` twice
        // (`SpellingCandidateRanker.habitLeadCount`)

        // #when the slip is typed again
        let decision = try gateDecision(for: "Tell me wich ", afterFixing: "wich", to: "with", times: 2)

        // #then their fix is the first one offered
        XCTAssertEqual(firstOfferedFix(decision), "with")
    }

    func test_fixMadeExactlyTwice_isNotTypedForTheWriter() throws {
        // #given the same writer and slip

        // #when the slip is typed again
        let decision = try gateDecision(for: "Tell me wich ", afterFixing: "wich", to: "with", times: 2)

        // #then nothing is changed without asking: that starts at the third time
        XCTAssertNil(appliedFix(decision))
    }

    func test_fixMadeThreeTimes_isTypedForTheWriter() throws {
        // #given the writer has made the fix three times (`SpellingCandidateRanker.habitAutoCount`)

        // #when the slip is typed again
        let decision = try gateDecision(for: "Tell me wich ", afterFixing: "wich", to: "with", times: 3)

        // #then it is made for them
        XCTAssertEqual(appliedFix(decision), "with")
    }

    func test_fixTheEngineIsSureOfAnyway_isStillTypedAfterItWasMadeTwice() throws {
        // #given a slip the engine fixes without asking, which is how it came to be fixed twice

        // #when it is typed a third time
        let decision = try gateDecision(for: "We met at the restarant ", afterFixing: "restarant", to: "restaurant", times: 2)

        // #then it is fixed as it was the first two times, not held back for the bar
        XCTAssertEqual(appliedFix(decision), "restaurant")
    }

    func test_habit_doesNotRewriteACapitalizedNameInsideASentence() throws {
        // #given a writer who has fixed the lowercase slip `wil` to `will` three times

        // #when they type the name `Wil` inside a sentence
        let decision = try gateDecision(for: "my friend Wil ", afterFixing: "wil", to: "will", times: 3)

        // #then the name is not changed without asking
        XCTAssertNil(appliedFix(decision))
    }

    func test_capitalizedWordInsideASentence_spelledLikeAKnownSlip_isNotChangedWithoutAsking() throws {
        // #given a brand name whose letters are a key of the certain-misspellings table
        let text = "We bought a Shure "
        let rig = try makeRig(text: text)

        // #when it is typed with its capital inside a sentence
        let decision = gateDecision(for: text, in: rig)

        // #then it is a name first: nothing is typed for the writer
        XCTAssertNil(appliedFix(decision))
    }

    func test_sameLettersInLowercase_areStillFixedForTheWriter() throws {
        let text = "I am not shure "
        let rig = try makeRig(text: text)

        XCTAssertEqual(appliedFix(gateDecision(for: text, in: rig)), "sure")
    }

    func test_capitalizedKnownSlipThatStartsItsLine_isStillFixed() throws {
        // #given a second line of a message whose first line has no full stop
        let text = "see the list below\nWat "
        let rig = try makeRig(text: text)

        // #then the capital is the line's, and the slip is fixed as at the start of a sentence
        XCTAssertEqual(appliedFix(gateDecision(for: text, in: rig)), "What")
    }

    func test_capitalizedKnownSlipBehindAListMark_isStillFixed() throws {
        let text = "todo\n- Wat "
        let rig = try makeRig(text: text)

        XCTAssertEqual(appliedFix(gateDecision(for: text, in: rig)), "What")
    }

    func test_wordOnTheWritersOwnList_isNotAMisspelling_norAreItsFirstLetters() throws {
        // #given a name the system checker does not know, added to My Words
        let suite = "SpellingModelTests.myWords.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let list = MyWords(defaults: defaults)
        let rig = try makeRig(text: "ask Zorblatt ")
        var inputs = TypoGateInputs(dependencies: rig.coordinator.spellingEngineDependencies, precedingText: "ask Zorblatt ", textAfter: "")
        XCTAssertTrue(inputs.isTypo("Zorblatt"))

        // #when it is listed
        list.add("Zorblatt")
        rig.coordinator.myWords = list
        inputs = TypoGateInputs(dependencies: rig.coordinator.spellingEngineDependencies, precedingText: "ask Zorblatt ", textAfter: "")

        // #then it is spelled right, in any casing, and so is the start of it while it is typed
        XCTAssertFalse(inputs.isTypo("Zorblatt"))
        XCTAssertFalse(inputs.isTypo("zorblatt"))
        XCTAssertTrue(inputs.isWordInProgress("zorbl"))
    }

    func test_habit_isStillAppliedToTheSameSlipAtTheStartOfASentence() throws {
        // #given the same writer

        // #when the slip opens a sentence, where a capital says nothing about names
        let decision = try gateDecision(for: "Wil ", afterFixing: "wil", to: "will", times: 3)

        // #then the habitual fix is made, with the sentence's capital
        XCTAssertEqual(appliedFix(decision), "Will")
    }

    func test_americanWriter_slipNearTheBritishSpelling_isFixedToTheAmericanWord() async throws {
        // #given slips of words the dictionary used to hold only in British spelling
        for (text, expected) in [("Our neighbur ", "neighbor "), ("She lost her jewlery ", "jewelry ")] {
            let rig = try makeAmericanRig(text: text)

            // #when the word is finished
            scheduleCycleForTypedText(in: rig)
            await waitUntil("No fix for \(text)") { !rig.inserter.replacements.isEmpty }

            // #then the American word is typed into the field
            XCTAssertEqual(rig.inserter.replacements.first?.text, expected, text)
        }
    }

    func test_americanWriter_offeredFixes_leadWithTheAmericanSpelling_once() async throws {
        // #given a slip the engine offers fixes for
        let text = "The neigborhood "
        let rig = try makeAmericanRig(text: text)
        let (decision, _) = engineDecision(for: text, in: rig, word: "neigborhood")

        // #then the first fix is the American word, and its British twin is not listed beside it
        let fixes: [String]
        switch decision {
        case let .applyCorrection(_, corrected), let .offerCorrection(_, corrected):
            fixes = [corrected]
        case let .offerRankedCorrection(_, candidates), let .offerChoices(_, candidates), let .offerRealWordFix(_, candidates):
            fixes = candidates.map(\.term)
        case .proceed, .suppress:
            return XCTFail("Expected a fix for neigborhood, got \(decision)")
        }
        XCTAssertEqual(fixes.first, "neighborhood")
        XCTAssertFalse(fixes.contains("neighbourhood"))
    }

    func test_americanWriter_ordinaryFixes_areUnchanged() async throws {
        // #given a slip that has nothing to do with spelling styles
        let text = "We met at the restarant "
        let rig = try makeAmericanRig(text: text)

        scheduleCycleForTypedText(in: rig)
        await waitUntil("The fix never reached the field") { !rig.inserter.replacements.isEmpty }

        XCTAssertEqual(rig.inserter.replacements.first?.text, "restaurant ")
    }

    /// Milliseconds from scheduling a cycle to the fix being handed to the inserter. A fresh word each
    /// time, so the spell checker's own caches do not hide the cost.
    private func millisecondsToFix(text: String, prepared: Bool) async throws -> Double {
        let rig = try makeRig(text: text)
        if prepared {
            rig.coordinator.prepareTypoGate(precedingText: text, textAfter: "")
            XCTAssertNotNil(rig.coordinator.preparedTypoGate)
        }
        let started = DispatchTime.now().uptimeNanoseconds
        scheduleCycleForTypedText(in: rig)
        await waitUntil("No fix for \(text)") { !rig.inserter.replacements.isEmpty }
        XCTAssertNil(rig.coordinator.preparedTypoGate, "Prepared work is used once")
        return Double((rig.inserter.replacementUptimes.first ?? started) - started) / 1_000_000
    }

    func test_workPreparedAtTheKeystroke_isWhatTheGateUsesAndLeavesLittleToDo() async throws {
        // Two different misspellings of similar cost: one decided from scratch after the field is
        // read, one whose lookups already ran when the key was pressed.
        let cold = try await millisecondsToFix(text: "We met at the restarant ", prepared: false)
        let prepared = try await millisecondsToFix(text: "It was very intresting and unfortunatly ", prepared: true)

        // Both include the 1 ms debounce and a task hop. Logged for the record; the bound is loose
        // because CI machines vary, and only guards against the prepared path doing the work twice.
        print(String(format: "spelling pipeline: fix handed to the inserter %.1f ms after scheduling from scratch, "
                + "%.1f ms with the work prepared at the keystroke", cold, prepared))
        XCTAssertLessThan(prepared, 25)
    }

    func test_midWordTypo_barIsOfferedFromWorkPreparedAtTheKeystroke() async throws {
        let text = "that was unfortunatl"
        let rig = try makeRig(text: text)
        let presenter = SpellingOfferRecorder()
        rig.coordinator.candidateOfferPresenter = presenter

        rig.coordinator.prepareTypoGate(precedingText: text, textAfter: "")
        scheduleCycleForTypedText(in: rig)
        await waitUntil("The bar was never offered") { !presenter.presented.isEmpty }

        XCTAssertNil(rig.coordinator.preparedTypoGate)
        XCTAssertEqual(presenter.presented.first?.candidates.first, "unfortunatl")
        XCTAssertTrue(presenter.presented.first?.candidates.contains("unfortunately") == true)
        XCTAssertTrue(rig.inserter.replacements.isEmpty, "An unfinished word is never changed")
    }

    // MARK: - Unfinished software terms and kept words are not misspellings

    func test_unfinishedSoftwareTerm_isLetThrough() throws {
        // #given the letters of bundled terms the frequency dictionary has no common word for
        let rig = try makeRig(text: "")
        rig.coordinator.technicalTerms = TechnicalVocabulary.spellingTerms()

        // #then each start is a word in progress, not a typo to put a bar on
        for start in ["we need to debounc", "deploy with cloudfo", "query the clickhou"] {
            XCTAssertEqual(engineDecision(for: start, in: rig, word: "").0, .proceed, start)
        }
    }

    func test_unfinishedKeptWord_isLetThrough() throws {
        // #given a name the writer keeps, typed up to its last letter but one
        let rig = try makeRig(text: "")
        let memory = makeMemory()
        memory.recordKept("zorvexia")
        rig.coordinator.personalCorrectionMemory = memory

        // #then it is not flagged on the way
        XCTAssertEqual(engineDecision(for: "send it to zorvexi", in: rig, word: "").0, .proceed)
    }

    // MARK: - Words left standing in a finished line

    func test_wordsLeftStanding_areTheFlaggedWordsTheEngineHasNoGoodFixFor() throws {
        // #given a line with an invented product name, a certain misspelling, and a slip with a clear fix
        let rig = try makeRig(text: "")

        // #then only the name is a candidate for being the writer's own word
        XCTAssertEqual(rig.coordinator.wordsLeftStanding(in: "we moved the zorvex data yesterday"), ["zorvex"])
        XCTAssertEqual(rig.coordinator.wordsLeftStanding(in: "I saw teh cat and it was unfortunatly gone"), [])
    }

    func test_wordsLeftStanding_leavesIdentifiersAndPathsOut() throws {
        let rig = try makeRig(text: "")

        XCTAssertEqual(rig.coordinator.wordsLeftStanding(in: "look at zorvex_qlmt and src/zorvex before lunch"), [])
    }

    func test_wordsLeftStanding_countsAWordOncePerLine() throws {
        let rig = try makeRig(text: "")

        XCTAssertEqual(rig.coordinator.wordsLeftStanding(in: "the zorvex job feeds the Zorvex table"), ["zorvex"])
    }

    // MARK: - The bar for an unfinished word waits for a pause (word strip on)

    func test_midWordTypo_withTheStripOn_keepsTheStrip_andShowsNoBarWhileTyping() async throws {
        // #given the word strip on, and a word with a slip in it that is not finished
        let text = "that was unfortunatl"
        let rig = try makeRig(text: text)
        let bar = SpellingOfferRecorder()
        let strip = StripRecorder()
        rig.coordinator.candidateOfferPresenter = bar
        rig.coordinator.wordPredictionPresenter = strip

        // #when the key is published and the cycle runs
        rig.coordinator.prepareTypoGate(precedingText: text, textAfter: "")
        scheduleCycleForTypedText(in: rig)
        await waitUntil("The strip was never told the text") { strip.noted.last == text }

        // #then the strip has the word, was not taken down, and no bar is up
        XCTAssertFalse(rig.coordinator.isSpellingPendingForLastKey, "the strip may draw for this key")
        XCTAssertEqual(strip.timesHidden, 0)
        XCTAssertTrue(bar.presented.isEmpty)
    }

    func test_midWordTypo_withTheStripOn_showsTheBarOnceTheWriterStops() async throws {
        // #given the same, and nothing typed after it
        let text = "that was unfortunatl"
        let rig = try makeRig(text: text)
        let bar = SpellingOfferRecorder()
        let strip = StripRecorder()
        rig.coordinator.candidateOfferPresenter = bar
        rig.coordinator.wordPredictionPresenter = strip
        rig.coordinator.prepareTypoGate(precedingText: text, textAfter: "")
        scheduleCycleForTypedText(in: rig)

        // #when the hold passes with the field unchanged
        await waitUntil("The bar never came up after the pause") { !bar.presented.isEmpty }

        // #then the bar offers the word and the strip steps aside for it
        XCTAssertTrue(bar.presented.first?.candidates.contains("unfortunately") == true)
        XCTAssertEqual(strip.timesHidden, 1)
    }

    func test_midWordTypo_afterEscapeOnTheStrip_showsNoBarAtThePause() async throws {
        // #given a bar held back for an unfinished word the writer pressed Escape on
        let text = "that was unfortunatl"
        let rig = try makeRig(text: text)
        let bar = SpellingOfferRecorder()
        let strip = StripRecorder()
        strip.isSilencedForThisWord = true
        rig.coordinator.candidateOfferPresenter = bar
        rig.coordinator.wordPredictionPresenter = strip
        rig.coordinator.prepareTypoGate(precedingText: text, textAfter: "")
        scheduleCycleForTypedText(in: rig)
        await waitUntil("The strip was never told the text") { strip.noted.last == text }

        // #when the writer stops for longer than a bar is held back
        try await Task.sleep(nanoseconds: UInt64((SuggestionCoordinator.midWordBarHoldSeconds + 0.2) * 1_000_000_000))

        // #then nothing comes up for the word they waved away
        XCTAssertTrue(bar.presented.isEmpty)
    }

    func test_midWordTypo_whenTheStripAlreadyListsTheFix_keepsTheStripThroughAPause() async throws {
        // #given a bar held back for an unfinished word, and a strip that already lists the fix
        let text = "that was unfortunatl"
        let rig = try makeRig(text: text)
        let bar = SpellingOfferRecorder()
        let strip = StripRecorder()
        strip.listsWhateverIsAsked = true
        rig.coordinator.candidateOfferPresenter = bar
        rig.coordinator.wordPredictionPresenter = strip
        rig.coordinator.prepareTypoGate(precedingText: text, textAfter: "")
        scheduleCycleForTypedText(in: rig)
        await waitUntil("The strip was never told the text") { strip.noted.last == text }

        // #when the writer stops for longer than a bar is held back
        try await Task.sleep(nanoseconds: UInt64((SuggestionCoordinator.midWordBarHoldSeconds + 0.2) * 1_000_000_000))

        // #then the strip was asked about the fix, and no bar replaces it to say the same
        XCTAssertFalse(strip.askedAbout.isEmpty)
        XCTAssertTrue(bar.presented.isEmpty)
        XCTAssertEqual(strip.timesHidden, 0)
    }

    func test_midWordTypo_withTheStripOn_aKeyBeforeThePauseEnds_showsNoBar() async throws {
        // #given a bar held back for an unfinished word
        let text = "that was unfortunatl"
        let rig = try makeRig(text: text)
        let bar = SpellingOfferRecorder()
        let strip = StripRecorder()
        rig.coordinator.candidateOfferPresenter = bar
        rig.coordinator.wordPredictionPresenter = strip
        rig.coordinator.prepareTypoGate(precedingText: text, textAfter: "")
        scheduleCycleForTypedText(in: rig)
        await waitUntil("The strip was never told the text") { strip.noted.last == text }

        // #when the writer types the next letter before the hold is over
        _ = rig.coordinator.handleInputEvent(CapturedInputEvent(kind: .textMutation, keyCode: 0, characters: "y", flags: []))
        try await Task.sleep(nanoseconds: UInt64((SuggestionCoordinator.midWordBarHoldSeconds + 0.2) * 1_000_000_000))

        // #then the bar that was waiting is not shown
        XCTAssertTrue(bar.presented.isEmpty)
    }

    func test_secondHalfOfACompound_withTheStripOn_keepsTheStripThroughAPause() async throws {
        // #given the strip on, and a hyphenated word whose second half is not finished. No
        // dictionary word starts with the whole token, which used to make it a misspelling.
        let text = "this page is user-fac"
        let rig = try makeRig(text: text)
        let bar = SpellingOfferRecorder()
        let strip = StripRecorder()
        rig.coordinator.candidateOfferPresenter = bar
        rig.coordinator.wordPredictionPresenter = strip
        rig.coordinator.prepareTypoGate(precedingText: text, textAfter: "")
        scheduleCycleForTypedText(in: rig)
        await waitUntil("The strip was never told the text") { strip.noted.last == text }

        // #when the writer stops for longer than a bar is held back
        try await Task.sleep(nanoseconds: UInt64((SuggestionCoordinator.midWordBarHoldSeconds + 0.2) * 1_000_000_000))

        // #then no bar came for the half-typed word, and the strip was never taken down
        XCTAssertTrue(bar.presented.isEmpty)
        XCTAssertEqual(strip.timesHidden, 0)
    }

    func test_finishedTypo_withTheStripOn_isDecidedAtOnce() throws {
        // #given the strip on and a misspelled word finished with a space
        let text = "We met at the restarant "
        let rig = try makeRig(text: text)
        rig.coordinator.wordPredictionPresenter = StripRecorder()
        rig.coordinator.prepareTypoGate(precedingText: text, textAfter: "")

        // #then the fix is pending for this key, and is typed the moment the key is published
        XCTAssertTrue(rig.coordinator.isSpellingPendingForLastKey)
        noteKeyPublished(in: rig)
        XCTAssertTrue(rig.coordinator.handlePreparedTypoGateWithoutQueueing(context: rig.focusProvider.snapshot.context))
        XCTAssertEqual(rig.inserter.replacements.first?.text, "restaurant ")
    }

    func test_preparedFix_isTypedInTheSameTurnTheFieldShowsTheKey() throws {
        // #given the spelling work done at the keypress for the text the field now shows
        let text = "We met at the restarant "
        let rig = try makeRig(text: text)
        rig.coordinator.prepareTypoGate(precedingText: text, textAfter: "")
        XCTAssertTrue(rig.coordinator.isSpellingPendingForLastKey)

        // #when the host publishes the key
        noteKeyPublished(in: rig)
        let handled = rig.coordinator.handlePreparedTypoGateWithoutQueueing(context: rig.focusProvider.snapshot.context)

        // #then the fix is typed there and then, with no task in between
        XCTAssertTrue(handled)
        XCTAssertEqual(rig.inserter.replacements.first?.text, "restaurant ")
        XCTAssertNil(rig.coordinator.preparedTypoGate)
    }

    func test_preparedBar_isOfferedInTheSameTurnTheFieldShowsTheKey() throws {
        let text = "that was unfortunatl"
        let rig = try makeRig(text: text)
        let presenter = SpellingOfferRecorder()
        rig.coordinator.candidateOfferPresenter = presenter
        rig.coordinator.prepareTypoGate(precedingText: text, textAfter: "")

        noteKeyPublished(in: rig)
        let handled = rig.coordinator.handlePreparedTypoGateWithoutQueueing(context: rig.focusProvider.snapshot.context)

        XCTAssertTrue(handled)
        XCTAssertEqual(presenter.presented.first?.candidates.first, "unfortunatl")
        XCTAssertTrue(rig.inserter.replacements.isEmpty, "An unfinished word is never changed")
    }

    func test_fastLane_leavesCorrectWordsAndOtherTextToTheNormalRoute() throws {
        // #given a correctly spelled word: nothing for the gate to do
        let rig = try makeRig(text: "We met at the restaurant ")
        rig.coordinator.prepareTypoGate(precedingText: "We met at the restaurant ", textAfter: "")
        XCTAssertFalse(rig.coordinator.isSpellingPendingForLastKey)
        noteKeyPublished(in: rig)
        XCTAssertFalse(rig.coordinator.handlePreparedTypoGateWithoutQueueing(context: rig.focusProvider.snapshot.context))

        // #when the field reads something other than the text the work was prepared for
        setText("See you tomorow ", in: rig)
        rig.coordinator.prepareTypoGate(precedingText: "See you tomorrow ", textAfter: "")
        noteKeyPublished(in: rig)

        // #then the fast lane stands down
        XCTAssertFalse(rig.coordinator.handlePreparedTypoGateWithoutQueueing(context: rig.focusProvider.snapshot.context))
        XCTAssertTrue(rig.inserter.replacements.isEmpty)
    }

    func test_keyTheFieldAlreadyShows_isFixedWithoutWaitingForTheTextToChange() async throws {
        // #given the gate last saw `I saw teh`, and the host published the space before Cotabby's
        // key callback ran, so the field already reads `I saw teh `
        let rig = try makeRig(text: "I saw teh ")
        rig.coordinator.lastGatedPrecedingText = "I saw teh"
        let started = ContinuousClock.now

        // #when the space key's callback arrives
        _ = rig.coordinator.handleInputEvent(CapturedInputEvent(kind: .textMutation, keyCode: 49, characters: " ", flags: []))
        await waitUntil("The fix never reached the field") { !rig.inserter.replacements.isEmpty }

        // #then the fix does not wait out the 400 ms "text never changed" ceiling
        XCTAssertEqual(rig.inserter.replacements.first?.text, "the ")
        XCTAssertLessThan(ContinuousClock.now - started, .milliseconds(250))
    }

    func test_keyTheFieldAlreadyShows_inAWordTheGateNeverLookedAt_isFixedWithoutWaiting() async throws {
        // #given `teh` typed in one go, so the gate last looked at the text before the word, and a
        // host that published the space before Cotabby's key callback ran. The strip followed
        // every key and knows the field is one key ahead.
        let rig = try makeRig(text: "I saw teh ")
        let strip = StripRecorder()
        strip.showsTheKeyAlready = true
        rig.coordinator.wordPredictionPresenter = strip
        rig.coordinator.lastGatedPrecedingText = "I saw "
        let started = ContinuousClock.now

        // #when the space key's callback arrives
        _ = rig.coordinator.handleInputEvent(CapturedInputEvent(kind: .textMutation, keyCode: 49, characters: " ", flags: []))
        await waitUntil("The fix never reached the field") { !rig.inserter.replacements.isEmpty }

        // #then the finished word is fixed, and not after the 400 ms "text never changed" ceiling
        XCTAssertEqual(rig.inserter.replacements.first?.text, "the ")
        XCTAssertLessThan(ContinuousClock.now - started, .milliseconds(250))
    }

    func test_stripThatSaysTheFieldIsNotAhead_isBelievedOverTheGatesLastLook() throws {
        // #given a doubled letter: the gate last saw `a`, the field reads `al`, and a second `l`
        // arrives. One typed character ahead of the gate's last look, yet the strip knows the
        // field is the text before this key.
        let rig = try makeRig(text: "al")
        let strip = StripRecorder()
        strip.showsTheKeyAlready = false
        rig.coordinator.wordPredictionPresenter = strip
        rig.coordinator.lastGatedPrecedingText = "a"

        // #when the second `l` arrives
        _ = rig.coordinator.handleInputEvent(CapturedInputEvent(kind: .textMutation, keyCode: 37, characters: "l", flags: []))

        // #then the spelling work is prepared for the text the key will leave
        XCTAssertEqual(rig.coordinator.preparedTypoGate?.precedingText, "all")
    }

    // MARK: - An app that is slow to show keys

    /// A field that still reads `I saw t` while the keys have left `I saw teh`, in an app that
    /// has been showing keys 200 ms late; the strip vouches for the keys' text.
    private func makeLateRig() throws -> (rig: CoordinatorRig, strip: StripRecorder) {
        let rig = try makeRig(text: "I saw t")
        let strip = StripRecorder()
        strip.textTheKeysLeft = "I saw teh"
        rig.coordinator.wordPredictionPresenter = strip
        let app = try XCTUnwrap(rig.focusProvider.snapshot.context?.bundleIdentifier)
        (0..<3).forEach { _ in rig.coordinator.hostLateness.note(publishedAfter: 200, inApp: app) }
        return (rig, strip)
    }

    private func pressSpace(in rig: CoordinatorRig, strip: StripRecorder) {
        _ = rig.coordinator.handleInputEvent(CapturedInputEvent(kind: .textMutation, keyCode: 49, characters: " ", flags: []))
        // The strip hears the key right after the coordinator has prepared for it.
        strip.textTheKeysLeft = strip.textTheKeysLeft.map { $0 + " " }
    }

    func test_lateApp_finishedSlipIsFixedFromTheKeys_beforeTheFieldShowsTheWord() async throws {
        // #given a late app whose field is three keys behind
        let (rig, strip) = try makeLateRig()

        // #when the space that finishes `teh` is pressed, and the field never catches up
        pressSpace(in: rig, strip: strip)
        await waitUntil("The fix never reached the field") { !rig.inserter.replacements.isEmpty }

        // #then the word the keys left is fixed: four backspaces and the right word
        XCTAssertEqual(rig.inserter.replacements.first?.deleteCount, 4)
        XCTAssertEqual(rig.inserter.replacements.first?.text, "the ")
    }

    func test_lateApp_theStripIsToldTheTextTheFixLeaves() async throws {
        let (rig, strip) = try makeLateRig()

        pressSpace(in: rig, strip: strip)
        await waitUntil("The fix never reached the field") { !rig.inserter.replacements.isEmpty }

        XCTAssertEqual(strip.fixesNoted, ["I saw the "])
    }

    func test_lateApp_theUnfixedWordReportedAfterwards_isNotFixedASecondTime() async throws {
        // #given a slip fixed from the keys
        let (rig, strip) = try makeLateRig()
        pressSpace(in: rig, strip: strip)
        await waitUntil("The fix never reached the field") { !rig.inserter.replacements.isEmpty }

        // #when the app at last reports the word as it was typed, and that read is acted on
        setText("I saw teh ", in: rig)
        scheduleCycleForTypedText(in: rig)
        try await Task.sleep(nanoseconds: 300_000_000)

        // #then no second set of backspaces goes out over the word that is already right
        XCTAssertEqual(rig.inserter.replacements.count, 1)
    }

    func test_promptApp_fixWaitsForTheFieldToShowTheWord() async throws {
        // #given the same field and keys in an app that shows keys promptly
        let rig = try makeRig(text: "I saw t")
        let strip = StripRecorder()
        strip.textTheKeysLeft = "I saw teh"
        rig.coordinator.wordPredictionPresenter = strip

        // #when the space is pressed and the field has not shown the word yet
        pressSpace(in: rig, strip: strip)
        try await Task.sleep(nanoseconds: 150_000_000)

        // #then nothing is typed blind: the read is waited for, as before
        XCTAssertTrue(rig.inserter.replacements.isEmpty)
    }

    // MARK: - A fix typed in place of the Space

    /// A field that reads `I saw teh`, the keys agreeing, and a tap that can keep the Space.
    private func makeTakingRig() throws -> (rig: CoordinatorRig, strip: StripRecorder) {
        let rig = try makeRig(text: "I saw teh")
        let strip = StripRecorder()
        strip.textTheKeysLeft = "I saw teh"
        strip.showsTheKeyAlready = false
        rig.coordinator.wordPredictionPresenter = strip
        rig.coordinator.canTakeKeyForFix = { true }
        return (rig, strip)
    }

    func test_spaceThatCanBeKept_armsTheFix_andTypesNothingYet() throws {
        // #given a slip, and a tap that can keep a key from the app
        let (rig, strip) = try makeTakingRig()

        // #when the space that finishes the slip is heard
        pressSpace(in: rig, strip: strip)

        // #then the fix waits for the tap to hand over that very key
        XCTAssertEqual(rig.coordinator.fixInPlaceOfLastKey?.text, "I saw teh ")
        XCTAssertTrue(rig.inserter.replacements.isEmpty)
    }

    func test_fixInPlaceOfTheSpace_deletesTheWordOnly_andTypesTheSpaceItself() throws {
        // #given a fix armed for the space
        let (rig, strip) = try makeTakingRig()
        pressSpace(in: rig, strip: strip)

        // #when the tap asks whether the space is Cotabby's
        let taken = rig.coordinator.typeFixInPlaceOfKey()

        // #then it is: three backspaces for `teh` (the space never reached the app) and `the `
        XCTAssertTrue(taken)
        XCTAssertEqual(rig.inserter.replacements.first?.deleteCount, 3)
        XCTAssertEqual(rig.inserter.replacements.first?.text, "the ")
    }

    func test_fixInPlaceOfTheSpace_tellsTheStripTheTextItLeaves() throws {
        let (rig, strip) = try makeTakingRig()
        pressSpace(in: rig, strip: strip)

        _ = rig.coordinator.typeFixInPlaceOfKey()

        XCTAssertEqual(strip.fixesNoted, ["I saw the "])
    }

    func test_fixGivenUpInPlaceOfTheSpace_isStillAwaitedFromTheRead_untilItIsTyped() throws {
        // #given a fix armed for the space, which cannot go in its place: the keys since tell
        // another text than the fix was prepared for
        let (rig, strip) = try makeTakingRig()
        pressSpace(in: rig, strip: strip)
        strip.textTheKeysLeft = "I saw teh x"
        XCTAssertFalse(rig.coordinator.typeFixInPlaceOfKey())

        // #then the read will still type it, and the input monitor is told so
        XCTAssertTrue(rig.coordinator.isFixForLastKeyAwaitingTheRead)

        // #when the read decides about the word
        strip.textTheKeysLeft = "I saw teh "
        let field = try XCTUnwrap(rig.focusProvider.snapshot.context?.focusChangeSequence)
        XCTAssertTrue(rig.coordinator.typeFixFromKeys(SuggestionCoordinator.FixFromKeys(text: "I saw teh ", field: field)))

        // #then nothing is awaited any longer
        XCTAssertFalse(rig.coordinator.isFixForLastKeyAwaitingTheRead)
    }

    func test_fixTypedInPlaceOfTheSpace_isNotAwaitedFromTheRead() throws {
        let (rig, strip) = try makeTakingRig()
        pressSpace(in: rig, strip: strip)

        XCTAssertTrue(rig.coordinator.typeFixInPlaceOfKey())

        XCTAssertFalse(rig.coordinator.isFixForLastKeyAwaitingTheRead)
    }

    func test_fixInPlaceOfTheSpace_isAskedForOnce() throws {
        // #given a fix typed in place of the space
        let (rig, strip) = try makeTakingRig()
        pressSpace(in: rig, strip: strip)
        XCTAssertTrue(rig.coordinator.typeFixInPlaceOfKey())

        // #when the tap asks again
        let takenAgain = rig.coordinator.typeFixInPlaceOfKey()

        // #then nothing more is typed and no second key is kept
        XCTAssertFalse(takenAgain)
        XCTAssertEqual(rig.inserter.replacements.count, 1)
    }

    func test_fixInPlaceOfTheSpace_isNotedAsItsOwnRoute() throws {
        let (rig, strip) = try makeTakingRig()
        let notes = TrainingNoteBox()
        rig.coordinator.onTrainingNote = { notes.notes.append($0) }
        pressSpace(in: rig, strip: strip)

        _ = rig.coordinator.typeFixInPlaceOfKey()

        XCTAssertEqual(notes.notes.first { $0.kind == "fixRoute" }?.how, "atKey")
    }

    func test_noTapToKeepTheKey_nothingIsArmed_andTheSpaceIsNotTaken() throws {
        // #given the same slip with no consuming tap installed
        let (rig, strip) = try makeTakingRig()
        rig.coordinator.canTakeKeyForFix = { false }

        // #when the space is heard and the tap, were there one, asked
        pressSpace(in: rig, strip: strip)
        let taken = rig.coordinator.typeFixInPlaceOfKey()

        // #then the space is the app's and the fix waits for the read, as before
        XCTAssertNil(rig.coordinator.fixInPlaceOfLastKey)
        XCTAssertFalse(taken)
        XCTAssertTrue(rig.inserter.replacements.isEmpty)
    }

    func test_wordSpelledRight_armsNothing() throws {
        let rig = try makeRig(text: "I saw the")
        let strip = StripRecorder()
        strip.textTheKeysLeft = "I saw the"
        strip.showsTheKeyAlready = false
        rig.coordinator.wordPredictionPresenter = strip
        rig.coordinator.canTakeKeyForFix = { true }

        pressSpace(in: rig, strip: strip)

        XCTAssertNil(rig.coordinator.fixInPlaceOfLastKey)
        XCTAssertFalse(rig.coordinator.typeFixInPlaceOfKey())
    }

    func test_nextKeyHeard_disarmsTheFix() throws {
        // #given a fix armed for the space, whose tap turn never came
        let (rig, strip) = try makeTakingRig()
        pressSpace(in: rig, strip: strip)

        // #when the next key is heard
        _ = rig.coordinator.handleInputEvent(CapturedInputEvent(kind: .textMutation, keyCode: 45, characters: "n", flags: []))

        // #then that key is not taken for the fix of the word before it
        XCTAssertFalse(rig.coordinator.typeFixInPlaceOfKey())
        XCTAssertTrue(rig.inserter.replacements.isEmpty)
    }

    func test_keysMovedOnSinceTheSpace_theSpaceIsNotTaken() throws {
        // #given a fix armed for the space, and a key since that the coordinator was not told of
        let (rig, strip) = try makeTakingRig()
        pressSpace(in: rig, strip: strip)
        strip.textTheKeysLeft = "I saw teh n"

        // #when the tap asks
        let taken = rig.coordinator.typeFixInPlaceOfKey()

        // #then the fix is not typed over text it was not planned for
        XCTAssertFalse(taken)
        XCTAssertTrue(rig.inserter.replacements.isEmpty)
    }

    func test_keysThatCouldNotBeSent_leaveTheSpaceToTheApp() throws {
        // #given a fix armed for the space, and keys that cannot be posted
        let (rig, strip) = try makeTakingRig()
        rig.inserter.shouldInsert = false
        pressSpace(in: rig, strip: strip)

        // #when the tap asks
        let taken = rig.coordinator.typeFixInPlaceOfKey()

        // #then the space is not kept: a word left unfixed, never a space lost
        XCTAssertFalse(taken)
    }

    func test_letterOfAWord_saysAFixMayComeAtTheNextKey() throws {
        // #given a writer in a field where slips are fixed for them
        let rig = try makeRig(text: "I saw te")

        // #when a letter is heard
        _ = rig.coordinator.handleInputEvent(CapturedInputEvent(kind: .textMutation, keyCode: 4, characters: "h", flags: []))

        // #then the tap is asked to stay for the space that may follow
        XCTAssertTrue(rig.coordinator.isWordInProgressForFix)
    }

    func test_spaceOrMark_saysNoFixIsComingAfterIt() throws {
        let rig = try makeRig(text: "I saw the")
        _ = rig.coordinator.handleInputEvent(CapturedInputEvent(kind: .textMutation, keyCode: 4, characters: "n", flags: []))

        _ = rig.coordinator.handleInputEvent(CapturedInputEvent(kind: .textMutation, keyCode: 49, characters: " ", flags: []))

        XCTAssertFalse(rig.coordinator.isWordInProgressForFix)
    }

    func test_arrowKeyAfterALetter_saysNoFixIsComing() throws {
        let rig = try makeRig(text: "I saw te")
        _ = rig.coordinator.handleInputEvent(CapturedInputEvent(kind: .textMutation, keyCode: 4, characters: "h", flags: []))

        _ = rig.coordinator.handleInputEvent(CapturedInputEvent(kind: .navigation, keyCode: 123, characters: "", flags: []))

        XCTAssertFalse(rig.coordinator.isWordInProgressForFix)
    }

    func test_fixDeletedAndTheWordTypedAgain_beforeTheAppShowedTheFix_isNotFixedASecondTime() throws {
        // #given a fix typed in place of the space, in a field that has not shown it yet
        let (rig, strip) = try makeTakingRig()
        pressSpace(in: rig, strip: strip)
        XCTAssertTrue(rig.coordinator.typeFixInPlaceOfKey())

        // #when the writer deletes the fix and types their word and the space again
        strip.textTheKeysLeft = "I saw teh"
        pressSpace(in: rig, strip: strip)
        let takenAgain = rig.coordinator.typeFixInPlaceOfKey()

        // #then the word is theirs: the space goes to the app and nothing more is typed
        XCTAssertFalse(takenAgain)
        XCTAssertEqual(rig.inserter.replacements.count, 1)
    }

    func test_repeatOfAHeldKey_startsNoReadOfTheField() async throws {
        // #given a field and a letter held down
        let rig = try makeRig(text: "I saw te")
        var held = CapturedInputEvent(kind: .textMutation, keyCode: 4, characters: "h", flags: [])
        held.isRepeat = true

        // #when its repeats are heard
        for _ in 0..<5 { _ = rig.coordinator.handleInputEvent(held) }
        try await Task.sleep(nanoseconds: 120_000_000)

        // #then none of them started the wait for the field, which reads it on the main thread
        XCTAssertEqual(rig.focusProvider.refreshCount, 0)
        XCTAssertFalse(rig.coordinator.isWordInProgressForFix)
    }

    func test_keyThatIsNotARepeat_stillReadsTheField() async throws {
        let rig = try makeRig(text: "I saw te")

        _ = rig.coordinator.handleInputEvent(CapturedInputEvent(kind: .textMutation, keyCode: 4, characters: "h", flags: []))
        await waitUntil("The field was never read after the key") { rig.focusProvider.refreshCount > 0 }
    }

    func test_pastedTextEndingInASlip_isNotFixed() async throws {
        // #given a field, and text pasted into it whose last word is a slip
        let rig = try makeRig(text: "Notes: ")
        _ = rig.coordinator.handleInputEvent(
            CapturedInputEvent(kind: .shortcutMutation, keyCode: 9, characters: "", flags: .maskCommand)
        )
        setText("Notes: I saw teh ", in: rig)

        // #when the field shows it
        try await Task.sleep(nanoseconds: 300_000_000)

        // #then nobody typed that word, and it is left as it was pasted
        XCTAssertTrue(rig.inserter.replacements.isEmpty)
    }

    func test_typedSpaceAfterASlip_isStillFixedWhenTheFieldShowsIt() async throws {
        // #given the same text arriving because the writer typed its last key
        let rig = try makeRig(text: "Notes: I saw teh")
        _ = rig.coordinator.handleInputEvent(CapturedInputEvent(kind: .textMutation, keyCode: 49, characters: " ", flags: []))
        setText("Notes: I saw teh ", in: rig)

        // #then the slip is fixed
        await waitUntil("The typed slip was never fixed") { !rig.inserter.replacements.isEmpty }
    }

    func test_spaceWithOptionHeld_isNotTaken() throws {
        let (rig, strip) = try makeTakingRig()

        _ = rig.coordinator.handleInputEvent(
            CapturedInputEvent(kind: .textMutation, keyCode: 49, characters: " ", flags: [.maskAlternate])
        )
        strip.textTheKeysLeft = "I saw teh "

        XCTAssertNil(rig.coordinator.fixInPlaceOfLastKey)
    }

    func test_spaceHeldDown_isNotTaken() throws {
        let (rig, strip) = try makeTakingRig()
        var repeated = CapturedInputEvent(kind: .textMutation, keyCode: 49, characters: " ", flags: [])
        repeated.isRepeat = true

        _ = rig.coordinator.handleInputEvent(repeated)
        strip.textTheKeysLeft = "I saw teh "

        XCTAssertNil(rig.coordinator.fixInPlaceOfLastKey)
    }

    func test_lateAppWithATap_isNotFixedBlindAsWell() async throws {
        // #given a late app, where the fix used to be typed from the keys a turn later
        let (rig, strip) = try makeLateRig()
        rig.coordinator.canTakeKeyForFix = { true }

        // #when the space is heard and a few turns of the run loop pass
        pressSpace(in: rig, strip: strip)
        try await Task.sleep(nanoseconds: 100_000_000)

        // #then only the armed fix exists: two routes typing one fix would double it
        XCTAssertTrue(rig.inserter.replacements.isEmpty)
        XCTAssertTrue(rig.coordinator.typeFixInPlaceOfKey())
        XCTAssertEqual(rig.inserter.replacements.first?.deleteCount, 3)
    }

    func test_fixInPlaceOfTheSpace_theWordReadWithoutItsSpaceAfterwards_isNotFixedAgain() async throws {
        // #given a slip fixed in place of the space
        let (rig, strip) = try makeTakingRig()
        pressSpace(in: rig, strip: strip)
        XCTAssertTrue(rig.coordinator.typeFixInPlaceOfKey())

        // #when the fixed text is read back and acted on
        setText("I saw the ", in: rig)
        scheduleCycleForTypedText(in: rig)
        try await Task.sleep(nanoseconds: 300_000_000)

        // #then nothing more is typed
        XCTAssertEqual(rig.inserter.replacements.count, 1)
    }

    func test_lateApp_keysTheStripCannotVouchFor_typeNoFix() async throws {
        // #given a late app, and a key since the last read whose effect is not known
        let (rig, strip) = try makeLateRig()
        strip.textTheKeysLeft = nil

        pressSpace(in: rig, strip: strip)
        try await Task.sleep(nanoseconds: 150_000_000)

        XCTAssertTrue(rig.inserter.replacements.isEmpty)
    }

    func test_workPreparedForOtherText_isIgnored() async throws {
        let rig = try makeRig(text: "See you tomorow ")

        rig.coordinator.prepareTypoGate(precedingText: "See you tomorrow ", textAfter: "")
        scheduleCycleForTypedText(in: rig)
        await waitUntil("The fix never reached the field") { !rig.inserter.replacements.isEmpty }

        XCTAssertEqual(rig.inserter.replacements.first?.text, "tomorrow ")
        XCTAssertNil(rig.coordinator.preparedTypoGate)
    }

    func test_escapeOnTheBar_bringsTheWordStripBackWithoutAnotherKey() async throws {
        // #given a bar up for a word, which keeps the strip down
        let rig = try makeRig(text: "See you tomorow")
        let strip = StripRecorder()
        rig.coordinator.wordPredictionPresenter = strip

        // #when the writer waves the bar away
        rig.coordinator.noteSpellingBarDismissed()

        // #then the strip is told the text as it stands, with no key pressed
        await waitUntil("The strip was never told the text") { strip.noted.last == "See you tomorow" }
    }

    func test_lettersBeforeACaretInsideAWord_areNotJudged() throws {
        // #given `brox|wn`: a letter being put right by hand, two letters still after the caret
        let rig = try makeRig(text: "The brox")
        let inside = TypoGateInputs(dependencies: rig.coordinator.spellingEngineDependencies, precedingText: "The brox", textAfter: "wn fox")
        let atTheEnd = TypoGateInputs(dependencies: rig.coordinator.spellingEngineDependencies, precedingText: "The brox ", textAfter: "")
        let settings = TypoGate.Settings(suppressCompletionsOnTypo: true, offerTypoCorrections: true, automaticallyFixTypos: true)

        // #then nothing is offered for the front half of a word, and a finished word still is judged
        XCTAssertEqual(inside.decide(settings: settings), .proceed)
        XCTAssertNotEqual(atTheEnd.decide(settings: settings), .proceed)
    }


    func test_newWordTypedInFrontOfAnotherWord_isJudged() throws {
        // #given `my wrdo|name`: a new word typed straight in front of another, as the strip says
        let rig = try makeRig(text: "my wrdo")
        let inFront = TypoGateInputs(dependencies: rig.coordinator.spellingEngineDependencies, precedingText: "my wrdo", textAfter: "name")
        var settings = TypoGate.Settings(suppressCompletionsOnTypo: true, offerTypoCorrections: true, automaticallyFixTypos: true)
        settings.newWordInFrontOfText = true

        // #then the slip gets its bar, as it would at the end of the line
        XCTAssertNotEqual(inFront.decide(settings: settings), .proceed)
    }

    func test_textReplacementShortcut_isNotAMisspelledWord() throws {
        // #given letters that are no word, which the writer set up in macOS to expand at the space
        let rig = try makeRig(text: "tell them myaddr")
        rig.coordinator.systemTextShortcuts = []
        let unknown = TypoGateInputs(dependencies: rig.coordinator.spellingEngineDependencies, precedingText: "tell them myaddr ", textAfter: "")
        XCTAssertTrue(unknown.isTypo("myaddr"), "the test needs letters the checker calls misspelled")

        // #when Cotabby knows the shortcut
        rig.coordinator.systemTextShortcuts = ["myaddr"]
        let known = TypoGateInputs(dependencies: rig.coordinator.spellingEngineDependencies, precedingText: "tell them myaddr ", textAfter: "")

        // #then it is left for macOS to expand, in any capitals
        XCTAssertFalse(known.isTypo("myaddr"))
        XCTAssertFalse(known.isTypo("Myaddr"))
    }

    func test_wordOnTheWritersOwnList_isNotAskedAboutAsAWrongWord() throws {
        // #given a real word the context check has another word for
        let text = "I asked weather "
        let rig = try makeRig(text: text)
        var inputs = TypoGateInputs(dependencies: rig.coordinator.spellingEngineDependencies, precedingText: text, textAfter: "")
        let offeredBefore = inputs.realWordCandidates("weather")
        XCTAssertFalse(offeredBefore.isEmpty, "the test needs a word the check would ask about")

        // #when the writer has it on My Words
        let suite = "SpellingModelTests.myWords.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let list = MyWords(defaults: defaults)
        list.add("weather")
        rig.coordinator.myWords = list
        inputs = TypoGateInputs(dependencies: rig.coordinator.spellingEngineDependencies, precedingText: text, textAfter: "")

        // #then nothing is offered in its place, whatever was before
        XCTAssertTrue(inputs.realWordCandidates("weather").isEmpty)
    }

    func test_escapeOnTheBar_holdsTheFixBackUntilTheCaretMovesOn() async throws {
        let rig = try makeRig(text: "See you tomorow")
        rig.coordinator.noteSpellingBarDismissed()
        XCTAssertEqual(rig.coordinator.dismissedTypo?.word, "tomorow")

        setText("See you tomorow ", in: rig)
        scheduleCycleForTypedText(in: rig)
        // With the word left alone the cycle proceeds to an ordinary completion request.
        await waitUntil("The cycle never proceeded") { !rig.engine.requests.isEmpty }
        XCTAssertTrue(rig.inserter.replacements.isEmpty, "Escape means leave this word alone")

        setText("See you tomorow and teh ", in: rig)
        scheduleCycleForTypedText(in: rig)
        await waitUntil("The next typo was not fixed") { !rig.inserter.replacements.isEmpty }
        XCTAssertNil(rig.coordinator.dismissedTypo)
        XCTAssertEqual(rig.inserter.replacements.first?.text, "the ")
    }

    func test_wrongWordAtTheCaret_isOfferedAndNeverTyped() async throws {
        let rig = try makeRig(text: "I want to go their ")
        let presenter = SpellingOfferRecorder()
        rig.coordinator.candidateOfferPresenter = presenter

        scheduleCycleForTypedText(in: rig)
        await waitUntil("The wrong word was never offered") { !presenter.presented.isEmpty }

        XCTAssertEqual(presenter.presented.first?.candidates.prefix(2), ["their", "there"])
        XCTAssertTrue(rig.inserter.replacements.isEmpty, "A wrong word is offered, never changed unasked")
    }

    func test_rightWordAtTheCaret_isLeftAlone() async throws {
        let rig = try makeRig(text: "I want to go there ")
        let presenter = SpellingOfferRecorder()
        rig.coordinator.candidateOfferPresenter = presenter

        scheduleCycleForTypedText(in: rig)
        await waitUntil("The cycle never proceeded") { !rig.engine.requests.isEmpty }

        XCTAssertTrue(presenter.presented.isEmpty)
        XCTAssertTrue(rig.inserter.replacements.isEmpty)
    }

    func test_sentencePass_flagsAWrongWordAndLeavesTheCorrectSentenceAlone() throws {
        let rig = try makeRig(text: "")
        func proofread(_ sentence: String) -> LocalProofreadResult {
            rig.coordinator.proofreadLocally(FinishedSentence(sentence: sentence, trailingWhitespace: " ", precedingContext: ""))
        }

        let wrong = proofread("He was to tired to walk home.")
        XCTAssertEqual(wrong.autoCorrected, "He was to tired to walk home.", "A wrong word is never changed without asking")
        XCTAssertEqual(wrong.suggested, "He was too tired to walk home.")

        XCTAssertFalse(proofread("He was too tired to walk home.").hasSuggestions)
        XCTAssertEqual(proofread("I could of done it better.").autoCorrected, "I could have done it better.")
    }

    // MARK: - Edits checked before the spelling stages

    private func makeStripRig(text: String) throws -> (rig: CoordinatorRig, strip: StripRecorder) {
        let rig = try makeRig(text: text)
        let strip = StripRecorder()
        rig.coordinator.wordPredictionPresenter = strip
        return (rig, strip)
    }

    func test_readThatIsAnEditStillLanding_typesNoFixAndShowsNoBar() async throws {
        // #given a finished slip the engine fixes, and a strip that takes this read for an edit still landing
        let (rig, strip) = try makeStripRig(text: "We met at the restarant ")
        let presenter = SpellingOfferRecorder()
        rig.coordinator.candidateOfferPresenter = presenter
        strip.readsAsAnEditStillLanding = true

        // #when the host publishes the key
        scheduleCycleForTypedText(in: rig)
        try await Task.sleep(nanoseconds: 150_000_000)

        // #then nothing is typed and nothing is offered for that read
        XCTAssertTrue(rig.inserter.replacements.isEmpty)
        XCTAssertTrue(presenter.presented.isEmpty)
    }

    func test_readThatIsNotAnEditStillLanding_typesTheFixAndTellsTheStrip() async throws {
        // #given the same slip and a strip that has no edit to check
        let (rig, strip) = try makeStripRig(text: "We met at the restarant ")
        strip.readsAsAnEditStillLanding = false

        // #when the host publishes the key
        scheduleCycleForTypedText(in: rig)
        await waitUntil("The fix never reached the field") { !rig.inserter.replacements.isEmpty }

        // #then the fix is typed and the strip hears the text it leaves
        XCTAssertEqual(rig.inserter.replacements.first?.text, "restaurant ")
        XCTAssertEqual(strip.fixesNoted, ["We met at the restaurant "])
    }

    func test_emptyReadBehindTheKeys_doesNotTakeTheStripDown() async throws {
        // #given a field that still reads as empty, and a strip that says the writer has
        // typed since (the first letter after Return, drawn from the key)
        let (rig, strip) = try makeStripRig(text: "")
        strip.fieldIsBehindTheKeys = true

        // #when the coordinator looks at the field
        scheduleCycleForTypedText(in: rig)
        await waitUntil("The strip was never told about the empty field") { strip.timesToldTheFieldIsEmpty > 0 }

        // #then the strip stays up
        XCTAssertEqual(strip.timesHidden, 0)
    }

    func test_emptyReadThatIsTheFieldNow_takesTheStripDown() async throws {
        // #given an empty field nobody has typed into since
        let (rig, strip) = try makeStripRig(text: "")

        // #when the coordinator looks at the field
        scheduleCycleForTypedText(in: rig)
        await waitUntil("The strip was never told about the empty field") { strip.timesToldTheFieldIsEmpty > 0 }

        // #then the strip is taken down, and told why in words of its own
        XCTAssertEqual(strip.reasonsHidden, ["the field reads as empty"])
    }

    func test_fixDecidedWhileTheFieldIsBehindTheKeys_isNotTypedAndIsNoted() async throws {
        // #given a fix the engine decides, while the strip says the writer has typed on
        let (rig, strip) = try makeStripRig(text: "We met at the restarant ")
        strip.fieldIsBehindTheKeys = true
        let notes = TrainingNoteBox()
        rig.coordinator.onTrainingNote = { notes.notes.append($0) }

        // #when the host publishes the key
        scheduleCycleForTypedText(in: rig)
        await waitUntil("The missed fix was never noted") { !notes.notes.isEmpty }

        // #then no Backspaces go out and the training record hears why
        XCTAssertTrue(rig.inserter.replacements.isEmpty)
        XCTAssertEqual(notes.notes.first?.kind, "fixMiss")
        XCTAssertEqual(notes.notes.first?.how, "writerTypedOn")
    }

    func test_decisionForAFinishedWord_isReportedAsNotMidWord() async throws {
        // #given a finished slip and a listener for decisions
        let rig = try makeRig(text: "We met at the restarant ")
        let records = SpellingDecisionBox()
        rig.coordinator.onSpellingDecision = { records.records.append($0) }

        // #when the host publishes the key
        scheduleCycleForTypedText(in: rig)
        await waitUntil("The decision was never reported") { !records.records.isEmpty }

        // #then the record says the word was finished
        XCTAssertEqual(records.records.first?.typed, "restarant")
        XCTAssertEqual(records.records.first?.midWord, false)
    }

    func test_decisionForAWordStillBeingTyped_isReportedAsMidWord() async throws {
        // #given an unfinished slip and a listener for decisions
        let text = "that was unfortunatl"
        let rig = try makeRig(text: text)
        rig.coordinator.candidateOfferPresenter = SpellingOfferRecorder()
        let records = SpellingDecisionBox()
        rig.coordinator.onSpellingDecision = { records.records.append($0) }

        // #when the host publishes the key
        rig.coordinator.prepareTypoGate(precedingText: text, textAfter: "")
        scheduleCycleForTypedText(in: rig)
        await waitUntil("The decision was never reported") { !records.records.isEmpty }

        // #then the record says the word was still being typed
        XCTAssertEqual(records.records.first?.midWord, true)
    }
}

/// The word strip as the coordinator sees it: on, and recording what it was told.
@MainActor
private final class StripRecorder: WordPredictionPresenting {
    let replacesGhostText = true
    private(set) var noted: [String] = []
    private(set) var timesHidden = 0

    func noteTypedText(_ precedingText: String, caretRect: CGRect, focusChangeSequence: UInt64) { noted.append(precedingText) }
    private(set) var reasonsHidden: [String] = []
    func hidePredictions(because reason: String) {
        timesHidden += 1
        reasonsHidden.append(reason)
    }
    private(set) var timesToldTheFieldIsEmpty = 0
    func noteFieldHasNoText() { timesToldTheFieldIsEmpty += 1 }
    var lineSentByReturn: String?
    /// True stands for a strip that has the spelling bar's first fix on screen.
    var listsWhateverIsAsked = false
    private(set) var askedAbout: [String] = []
    func isOffering(_ word: String) -> Bool {
        askedAbout.append(word)
        return listsWhateverIsAsked
    }
    /// True stands for a strip the writer pressed Escape on while typing this word.
    var isSilencedForThisWord = false
    /// True stands for a strip that knows the writer has typed on past what the field shows.
    var fieldIsBehindTheKeys = false
    func isBehindTheKeys(_ precedingText: String) -> Bool { fieldIsBehindTheKeys }
    /// What the strip says about a field that may already show the key; nil is "cannot say".
    var showsTheKeyAlready: Bool?
    func alreadyShows(typed: String, in precedingText: String) -> Bool? { showsTheKeyAlready }
    /// The text the keys have left, when the strip vouches for it; nil is "cannot say".
    var textTheKeysLeft: String?
    private(set) var fixesNoted: [String] = []
    func textAfterKeys(typing typed: String) -> String? { textTheKeysLeft.map { $0 + typed } }
    /// What the strip says about a read after an edit of Cotabby's own; true is "not text to act on".
    var readsAsAnEditStillLanding = false
    func checksLastEdit(in precedingText: String) -> Bool { readsAsAnEditStillLanding }
    func noteFixTyped(_ typed: String, replacing replaced: String, after stem: String) {
        fixesNoted.append(stem + typed)
        textTheKeysLeft = stem + typed
    }
}

@MainActor
private final class SpellingOfferRecorder: CandidateOfferPresenting {
    private(set) var presented: [CandidateOffer] = []
    var isShowingChoices: Bool { !presented.isEmpty }

    func presentChoices(_ offer: CandidateOffer) { presented.append(offer) }
    func armChoices(_ offer: CandidateOffer) {}
    func disarmChoices() {}
    func dismissChoices() {}
    func flashAutoCorrection(typo: String, correction: String, caretRect: CGRect) {}
}

@MainActor
private final class TrainingNoteBox {
    var notes: [TrainingNote] = []
}

@MainActor
private final class SpellingDecisionBox {
    var records: [SpellingDecisionRecord] = []
}
