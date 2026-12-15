import XCTest
@preconcurrency @testable import Cotabby

/// Sentence and line shape as a writer meets it: where a sentence starts (after `.`, `!`, `?`,
/// a line break, a list number or a bullet), when the strip's first word gets a capital, how
/// quotes and abbreviations end or do not end a sentence, and what is learned and recorded as
/// "the sentence so far". The strip and the capitalizer typed a word later must agree: a capital
/// the strip offers and the capitalizer would not add (or the other way round) is a word the
/// writer has to fix by hand.
@MainActor
final class SentenceShapeScenarioTests: XCTestCase {
    private var retained: [AnyObject] = []

    override func tearDown() {
        retained.removeAll()
        super.tearDown()
    }

    private let model = NextWordModelFixture.make([
        "": (1000, [("the", 300), ("to", 150), ("we", 60), ("and", 50)]),
        "<s>": (500, [("we", 200), ("the", 150), ("i", 100)]),
        "the": (100, [("team", 40), ("report", 30)]),
    ])

    private func sources() -> NextWordPredictor.Sources {
        NextWordPredictor.Sources(
            model: model,
            completions: { _, _ in [] },
            personal: { _ in nil },
            languageModel: { _ in nil }
        )
    }

    private func strip(after text: String) -> [String] {
        NextWordPredictor.predict(textBefore: text, sources: sources())?.words ?? []
    }

    private func startsWithACapital(_ word: String?) -> Bool {
        word?.first?.isUppercase == true
    }

    // MARK: - Quotes

    func test_afterAQuotedQuestionAndASpace_theStripContinuesTheSentenceInLowercase() {
        // #given a reported question, closed by its quote, and the narration going on after it
        let text = "She asked \"Why?\" "

        // #when the strip is drawn for the next word
        let first = strip(after: text).first

        // #then it is not offered with a capital: the capitalizer leaves `"Why?" he` alone, so a
        // pick of `He` would put a capital in the middle of the sentence
        XCTAssertFalse(startsWithACapital(first), "strip offered \(first ?? "nothing")")
    }

    func test_afterAFullStopAndAnOpeningQuote_theStripOffersACapital() {
        // #given a finished sentence and a quote opened for the next one
        let text = "We left. \""

        // #when the strip is drawn right after the quote
        let first = strip(after: text).first

        // #then the next sentence's first word comes with its capital
        XCTAssertTrue(startsWithACapital(first), "strip offered \(first ?? "nothing")")
    }

    // MARK: - Abbreviations and initials

    func test_afterADottedAcronymMidSentence_theStripDoesNotStartANewSentence() {
        // #given a sentence that goes on past `U.S.`
        let text = "We moved to the U.S. "

        // #when the strip is drawn for the next word
        let first = strip(after: text).first

        // #then the word is offered in lowercase, as the capitalizer reads `the U.S. economy`
        XCTAssertFalse(startsWithACapital(first), "strip offered \(first ?? "nothing")")
    }

    // MARK: - Lines and lists

    func test_afterALineSeparator_theStripOffersSentenceOpenersWithACapital() {
        // #given a line ended with the Unicode line separator some text views write for a soft
        // line break
        let text = "Thanks for the notes\u{2028}"

        // #when the strip is drawn for the first word of the next line
        let first = strip(after: text).first

        // #then it starts a line, as after "\n", and the capitalizer agrees it is a sentence start
        XCTAssertTrue(startsWithACapital(first), "strip offered \(first ?? "nothing")")
    }

    func test_afterAHyphenBulletOnANewLine_theStripOffersACapital() {
        // #given a list started with a hyphen bullet under a heading line
        let text = "Plan for the week:\n- "

        // #when the strip is drawn for the item's first word
        let first = strip(after: text).first

        // #then the item starts like a sentence
        XCTAssertTrue(startsWithACapital(first), "strip offered \(first ?? "nothing")")
    }

    func test_numberedListItem_isASentenceStartForTheCapitalizerToo() {
        // #given a numbered list item, where the strip offers its first word with a capital
        let before = "Steps:\n1. "
        XCTAssertTrue(startsWithACapital(strip(after: before).first))

        // #when the writer types the word themselves and finishes it
        let capitalized = SentenceCapitalization.capitalized("buy", textBefore: before)

        // #then the capitalizer gives it the same capital the strip would have typed
        XCTAssertEqual(capitalized, "Buy")
    }

    // MARK: - Hyphens

