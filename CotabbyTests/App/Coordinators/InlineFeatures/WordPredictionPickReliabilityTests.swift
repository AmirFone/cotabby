import CoreGraphics
import XCTest
@preconcurrency @testable import Cotabby

/// A pick (Tab, Option+digit, a click) is a key the app never sees, so it must type its word once
/// whenever it can, from the field when the field shows everything and from the writer's own keys
/// when the host is late, and must say why when it types nothing.
@MainActor
final class PickNoteLog {
    var notes: [TrainingNote] = []
}

extension WordPredictionControllerTests {
    // MARK: - Helpers

    private func recordNotes(of harness: Harness) -> PickNoteLog {
        let log = PickNoteLog()
        harness.controller.onNote = { log.notes.append($0) }
        return log
    }

    /// Lets the main queue run for a moment, for picks that are typed a runloop turn or a few
    /// milliseconds after the key.
    private func letPicksSettle(for seconds: TimeInterval = 0.1) {
        let fence = expectation(description: "picks settle")
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { fence.fulfill() }
        wait(for: [fence], timeout: 1)
    }

    private func pressTab(_ harness: Harness) -> Bool {
        let taken = harness.controller.observe(Self.key(48))
        flushMainQueue()
        return taken
    }

    // MARK: - The field shows everything

    func test_tab_typesOnce_whenTheFieldShowsEveryLetter() {
        // #given a strip completing the `g` the field shows
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")

        // #when Tab is pressed
        let taken = pressTab(harness)

        // #then the key is taken, and the letter is replaced by the word and its space, once
        XCTAssertTrue(taken)
        XCTAssertEqual(harness.inserter.insertedChunks, ["o "])
    }

    func test_click_typesTheWordInThatSlot() {
        // #given a strip listing `go` and `get`
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        XCTAssertEqual(harness.panel.words.prefix(2), ["go", "get"])

        // #when the second word is clicked
        harness.panel.onSelectIndex?(1)
        flushMainQueue()

        // #then that word replaces the typed letter
        XCTAssertEqual(harness.inserter.insertedChunks, ["et "])
    }

    func test_tabAndItsKeyDecision_pickOnlyOnce() {
        // #given a strip completing `g`
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")

        // #when Tab is pressed and the main queue then runs on for a while
        _ = harness.controller.observe(Self.key(48))
        let firstDecision = harness.controller.decideCaptureKey(InputMonitorKeyEvent(keyCode: 48))
        let secondDecision = harness.controller.decideCaptureKey(InputMonitorKeyEvent(keyCode: 48))
        flushMainQueue()
        letPicksSettle()

        // #then the word was typed once, and the key was consumed once
        XCTAssertEqual(harness.inserter.insertedChunks, ["o "])
        XCTAssertEqual([firstDecision, secondDecision], [.consume, .notHandled])
    }

    // MARK: - The host is behind the keys

    func test_tab_typesFromTheKeys_whenOneLetterIsNotPublishedYet() {
        // #given the field showing `g` while the writer has already typed `e`
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        _ = harness.controller.observe(Self.typed("e"))

        // #when Tab is pressed before the host publishes the `e`
        let taken = pressTab(harness)

        // #then both letters are deleted, and the word for `ge` is typed
        XCTAssertTrue(taken)
        XCTAssertEqual(harness.inserter.insertedChunks, ["t "])
    }

    func test_tab_typesFromTheKeys_whenTwoLettersAreNotPublishedYet() {
        // #given the field still showing the text before `g` and `e`
        let harness = makeHarness(precedingText: "I want to ")
        harness.note("I want to ")
        _ = harness.controller.observe(Self.typed("g"))
        _ = harness.controller.observe(Self.typed("e"))

        // #when Tab is pressed
        _ = pressTab(harness)

        // #then both unpublished letters are replaced, once
        XCTAssertEqual(harness.inserter.insertedChunks, ["t "])
    }

    func test_tab_typesTheNextWord_whenTheFieldStillLacksTheSpace() {
        // #given a word finished with a space the host has not published
        let harness = makeHarness(precedingText: "I want")
        harness.note("I want")
        _ = harness.controller.observe(Self.typed(" ", keyCode: 49))

        // #when Tab is pressed on the strip for the next word
        _ = pressTab(harness)

        // #then nothing is deleted: the next word and its space are typed after the keys on their way
        XCTAssertEqual(harness.inserter.insertedChunks, ["to "])
        XCTAssertTrue(harness.inserter.replacements.isEmpty)
    }

