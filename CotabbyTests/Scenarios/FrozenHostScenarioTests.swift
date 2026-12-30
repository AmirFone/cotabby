import CoreGraphics
import XCTest
@preconcurrency @testable import Cotabby

/// The word strip in an app that stops telling Accessibility about its text for seconds and then
/// catches up, while the writer types on and sees their letters appear as always.
///
/// Two recorded days showed a work chat app doing this: one word in eight was typed with every read
/// of the field an old state of the same text, for up to twenty seconds at a stretch, and nearly
/// every failed Tab and unconfirmed fix of those days was inside such a stretch. It is not the app
/// being a key or two late (`SlowHostScenarioTests`): it answers at once, with old text, and goes on
/// doing so long after the writer has paused.
@MainActor
final class FrozenHostScenarioTests: XCTestCase {
    private var retained: [AnyObject] = []

    override func tearDown() {
        retained.removeAll()
        super.tearDown()
    }

    // MARK: - The strip

    func test_writerPausesWhileTheAppIsFrozen_theStripStaysOnTheWordTheyAreTyping() {
        // #given `want to g` typed after `I `, in an app that still shows the first letters
        let harness = makeHarness(precedingText: "I ")
        harness.note("I ")
        type("want to g", into: harness)
        harness.focus.setPrecedingText("I wa")

        // #when the writer looks at the strip for a while, and the field is read again
        waitOut(1.4)
        harness.note("I wa")

        // #then the strip is still for the last letter, and the keys still hold the whole line
        XCTAssertEqual(harness.panel.words.first, "go")
        XCTAssertFalse(harness.panel.isHidden)
        XCTAssertEqual(harness.controller.textAfterKeys(typing: ""), "I want to g")
    }

    func test_theAppStaysFrozenForAWholeParagraph_itsOldTextIsStillKnownForOld() {
        // #given more keys typed than an app is ever late by, all in one freeze
        let harness = makeHarness(precedingText: "I ")
        harness.note("I ")
        let paragraph = String(repeating: "we went over the numbers again and they look fine ", count: 6) + "I want to g"
        type(paragraph, into: harness)

        // #when a read from the start of the freeze comes in
        harness.focus.setPrecedingText("I we")
        harness.note("I we")

        // #then it is an old state, not news
        XCTAssertTrue(harness.controller.isBehindTheKeys("I we"))
        XCTAssertEqual(harness.panel.words.first, "go")
    }

    func test_theSameWordTypedAgain_isTheTextNow_notAnOldStateOfIt() {
        // #given `want`, deleted and typed again
        let harness = makeHarness(precedingText: "I ")
        harness.note("I ")
        type("want", into: harness)
        for _ in 0..<4 { _ = harness.controller.observe(CapturedInputEvent(kind: .textMutation, keyCode: 51, characters: "", flags: [])) }
        type("want", into: harness)

        // #then a read of it is the app caught up
        XCTAssertFalse(harness.controller.isBehindTheKeys("I want"))
    }

    func test_anAppThatTookOneKeyForItself_isStillBelievedAfterTheLongestLag() {
        // #given `want ` typed after `I `, and the app without its last letter well over a second later
        let harness = makeHarness(precedingText: "I ")
        harness.note("I ")
        type("want ", into: harness)
        waitOut(1.4)

        // #then the field is right and the keys are wrong
        XCTAssertFalse(harness.controller.isBehindTheKeys("I wan"))
    }

    func test_whileTheAppIsFrozen_theStripMovesAlongWithTheLettersTyped() throws {
        // #given a field whose reads showed the caret 8 points further for each letter
        let harness = makeHarness(precedingText: "I ")
        harness.show("I ", caretX: 116)
        for (count, text) in ["I w", "I wa", "I wan"].enumerated() {
            type(String(text.last ?? " "), into: harness)
            harness.show(text, caretX: 124 + 8 * CGFloat(count))
        }

        // #when the app freezes there and the writer types on
        type("t", into: harness)
        waitOut(0.7)
        type(" to g", into: harness)

        // #then the strip stands about where the caret is, not where the freeze began
        let place = try XCTUnwrap(harness.panel.caretRect)
        XCTAssertEqual(place.minX, 140 + 6 * 8, accuracy: 4)
        XCTAssertEqual(place.minY, 200)

        // #when the app shows its text again
        harness.show("I want to g", caretX: 185)

        // #then the strip goes by that
        XCTAssertEqual(harness.panel.caretRect?.minX, 185)
    }

