import CoreGraphics
import XCTest
@preconcurrency @testable import Cotabby

/// The training notes a test's controller reported.
@MainActor
final class EditNoteLog {
    var all: [TrainingNote] = []
    var edits: [TrainingNote] { all.filter { $0.kind == "edit" } }
}

/// After a blind edit (a pick, an automatic fix, a repair) the next reads of the field are asked whether it landed,
/// and a leftover from a lost Backspace is typed again exactly once.
extension WordPredictionControllerTests {
    private static let picked = "I want to Get "
    private static let leftover = "I want to GGet "

    /// `GE` picked as `Get` with Tab; the field itself still reads `I want to GE` until a test sets it.
    /// Letters in another case than the word has them are the pick that still deletes: where the
    /// field holds the word's own first letters only the rest is typed, no Backspace is sent, and
    /// none can be lost.
    private func harnessAfterPick(log: EditNoteLog) -> Harness {
        let harness = makeHarness(precedingText: "I want to GE")
        harness.controller.onNote = { log.all.append($0) }
        harness.note("I want to GE")
        XCTAssertTrue(harness.controller.observe(Self.key(48)))
        flushMainQueue()
        XCTAssertEqual(harness.inserter.replacements.map(\.deleteCount), [2])
        return harness
    }

    /// `teh ` typed after `I saw `, then fixed by Cotabby to `typed`.
    private func harnessAfterFix(
        wrote written: String = "teh ", typed: String = "the ", log: EditNoteLog
    ) -> Harness {
        let harness = makeHarness(precedingText: "I saw ")
        harness.controller.onNote = { log.all.append($0) }
        harness.note("I saw ")
        for character in written { _ = harness.controller.observe(Self.typed(String(character), keyCode: character == " " ? 49 : 0)) }
        harness.controller.noteFixTyped(typed, replacing: written, after: "I saw ")
        return harness
    }

    private func read(_ text: String, in harness: Harness) {
        harness.focus.setPrecedingText(text)
        harness.note(text)
    }

    // MARK: - After a pick

    func test_pickThatTypesOnlyTheRest_keepsTheCheckOfTheDeletingPickBeforeIt() throws {
        // #given `GE` picked as `Get` in an app that lost a Backspace, then `t` typed and the
        // next word picked, which only adds letters, before the field was read once
        let log = EditNoteLog()
        let harness = harnessAfterPick(log: log)
        _ = harness.controller.observe(Self.typed("t"))
        XCTAssertTrue(harness.controller.observe(Self.key(48)))
        flushMainQueue()
        let rest = try XCTUnwrap(harness.inserter.insertedChunks.last, "the second Tab typed no word")

        // #when the field is read, with the letter still in front of the first word
        read("I want to GGet t" + rest, in: harness)

        // #then the first pick is still checked and repaired with the second word behind it
        XCTAssertEqual(harness.inserter.replacements.last?.text, "Get t" + rest)
        XCTAssertEqual(log.edits.map(\.how), ["repaired"])
    }

    func test_pickThatLanded_endsTheCheckAsLanded_andTypesNothingMore() {
        // #given `GE` picked as `Get`
        let log = EditNoteLog()
        let harness = harnessAfterPick(log: log)

        // #when the field is read with the word in it
        read(Self.picked, in: harness)

        // #then the check ends as landed, for a pick, and no second edit is typed
        XCTAssertEqual(harness.inserter.replacements.count, 1)
        XCTAssertEqual(log.edits.map(\.how), ["landed"])
        XCTAssertEqual(log.edits.first?.what, "pick")
    }

    func test_pickThatLeftALetter_isRepairedOnce_withTheLeftoverCountedInTheNote() {
        // #given `GE` picked as `Get` in an app that lost the pick's Backspace
        let log = EditNoteLog()
        let harness = harnessAfterPick(log: log)

        // #when the field is read with the letter still in front of the word
        read(Self.leftover, in: harness)

        // #then the letter and the word are deleted and the word typed again, and the note says so
        XCTAssertEqual(harness.inserter.replacements.last?.deleteCount, 5)
        XCTAssertEqual(harness.inserter.replacements.last?.text, "Get ")
        XCTAssertEqual(log.edits.map(\.how), ["repaired"])
        XCTAssertEqual(log.edits.first?.left, 1)
        XCTAssertEqual(log.edits.first?.what, "pick")
    }

