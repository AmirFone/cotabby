import CoreGraphics
import XCTest
@preconcurrency @testable import Cotabby

/// The training notes a follow-up test's controller reported.
@MainActor
final class FollowUpNoteLog {
    var all: [TrainingNote] = []
    var edits: [TrainingNote] { all.filter { $0.kind == "edit" } }
}

/// The key right after a Tab pick: a closing mark is taken from the app and typed against the word
/// (the pick's space moves behind it), a Space is swallowed unless a click came in between, and the
/// Right arrow only steps the highlight when it has nowhere else to take the caret.
extension WordPredictionControllerTests {
    private static let followUpPicked = "I want to go "

    // MARK: - Helpers

    /// `g` picked as `go` with Tab; the field itself still reads `I want to g` until a test sets it.
    private func followUpHarnessAfterPick(log given: FollowUpNoteLog? = nil) -> Harness {
        let log = given ?? FollowUpNoteLog()
        let harness = makeHarness(precedingText: "I want to g")
        harness.controller.onNote = { log.all.append($0) }
        harness.note("I want to g")
        XCTAssertTrue(harness.controller.observe(Self.key(48)))
        flushMainQueue()
        XCTAssertEqual(harness.inserter.insertedChunks, ["o "])
        return harness
    }

    private func followUpLetSynthesisSettle() {
        let fence = expectation(description: "the pick's space has moved")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { fence.fulfill() }
        wait(for: [fence], timeout: 1)
    }

    /// Types `mark` as the key after the pick and waits for the space to be moved or the mark typed.
    @discardableResult
    private func followUpTypeMark(_ mark: String, keyCode: CGKeyCode = 47, in harness: Harness) -> Bool {
        let taken = harness.controller.observe(Self.typed(mark, keyCode: keyCode))
        followUpLetSynthesisSettle()
        return taken
    }

    // MARK: - A closing mark after a pick

    func test_period_afterAPick_movesTheSpace_whenTheFieldEndsAsThePickLeftIt() {
        // #given a pick of `go` that the field already shows
        let harness = followUpHarnessAfterPick()
        harness.focus.setPrecedingText(Self.followUpPicked)

        // #when the writer types a period
        let taken = followUpTypeMark(".", in: harness)

        // #then the key is taken and the space is replaced by the period and a space
        XCTAssertTrue(taken)
        XCTAssertEqual(harness.inserter.replacements.last?.deleteCount, 1)
        XCTAssertEqual(harness.inserter.replacements.last?.text, ". ")
    }

    func test_period_afterAPick_movesTheSpace_whenTheHostHasNotPublishedThePick() {
        // #given a pick of `go`, and a field that still reads as it did before it
        let harness = followUpHarnessAfterPick()
        harness.focus.setPrecedingText("I want to g")

        // #when the writer types a period
        followUpTypeMark(".", in: harness)

        // #then the space is still moved, and the period is not typed on its own
        XCTAssertEqual(harness.inserter.replacements.last?.deleteCount, 1)
        XCTAssertEqual(harness.inserter.replacements.last?.text, ". ")
    }

    func test_period_afterAPick_movesTheSpace_whenTheFieldReadsTheStemOnly() {
        // #given a pick of `go`, and a field that shows the text without the typed letters
        let harness = followUpHarnessAfterPick()
        harness.focus.setPrecedingText("I want to ")

        // #when the writer types a period
        followUpTypeMark(".", in: harness)

        // #then the space is moved
        XCTAssertEqual(harness.inserter.replacements.last?.text, ". ")
    }

    func test_period_afterAPick_movesTheSpace_whenTheFieldReadsTheWordWithoutItsSpace() {
        // #given a pick of `go`, and a field that shows the word but not yet the space
        let harness = followUpHarnessAfterPick()
        harness.focus.setPrecedingText("I want to go")

        // #when the writer types a period
        followUpTypeMark(".", in: harness)

        // #then the space is moved
        XCTAssertEqual(harness.inserter.replacements.last?.deleteCount, 1)
        XCTAssertEqual(harness.inserter.replacements.last?.text, ". ")
    }

    func test_period_afterAPick_isTypedAsIs_andTheCheckEndsUnverified_whenTheFieldHoldsUnrelatedText() {
        // #given a pick of `go`, and a field that now holds something else
        let log = FollowUpNoteLog()
        let harness = followUpHarnessAfterPick(log: log)
        harness.focus.setPrecedingText("Completely different text")

        // #when the writer types a period
        followUpTypeMark(".", in: harness)

        // #then only the period is typed, and the pick's check ends as unverified
        XCTAssertEqual(harness.inserter.insertedChunks, ["o ", "."])
        XCTAssertTrue(harness.inserter.replacements.isEmpty)
        XCTAssertEqual(log.edits.map(\.how), ["unverified"])
    }