    func test_whileTheAppIsFrozen_aLineThatRunsOverTheBoxGoesOnAtItsLeftEdge() throws {
        // #given a caret near the right edge of a 400 point wide box
        let harness = makeHarness(precedingText: "I want t")
        harness.show("I want", caretX: 372)
        harness.show("I want ", caretX: 380)
        harness.show("I want t", caretX: 388)
        waitOut(0.6)
        type("o", into: harness)
        waitOut(0.7)

        // #when the writer types past the edge
        type(" go to g", into: harness)

        // #then the strip is on the new line's first letters, inside the box
        let place = try XCTUnwrap(harness.panel.caretRect)
        XCTAssertGreaterThanOrEqual(place.minX, 100)
        XCTAssertLessThan(place.minX, 200)
    }

    /// The same chat app leaves blank lines out of the text it reports.
    func test_typingUnderABlankLine_inAnAppALetterLate_theTextStaysKnownAtEveryLetter() {
        // #given a line, Shift+Return twice, in an app that tells of one line break
        let harness = makeHarness(precedingText: "We are done")
        harness.show("We are done", caretX: 200)
        harness.note("We are done")
        let newLine = CapturedInputEvent(kind: .textMutation, keyCode: 36, characters: "\r", flags: .maskShift)
        for _ in 0..<2 { _ = harness.controller.observe(newLine) }

        // #when the next line is typed, each letter shown after the next one is pressed
        var line = ""
        for letter in "I want to g" {
            type(String(letter), into: harness)
            harness.show("We are done\n" + line, caretX: 100 + 8 * CGFloat(line.count))
            line.append(letter)

            // #then the text is known at each, which is what the strip is drawn from
            XCTAssertNotNil(harness.controller.textAfterKeys(typing: ""), "nothing known at \(line)")
        }
        XCTAssertEqual(harness.panel.words.first, "go")
    }

    // MARK: - Clicks and arrows

    /// Found by typing at random into an app that freezes (session 14).
    func test_clickWhileTheAppIsFrozen_itsOldTextIsNotTakenForTheTextNow() {
        // #given `want to g` typed after `I `, in an app that still shows the first letters
        let harness = makeHarness(precedingText: "I ")
        harness.note("I ")
        type("want to g", into: harness)
        harness.focus.setPrecedingText("I wa")

        // #when the writer clicks, and the field has been quiet for long enough to be read
        click(harness)
        waitOut(0.6)

        // #then nothing is known yet: the old text is still the old text
        XCTAssertTrue(harness.controller.isBehindTheKeys("I wa"))
        XCTAssertNil(harness.controller.textAfterKeys(typing: ""))

        // #when the app reports again
        harness.focus.setPrecedingText("I want to g")
        waitOut(0.6)

        // #then the keys go on from there
        XCTAssertEqual(harness.controller.textAfterKeys(typing: ""), "I want to g")
    }

    /// The same session, as it went: the text was unknown before the click already.
    func test_returnThenDeleteThenClick_whileTheAppIsFrozen_itsOldTextIsNotTakenForTheTextNow() {
        // #given a word, Return, and that line break and two letters deleted, in an app that shows the word whole
        let harness = makeHarness(precedingText: "I want together")
        harness.show("I want together", caretX: 200)
        harness.note("I want together")
        _ = harness.controller.observe(CapturedInputEvent(kind: .textMutation, keyCode: 36, characters: "\r", flags: []))
        for _ in 0..<3 { _ = harness.controller.observe(CapturedInputEvent(kind: .textMutation, keyCode: 51, characters: "", flags: [])) }

        // #when the writer clicks at the end and waits
        click(harness)
        waitOut(0.6)

        // #then that word is not the text: the next letter would be counted onto it
        XCTAssertNil(harness.controller.textAfterKeys(typing: ""))

        // #when the app shows what the keys did
        harness.show("I want togeth", caretX: 185)
        waitOut(0.6)

        // #then the keys go on from there
        XCTAssertEqual(harness.controller.textAfterKeys(typing: ""), "I want togeth")
    }