    func test_repairedText_readBackAfterwards_typesNothingMore() {
        // #given a pick that was repaired
        let log = EditNoteLog()
        let harness = harnessAfterPick(log: log)
        read(Self.leftover, in: harness)

        // #when the field then shows the repaired text
        read(Self.picked, in: harness)

        // #then the repair is recorded as landed and nothing more is typed
        XCTAssertEqual(harness.inserter.replacements.count, 2)
        XCTAssertEqual(log.edits.map(\.how), ["repaired", "landed"])
        XCTAssertEqual(log.edits.last?.what, "repair")
    }

    func test_secondLeftoverAfterARepair_isNotRepairedAgain() {
        // #given a pick that was repaired
        let log = EditNoteLog()
        let harness = harnessAfterPick(log: log)
        read(Self.leftover, in: harness)

        // #when the field then shows two letters in front of the word, not a state the repair passes through
        let result = harness.controller.checksLastEdit(in: "I want to GGGet ")

        // #then it is recorded as a leftover and no third edit is typed
        XCTAssertFalse(result)
        XCTAssertEqual(harness.inserter.replacements.count, 2)
        XCTAssertEqual(log.edits.map(\.how), ["repaired", "leftover"])
        XCTAssertEqual(log.edits.last?.left, 2)
        XCTAssertEqual(log.edits.last?.what, "repair")
    }

    func test_leftoverWithOneLetterTypedSince_waitsUntilTheFieldShowsTheLetter_thenRepairsWithIt() {
        // #given a pick and the writer's `t` typed after it
        let log = EditNoteLog()
        let harness = harnessAfterPick(log: log)
        _ = harness.controller.observe(Self.typed("t"))

        // #when the field shows the leftover but not the `t`
        let early = harness.controller.checksLastEdit(in: Self.leftover)

        // #then nothing is typed yet and the read is not to be acted on
        XCTAssertTrue(early)
        XCTAssertEqual(harness.inserter.replacements.count, 1)

        // #when the field then shows the `t` too
        let late = harness.controller.checksLastEdit(in: Self.leftover + "t")

        // #then the leftover, the word and the `t` are deleted and the word and the `t` typed
        XCTAssertTrue(late)
        XCTAssertEqual(harness.inserter.replacements.last?.deleteCount, 6)
        XCTAssertEqual(harness.inserter.replacements.last?.text, "Get t")
        XCTAssertEqual(log.edits.map(\.how), ["repaired"])
        XCTAssertEqual(log.edits.first?.keys, 1)
    }

    func test_leftoverWithThreeLettersTypedSince_repairsWithAllThree() {
        // #given a pick and three letters typed after it
        let log = EditNoteLog()
        let harness = harnessAfterPick(log: log)
        for letter in ["t", "h", "e"] { _ = harness.controller.observe(Self.typed(letter)) }

        // #when the field shows the leftover without them
        let early = harness.controller.checksLastEdit(in: Self.leftover)

        // #then nothing is typed yet
        XCTAssertTrue(early)
        XCTAssertEqual(harness.inserter.replacements.count, 1)

        // #when it shows them too
        _ = harness.controller.checksLastEdit(in: Self.leftover + "the")

        // #then the repair deletes the leftover, the word and the three letters and types the word and them
        XCTAssertEqual(harness.inserter.replacements.last?.deleteCount, 8)
        XCTAssertEqual(harness.inserter.replacements.last?.text, "Get the")
        XCTAssertEqual(log.edits.first?.keys, 3)
    }

