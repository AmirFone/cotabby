import XCTest
@testable import Cotabby

/// What the spelling gate decides for the word at the caret in the shapes a writer actually types:
/// going back into a contraction, links, email addresses, identifiers in a chat about code, numbers
/// and shouting. The engine is the app's own (bundled dictionary, bigrams, trained judges, the system
/// spell checker), so each test reads the decision the writer would see. Nothing in code or a link
/// may be changed without asking, and a word the writer is still in the middle of gets no bar.
@MainActor
final class TypoGateCaretScenarioTests: XCTestCase {
    private var rigs: [CoordinatorRig] = []
    private static var sharedCorrector: SymSpellCorrector?
    private static var sharedBigrams: BigramContextModel?

    override func tearDown() {
        rigs.forEach { $0.coordinator.cancelPredictionWork() }
        rigs.removeAll()
        super.tearDown()
    }

    // MARK: - Fixtures

    private static func resource(_ name: String) throws -> String {
        let url = Bundle.main.url(forResource: name, withExtension: "txt")
            ?? Bundle.main.url(forResource: name, withExtension: "txt", subdirectory: "Resources")
        return try String(contentsOf: try XCTUnwrap(url, "\(name).txt is not in the app bundle"), encoding: .utf8)
    }

    private static func appCorrector() throws -> SymSpellCorrector {
        if let sharedCorrector { return sharedCorrector }
        let corrector = SymSpellCorrector(preloadLanguage: nil)
        corrector.loadForTesting(
            contents: try resource("frequency_dictionary_en_82_765") + "\n" + SymSpellCorrector.englishOverrides()
                + "\n" + SymSpellCorrector.englishSupplement() + "\n" + TechnicalVocabulary.spellingLines()
        )
        sharedCorrector = corrector
        return corrector
    }

    private static func bigrams() throws -> BigramContextModel {
        if let sharedBigrams { return sharedBigrams }
        let model = BigramContextModel(contents: try resource("frequency_bigramdictionary_en_243_342"))
        sharedBigrams = model
        return model
    }

    /// A coordinator wired like the app, with every setting of the gate on.
    private func makeRig(text: String) throws -> CoordinatorRig {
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
        rig.coordinator.technicalTerms = TechnicalVocabulary.spellingTerms()
        rigs.append(rig)
        return rig
    }

    /// The gate's decision for the caret between `before` and `after`, as the coordinator asks it.
    private func decision(
        before: String, after: String = "", newWordInFrontOfText: Bool = false, isCaretInDrawnCode: (() -> Bool)? = nil
    ) throws -> TypoGateDecision {
        let rig = try makeRig(text: before)
        var dependencies = rig.coordinator.spellingEngineDependencies
        dependencies.isCaretInDrawnCode = isCaretInDrawnCode
        let inputs = TypoGateInputs(dependencies: dependencies, precedingText: before, textAfter: after)
        var settings = TypoGate.Settings(suppressCompletionsOnTypo: true, offerTypoCorrections: true, automaticallyFixTypos: true)
        settings.autoApplyMinimumConfidence = rig.coordinator.autoFixModel?.threshold
        settings.newWordInFrontOfText = newWordInFrontOfText
        return inputs.decide(settings: settings)
    }

    private func isApplied(_ decision: TypoGateDecision) -> Bool {
        if case .applyCorrection = decision { return true }
        return false
    }

    // MARK: - Going back into a word

    func test_changingIsntToWasnt_caretBeforeTheApostrophe_showsNoBar() throws {
        // #given the writer went back into "isn't", deleted "is" and typed "was": `wasn|'t ready`
        let before = "The build wasn"

        // #when the gate judges the letters before the caret
        let result = try decision(before: before, after: "'t ready yet")

        // #then the word goes on after the caret, so no bar replaces the strip
        XCTAssertEqual(result, .proceed)
    }

    func test_changingDidntToCouldnt_caretBeforeACurlyApostrophe_showsNoBar() throws {
        // #given the same edit in an app that curls the apostrophe: `couldn|’t`
        let before = "We couldn"

        // #when the gate judges the letters before the caret
        let result = try decision(before: before, after: "’t find it")

        // #then the contraction is not mistaken for a finished misspelling
        XCTAssertEqual(result, .proceed)
    }

    func test_typingDidntFast_atTheLetterBeforeTheApostrophe_showsNoBar() throws {
        // #given the writer is typing "didn't" at the end of the line and has reached `didn`
        let before = "Sorry, I didn"

        // #when the gate judges the unfinished word, one key before the apostrophe
        let result = try decision(before: before)

        // #then a contraction on its way is left to be finished, with no bar offering `did`
        XCTAssertEqual(result, .proceed)
    }

