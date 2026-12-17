import CoreGraphics
import XCTest
@preconcurrency @testable import Cotabby

/// Scenarios for the word strip and the keys that are not letters: the arrows, Escape, Return,
/// Command shortcuts, the caret keys beside the arrows, clicks and focus moving, as a writer hits
/// them while typing fast or going back to fix a word in a slow app.
@MainActor
final class ArrowsEscapeFocusScenarioTests: XCTestCase {
    private var retained: [AnyObject] = []

    override func tearDown() {
        retained.removeAll()
        super.tearDown()
    }

    // MARK: - Arrows

    func test_rightArrowCarryingTheFlagsARealArrowKeyHas_stillMovesTheHighlight() {
        // #given a strip at the end of the line; a real arrow key-down carries the fn and keypad bits
        let harness = makeHarness(precedingText: "I want to ")
        harness.note("I want to ")
        let right = Self.key(124, flags: [.maskSecondaryFn, .maskNumericPad])

        // #when Right is pressed
        _ = harness.controller.observe(right)

        // #then the highlight is on the second word, as for a bare arrow
        XCTAssertEqual(harness.controller.arrowedSlot, 1)
    }

    func test_lateReadOfTheSameTextAfterRight_keepsTheArrowedWordForReturn() {
        // #given a slow app: the space was typed, the strip drawn from the keys, and Right pressed
        // before the app published the space
        let harness = makeHarness(precedingText: "I want to")
        harness.note("I want to")
        _ = harness.controller.observe(Self.typed(" ", keyCode: 49))
        XCTAssertTrue(harness.controller.observe(Self.key(124)))

        // #when the app's read of "I want to " arrives, and the writer presses Return
        harness.focus.setPrecedingText("I want to ")
        harness.note("I want to ")
        _ = harness.controller.observe(Self.key(36))
        flushMainQueue()

        // #then the word the writer arrowed to is typed
        XCTAssertEqual(harness.inserter.insertedChunks, ["be "])
    }

    func test_shiftRightSelectingALetter_thenALetter_drawsNoStripFromTheOldText() {
        // #given a strip, and the writer selects the next letter to type over it
        let harness = makeHarness(precedingText: "I want to ", trailingText: " later")
        harness.note("I want to ")
        _ = harness.controller.observe(Self.key(124, flags: .maskShift))

        // #when a letter replaces the selection before the app is read again
        _ = harness.controller.observe(Self.typed("g"))

        // #then no strip is drawn from text the keys can no longer vouch for
        XCTAssertTrue(harness.panel.isHidden)
    }

    // MARK: - Escape and Return

    func test_escapeAfterArrowing_thenReturn_sendsTheLine() {
        // #given the writer arrowed to the second word, then changed their mind with Escape
        let harness = makeHarness(precedingText: "I want to ")
        harness.note("I want to ")
        XCTAssertTrue(harness.controller.observe(Self.key(124)))
        _ = harness.controller.observe(Self.key(53))

        // #when Return is pressed to send the message
        let claimed = harness.controller.observe(Self.key(36))

        // #then Return is the app's: no word from the dismissed strip is typed
        XCTAssertFalse(claimed)
    }

    func test_escapeThenArrowKeys_thenAWordTypedAtTheNewPlace_getsItsStrip() {
        // #given Escape silenced the strip on a word being typed
        let harness = escapedOnAWord()

        // #when the writer moves the caret back with the arrows and types a new word there
        _ = harness.controller.observe(Self.key(123))
        _ = harness.controller.observe(Self.key(123, flags: .maskAlternate))
        typeAtTheNewPlace(harness)

        // #then the Escape was for the old word: this one gets its strip
        XCTAssertFalse(harness.panel.isHidden)
    }

    func test_escapeThenHome_thenAWordTypedAtTheNewPlace_getsItsStrip() {
        // #given Escape silenced the strip on a word being typed
        let harness = escapedOnAWord()

        // #when Home moves the caret to the start of the line and a word is typed there
        _ = harness.controller.observe(CapturedInputEvent(kind: .other, keyCode: 115, characters: "\u{1}", flags: .maskSecondaryFn))
        typeAtTheNewPlace(harness)

        // #then it gets its strip
        XCTAssertFalse(harness.panel.isHidden)
    }