    func test_typedNoBreakSpace_keepsTheStripInStepWithThePlainSpace() {
        // #given the field showing a finished word
        let harness = makeHarness(precedingText: "I want")
        harness.note("I want")

        // #when the host's space key arrives as U+00A0
        _ = harness.controller.observe(Self.typed("\u{00A0}", keyCode: 49))

        // #then the strip is the one for the text after a plain space
        XCTAssertFalse(harness.panel.isHidden)
        XCTAssertEqual(harness.panel.words.first, "to")
    }

    func test_tab_typesOnce_afterANoBreakSpaceKeyWhenTheFieldReadsAPlainSpace() {
        // #given a space typed as U+00A0, and a read that has been folded to a plain space
        let harness = makeHarness(precedingText: "I want")
        harness.note("I want")
        _ = harness.controller.observe(Self.typed("\u{00A0}", keyCode: 49))
        harness.focus.setPrecedingText("I want ")

        // #when Tab is pressed
        _ = pressTab(harness)

        // #then the next word is typed once, with nothing deleted
        XCTAssertEqual(harness.inserter.insertedChunks, ["to "])
        XCTAssertTrue(harness.inserter.replacements.isEmpty)
    }

    func test_optionDigit_typesItsSlot_whenTheHostIsBehind() {
        // #given the field showing `g` while the writer has typed `e`
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        _ = harness.controller.observe(Self.typed("e"))

        // #when Option+1 is pressed before the host publishes the `e`
        let taken = harness.controller.observe(Self.key(18, flags: .maskAlternate))
        flushMainQueue()
        letPicksSettle()

        // #then the word in the first slot replaces both letters
        XCTAssertTrue(taken)
        XCTAssertEqual(harness.inserter.insertedChunks, ["t "])
    }

    // MARK: - Two picks in a row

    func test_twoTabsInARow_eachTypeTheirWordOnce() {
        // #given a strip after "I want "
        let harness = makeHarness(precedingText: "I want ")
        harness.note("I want ")

        // #when Tab is pressed twice before the host publishes anything
        let first = pressTab(harness)
        let second = pressTab(harness)
        letPicksSettle()

        // #then each pick typed its word and space once, the second from the strip the first left
        XCTAssertTrue(first && second)
        XCTAssertEqual(harness.inserter.insertedChunks, ["to ", "go "])
        XCTAssertEqual(harness.commits, 2)
    }

    func test_secondTab_afterAPickThatChangedItsLetters_typesTheNextWord_beforeTheAppShowsTheFirst() {
        // #given `GE` picked as `Get`: the letters are replaced, and the field still reads `GE`
        let harness = makeHarness(precedingText: "I want to GE")
        harness.note("I want to GE")
        XCTAssertTrue(pressTab(harness))
        XCTAssertEqual(harness.inserter.replacements.map(\.text), ["Get "])

        // #when Tab is pressed again on the strip that followed
        XCTAssertTrue(pressTab(harness))
        letPicksSettle()

        // #then the next word is typed after it
        XCTAssertEqual(harness.inserter.insertedChunks.count, 1)
    }

    func test_tab_typesOnlyTheRestOfTheWord_whenTheFieldHoldsItsFirstLetters() {
        // #given a strip for `g`
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")

        // #when Tab is pressed
        XCTAssertTrue(pressTab(harness))
        letPicksSettle()

        // #then the rest of `go` and its space are typed, and no letter is deleted
        XCTAssertEqual(harness.inserter.insertedChunks, ["o "])
        XCTAssertTrue(harness.inserter.replacements.isEmpty)
    }

    // MARK: - An app that shows a space late

