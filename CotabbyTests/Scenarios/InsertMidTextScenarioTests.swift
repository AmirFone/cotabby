import CoreGraphics
import XCTest
@preconcurrency @testable import Cotabby

/// Scenarios of a writer adding words in the middle of text that is already there: a new word
/// typed straight in front of the next one (`I want to g|home now`), reached by a click or by the
/// arrow keys, fixed with Backspace or Option+Delete, picked with Tab, and the spelling side's
/// view of the same word.
@MainActor
final class InsertMidTextScenarioTests: XCTestCase {
    private typealias Harness = WordPredictionControllerTests.Harness

    private var retained: [AnyObject] = []

    override func tearDown() {
        retained.removeAll()
        super.tearDown()
    }

    private static let tab: CGKeyCode = 48
    private static let leftArrow: CGKeyCode = 123
    private static let backspace = CapturedInputEvent(kind: .textMutation, keyCode: 51, characters: "", flags: [])
    private static let optionDelete = CapturedInputEvent(kind: .textMutation, keyCode: 51, characters: "", flags: .maskAlternate)

    // MARK: - Scenarios

    func test_caretMovedInFrontOfAWordWithTheArrowKeys_newWordPickedWithTab_typesTheRestAndASpace() {
        // #given `I want to home now`, and the writer arrowing back to put the caret before `home`
        let harness = makeHarness(precedingText: "I want to home now")
        harness.note("I want to home now")
        for _ in 0 ..< "home now".count { _ = harness.controller.observe(WordPredictionControllerTests.key(Self.leftArrow)) }
        showField(before: "I want to ", after: "home now", in: harness)
        type("g", after: "I want to ", inFrontOf: "home now", into: harness)

        // #when Tab is pressed
        _ = harness.controller.observe(WordPredictionControllerTests.key(Self.tab))
        flushMainQueue()

        // #then the word is finished and kept apart from `home`: `I want to go home now`
        XCTAssertEqual(harness.inserter.insertedChunks, ["o "])
    }

    func test_slipFixedWithBackspace_inANewWordInFrontOfAnother_stillHasTheStrip() {
        // #given a click in front of `home now`, and `gw` typed there by mistake
        let harness = makeClickedInFrontOfHome()
        type("gw", after: "I want to ", inFrontOf: "home now", into: harness)

        // #when the slip is deleted and the right letter typed: `I want to ge|home now`
        _ = harness.controller.observe(Self.backspace)
        showField(before: "I want to g", after: "home now", in: harness)
        type("e", after: "I want to g", inFrontOf: "home now", into: harness)

        // #then the strip offers the word being typed
        XCTAssertEqual(harness.panel.isHidden ? nil : harness.panel.words.first, "get")
    }

    func test_newWordCutWithOptionDelete_andTypedAgain_inFrontOfAnother_hasTheStrip() {
        // #given a click in front of `home now`, a slip `gp` typed there, and cut with Option+Delete
        let harness = makeClickedInFrontOfHome()
        type("gp", after: "I want to ", inFrontOf: "home now", into: harness)
        _ = harness.controller.observe(Self.optionDelete)
        showField(before: "I want to ", after: "home now", in: harness)

        // #when the word is typed again: `I want to ge|home now`
        type("ge", after: "I want to ", inFrontOf: "home now", into: harness)

        // #then every letter before the caret was typed here, so the strip offers the word
        XCTAssertEqual(harness.panel.isHidden ? nil : harness.panel.words.first, "get")
    }

    func test_newWordCutWithOptionDelete_andTypedAgain_isStillANewWordForTheSpellingSide() {
        // #given a click in front of `name is here`, a slip typed there and cut with Option+Delete
        let harness = makeHarness(precedingText: "my ", trailingText: "name is here")
        harness.note("my ")
        harness.controller.notePointerDown()
        type("wrd", after: "my ", inFrontOf: "name is here", into: harness)
        _ = harness.controller.observe(Self.optionDelete)
        showField(before: "my ", after: "name is here", in: harness)

        // #when `wrdo` is typed again in its place
        type("wrdo", after: "my ", inFrontOf: "name is here", into: harness)

        // #then the spelling side is told it is a new word, so its fix gets a space after it
        XCTAssertTrue(harness.controller.isNewWordTyped(before: "my wrdo"))
    }