    func test_escapeThenALetterOnTheSameWord_stillDrawsNoStrip() {
        // #given Escape silenced the strip on a word being typed
        let harness = escapedOnAWord()

        // #when the word goes on with no key that moves the caret
        _ = harness.controller.observe(Self.typed("a"))
        harness.focus.setPrecedingText("I want ta")
        harness.note("I want ta")

        // #then the strip stays away
        XCTAssertTrue(harness.panel.isHidden)
    }

    private func escapedOnAWord() -> Harness {
        let harness = makeHarness(precedingText: "I want ")
        harness.note("I want ")
        _ = harness.controller.observe(Self.typed("t"))
        harness.focus.setPrecedingText("I want t")
        harness.note("I want t")
        XCTAssertFalse(harness.panel.isHidden)
        _ = harness.controller.observe(Self.key(53))
        XCTAssertTrue(harness.panel.isHidden)
        return harness
    }

    private func typeAtTheNewPlace(_ harness: Harness) {
        harness.focus.setPrecedingText("I want ")
        harness.focus.setTrailingText("to t")
        harness.note("I want ")
        _ = harness.controller.observe(Self.typed("t"))
        harness.focus.setPrecedingText("I want t")
        harness.note("I want t")
    }

    func test_commandReturnAfterArrowing_learnsTheLineItSends() {
        // #given a chat app where Command+Return sends, and the writer looked through the strip
        let harness = makeHarness(precedingText: "I want to ")
        harness.note("I want to ")
        XCTAssertTrue(harness.controller.observe(Self.key(124)))

        // #when Command+Return sends the line instead of taking a word
        _ = harness.controller.observe(Self.key(36, flags: .maskCommand))
        flushMainQueue()

        // #then the line is learned like any other sent line
        XCTAssertEqual(harness.learned.values, ["I want to"])
    }

    /// Both key taps and the pick the Tab queues share the main run loop, which takes the queued
    /// pick before the next key's callback: Return pressed in the same motion as Tab is heard
    /// after the word was typed, however busy the main thread was.
    func test_returnRightAfterTab_isHeardAfterThePickTypedTheWord_andSendsTheLine() {
        // #given Tab pressed on `go` for "g", and the main queue's next turn, which runs its pick
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        XCTAssertTrue(harness.controller.observe(Self.key(48)))
        flushMainQueue()

        // #when Return follows to send the message
        let returnClaimed = harness.controller.observe(Self.key(36))

        // #then the word went in first, and Return is the app's: it sends "I want to go"
        XCTAssertEqual(harness.inserter.insertedChunks + ["Return taken \(returnClaimed)"], ["o ", "Return taken false"])
    }

    /// The second of grace after the idle timer is for Tab alone (`GraceStrip`): nothing is on
    /// screen then, and a Return is the writer sending the line in front of them.
    func test_returnJustAfterAnArrowedStripWasLeftAlone_isTheAppsAndTypesNoWord() {
        // #given the writer arrowed to `be`, then looked at it until the idle timer took the strip
        let idle = InlinePanelIdleTimer(seconds: 0.05)
        let harness = makeHarness(precedingText: "I want to ", idle: idle)
        idle.noteActivity()
        harness.note("I want to ")
        XCTAssertTrue(harness.controller.observe(Self.key(124)))
        flushMainQueue()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertTrue(harness.panel.isHidden)

        // #when Return lands in the moment a Tab would still have been the strip's
        let returnClaimed = harness.controller.observe(Self.key(36))
        flushMainQueue()

        // #then Return goes on to the app, and no word from the strip that went is typed
        XCTAssertEqual(harness.inserter.insertedChunks + ["Return taken \(returnClaimed)"], ["Return taken false"])
    }

    // MARK: - Caret keys and shortcuts

    func test_endKeyWithAStripUp_takesTheStripDown() {
        // #given the writer went back to fix a word mid-line and has a strip there
        let harness = makeHarness(precedingText: "I want to g", trailingText: " home soon")
        harness.note("I want to g")
        XCTAssertFalse(harness.panel.isHidden)

        // #when End (fn+Right) moves the caret to the end of the line
        let end = CapturedInputEvent(kind: .other, keyCode: 119, characters: "\u{4}", flags: .maskSecondaryFn)
        _ = harness.controller.observe(end)

        // #then the strip steps aside as it does for an arrow: its ring promised a word at the old caret
        XCTAssertTrue(harness.panel.isHidden)
    }