    func test_comma_afterAPick_movesTheSpaceToo() {
        // #given a pick of `go` that the field already shows
        let harness = followUpHarnessAfterPick()
        harness.focus.setPrecedingText(Self.followUpPicked)

        // #when the writer types a comma
        let taken = followUpTypeMark(",", keyCode: 43, in: harness)

        // #then the key is taken and the space is replaced by the comma and a space
        XCTAssertTrue(taken)
        XCTAssertEqual(harness.inserter.replacements.last?.deleteCount, 1)
        XCTAssertEqual(harness.inserter.replacements.last?.text, ", ")
    }

    func test_shiftedMark_afterAPick_movesTheSpace() {
        // #given a pick of `go` that the field already shows
        let harness = followUpHarnessAfterPick()
        harness.focus.setPrecedingText(Self.followUpPicked)

        // #when the writer types a question mark, which needs Shift
        let event = CapturedInputEvent(kind: .textMutation, keyCode: 44, characters: "?", flags: .maskShift)
        let taken = harness.controller.observe(event)
        followUpLetSynthesisSettle()

        // #then the key is taken and the space is replaced by the mark and a space
        XCTAssertTrue(taken)
        XCTAssertEqual(harness.inserter.replacements.last?.text, "? ")
    }

    func test_period_withNoPickBefore_isNotTaken() {
        // #given a strip on screen and no pick
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")

        // #when the writer types a period
        let taken = harness.controller.observe(Self.typed(".", keyCode: 47))
        followUpLetSynthesisSettle()

        // #then the app gets the key and nothing is typed
        XCTAssertFalse(taken)
        XCTAssertTrue(harness.typedNothing)
    }

    func test_period_afterAnotherKeyFollowedThePick_isNotTaken() {
        // #given a pick of `go`, and a letter typed after it
        let harness = followUpHarnessAfterPick()
        _ = harness.controller.observe(Self.typed("t"))

        // #when the writer then types a period
        let taken = harness.controller.observe(Self.typed(".", keyCode: 47))
        followUpLetSynthesisSettle()

        // #then the period is the app's, and no space is moved
        XCTAssertFalse(taken)
        XCTAssertEqual(harness.inserter.edits, 1)
    }

    // MARK: - The check carries on with the mark

    func test_checkAfterAMovedSpace_repairsALeftLetterOnce() {
        // #given `GE` picked as `Get` (letters in another case, so the pick deleted them), and
        // its space moved behind a period
        let log = FollowUpNoteLog()
        let harness = makeHarness(precedingText: "I want to GE")
        harness.controller.onNote = { log.all.append($0) }
        harness.note("I want to GE")
        XCTAssertTrue(harness.controller.observe(Self.key(48)))
        flushMainQueue()
        harness.focus.setPrecedingText("I want to Get ")
        followUpTypeMark(".", in: harness)
        XCTAssertEqual(harness.inserter.replacements.count, 2)

        // #when the field is read with a letter of the replaced prefix still in front
        let result = harness.controller.checksLastEdit(in: "I want to GGet. ")

        // #then the letter and `Get. ` are deleted and `Get. ` typed again
        XCTAssertTrue(result)
        XCTAssertEqual(harness.inserter.replacements.count, 3)
        XCTAssertEqual(harness.inserter.replacements.last?.deleteCount, 6)
        XCTAssertEqual(harness.inserter.replacements.last?.text, "Get. ")
        XCTAssertEqual(log.edits.map(\.how), ["repaired"])
    }

    func test_checkAfterAMovedSpace_endsAsLanded_whenTheFieldHoldsTheMark() {
        // #given a pick of `go` whose space was moved behind a period
        let log = FollowUpNoteLog()
        let harness = followUpHarnessAfterPick(log: log)
        harness.focus.setPrecedingText(Self.followUpPicked)
        followUpTypeMark(".", in: harness)

        // #when the field is read with the word, the period and the space
        let result = harness.controller.checksLastEdit(in: "I want to go. ")

        // #then the check ends as landed and nothing more is typed
        XCTAssertFalse(result)
        XCTAssertEqual(harness.inserter.edits, 2)
        XCTAssertEqual(log.edits.map(\.how), ["landed"])
    }

