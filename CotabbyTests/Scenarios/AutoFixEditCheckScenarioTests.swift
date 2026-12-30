import CoreGraphics
import XCTest
@preconcurrency @testable import Cotabby

/// Scenarios a writer hits around Cotabby's automatic spelling fixes: the check that the fix
/// landed, the one-time repair of a letter a lost Backspace left (`tthe`), fixes in front of a
/// comma or a period, a writer who types on while the app is slow, and a fix taken back with
/// Command+Z. Each one drives `WordPredictionController` the way the spelling side does
/// (`noteFixTyped`) and reads the field back the way the focus tracker does.
extension WordPredictionControllerTests {
    /// `written` typed key by key after `stem`, then fixed by Cotabby to `typed`.
    private func scenarioAfterFix(
        stem: String = "I saw ", wrote written: String = "teh ", typed: String = "the ", log: EditNoteLog, dictionary: Set<String> = []
    ) -> Harness {
        let harness = makeHarness(precedingText: stem, dictionary: dictionary)
        harness.controller.onNote = { log.all.append($0) }
        harness.note(stem)
        typeKeys(written, into: harness)
        harness.controller.noteFixTyped(typed, replacing: written, after: stem)
        return harness
    }

    private func typeKeys(_ text: String, into harness: Harness) {
        for character in text {
            _ = harness.controller.observe(Self.typed(String(character), keyCode: character == " " ? 49 : 0))
        }
    }

    private func fieldReads(_ text: String, in harness: Harness) {
        harness.focus.setPrecedingText(text)
        harness.note(text)
    }