    /// The letters left before the caret were typed before the pick, and the count of letters
    /// typed at the caret starts again at a pick (`wordTypedAtTheCaret`). Nothing then proves
    /// `g|home` is a new word, and the strip stays down as it does inside any word: a pick there
    /// could leave half a word standing (`Please wr|old`). The cost is a missing strip, not text.
    func test_backspaceOverAPickInFrontOfAWord_showsNoStripForTheLetterTypedBeforeThePick() {
        // #given `go ` picked with Tab in front of `home now`, and the field showing it
        let harness = makeClickedInFrontOfHome()
        type("g", after: "I want to ", inFrontOf: "home now", into: harness)
        _ = harness.controller.observe(WordPredictionControllerTests.key(Self.tab))
        flushMainQueue()
        showField(before: "I want to go ", after: "home now", in: harness)

        // #when the writer takes the pick back to the letter they typed: `I want to g|home now`
        _ = harness.controller.observe(Self.backspace)
        showField(before: "I want to go", after: "home now", in: harness)
        _ = harness.controller.observe(Self.backspace)
        showField(before: "I want to g", after: "home now", in: harness)

        // #then the caret reads as inside the word `ghome`, and no strip is drawn there
        XCTAssertTrue(harness.panel.isHidden)
    }

    func test_writersOwnSpaceAfterANewWordInFrontOfAnother_tabTypesTheNextWordWithItsSpace() {
        // #given `go` typed in front of `home now`, and a Space typed by the writer after it
        let harness = makeClickedInFrontOfHome()
        type("go", after: "I want to ", inFrontOf: "home now", into: harness)
        _ = harness.controller.observe(WordPredictionControllerTests.typed(" ", keyCode: 49))
        showField(before: "I want to go ", after: "home now", in: harness)
        let next = harness.panel.words.first ?? ""

        // #when Tab is pressed
        _ = harness.controller.observe(WordPredictionControllerTests.key(Self.tab))
        flushMainQueue()

        // #then the next word goes in between, with a space before `home`
        XCTAssertEqual(harness.inserter.insertedChunks, [next + " "])
    }

    func test_fastTypingInFrontOfAWord_inASlowApp_tabTypesTheRestFromTheKeysAndASpace() {
        // #given `g` typed in front of `home now` and shown, then an `e` the app has not shown yet
        let harness = makeClickedInFrontOfHome()
        type("g", after: "I want to ", inFrontOf: "home now", into: harness)
        _ = harness.controller.observe(WordPredictionControllerTests.typed("e"))

        // #when Tab is pressed before the app catches up
        _ = harness.controller.observe(WordPredictionControllerTests.key(Self.tab))
        flushMainQueue()

        // #then `get` is finished from the keys and kept apart from `home`
        XCTAssertEqual(harness.inserter.insertedChunks.first, "t ")
    }

    func test_letterTypedInsideAWordReachedWithTheArrowKeys_showsNoStrip() {
        // #given `gld` typed at the end, then the caret arrowed back to `g|ld`
        let harness = makeHarness(precedingText: "I want to ")
        harness.note("I want to ")
        type("gld", after: "I want to ", inFrontOf: "", into: harness)
        _ = harness.controller.observe(WordPredictionControllerTests.key(Self.leftArrow))
        _ = harness.controller.observe(WordPredictionControllerTests.key(Self.leftArrow))
        showField(before: "I want to g", after: "ld", in: harness)

        // #when the missing letter is typed there: `I want to go|ld`
        type("o", after: "I want to g", inFrontOf: "ld", into: harness)

        // #then no strip: a pick would cut `gold` in two
        XCTAssertTrue(harness.panel.isHidden)
    }

    /// One letter more than counted is taken for the key the spelling side asks about before
    /// the strip hears it, so `the q|` right after a click reads as a new word on its own; the
    /// gate judges no word that short. Once a letter is typed there, the word is plainly one
    /// being edited.
    func test_clickAfterTheFirstLetterOfAWord_andALetterTypedThere_isNotANewWordForTheSpellingSide() {
        // #given a click into `the q|ick fox`
        let harness = makeHarness(precedingText: "the q", trailingText: "ick fox")
        harness.note("the q")
        harness.controller.notePointerDown()

        // #when the missing `u` is typed there: `the qu|ick fox`
        type("u", after: "the q", inFrontOf: "ick fox", into: harness)

        // #then `qu` is the front of a word being edited, not a new word
        XCTAssertFalse(harness.controller.isNewWordTyped(before: "the qu"))
    }

    func test_barPickForASlipRetypedAfterOptionDelete_inFrontOfAWord_endsInASpace() {
        // #given a slip typed in front of `and more`, cut with Option+Delete and typed again as `dady`
        let harness = makeHarness(precedingText: "my ", trailingText: "and more")
        harness.note("my ")
        harness.controller.notePointerDown()
        type("dsd", after: "my ", inFrontOf: "and more", into: harness)
        _ = harness.controller.observe(Self.optionDelete)
        showField(before: "my ", after: "and more", in: harness)
        type("dady", after: "my ", inFrontOf: "and more", into: harness)
        let bar = makeBar(on: harness)

        // #when the spelling bar's fix is picked
        _ = bar.inserter.observeTab(bar.controller)
        flushMainQueue()

        // #then the fix is kept apart from `and`: `my dad and more`, not `my dadand more`
        XCTAssertEqual(bar.inserter.replacements.map(\.text), ["dad "])
    }