    func test_clickBackIntoTheLine_isBelieved_thoughTheTextWasOnceThat() {
        // #given a line typed in an app that keeps up, and a click behind its second word
        let harness = makeHarness(precedingText: "I ")
        harness.note("I ")
        type("want to g", into: harness)
        click(harness)
        harness.focus.publish(precedingText: "I want", focusChangeSequence: 1, sameElement: true, trailingText: " to g")

        // #when the field has been quiet for a moment
        waitOut(0.6)

        // #then the text before the caret is the text before the caret
        XCTAssertFalse(harness.controller.isBehindTheKeys("I want"))
    }

    // MARK: - Tab

    func test_tabAfterAPause_whileTheAppIsFrozen_typesTheWordOnTheStrip() {
        // #given `to g` typed after `I want `, and the app still showing the text before it
        let harness = makeHarness(precedingText: "I want ")
        harness.note("I want ")
        type("to g", into: harness)
        waitOut(1.4)

        // #when the writer, having read the strip, presses Tab
        let taken = harness.controller.observe(Self.tab)
        letPicksSettle()

        // #then the rest of the word they saw is typed
        XCTAssertTrue(taken)
        XCTAssertEqual(harness.inserter.insertedChunks, ["o "])
    }

    /// Seen in the real chat app: it drew the line again after a fix, gave one read with a piece missing, and
    /// then stayed a letter behind. The one odd read had made the text unknown, and Tab typed nothing.
    func test_tabAfterOneOddRead_andThenAReadALetterShort_typesTheWordOnTheStrip() {
        // #given `to go` and `to g` typed after `I want `, letter by letter, with the app keeping up at first
        let harness = makeHarness(precedingText: "I want ")
        harness.show("I want ", caretX: 150)
        harness.note("I want ")
        type("to g", into: harness)
        harness.show("I want to", caretX: 166)

        // #when one read lacks a piece of the line, and those after it lack the last letter
        harness.show("I to ", caretX: 140)
        harness.show("I want to ", caretX: 174)
        waitOut(1.4)
        let taken = harness.controller.observe(Self.tab)
        letPicksSettle()

        // #then the word on the strip is typed
        XCTAssertTrue(taken)
        XCTAssertEqual(harness.inserter.insertedChunks, ["o "])
    }

    func test_tabLongAfterTheLastKey_whenTheAppNeverShowedIt_typesNothing() {
        // #given a letter the app has not shown for longer than any freeze
        let harness = makeHarness(precedingText: "I want ", longestFreeze: 1.3)
        harness.note("I want ")
        type("to g", into: harness)
        waitOut(1.4)

        // #when Tab is pressed
        _ = harness.controller.observe(Self.tab)
        letPicksSettle()

        // #then the field is believed: nothing is typed into a line the keys do not know
        XCTAssertTrue(harness.inserter.insertedChunks.isEmpty)
    }

    // MARK: - Fixes

    func test_aFixTheFieldShows_isConfirmed_thoughTheLettersTypedSinceAreNotThereYet() {
        // #given `teh ` fixed to `the `, and three letters typed since
        let harness = makeHarness(precedingText: "I want teh ")
        harness.note("I want teh ")
        var ends: [String] = []
        harness.controller.onNote = { if $0.kind == "edit" { ends.append($0.how ?? "") } }
        harness.controller.noteFixTyped("the ", replacing: "teh ", after: "I want ")
        type("not", into: harness)

        // #when the app gets as far as the first of them
        harness.show("I want the n", caretX: 200)

        // #then the fix is known to have landed
        XCTAssertEqual(ends, ["landed"])
    }

    func test_aFixTheFrozenAppHasNotShown_isNotTakenForOneThatFailed() {
        // #given a fix, letters typed since, and an app that shows neither
        let harness = makeHarness(precedingText: "I want teh ")
        harness.note("I want teh ")
        harness.controller.noteFixTyped("to ", replacing: "teh ", after: "I want ")
        type("g", into: harness)
        waitOut(1.3)

        // #when the old text is read once more
        harness.note("I want teh ")

        // #then the keys keep the fix, and the strip the word after it
        XCTAssertEqual(harness.controller.textAfterKeys(typing: ""), "I want to g")
        XCTAssertEqual(harness.panel.words.first, "go")
    }

    // MARK: - The record