    func test_fixingTheNameOfADomain_caretBeforeDotCom_offersNoFixInsideTheLink() throws {
        // #given the writer clicked back into a link and deleted a letter: `exmaple|.com`
        let before = "The docs are at exmaple"

        // #when the gate judges the letters before the caret
        let result = try decision(before: before, after: ".com/start")

        // #then a link is left alone, as it is when the caret is at its end
        XCTAssertEqual(result, .proceed)
    }

    func test_typingOtherContractions_atTheLetterBeforeTheApostrophe_showNoBar() throws {
        // #given the stems of other `n't` contractions typed at the end of the line
        let stems = ["It doesn", "They weren", "We hadn", "You shouldn"]

        // #when the gate judges each one key before the apostrophe
        let results = try stems.map { try decision(before: $0) }

        // #then each is left to be finished
        XCTAssertEqual(results, Array(repeating: .proceed, count: stems.count))
    }

    func test_fixingTheNameInAnEmailAddress_caretBeforeTheAtSign_offersNoFixInsideTheAddress() throws {
        // #given the writer clicked back into an address: `smiht|@example.com`
        let before = "Mail smiht"

        // #when the gate judges the letters before the caret
        let result = try decision(before: before, after: "@example.com today")

        // #then an address is left alone
        XCTAssertEqual(result, .proceed)
    }

    func test_fixingASnakeCaseIdentifier_caretBeforeTheUnderscore_offersNoFix() throws {
        // #given the writer clicked back into an identifier: `retyr|_count`
        let before = "Set retyr"

        // #when the gate judges the letters before the caret
        let result = try decision(before: before, after: "_count to five")

        // #then an identifier is left alone
        XCTAssertEqual(result, .proceed)
    }

    func test_slipInFrontOfAnEllipsis_caretBeforeTheDots_isStillJudged() throws {
        // #given the writer went back to a slip that trails off: `recieve|... and then`
        let before = "We will recieve"

        // #when the gate judges the word
        let result = try decision(before: before, after: "... and then")

        // #then dots with no letter after them only end the word, and the slip is still caught
        XCTAssertNotEqual(result, .proceed)
    }

    func test_newWordTypedInFrontOfAPeriodNotAWord_isStillOfferedAFix() throws {
        // #given the writer typed a new word right before the full stop of an earlier sentence
        let before = "Send it to the recieve"

        // #when the gate judges it while the word is being typed
        let result = try decision(before: before, after: ". Thanks", newWordInFrontOfText: true)

        // #then a misspelling in front of punctuation is still caught
        XCTAssertNotEqual(result, .proceed)
    }

    // MARK: - Links, addresses and code

    func test_emailAddressFinishedWithSpace_isNeverChanged() throws {
        // #given an address with a slip-like local part, finished with Space
        let before = "Write to " + ["jo.smiht", "exmaple.com"].joined(separator: "@") + " "

        // #when the gate judges the token at the caret
        let result = try decision(before: before)

        // #then nothing about an address is fixed
        XCTAssertEqual(result, .proceed)
    }

    func test_acronymPrefixedTypeName_inAChatAboutCode_isNotAutoFixed() throws {
        // #given a correctly typed framework type name, finished with Space, mid-sentence
        let before = "Then subclass UIView "

        // #when the gate judges it
        let result = try decision(before: before)

        // #then the identifier is not rewritten for the writer
        XCTAssertFalse(isApplied(result), "UIView was changed unasked: \(result)")
    }

    func test_acronymPrefixedSessionType_inAChatAboutCode_isNotAutoFixed() throws {
        // #given another type name that starts with an acronym, finished with Space
        let before = "Make a shared URLSession "

        // #when the gate judges it
        let result = try decision(before: before)

        // #then it stays as typed
        XCTAssertFalse(isApplied(result), "URLSession was changed unasked: \(result)")
    }

    func test_misspelledWordInsideAnOpenInlineCodeSpan_isNotAutoFixed() throws {
        // #given a command typed in backticks in a chat app, Space after its second word
        let before = "Run `git comit "

        // #when the gate judges the word at the caret
        let result = try decision(before: before)

        // #then code is not changed unasked
        XCTAssertFalse(isApplied(result), "code in backticks was changed unasked: \(result)")
    }

