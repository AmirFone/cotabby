import CoreGraphics
import XCTest
@preconcurrency @testable import Cotabby

/// Picking from the word strip as a fast writer does it on a busy Mac: keys that arrive before the
/// pick they follow has run, Shift or Option still held from the key before, a pick from a slot or
/// from the arrows followed by punctuation, and a pick made in front of text already on the line.
@MainActor
final class PickAndTabScenarioTests: XCTestCase {
    private var retained: [AnyObject] = []

    override func tearDown() {
        retained.removeAll()
        super.tearDown()
    }

    // MARK: - Keys heard before the pick they follow has run

    func test_tabThenSpace_heardBeforeThePickRan_stillTypesThePickedWord() {
        // #given the strip for `I want to g`, on a Mac too busy to run the pick before the next key
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")

        // #when the writer presses Tab and, by habit, Space straight after it
        _ = harness.controller.observe(Self.key(Key.tab))
        _ = harness.controller.observe(Self.typed(" ", keyCode: Key.space))
        flushMainQueue()

        // #then the ringed word is typed, as the Tab asked, before anything else
        XCTAssertEqual(harness.inserter.insertedChunks, ["o "], "Tab then Space lost the pick")
    }

    func test_tabThenTheNextWordsFirstLetter_heardBeforeThePickRan_doesNotTypeAWordThatWasNotRinged() {
        // #given the strip for `I want to g` with `go` ringed and `get` further along
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        XCTAssertEqual(harness.panel.words.first, "go")

        // #when the writer presses Tab and starts the next word (`e`) before the pick has run
        _ = harness.controller.observe(Self.key(Key.tab))
        _ = harness.controller.observe(Self.typed("e"))
        flushMainQueue()

        // #then the `e` typed after the Tab is not taken for more letters of the word Tab completed
        XCTAssertFalse(harness.inserter.insertedChunks.contains("t "), "Tab typed `get`, a word the writer did not ring")
    }

    func test_tabOnAnArrowedWordThenALetter_heardBeforeThePickRan_doesNotTypeTheWordOverTheLetter() {
        // #given the strip for `I want to g` with the highlight arrowed to `get`, which the strip for `ge` still offers
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        _ = harness.controller.observe(Self.key(Key.right))
        XCTAssertEqual(harness.panel.words[1], "get")

        // #when the writer presses Tab and starts the next word (`e`) before the pick has run
        _ = harness.controller.observe(Self.key(Key.tab))
        _ = harness.controller.observe(Self.typed("e"))
        harness.focus.setPrecedingText("I want to ge")
        flushMainQueue()

        // #then the `e` is not taken for letters of the word Tab picked: `get` is not typed over it
        XCTAssertEqual(harness.inserter.insertedChunks, [])
    }

    func test_optionDigitThenALetter_heardBeforeThePickRan_doesNotTypeTheWordOverTheLetter() {
        // #given the strip for `I want to g`, `get` in the second slot
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        XCTAssertEqual(harness.panel.words[1], "get")

        // #when Option+2 is followed by the next word's first letter inside the Option release wait
        _ = harness.controller.observe(Self.key(Key.optionDigits[1], flags: .maskAlternate))
        _ = harness.controller.observe(Self.typed("e"))
        harness.focus.setPrecedingText("I want to ge")
        letKeysSettle()

        // #then the `e` is not taken for letters of the word picked
        XCTAssertEqual(harness.inserter.insertedChunks, [])
    }

    func test_tabThenSpace_heardBeforeThePickRan_whenThePickTypesNoSpace_stillTypesTheWritersSpace() {
        // #given the strip for `I want to g` in front of a period, where a pick adds no space
        let harness = makeHarness(precedingText: "I want to g", trailingText: ".")
        harness.note("I want to g")

        // #when the writer presses Tab and Space before the pick has run
        _ = harness.controller.observe(Self.key(Key.tab))
        let spaceTaken = harness.controller.observe(Self.typed(" ", keyCode: Key.space))
        flushMainQueue()

        // #then the Space, kept from the app, is typed after the word: it was the writer's own
        XCTAssertEqual(harness.inserter.insertedChunks + ["Space taken \(spaceTaken)"], ["o", " ", "Space taken true"])
    }

    // MARK: - Modifiers still held from the key before

    func test_shiftSpaceRightAfterAPick_isSwallowedLikeAPlainSpace() {
        // #given `to ` picked after `I want `
        let harness = makeHarness(precedingText: "I want ")
        harness.note("I want ")
        _ = harness.controller.observe(Self.key(Key.tab))
        flushMainQueue()

        // #when the writer presses Space with Shift already down for the capital of the next word
        let taken = harness.controller.observe(Self.typed(" ", keyCode: Key.space, flags: .maskShift))

        // #then that Space is the habit Space after a pick too, and the text gets one space
        XCTAssertTrue(taken, "Shift+Space after a pick reached the app: two spaces")
    }