    func test_aWordTypedWhileTheAppIsFrozen_saysSoInItsRecord() {
        // #given an app that froze before the word `want`
        let harness = makeHarness(precedingText: "I ")
        harness.show("I ", caretX: 116)
        harness.note("I ")
        var uses: [StripUse] = []
        harness.controller.onStripUse = { uses.append($0) }
        type("wa", into: harness)
        waitOut(0.7)

        // #when that word and the next letters are typed
        type("nt to", into: harness)

        // #then its record holds how long nothing new had been shown
        XCTAssertEqual(uses.first?.word, "want")
        XCTAssertGreaterThanOrEqual(uses.first?.timing?.frozen ?? 0, 600)
    }

    /// Nineteen of the thirty-two latest strips of two recorded days were the time their writer had taken to
    /// choose on the spelling bar.
    func test_theStripAfterAPickFromTheSpellingBar_isTimedFromThatPick() {
        // #given a slip, and a while spent on the bar
        let harness = makeHarness(precedingText: "I want ot")
        harness.note("I want o")
        type("t", into: harness)
        waitOut(0.5)
        var uses: [StripUse] = []
        harness.controller.onStripUse = { uses.append($0) }

        // #when a word is picked there and the next strip comes with the read after it
        harness.controller.notePickTyped(expectedText: "I want to ", addedSpace: true)
        harness.focus.setPrecedingText("I want to ")
        harness.note("I want to ")
        type("go ", into: harness)

        // #then the time on the bar is not the strip's
        XCTAssertLessThan(uses.last?.timing?.strip ?? 0, 200)
    }

    // MARK: - Harness

    @MainActor
    struct Harness {
        let controller: WordPredictionController
        let panel: RecordingStripPanel
        let focus: StripFocus
        let inserter: RigInserter

        func note(_ text: String) {
            controller.noteTypedText(text, caretRect: CGRect(x: 100, y: 200, width: 1, height: 20), focusChangeSequence: 1)
        }

        /// The app shows `text`, and the tracker tells of it.
        func show(_ text: String, caretX: CGFloat) {
            focus.publish(
                precedingText: text, focusChangeSequence: 1, sameElement: true,
                caretRect: CGRect(x: caretX, y: 200, width: 1, height: 20), inputFrameRect: CGRect(x: 100, y: 190, width: 300, height: 40)
            )
        }
    }

    private func makeHarness(precedingText: String, longestFreeze: TimeInterval = 5) -> Harness {
        let model = NextWordModelFixture.make([
            "": (100, [("the", 30), ("to", 20)]),
            "<s>": (50, [("we", 20), ("i", 10)]),
            "want": (40, [("to", 30), ("it", 5)]),
            "want to": (30, [("go", 12), ("be", 8), ("get", 4)])
        ])
        let sources = NextWordPredictor.Sources(
            model: model, completions: { _, _ in [] }, personal: { _ in nil }, languageModel: { _ in nil }
        )
        let panel = RecordingStripPanel(), focus = StripFocus(precedingText: precedingText), inserter = RigInserter()
        let controller = WordPredictionController(
            panel: panel, focusModel: focus, inserter: inserter,
            predict: { NextWordPredictor.predict(textBefore: $0, sources: sources) },
            isEnabled: { true }, learn: { _ in }, learnDelay: 0, languageModelWait: 0.03, heldKeyQuiet: 0.04,
            longestFreeze: longestFreeze
        )
        controller.start()
        retained.append(contentsOf: [controller, panel, focus, inserter] as [AnyObject])
        return Harness(controller: controller, panel: panel, focus: focus, inserter: inserter)
    }

    private func type(_ text: String, into harness: Harness) {
        for character in text {
            _ = harness.controller.observe(
                CapturedInputEvent(kind: .textMutation, keyCode: character == " " ? 49 : 0, characters: String(character), flags: [])
            )
        }
    }

    /// A click in the field with the strip up is reported by the event tap and by the strip's own panel.
    private func click(_ harness: Harness) {
        harness.controller.notePointerDown()
        harness.panel.onClickOutside?()
    }

    private func waitOut(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func letPicksSettle() { waitOut(0.1) }

    private static let tab = CapturedInputEvent(kind: .acceptance, keyCode: 48, characters: "\t", flags: [])
}