    func test_misspelledWordInACodeBlockTheAppDrew_isOfferedNotChanged() throws {
        // #given a code block a chat app made from typed backticks, so the text read has none,
        // and a slip-shaped keyword finished with Space on its second line
        let before = "const userConfg = loadConfg(pth)\nif (!userConfg.retrys) retrun "

        // #when the gate judges it with the caret inside the drawn code
        let result = try decision(before: before, isCaretInDrawnCode: { true })

        // #then code is not changed unasked
        XCTAssertFalse(isApplied(result), "code the app drew was changed unasked: \(result)")
    }

    func test_firstWordOfALineInACodeBlockTheAppDrew_keepsItsLowercase() throws {
        // #given a keyword typed at the start of a line of a drawn code block
        let before = "const userConfg = loadConfg(pth)\nif "

        // #when the gate judges it
        let result = try decision(before: before, isCaretInDrawnCode: { true })

        // #then it is not given a sentence capital
        XCTAssertFalse(isApplied(result), "a keyword in drawn code was capitalized: \(result)")
    }

    func test_sameSlipOutsideDrawnCode_isStillFixed() throws {
        // #given the same slip in a sentence, with the caret outside any code
        let before = "I will retrun "

        // #when the gate judges it
        let result = try decision(before: before, isCaretInDrawnCode: { false })

        // #then the fix is made as before
        XCTAssertEqual(result, .applyCorrection(word: "retrun", correctedWord: "return"))
    }

    func test_rightlySpelledWord_doesNotAskTheAppAboutCode() throws {
        // #given a word with nothing to change, and a count of the questions to the app
        var asked = 0

        // #when the gate judges it
        _ = try decision(before: "We shipped the build ", isCaretInDrawnCode: { asked += 1; return true })

        // #then the app is not asked, since that is a round trip on every word
        XCTAssertEqual(asked, 0)
    }

    func test_misspelledWordInsideAnOpenFencedCodeBlock_isNotAutoFixed() throws {
        // #given a command typed on its own line inside an open fenced block, Space after it
        let before = "Try this:\n```\ngit comit "

        // #when the gate judges the word at the caret
        let result = try decision(before: before)

        // #then code is not changed unasked
        XCTAssertFalse(isApplied(result), "code in a fenced block was changed unasked: \(result)")
    }

    func test_misspelledWordAfterAClosedInlineCodeSpan_isStillAutoFixed() throws {
        // #given a slip in prose after a code span that was closed
        let before = "Run `git commit` and we recieve "

        // #when the gate judges the word at the caret
        let result = try decision(before: before)

        // #then prose after the span gets its fix as anywhere else
        XCTAssertTrue(isApplied(result), "prose after a closed code span was not fixed: \(result)")
    }

    func test_snakeCaseIdentifierWithSlip_isLeftAlone() throws {
        // #given a snake_case name with a slip in it, finished with Space
        let before = "Bump the retry_cuont "

        // #when the gate judges the token
        let result = try decision(before: before)

        // #then the identifier is not touched
        XCTAssertEqual(result, .proceed)
    }

    func test_dottedIdentifierWithSlip_isOfferedButNeverApplied() throws {
        // #given a dotted setting name with a slip in its last part, finished with Space
        let before = "Raise config.timout "

        // #when the gate judges the last part
        let result = try decision(before: before)

        // #then it may be offered, never applied
        XCTAssertFalse(isApplied(result), "a dotted identifier was changed unasked: \(result)")
    }

    // MARK: - Numbers, capitals and shouting

    func test_ordinalNumber_isLeftAlone() throws {
        // #given an ordinal typed fast, finished with Space
        let before = "It ships on the 3rd "

        // #when the gate judges it
        let result = try decision(before: before)

        // #then digits are never a spelling slip
        XCTAssertEqual(result, .proceed)
    }

    func test_shoutedWordWithSlip_isLeftAsTyped() throws {
        // #given a word typed in capitals for emphasis, with a slip, finished with Space
        let before = "Please do NOT RECIEVE "

        // #when the gate judges it
        let result = try decision(before: before)

        // #then an all-caps token is not fixed or recased
        XCTAssertEqual(result, .proceed)
    }

    func test_surnameSpelledLikeASlip_midSentence_isOfferedNotApplied() throws {
        // #given a capitalized word mid-sentence whose letters are a known slip (`Ive` / I've)
        let before = "The talk was given by Ive "

        // #when the gate judges it
        let result = try decision(before: before)

        // #then the name is not rewritten without asking
        XCTAssertFalse(isApplied(result), "a name was changed unasked: \(result)")
    }
}