    func test_undoWithAStripUp_thenALetter_drawsNoStripFromTheOldText() {
        // #given a strip for "g"
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")

        // #when Command+Z undoes typing the app's own way, and a letter follows before a read
        _ = harness.controller.observe(CapturedInputEvent(kind: .shortcutMutation, keyCode: 6, characters: "", flags: .maskCommand))
        _ = harness.controller.observe(Self.typed("o"))

        // #then no strip is drawn for "I want to go", which the field may not hold
        XCTAssertTrue(harness.panel.isHidden)
    }

    // MARK: - Clicks and focus

    func test_clickElsewhereWithAStripUp_thenAFastLetter_drawsNoStripFromTheOldPlace() {
        // #given a strip at the end of a line
        let harness = makeHarness(precedingText: "I want to ")
        harness.note("I want to ")

        // #when the writer clicks earlier in the text and types at once, before any read
        harness.controller.notePointerDown()
        harness.panel.onClickOutside?()
        _ = harness.controller.observe(Self.typed("g"))

        // #then no strip completes "g" as if it followed "I want to "
        XCTAssertTrue(harness.panel.isHidden)
    }

    func test_fieldGrowingALineWhileArrowed_keepsTheArrowedWordForReturn() {
        // #given the writer arrowed to `be` in a message box
        let harness = makeHarness(precedingText: "I want to ")
        harness.note("I want to ")
        XCTAssertTrue(harness.controller.observe(Self.key(124)))

        // #when the box grows a line: same element, new number, the caret a line lower
        let lower = CGRect(x: 10, y: 40, width: 1, height: 16)
        harness.focus.publish(precedingText: "I want to ", focusChangeSequence: 2, sameElement: true, caretRect: lower)
        _ = harness.controller.observe(Self.key(36))
        flushMainQueue()

        // #then Return still types the arrowed word
        XCTAssertEqual(harness.inserter.insertedChunks, ["be "])
    }

    // MARK: - Harness

    @MainActor
    struct Harness {
        let controller: WordPredictionController
        let panel: RecordingStripPanel
        let focus: StripFocus
        let inserter: RigInserter
        let learned: LearnedSentences

        func note(_ text: String) {
            controller.noteTypedText(text, caretRect: .zero, focusChangeSequence: 1)
        }
    }

    private func makeHarness(precedingText: String, trailingText: String = "", idle: InlinePanelIdleTimer? = nil) -> Harness {
        let model = NextWordModelFixture.make([
            "": (100, [("the", 30), ("to", 20)]),
            "<s>": (50, [("we", 20), ("i", 10)]),
            "want": (40, [("to", 30), ("it", 5)]),
            "want to": (30, [("go", 12), ("be", 8), ("get", 4)])
        ])
        var sources = NextWordPredictor.Sources(
            model: model,
            completions: { _, _ in [] },
            personal: { _ in nil },
            languageModel: { _ in nil }
        )
        sources.generalCount = { _ in 0 }
        let panel = RecordingStripPanel()
        let focus = StripFocus(precedingText: precedingText, trailingText: trailingText)
        let inserter = RigInserter()
        let learned = LearnedSentences()
        let controller = WordPredictionController(
            panel: panel,
            focusModel: focus,
            inserter: inserter,
            predict: { NextWordPredictor.predict(textBefore: $0, sources: sources) },
            isEnabled: { true },
            learn: { learned.values.append($0) },
            learnDelay: 0,
            languageModelWait: 0.03,
            idle: idle,
            heldKeyQuiet: 0.04
        )
        controller.start()
        retained.append(contentsOf: [controller, panel, focus, inserter, learned] as [AnyObject])
        return Harness(controller: controller, panel: panel, focus: focus, inserter: inserter, learned: learned)
    }

    private func flushMainQueue() {
        let fence = expectation(description: "flush main queue")
        DispatchQueue.main.async { fence.fulfill() }
        wait(for: [fence], timeout: 1)
    }

    private static func key(_ keyCode: CGKeyCode, flags: CGEventFlags = []) -> CapturedInputEvent {
        CapturedInputEvent(kind: .navigation, keyCode: keyCode, characters: "", flags: flags)
    }

    private static func typed(_ characters: String, keyCode: CGKeyCode = 0) -> CapturedInputEvent {
        CapturedInputEvent(kind: .textMutation, keyCode: keyCode, characters: characters, flags: [])
    }
}