    // MARK: - Helpers

    /// `I want to |home now`, the caret put in front of `home` by a click.
    private func makeClickedInFrontOfHome() -> Harness {
        let harness = makeHarness(precedingText: "I want to ", trailingText: "home now")
        harness.note("I want to ")
        harness.controller.notePointerDown()
        return harness
    }

    /// The app reports the field as `before|after`.
    private func showField(before: String, after: String, in harness: Harness) {
        harness.focus.setPrecedingText(before)
        harness.focus.setTrailingText(after)
        harness.note(before)
        flushMainQueue()
    }

    /// Types `letters` one key at a time in front of `after`, the app showing each one.
    private func type(_ letters: String, after before: String, inFrontOf after: String, into harness: Harness) {
        var text = before
        for letter in letters {
            _ = harness.controller.observe(WordPredictionControllerTests.typed(String(letter)))
            text.append(letter)
            harness.focus.setPrecedingText(text)
            harness.focus.setTrailingText(after)
            harness.note(text)
        }
        flushMainQueue()
    }

    private func flushMainQueue() {
        let fence = expectation(description: "flush main queue")
        DispatchQueue.main.async { fence.fulfill() }
        wait(for: [fence], timeout: 1)
    }

    private struct Bar {
        let controller: CandidateListController
        let inserter: BarInserter
    }

    /// The spelling bar up for `dady` in the same field, wired to the strip as the app wires it.
    private func makeBar(on harness: Harness) -> Bar {
        let suite = "InsertMidTextScenarioTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let inserter = BarInserter()
        let panel = RecordingStripPanel()
        let memory = PersonalCorrectionMemory(userDefaults: defaults)
        let metrics = SuggestionQualityMetricsStore(userDefaults: defaults)
        let controller = CandidateListController(
            panel: panel,
            focusModel: harness.focus,
            inserter: inserter,
            isWordAcceptKey: { $0.keyCode == Self.tab },
            acceptKeyLabel: { "Tab" },
            correctionMemory: memory,
            qualityMetricsStore: metrics
        )
        let strip = harness.controller
        controller.isNewWordTyped = { [weak strip] text in strip?.isNewWordTyped(before: text) ?? false }
        controller.start()
        controller.pickRereadWaits = [0.06, 0.06, 0.06]
        let candidates = ["dady", "dad", "day"]
        var offer = CandidateOffer(
            source: .spelling(typo: "dady"), candidates: candidates, scores: candidates.map { _ in 0.8 },
            caretRect: .zero, focusChangeSequence: 1
        )
        offer.preferredIndex = 1
        controller.presentChoices(offer)
        retained.append(contentsOf: [controller, inserter, panel, memory, metrics] as [AnyObject])
        return Bar(controller: controller, inserter: inserter)
    }

    private func makeHarness(precedingText: String, trailingText: String = "") -> Harness {
        let model = NextWordModelFixture.make([
            "": (100, [("the", 30), ("to", 20)]),
            "<s>": (50, [("we", 20), ("i", 10)]),
            "want": (40, [("to", 30), ("it", 5)]),
            "want to": (30, [("go", 12), ("be", 8), ("get", 4)])
        ])
        let sources = NextWordPredictor.Sources(
            model: model,
            completions: { _, _ in [] },
            personal: { _ in nil },
            languageModel: { _ in nil }
        )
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
            isSpellingPending: { false },
            learnDelay: 0,
            isLanguageModelPending: { _ in false },
            languageModelWait: 0.03,
            isAnotherPanelUp: { false },
            idle: nil,
            heldKeyQuiet: 0.04,
            pickFollow: 5
        )
        controller.onCommitted = { counter.value += 1 }
        controller.start()
        retained.append(contentsOf: [controller, panel, focus, inserter, learned, counter] as [AnyObject])
        return Harness(controller: controller, panel: panel, focus: focus, inserter: inserter, learned: learned, commitCounter: counter)
    }
}

/// The spelling bar's inserter, which also presses its Tab the way the input tap does.
@MainActor
private final class BarInserter: SuggestionInserting {
    var lastErrorMessage: String?
    private(set) var replacements: [(deleteCount: Int, text: String)] = []

    func insert(_ suggestion: String) -> Bool { true }

    func replace(deletingUTF16Count: Int, with text: String) -> Bool {
        replacements.append((deletingUTF16Count, text))
        return true
    }

    func observeTab(_ controller: CandidateListController) -> Bool {
        controller.observe(WordPredictionControllerTests.key(48))
    }
}