    /// Runs the main run loop for `seconds` of real time, longer than the slowest an app is
    /// believed to be about a letter.
    private func waitOut(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    /// The writer's record: in the chat apps, the space after a word was at times not in the
    /// field for seconds, while everything before it was. A Tab on `organization` after
    /// `scoped to an ` typed nothing (`hostNeverCaughtUp`), and so did one on `vocabulary`.
    func test_tab_typesTheNextWord_whenTheFieldStillLacksTheSpaceLongAfterIt() {
        // #given `I want` read, a space typed, and the field still without it well after
        let harness = makeHarness(precedingText: "I want")
        harness.note("I want")
        _ = harness.controller.observe(Self.typed(" ", keyCode: 49))
        waitOut(1.4)
        harness.note("I want")

        // #when Tab is pressed
        let taken = pressTab(harness)
        letPicksSettle()

        // #then the next word is typed after the space, and nothing is deleted
        XCTAssertTrue(taken)
        XCTAssertEqual(harness.inserter.insertedChunks, ["to "])
        XCTAssertTrue(harness.inserter.replacements.isEmpty)
    }

    /// Believed, that read put the strip back on the word before the space: `provisions`,
    /// fixed and finished, was offered `provisioned`, and the strip went as soon as the app
    /// showed the space, a moment before the writer's Tab.
    func test_aReadWithoutTheLastSpace_longAfterIt_isStillTheFieldBeingBehind() {
        // #given `want ` typed after `I `, and well over a second gone
        let harness = makeHarness(precedingText: "I ")
        harness.note("I ")
        for character in "want " { _ = harness.controller.observe(Self.typed(String(character), keyCode: character == " " ? 49 : 0)) }
        waitOut(1.4)

        // #then the text without the space is behind, and text without a letter is the field
        XCTAssertTrue(harness.controller.isBehindTheKeys("I want"))
        XCTAssertFalse(harness.controller.isBehindTheKeys("I wan"), "a letter missing this long is one the app did something else with")
    }

    // MARK: - A pick that types nothing

    func test_tab_typesNothingAndHidesTheStrip_whenTheFieldHoldsUnrelatedText() {
        // #given a strip for "I want to g", and a field that now holds something else
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        let log = recordNotes(of: harness)
        harness.focus.setPrecedingText("Meeting notes for Monday")

        // #when Tab is pressed, and its second look at the field (a rest after the first) is over
        _ = pressTab(harness)
        letPicksSettle(for: 0.3)

        // #then nothing is typed, the strip is gone, and the record says why
        XCTAssertTrue(harness.typedNothing)
        XCTAssertTrue(harness.panel.isHidden)
        XCTAssertEqual(log.notes.map(\.kind), ["pickMiss"])
        XCTAssertEqual(log.notes.map(\.how), ["fieldChanged"])
    }

    func test_tab_typesNothingAfterAReread_whenAKeyIsUnpublishedAndTheFieldHoldsUnrelatedText() {
        // #given a strip drawn from the keys, and a field that holds text the keys did not leave
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        let log = recordNotes(of: harness)
        _ = harness.controller.observe(Self.typed("e"))
        harness.focus.setPrecedingText("Meeting notes for Monday")

        // #when Tab is pressed and the second read comes
        _ = pressTab(harness)
        letPicksSettle(for: 0.15)

        // #then the pick was given up, with nothing typed and no strip left
        XCTAssertTrue(harness.typedNothing)
        XCTAssertTrue(harness.panel.isHidden)
        XCTAssertEqual(log.notes.map(\.how), ["fieldChanged"])
    }

    func test_tab_typesNothingAndHidesTheStrip_whenTheCaretIsInsideAWord() {
        // #given a strip, and letters that now follow the caret
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        let log = recordNotes(of: harness)
        harness.focus.setTrailingText("old")

        // #when Tab is pressed
        _ = pressTab(harness)

        // #then nothing is typed and the strip does not stay up promising a word
        XCTAssertTrue(harness.typedNothing)
        XCTAssertTrue(harness.panel.isHidden)
        XCTAssertEqual(log.notes.map(\.how), ["caretInsideWord"])
    }

    func test_tab_hidesTheStripAndNotesNotTyped_whenTheInserterRefuses() {
        // #given an inserter that refuses the edit
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        let log = recordNotes(of: harness)
        harness.inserter.shouldInsert = false

        // #when Tab is pressed
        _ = pressTab(harness)

        // #then the strip is gone and the record says nothing was typed
        XCTAssertTrue(harness.panel.isHidden)
        XCTAssertEqual(log.notes.map(\.kind), ["pickMiss"])
        XCTAssertEqual(log.notes.map(\.how), ["notTyped"])
        XCTAssertEqual(harness.commits, 0)
    }

    func test_pickNote_carriesTheWordThatWasNotTyped() {
        // #given an inserter that refuses the edit
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        let log = recordNotes(of: harness)
        harness.inserter.shouldInsert = false

        // #when Tab is pressed on `go`
        _ = pressTab(harness)

        // #then the note names the word
        XCTAssertEqual(log.notes.map(\.word), ["go"])
    }

    // MARK: - Shift+Tab

    func test_shiftTab_goesToTheApp_typesNothing_andHidesTheStrip() {
        // #given a strip completing `g`
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")

        // #when Shift+Tab is pressed
        let taken = harness.controller.observe(Self.key(48, flags: .maskShift))
        flushMainQueue()

        // #then the app gets the key, nothing is typed, and the ring no longer promises a word
        XCTAssertFalse(taken)
        XCTAssertTrue(harness.typedNothing)
        XCTAssertTrue(harness.panel.isHidden)
    }
}