    func test_optionSpaceAfterAWord_drawsTheNextWordsStripAtTheKey() {
        // #given `I want` read from the field
        let harness = makeHarness(precedingText: "I want")
        harness.note("I want")

        // #when the writer types the space with Option held, which types a no-break space
        _ = harness.controller.observe(Self.typed("\u{00A0}", keyCode: Key.space, flags: .maskAlternate))

        // #then the strip for the next word is up before the slow app reports the space
        XCTAssertEqual(harness.panel.isHidden ? nil : harness.panel.words.first, "to")
    }

    // MARK: - A pick from a slot or the arrows, then what comes after

    func test_optionTwoPickThenComma_putsTheCommaAgainstTheWord() {
        // #given `be` picked with Option+2 after `I want to `, and the field showing it
        let harness = makeHarness(precedingText: "I want to ")
        harness.note("I want to ")
        _ = harness.controller.observe(Self.key(Key.optionDigits[1], flags: .maskAlternate))
        letKeysSettle()
        XCTAssertEqual(harness.inserter.insertedChunks, ["be "])
        harness.focus.setPrecedingText("I want to be ")

        // #when a comma is typed straight after
        _ = harness.controller.observe(Self.typed(",", keyCode: Key.comma))
        letKeysSettle()

        // #then the pick's space moves after the comma: `I want to be, `
        XCTAssertEqual(harness.inserter.replacements.last.map { "\($0.deleteCount)|\($0.text)" }, "1|, ")
    }

    func test_pickThenComma_whenTheCaretIsToldBeforeThePicksSpace_stillPutsTheCommaAgainstTheWord() {
        // #given `be` picked, and seen in the field
        let harness = makeHarness(precedingText: "I want to ")
        harness.note("I want to ")
        _ = harness.controller.observe(Self.key(Key.optionDigits[1], flags: .maskAlternate))
        letKeysSettle()
        harness.focus.setPrecedingText("I want to be ")
        harness.note("I want to be ")

        // #when a comma is typed, and the app then tells the caret from before the pick's space
        _ = harness.controller.observe(Self.typed(",", keyCode: Key.comma))
        harness.focus.setPrecedingText("I want to be")
        harness.focus.setTrailingText(" ")
        letKeysSettle()

        // #then the space still moves after the comma, where the field held `be ,`
        XCTAssertEqual(harness.inserter.replacements.last.map { "\($0.deleteCount)|\($0.text)" }, "1|, ")
    }

    func test_rightRightThenTab_typesTheThirdWord() {
        // #given the strip after `I want to ` at the end of the field
        let harness = makeHarness(precedingText: "I want to ")
        harness.note("I want to ")
        XCTAssertEqual(Array(harness.panel.words.prefix(3)), ["go", "be", "get"])

        // #when Right is pressed twice and then Tab
        _ = harness.controller.observe(Self.key(Key.right))
        _ = harness.controller.observe(Self.key(Key.right))
        _ = harness.controller.observe(Self.key(Key.tab))
        flushMainQueue()

        // #then the highlighted word is typed, not the first one
        XCTAssertEqual(harness.inserter.insertedChunks, ["get "])
    }

    func test_tabAfterAnArrowedPick_typesTheFirstWordOfTheNextStrip() {
        // #given `get` picked with Right, Right, Tab
        let harness = makeHarness(precedingText: "I want to ")
        harness.note("I want to ")
        _ = harness.controller.observe(Self.key(Key.right))
        _ = harness.controller.observe(Self.key(Key.right))
        _ = harness.controller.observe(Self.key(Key.tab))
        flushMainQueue()
        let ringed = harness.panel.words.first ?? ""

        // #when Tab is pressed again on the strip that followed
        _ = harness.controller.observe(Self.key(Key.tab))
        flushMainQueue()

        // #then the next strip's first word is typed: the highlight did not carry over to slot 3
        XCTAssertEqual(harness.inserter.insertedChunks.last, ringed + " ")
    }