    // MARK: - A space after a pick

    func test_space_rightAfterAPick_isSwallowed() {
        // #given a pick of `go`
        let harness = followUpHarnessAfterPick()

        // #when the writer presses Space out of habit
        let taken = harness.controller.observe(Self.typed(" ", keyCode: 49))
        flushMainQueue()

        // #then the key is taken and nothing more is typed
        XCTAssertTrue(taken)
        XCTAssertEqual(harness.inserter.edits, 1)
    }

    func test_space_afterAPickAndAClickOutsideTheStrip_isNotSwallowed() {
        // #given a pick of `go`, and then a click elsewhere that moves the caret
        let harness = followUpHarnessAfterPick()
        harness.panel.onClickOutside?()

        // #when the writer presses Space
        let taken = harness.controller.observe(Self.typed(" ", keyCode: 49))
        flushMainQueue()

        // #then the app gets the Space
        XCTAssertFalse(taken)
    }

    func test_clickOutsideTheStrip_givesTheKeysTheFieldAgain_onceItHasBeenQuiet() {
        // #given a strip for `g` and a click elsewhere in the same field
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        harness.panel.onClickOutside?()
        XCTAssertNil(harness.controller.textAfterKeys(typing: "o"), "the click may have moved the caret")

        // #when the writer does not type for longer than an app takes to show a click
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))

        // #then the keys follow the text again, with no key needed to ask for the read
        XCTAssertEqual(harness.controller.textAfterKeys(typing: "o"), "I want to go")
    }

    func test_mark_afterAPickAndAClickOutsideTheStrip_isNotTaken() {
        // #given a pick of `go`, and then a click elsewhere
        let harness = followUpHarnessAfterPick()
        harness.panel.onClickOutside?()

        // #when the writer types a period
        let taken = harness.controller.observe(Self.typed(".", keyCode: 47))
        followUpLetSynthesisSettle()

        // #then the period is the app's and no space is moved
        XCTAssertFalse(taken)
        XCTAssertEqual(harness.inserter.edits, 1)
    }

    // MARK: - The Right arrow

    /// This used to be the app's key: with a line below, Right steps onto it. In a note that
    /// made the arrows useless on every line but the last, so the strip takes the key until the
    /// highlight is on its last word (see the tests for the press after that one).
    func test_rightArrow_isTaken_atTheEndOfALine_whenTextFollowsOnTheNextLine() {
        // #given a strip with a line of text after the caret's line
        let harness = makeHarness(precedingText: "I want ", trailingText: "\nnext line")
        harness.note("I want ")
        XCTAssertFalse(harness.panel.isHidden)
        XCTAssertGreaterThan(harness.panel.words.count, 1)

        // #when Right is pressed
        let taken = harness.controller.observe(Self.key(124))

        // #then the highlight steps to the next word and the caret stays
        XCTAssertTrue(taken)
        XCTAssertEqual(harness.controller.arrowedSlot, 1)
    }

    func test_rightArrow_isTaken_whenNothingFollowsTheCaret() {
        // #given a strip with nothing after the caret
        let harness = makeHarness(precedingText: "I want ", trailingText: "")
        harness.note("I want ")

        // #when Right is pressed
        let taken = harness.controller.observe(Self.key(124))

        // #then the strip takes it and moves the highlight
        XCTAssertTrue(taken)
        XCTAssertEqual(harness.panel.selectedIndex, 1)
    }

    func test_rightArrow_isTaken_whenOnlyANewlineFollowsTheCaret() {
        // #given a strip with only a line break after the caret
        let harness = makeHarness(precedingText: "I want ", trailingText: "\n")
        harness.note("I want ")

        // #when Right is pressed
        let taken = harness.controller.observe(Self.key(124))

        // #then the strip takes it
        XCTAssertTrue(taken)
    }

    func test_rightArrow_isTakenAgain_afterTheHighlightHasMoved_whateverFollows() {
        // #given a strip whose highlight was moved once
        let harness = makeHarness(precedingText: "I want ", trailingText: "")
        harness.note("I want ")
        XCTAssertTrue(harness.controller.observe(Self.key(124)))

        // #when text appears on the next line and Right is pressed again
        harness.focus.setTrailingText("\nnext line")
        let taken = harness.controller.observe(Self.key(124))

        // #then the key still moves the highlight
        XCTAssertTrue(taken)
    }
}