    private func pause(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    // MARK: - Fixes in front of punctuation

    func test_scenario_fixBeforeAComma_thatLeftItsFirstLetter_isRepairedWithTheComma() {
        // #given `teh, ` fixed to `the, ` in a notes app whose own autocorrect ate one Backspace
        let log = EditNoteLog()
        let harness = scenarioAfterFix(wrote: "teh, ", typed: "the, ", log: log)

        // #when the field reads with the `t` still in front of the fix
        fieldReads("I saw tthe, ", in: harness)

        // #then the letter, the word and its comma are deleted once and the fix typed again
        XCTAssertEqual(harness.inserter.replacements.map(\.deleteCount), [6])
    }

    func test_scenario_fixBeforeAPeriod_writerTypesTheNextWordWhileReadsTrail_repairsOnceTheReadShowsEveryKey() {
        // #given `teh. ` fixed to `the. `, then `It` typed at once, in an app whose reads trail the keys
        let log = EditNoteLog()
        let harness = scenarioAfterFix(wrote: "teh. ", typed: "the. ", log: log)
        typeKeys("It", into: harness)

        // #when the reads show the leftover with one letter of the next word, then with both
        fieldReads("I saw tthe. I", in: harness)
        fieldReads("I saw tthe. It", in: harness)

        // #then one repair deletes the leftover, the fix and `It` and types the fix and `It` again
        XCTAssertEqual(harness.inserter.replacements.map(\.text), ["the. It"])
    }

    // MARK: - The writer types on

    func test_scenario_fixThatLanded_withTheWriterTypingOnInASlowApp_endsAsLandedWithTheirKeysCounted() {
        // #given `teh ` fixed to `the `, and `cat` typed before the app shows any of it
        let log = EditNoteLog()
        let harness = scenarioAfterFix(log: log)
        typeKeys("cat", into: harness)

        // #when the reads catch up one key at a time
        for read in ["I saw the ", "I saw the c", "I saw the ca", "I saw the cat"] { fieldReads(read, in: harness) }

        // #then the fix is recorded once, as landed with the three keys, and nothing is typed
        XCTAssertEqual(log.edits.map { "\($0.how):\($0.keys ?? -1)" }, ["landed:3"])
    }

    func test_scenario_repairedFix_withTheWriterTypingOnRightAfter_endsAsLandedAndTypesNothingMore() {
        // #given a fix that left a letter and was repaired
        let log = EditNoteLog()
        let harness = scenarioAfterFix(log: log)
        fieldReads("I saw tthe ", in: harness)

        // #when the writer types `cat` and the field shows the repaired text with it
        typeKeys("cat", into: harness)
        fieldReads("I saw the cat", in: harness)

        // #then the repair is checked as landed, and no third edit is typed
        XCTAssertEqual(log.edits.map(\.how) + ["edits \(harness.inserter.edits)"], ["repaired", "landed", "edits 1"])
    }

    func test_scenario_fixThenTwoLettersAndTabBeforeAnyRead_leftoverOfTheFixIsRepairedWithThePickedWord() throws {
        // #given `teh ` fixed to `the `, `ca` typed and `cat` picked with Tab before any read
        let log = EditNoteLog()
        let harness = scenarioAfterFix(log: log, dictionary: ["cat", "cats"])
        typeKeys("ca", into: harness)
        XCTAssertTrue(harness.controller.observe(Self.key(48)))
        flushMainQueue()
        let rest = try XCTUnwrap(harness.inserter.insertedChunks.last, "the Tab typed no word")

        // #when the field is read with the fix's leftover in front of everything
        fieldReads("I saw tthe ca" + rest, in: harness)

        // #then the fix's check was kept through the pick and repairs both words at once
        XCTAssertEqual(harness.inserter.replacements.last?.text, "the ca" + rest)
    }

    /// An app that shows neither the fix nor anything typed after it is not reporting, and its old text
    /// says nothing about the fix. Taken for a fix the app had dropped, that read put the keys back on
    /// the misspelling while the screen showed the fix.
    func test_scenario_textFromBeforeTheFix_readLongAfterIt_withKeysTypedSince_isAnAppThatIsNotReporting() {
        // #given `teh ` fixed to `the `, no read for longer than an app is late, then `cat` typed
        let log = EditNoteLog()
        let harness = scenarioAfterFix(log: log)
        pause(1.3)
        typeKeys("cat", into: harness)

        // #when the field reads with the text from before the fix
        fieldReads("I saw teh ", in: harness)

        // #then nothing is said about the fix yet
        XCTAssertEqual(log.edits.map(\.how), [])

        // #when the app reports again
        fieldReads("I saw the cat", in: harness)

        // #then the fix is known to have landed
        XCTAssertEqual(log.edits.map(\.how), ["landed"])
    }

    func test_scenario_textFromBeforeTheFix_readLongAfterIt_withNoKeySince_isAFixTheAppNeverApplied() {
        // #given `teh ` fixed to `the `, and nothing typed for longer than an app is late
        let log = EditNoteLog()
        let harness = scenarioAfterFix(log: log)
        pause(1.3)

        // #when the field still reads with the text from before the fix
        fieldReads("I saw teh ", in: harness)

        // #then the record says the app never applied the fix
        XCTAssertEqual(log.edits.map(\.how), ["notLanded"])
    }

    /// A Backspace into the fix's own text leaves nobody able to say what the field should
    /// hold: in an app that already lost one of the fix's Backspaces, whether the writer's own
    /// landed cannot be told, and a repair counted from the keys could delete one character too
    /// many. The check is given up and the text left as the writer has it (`checksLastEdit`).
    func test_scenario_writerDeletesTheFixSpaceAndTypesAComma_checkIsGivenUpAndNothingIsTyped() {
        // #given `teh ` fixed to `the `, then Backspace and `,` because the writer wanted a comma
        let log = EditNoteLog()
        let harness = scenarioAfterFix(log: log)
        _ = harness.controller.observe(Self.typed("", keyCode: 51))
        typeKeys(",", into: harness)

        // #when the field shows the fix with its first letter left in front and the comma
        fieldReads("I saw tthe,", in: harness)

        // #then the check ends unverified and nothing is typed over the writer's edit
        XCTAssertEqual(log.edits.map(\.how) + ["typed \(harness.inserter.edits)"], ["unverified", "typed 0"])
    }

    // MARK: - A fix taken back, or never applied

    func test_scenario_fixUndoneWithCommandZ_readShowingTheMisspelling_typesNothing() {
        // #given `teh ` fixed to `the `, and the writer pressing Command+Z because they meant it
        let log = EditNoteLog()
        let harness = scenarioAfterFix(log: log)
        XCTAssertFalse(harness.controller.observe(Self.key(6, flags: .maskCommand)))

        // #when the field shows the misspelling back
        fieldReads("I saw teh ", in: harness)

        // #then nothing is typed over the writer's undo, and the check ends unverified
        XCTAssertEqual(log.edits.map(\.how) + ["typed \(harness.inserter.edits)"], ["unverified", "typed 0"])
    }

    /// An app that applies a fix says so within the longest lag an app is believed to have, and
    /// that read closes the check. A Command+Z a while later is the writer's, after the fact.
    func test_scenario_fixUndoneWithCommandZ_afterAPause_isNotRecordedAsAFixTheAppNeverApplied() {
        // #given `teh ` fixed to `the `, the field showing the fix, then a pause and Command+Z
        let log = EditNoteLog()
        let harness = scenarioAfterFix(log: log)
        fieldReads("I saw the ", in: harness)
        pause(1.3)
        XCTAssertFalse(harness.controller.observe(Self.key(6, flags: .maskCommand)))

        // #when the field shows the misspelling back
        fieldReads("I saw teh ", in: harness)

        // #then the fix is recorded once, as landed, and nothing is typed over the undo
        XCTAssertEqual(log.edits.map(\.how) + ["typed \(harness.inserter.edits)"], ["landed", "typed 0"])
    }

    func test_scenario_fixTypedInPlaceOfTheSpace_thatTheAppNeverApplied_isRecordedAsNotLanded() {
        // #given `teh` and a Space that Cotabby kept from the app to type `the ` in its place
        // (the keys heard the Space, the app never got it), and the app dropped the fix
        let log = EditNoteLog()
        let harness = scenarioAfterFix(log: log)
        pause(1.3)

        // #when the field is read, still showing the misspelling without a space
        fieldReads("I saw teh", in: harness)

        // #then the fix is recorded as one the app never applied
        XCTAssertEqual(log.edits.map(\.how), ["notLanded"])
    }
}