    func test_afterAHyphenInTheFirstWordOfASentence_theStripStaysInLowercase() {
        // #given the first word of a sentence, joined by a hyphen and not finished yet
        let text = "Done. Self-"

        // #when the strip is drawn right after the hyphen
        let first = strip(after: text).first

        // #then the second half of the compound is not given a capital
        XCTAssertFalse(startsWithACapital(first), "strip offered \(first ?? "nothing")")
    }

    // MARK: - The sentence so far, as recorded and learned

    func test_sentenceSoFar_doesNotCutTheSentenceAtAnAbbreviation() {
        // #given a sentence with `e.g.` in it, still being typed
        let text = "Bring snacks, e.g. fruit and "

        // #when the training record takes the sentence before the next word
        let before = StripUseTracker.sentenceSoFar(text)

        // #then it is the whole sentence the strip predicted from, not the part after `e.g.`
        XCTAssertEqual(before, "Bring snacks, e.g. fruit and")
    }

    func test_finishedSentenceWithAnAbbreviation_isLearnedWhole() {
        // #given a finished sentence with `e.g.` in the middle, typed in an editor
        let (controller, learned) = makeController(precedingText: "Bring snacks, e.g. fruit or nuts. ")

        // #when the field reports it and the learning delay passes
        controller.noteTypedText("Bring snacks, e.g. fruit or nuts. ", caretRect: .zero, focusChangeSequence: 1)
        flushMainQueue()

        // #then the whole sentence is learned, not `fruit or nuts` as if it opened a sentence
        XCTAssertEqual(learned.values, ["Bring snacks, e.g. fruit or nuts"])
    }

    // MARK: - Tab at a sentence start

    func test_tabAfterAFullStop_typesTheFirstWordWithItsCapital() {
        // #given a finished sentence and a space, in an editor
        let (controller, _) = makeController(precedingText: "Done. ")
        let inserter = retained.compactMap { $0 as? RigInserter }.first
        controller.noteTypedText("Done. ", caretRect: .zero, focusChangeSequence: 1)

        // #when Tab takes the strip's first word
        _ = controller.observe(WordPredictionControllerTests.key(48))
        flushMainQueue()

        // #then the word goes in with the capital the new sentence needs
        XCTAssertTrue(startsWithACapital(inserter?.insertedChunks.first), "typed \(inserter?.insertedChunks ?? [])")
    }

    func test_afterShiftReturnInAnEditor_theNextLineIsOfferedWithACapital() {
        // #given a line with no full stop, ended with Shift+Return, and a slow app that reports
        // the new line a moment later
        let (controller, _) = makeController(precedingText: "Thanks for the notes")
        let panel = retained.compactMap { $0 as? RecordingStripPanel }.first
        let focus = retained.compactMap { $0 as? StripFocus }.first
        controller.noteTypedText("Thanks for the notes", caretRect: .zero, focusChangeSequence: 1)
        _ = controller.observe(WordPredictionControllerTests.key(36, flags: .maskShift))

        // #when the field reports the empty new line
        focus?.setPrecedingText("Thanks for the notes\n")
        controller.noteTypedText("Thanks for the notes\n", caretRect: .zero, focusChangeSequence: 1)
        flushMainQueue()

        // #then the strip offers the line's first word with a capital
        XCTAssertTrue(startsWithACapital(panel?.words.first), "strip showed \(panel?.words ?? [])")
    }

    // MARK: - Harness

    private func makeController(precedingText: String) -> (WordPredictionController, LearnedSentences) {
        let sources = sources()
        let panel = RecordingStripPanel()
        let focus = StripFocus(precedingText: precedingText)
        let inserter = RigInserter()
        let learned = LearnedSentences()
        let controller = WordPredictionController(
            panel: panel,
            focusModel: focus,
            inserter: inserter,
            predict: { NextWordPredictor.predict(textBefore: $0, sources: sources) },
            isEnabled: { true },
            learn: { learned.values.append($0) },
            isSpellingPending: { false },
            learnDelay: 0,
            isLanguageModelPending: { _ in false },
            languageModelWait: 0.03
        )
        controller.start()
        retained.append(contentsOf: [controller, panel, focus, inserter, learned] as [AnyObject])
        return (controller, learned)
    }

    private func flushMainQueue() {
        let fence = expectation(description: "flush main queue")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { fence.fulfill() }
        wait(for: [fence], timeout: 1)
    }
}