    func test_pickedTextWithTheWritersLettersAfterIt_endsAsLanded() {
        // #given a pick and a letter typed after it
        let log = EditNoteLog()
        let harness = harnessAfterPick(log: log)
        _ = harness.controller.observe(Self.typed("t"))

        // #when the field shows the word and the letter
        let result = harness.controller.checksLastEdit(in: Self.picked + "t")

        // #then the pick landed, with the one key counted, and nothing is typed
        XCTAssertFalse(result)
        XCTAssertEqual(harness.inserter.replacements.count, 1)
        XCTAssertEqual(log.edits.first?.how, "landed")
        XCTAssertEqual(log.edits.first?.keys, 1)
    }

    func test_unrelatedRead_endsTheCheckAsOther_andTypesNothing() {
        // #given a pick
        let log = EditNoteLog()
        let harness = harnessAfterPick(log: log)

        // #when the field reads as text that has nothing to do with it
        let result = harness.controller.checksLastEdit(in: "Something else entirely ")

        // #then the check ends as other and nothing is typed
        XCTAssertFalse(result)
        XCTAssertEqual(harness.inserter.replacements.count, 1)
        XCTAssertEqual(log.edits.map(\.how), ["other"])
    }

    func test_arrowKeyAfterAPick_endsTheCheckAsUnverified_withoutTyping() {
        // #given a pick, and the writer then pressing Left, which moves the caret somewhere unknown
        let log = EditNoteLog()
        let harness = harnessAfterPick(log: log)
        XCTAssertFalse(harness.controller.observe(Self.key(123)))

        // #when the field shows a leftover
        let result = harness.controller.checksLastEdit(in: Self.leftover)

        // #then nothing can be said about the text, so nothing is repaired
        XCTAssertFalse(result)
        XCTAssertEqual(harness.inserter.replacements.count, 1)
        XCTAssertEqual(log.edits.map(\.how), ["unverified"])
    }

    func test_shortcutAfterAPick_endsTheCheckAsUnverified_withoutTyping() {
        // #given a pick, and the writer then pressing Command+Z
        let log = EditNoteLog()
        let harness = harnessAfterPick(log: log)
        XCTAssertFalse(harness.controller.observe(Self.key(6, flags: .maskCommand)))

        // #when the field shows a leftover
        let result = harness.controller.checksLastEdit(in: Self.leftover)

        // #then it is left as it is
        XCTAssertFalse(result)
        XCTAssertEqual(harness.inserter.replacements.count, 1)
        XCTAssertEqual(log.edits.map(\.how), ["unverified"])
    }

    func test_backspaceIntoThePickedWord_endsTheCheckWithoutARepair() {
        // #given a pick, and the writer deleting the space after the word
        let log = EditNoteLog()
        let harness = harnessAfterPick(log: log)
        _ = harness.controller.observe(Self.typed("", keyCode: 51))

        // #when the field shows text that looks like a leftover
        let result = harness.controller.checksLastEdit(in: Self.leftover)

        // #then the check ends as unverified and nothing is typed
        XCTAssertFalse(result)
        XCTAssertEqual(harness.inserter.replacements.count, 1)
        XCTAssertEqual(log.edits.map(\.how), ["unverified"])
    }

    func test_fixFollowedByEverythingSelectedAndDeleted_endsItsCheckAtTheNextRead() {
        // #given `teh` fixed to `the`, and the writer selecting everything and deleting it before
        // the field was read with the fix
        let log = EditNoteLog()
        let harness = harnessAfterFix(log: log)
        _ = harness.controller.observe(Self.key(0, flags: .maskCommand))
        _ = harness.controller.observe(Self.typed("", keyCode: 51))

        // #when the field is next read, with no spelling pass to ask about the check (it waits
        // for the field to show the keys, which the open check kept from being told)
        harness.focus.publish(precedingText: "", focusChangeSequence: 1)

        // #then the check ends there, not when it runs out three seconds later
        XCTAssertEqual(log.edits.map(\.how), ["unverified"])
    }