    func test_periodAfterPickingAWordTypedInFull_beforeTheAppShowsTheSpace_goesAgainstTheWord() {
        // #given `go` typed in full and picked (only its space is typed), the app not showing it yet
        let harness = makeHarness(precedingText: "I want to go", dictionary: ["go"])
        harness.note("I want to go")
        _ = harness.controller.observe(Self.key(Key.tab))
        flushMainQueue()
        XCTAssertEqual(harness.inserter.insertedChunks, [" "])

        // #when a period is typed straight after
        _ = harness.controller.observe(Self.typed(".", keyCode: Key.period))
        letKeysSettle()

        // #then the space behind `go` becomes `. `: `I want to go. `
        XCTAssertEqual(harness.inserter.replacements.last.map { "\($0.deleteCount)|\($0.text)" }, "1|. ")
    }

    func test_commaAfterAPickMadeInFrontOfAWord_goesAgainstThePickedWord() {
        // #given the writer went back and typed `g` in front of `home now`, then picked `go `
        let harness = makeHarness(precedingText: "I want to ", trailingText: "home now")
        harness.note("I want to ")
        harness.controller.notePointerDown()
        _ = harness.controller.observe(Self.typed("g"))
        harness.focus.setPrecedingText("I want to g")
        harness.focus.setTrailingText("home now")
        harness.note("I want to g")
        _ = harness.controller.observe(Self.key(Key.tab))
        flushMainQueue()
        XCTAssertEqual(harness.inserter.insertedChunks, ["o "])
        harness.focus.setPrecedingText("I want to go ")
        harness.focus.setTrailingText("home now")

        // #when a comma is typed straight after the pick
        _ = harness.controller.observe(Self.typed(",", keyCode: Key.comma))
        letKeysSettle()

        // #then it lands against `go` and the space stays before `home`: `I want to go, home now`
        XCTAssertEqual(harness.inserter.replacements.last.map { "\($0.deleteCount)|\($0.text)" }, "1|, ")
    }

    // MARK: - Harness

    private enum Key {
        static let tab: CGKeyCode = 48
        static let space: CGKeyCode = 49
        static let right: CGKeyCode = 124
        static let period: CGKeyCode = 47
        static let comma: CGKeyCode = 43
        static let optionDigits: [CGKeyCode] = [18, 19, 20, 21, 23]
    }

    private typealias Harness = WordPredictionControllerTests.Harness

    private func makeHarness(precedingText: String, trailingText: String = "", dictionary: Set<String> = []) -> Harness {
        let model = NextWordModelFixture.make([
            "": (100, [("the", 30), ("to", 20)]),
            "<s>": (50, [("we", 20), ("i", 10)]),
            "want": (40, [("to", 30), ("it", 5)]),
            "want to": (30, [("go", 12), ("be", 8), ("get", 4)])
        ])
        var sources = NextWordPredictor.Sources(
            model: model,
            completions: { prefix, limit in Array(dictionary.filter { $0.hasPrefix(prefix) }.sorted().prefix(limit)) },
            personal: { _ in nil },
            languageModel: { _ in nil }
        )
        sources.generalCount = { dictionary.contains($0) ? 1 : 0 }
        let panel = RecordingStripPanel()
        let focus = StripFocus(precedingText: precedingText, trailingText: trailingText)
        let inserter = RigInserter()
        let learned = LearnedSentences()
        let counter = StripCommitCounter()
        let controller = WordPredictionController(
            panel: panel,
            focusModel: focus,
            inserter: inserter,
            predict: { NextWordPredictor.predict(textBefore: $0, sources: sources) },
            isEnabled: { true },
            learn: { learned.values.append($0) },
            learnDelay: 0,
            languageModelWait: 0.03,
            heldKeyQuiet: 0.04
        )
        controller.onCommitted = { counter.value += 1 }
        controller.start()
        retained.append(contentsOf: [controller, panel, focus, inserter, learned, counter] as [AnyObject])
        return Harness(controller: controller, panel: panel, focus: focus, inserter: inserter, learned: learned, commitCounter: counter)
    }

    private func flushMainQueue() {
        let fence = expectation(description: "flush main queue")
        DispatchQueue.main.async { fence.fulfill() }
        wait(for: [fence], timeout: 1)
    }

    /// Long enough for a moved mark (`movePickSpace`) or an Option chord's pick to have run.
    private func letKeysSettle() {
        let fence = expectation(description: "keys settle")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { fence.fulfill() }
        wait(for: [fence], timeout: 1)
    }

    private static func key(_ keyCode: CGKeyCode, flags: CGEventFlags = []) -> CapturedInputEvent {
        CapturedInputEvent(kind: .navigation, keyCode: keyCode, characters: "", flags: flags)
    }

    private static func typed(_ characters: String, keyCode: CGKeyCode = 0, flags: CGEventFlags = []) -> CapturedInputEvent {
        CapturedInputEvent(kind: .textMutation, keyCode: keyCode, characters: characters, flags: flags)
    }
}