    func test_movingToAnotherField_endsTheCheck_andLaterReadsAreNotRepaired() {
        // #given a pick
        let log = EditNoteLog()
        let harness = harnessAfterPick(log: log)

        // #when another field takes focus, and a read there looks like a leftover
        harness.focus.publish(precedingText: "Other text", focusChangeSequence: 2)
        let result = harness.controller.checksLastEdit(in: Self.leftover)

        // #then the check ended as unverified and nothing is typed there
        XCTAssertFalse(result)
        XCTAssertEqual(harness.inserter.replacements.count, 1)
        XCTAssertEqual(log.edits.map(\.how), ["unverified"])
    }

    func test_repairTheInserterRefuses_endsAsLeftover_andIsNotTriedAgain() {
        // #given a pick, and an inserter that refuses the next edit
        let log = EditNoteLog()
        let harness = harnessAfterPick(log: log)
        harness.inserter.shouldInsert = false

        // #when the field shows a leftover, twice
        read(Self.leftover, in: harness)
        read(Self.leftover, in: harness)

        // #then one repair was asked for, the note says the letter was left, and nothing loops
        XCTAssertEqual(harness.inserter.replacements.count, 2)
        XCTAssertEqual(log.edits.map(\.how), ["leftover"])
        XCTAssertEqual(log.edits.first?.left, 1)
    }

    // MARK: - After an automatic fix

    func test_fixThatLanded_endsTheCheckAsLanded() {
        // #given `teh ` fixed to `the `
        let log = EditNoteLog()
        let harness = harnessAfterFix(log: log)

        // #when the field shows the fixed text
        let result = harness.controller.checksLastEdit(in: "I saw the ")

        // #then the fix landed and nothing is typed
        XCTAssertFalse(result)
        XCTAssertTrue(harness.typedNothing)
        XCTAssertEqual(log.edits.map(\.how), ["landed"])
        XCTAssertEqual(log.edits.first?.what, "fix")
    }

    func test_fixThatLeftALetter_isRepairedWithTheWholeWord() {
        // #given `teh ` fixed to `the `
        let log = EditNoteLog()
        let harness = harnessAfterFix(log: log)

        // #when the field shows the first letter of the misspelled word still in front
        let result = harness.controller.checksLastEdit(in: "I saw tthe ")

        // #then the leftover and the word are deleted and the word typed again
        XCTAssertTrue(result)
        XCTAssertEqual(harness.inserter.replacements.last?.deleteCount, 5)
        XCTAssertEqual(harness.inserter.replacements.last?.text, "the ")
        XCTAssertEqual(log.edits.map(\.how), ["repaired"])
        XCTAssertEqual(log.edits.first?.what, "fix")
        XCTAssertEqual(log.edits.first?.left, 1)
    }

    func test_caseOnlyFixThatLeftALetter_isRepaired() {
        // #given `they ` fixed to `They `
        let log = EditNoteLog()
        let harness = harnessAfterFix(wrote: "they ", typed: "They ", log: log)

        // #when the field shows `tThey `
        let result = harness.controller.checksLastEdit(in: "I saw tThey ")

        // #then the letter and the word are deleted and the capitalized word typed again
        XCTAssertTrue(result)
        XCTAssertEqual(harness.inserter.replacements.last?.deleteCount, 6)
        XCTAssertEqual(harness.inserter.replacements.last?.text, "They ")
    }

    func test_inBetweenStatesOfAFix_areNeverTreatedAsLeftovers() {
        // #given `teh ` fixed to `the `
        let log = EditNoteLog()
        let harness = harnessAfterFix(log: log)

        // #when the field is read while the fix's Backspaces are still landing
        let results = ["I saw te", "I saw t", "I saw "].map { harness.controller.checksLastEdit(in: $0) }

        // #then nothing is typed, nothing is recorded, and the check is still waiting for its result
        XCTAssertEqual(results, [false, false, false])
        XCTAssertTrue(harness.typedNothing)
        XCTAssertTrue(log.edits.isEmpty)
        _ = harness.controller.checksLastEdit(in: "I saw the ")
        XCTAssertEqual(log.edits.map(\.how), ["landed"])
    }
}
