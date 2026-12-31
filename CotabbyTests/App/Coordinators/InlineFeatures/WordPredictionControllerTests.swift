import Combine
import CoreGraphics
import XCTest
@preconcurrency @testable import Cotabby

/// Locks down the word strip's key contract: Return and Option+digit pick, Tab and letters never do,
/// Return still reaches the app where it means send or new line, and a pick replaces only the typed
/// prefix and immediately offers the next word.
@MainActor
final class WordPredictionControllerTests: XCTestCase {
    private var retained: [AnyObject] = []

    override func tearDown() {
        retained.removeAll()
        super.tearDown()
    }

    func test_tabTypesTheFirstWordAndPredictsTheNext() {
        // #given a strip after "I want "
        let harness = makeHarness(precedingText: "I want ")
        harness.note("I want ")

        // #when Tab is pressed
        XCTAssertTrue(harness.controller.observe(Self.key(48)))
        XCTAssertEqual(harness.controller.decideCaptureKey(InputMonitorKeyEvent(keyCode: 48)), .consume)
        flushMainQueue()

        // #then the top word is typed and the next strip shows, without the word just typed
        XCTAssertEqual(harness.inserter.insertedChunks, ["to "])
        XCTAssertEqual(harness.panel.words, ["go", "be", "get", "the"])
        XCTAssertEqual(harness.commits, 1)
    }

    func test_tabCompletesTheTypedPrefix() {
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")

        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        XCTAssertEqual(harness.inserter.insertedChunks.first, "o ")
    }

    func test_tabAfterAReadThatCameBackWithoutTheText_typesFromTheKeys() {
        // #given a strip a read has confirmed, and then a read the app answered in part: the
        // same field, with nothing before the caret. Reading again would get the same answer
        // (the tracker rests after a slow read)
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        harness.focus.setPrecedingTextOfAReadWithAHole("")

        // #when Tab is pressed
        XCTAssertTrue(harness.controller.observe(Self.key(48)))
        flushMainQueue()

        // #then the word is typed over the letter the keys still hold, with no second read
        XCTAssertEqual(harness.focus.refreshes, 0)
        XCTAssertEqual(harness.inserter.insertedChunks.first, "o ")
    }

    func test_tabAfterAReadThatShowsOnlyTheStartOfTheText_typesFromTheKeys() {
        // #given a strip a read has confirmed, and then a read that stops short of the last word
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        harness.focus.setPrecedingTextOfAReadWithAHole("I want ")

        // #when Tab is pressed
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then the pick is counted on the text the keys hold
        XCTAssertEqual(harness.inserter.insertedChunks.first, "o ")
    }

    func test_tabAfterAnEmptyReadThatWasAnsweredInFull_readsTheFieldAgain_andPicks() {
        // #given a strip a read has confirmed, and a read with every answer that shows nothing
        // before the caret (the hole is one nothing marked), which a second read puts right
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        harness.focus.setPrecedingText("")
        harness.focus.textAtTheNextRefresh = "I want to g"

        // #when Tab is pressed
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then the field is read once more, and the word is typed
        XCTAssertEqual(harness.focus.refreshes, 1)
        XCTAssertEqual(harness.inserter.insertedChunks.first, "o ")
    }

    func test_tabAfterAReadOfOtherText_readsTheFieldAgain_andPicks() {
        // #given a strip a read has confirmed, a read that shows other text, and a field that
        // shows the strip's text again when asked
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        harness.focus.setPrecedingText("Something else")
        harness.focus.textAtTheNextRefresh = "I want to g"

        // #when Tab is pressed
        XCTAssertTrue(harness.controller.observe(Self.key(48)))
        flushMainQueue()

        // #then the field is read once more, and the word is typed over the letter
        XCTAssertEqual(harness.focus.refreshes, 1)
        XCTAssertEqual(harness.inserter.insertedChunks.first, "o ")
    }

    func test_tabOnTheStripAfterAPick_whenTheFieldHoldsOtherText_typesNothingMore() {
        // #given a pick that has run, the strip for the word after it, and a field that reads
        // back as neither the text before the pick nor the text after it
        let harness = makeHarness(precedingText: "I want ")
        harness.note("I want ")
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        let typedByTheFirstPick = harness.inserter.insertedChunks.count
        harness.focus.setPrecedingText("I want tto ")

        // #when Tab is pressed again
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then the second word is not typed after text nobody can vouch for, and the field is
        // not read again to settle the keys on it
        XCTAssertEqual(harness.inserter.insertedChunks.count, typedByTheFirstPick)
        XCTAssertEqual(harness.focus.refreshes, 0)
    }

    func test_keysDoNotStartAgainFromASnapshotKeptThroughAnUnbelievedRead() {
        // #given the caret moved with an arrow, and a tracker that has not believed a read since:
        // its snapshot is from before the arrow
        let harness = makeHarness(precedingText: "I want it")
        harness.note("I want it")
        harness.focus.lastReadWasNotBelieved = true
        _ = harness.controller.observe(Self.key(123))
        wait(0.5)

        // #when a letter is typed
        _ = harness.controller.observe(Self.typed("g"))

        // #then no strip is drawn from the old text with the letter added to it
        XCTAssertTrue(harness.panel.isHidden)
    }

    func test_keysStartAgainFromTheFirstReadThatIsBelieved() {
        // #given an arrow, a quiet wait that found the latest read not believed, and then a
        // read that is
        let harness = makeHarness(precedingText: "I want it")
        harness.note("I want it")
        harness.focus.lastReadWasNotBelieved = true
        _ = harness.controller.observe(Self.key(123))
        wait(0.5)
        harness.focus.lastReadWasNotBelieved = false
        harness.focus.setPrecedingText("I want to ")
        wait(0.5)

        // #when a letter is typed
        _ = harness.controller.observe(Self.typed("g"))

        // #then the strip is for that letter after the text the believed read showed
        XCTAssertEqual(harness.panel.words.first, "go")
    }

    func test_tabOnAStripTheLastReadStillShows_doesNotReadTheFieldAgain() {
        // #given a strip a read has confirmed, and no read since
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")

        // #when Tab is pressed
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then the pick types from that read
        XCTAssertEqual(harness.focus.refreshes, 0)
        XCTAssertEqual(harness.inserter.insertedChunks.first, "o ")
    }

    func test_tabWhenTheFieldReallyHoldsOtherText_typesNothing() {
        // #given a strip a read has confirmed, and a field that now holds other text and goes
        // on holding it when read again
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        var notes: [TrainingNote] = []
        harness.controller.onNote = { notes.append($0) }
        harness.focus.setPrecedingText("Something else")

        // #when Tab is pressed, and the second look a moment later has been taken
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        XCTAssertTrue(waitFor(timeout: 2) { notes.contains { $0.kind == "pickMiss" } })

        // #then nothing is typed over text the strip was not drawn for
        XCTAssertTrue(harness.inserter.replacements.isEmpty)
        XCTAssertTrue(harness.inserter.insertedChunks.isEmpty)
        XCTAssertEqual(notes.filter { $0.kind == "pickMiss" }.map(\.how), ["fieldChanged"])
    }

    func test_tabCompletesAWordBegunRightAfterADot_andLeavesTheWordBeforeItAlone() {
        // #given a word begun against a dot, as in a table name (`want.t`)
        let harness = makeHarness(precedingText: "I want.t")
        harness.note("I want.t")

        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then only the one letter typed is replaced, and the pick is not capitalized
        XCTAssertEqual(harness.inserter.insertedChunks.first, "o ")
    }

    func test_rightAfterASlash_theStripSuggestsTheNextWord() {
        let harness = makeHarness(precedingText: "I want/")
        harness.note("I want/")
        flushMainQueue()

        XCTAssertEqual(harness.panel.words.first, "to")
    }

    func test_rightAfterADot_theStripSuggestsTheNextWord_andTabTypesItAgainstTheDot() {
        // #given a dot typed against a word, as in `name.folder`
        let harness = makeHarness(precedingText: "I want.")
        harness.note("I want.")
        flushMainQueue()

        // #then the strip offers what follows the word before the dot
        XCTAssertEqual(harness.panel.words.first, "to")

        // #when Tab takes it
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then the word is typed against the dot: nothing deleted, no space put before it
        XCTAssertEqual(harness.inserter.replacements.first?.deleteCount ?? 0, 0)
        XCTAssertEqual(harness.inserter.insertedChunks.first ?? harness.inserter.replacements.first?.text, "to ")
    }

    func test_inASingleLineField_tabMovesFocusAndOptionOneTakesTheFirstWord() {
        // #given a strip in a search box
        let harness = makeHarness(precedingText: "I want ")
        harness.focus.role = "AXSearchField"
        harness.focus.setPrecedingText("I want ")
        harness.note("I want ")

        // #when Tab, then Option+1. Tab went to the app, which may have done anything with it, so
        // the strip only takes a pick again once the field has been read (here: nothing changed).
        let tabClaimed = harness.controller.observe(Self.key(48))
        harness.note("I want ")
        _ = harness.controller.observe(Self.key(18, flags: .maskAlternate))
        flushMainQueue()
        let fence = expectation(description: "modifier release")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { fence.fulfill() }
        wait(for: [fence], timeout: 1)

        // #then Tab reached the app, the strip shows no Tab hint, and Option+1 typed the word
        XCTAssertFalse(tabClaimed)
        XCTAssertNil(harness.panel.selectedIndex)
        XCTAssertEqual(harness.inserter.insertedChunks, ["to "])
    }

    /// The promise the ring on the strip makes (`CandidateListView.wordStrip`): a ringed word is
    /// exactly what Tab types, and Tab is taken from the app; with no ring, Tab is the app's.
    /// Checked in every kind of field the strip decides by, and after the arrows moved the ring.
    func test_ringedWord_isExactlyWhatTabTypes_andNoRingMeansTabIsTheApps() {
        struct Case {
            let name: String
            let role: String
            let bundle: String
            let arrowRight: Bool
        }
        let cases = [
            Case(name: "message box", role: "AXTextArea", bundle: "com.example.chat", arrowRight: false),
            Case(name: "message box, arrowed", role: "AXTextArea", bundle: "com.example.chat", arrowRight: true),
            Case(name: "search box", role: "AXSearchField", bundle: "com.example.chat", arrowRight: false),
            Case(name: "single-line field", role: "AXTextField", bundle: "com.example.chat", arrowRight: false),
            Case(name: "search box, arrowed", role: "AXSearchField", bundle: "com.example.chat", arrowRight: true),
            Case(name: "code editor", role: "AXTextArea", bundle: "com.microsoft.VSCode", arrowRight: false)
        ]
        for testCase in cases {
            // #given a strip in this kind of field
            let harness = makeHarness(precedingText: "I want to ")
            harness.focus.role = testCase.role
            harness.focus.bundleIdentifier = testCase.bundle
            harness.focus.setPrecedingText("I want to ")
            harness.note("I want to ")
            if testCase.arrowRight { _ = harness.controller.observe(Self.key(124)) }
            let ringed = harness.panel.selectedIndex.map { harness.panel.words[$0] }
            // A message box has a ring. Without this the case passed when no strip was drawn
            // at all: no ring, no Tab taken, nothing typed, all three as "expected".
            if testCase.name.hasPrefix("message box") { XCTAssertNotNil(ringed, testCase.name) }

            // #when Tab is pressed
            let claimed = harness.controller.observe(Self.key(48))
            let decision = harness.controller.decideCaptureKey(InputMonitorKeyEvent(keyCode: 48))
            flushMainQueue()

            // #then a ring and a taken Tab go together, and Tab typed the ringed word
            XCTAssertEqual(claimed, ringed != nil, testCase.name)
            XCTAssertEqual(decision, ringed != nil ? .consume : .notHandled, testCase.name)
            XCTAssertEqual(harness.inserter.insertedChunks, ringed.map { [$0 + " "] } ?? [], testCase.name)
        }
    }

    // MARK: - The word typed, offered back

    func test_tabOnTheWordAlreadyTyped_typesOnlyTheSpace_andPredictsTheNext() {
        // #given "go" typed in full, a dictionary word the strip offers back first
        let harness = makeHarness(precedingText: "I want to go", dictionary: ["go"])
        harness.note("I want to go")
        XCTAssertEqual(harness.panel.words.first, "go")

        // #when Tab is pressed
        XCTAssertTrue(harness.controller.observe(Self.key(48)))
        flushMainQueue()

        // #then only the space is typed (nothing deleted and retyped), and the strip moves on
        XCTAssertEqual(harness.inserter.insertedChunks, [" "])
        XCTAssertTrue(harness.inserter.replacements.isEmpty)
        XCTAssertEqual(harness.commits, 1)
    }

    func test_wordAlreadyTyped_withTextAfterTheCaret_isRetypedAsBefore() {
        // #given the typed word with text already after the caret, where no space is added
        let harness = makeHarness(precedingText: "I want to go", trailingText: " now", dictionary: ["go"])
        harness.note("I want to go")
        XCTAssertEqual(harness.panel.words.first, "go")

        // #when Tab is pressed
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then nothing is inserted on its own: the pick goes the usual way and adds no space
        XCTAssertTrue(harness.inserter.insertedChunks.isEmpty)
        XCTAssertEqual(harness.inserter.replacements.map(\.text), ["go"])
    }

    func test_longerWordPicked_afterTheTypedWordWasOfferedBack_replacesTheLetters() throws {
        // #given "go" typed, offered back, with "going" further along the strip
        let harness = makeHarness(precedingText: "I want to go", dictionary: ["go", "going"])
        harness.note("I want to go")
        let slot = try XCTUnwrap(harness.panel.words.firstIndex(of: "going"), "the longer word should be listed")
        let optionDigits: [CGKeyCode] = [18, 19, 20, 21, 23]

        // #when that word is picked with its Option chord
        _ = harness.controller.observe(Self.key(optionDigits[slot], flags: .maskAlternate))
        let fence = expectation(description: "modifier release")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { fence.fulfill() }
        wait(for: [fence], timeout: 1)

        // #then the typed letters are replaced by the longer word
        XCTAssertEqual(harness.inserter.insertedChunks, ["ing "])
    }

    func test_inACodeEditor_tabIndents() {
        let harness = makeHarness(precedingText: "I want ")
        harness.focus.bundleIdentifier = "com.microsoft.VSCode"
        harness.focus.setPrecedingText("I want ")
        harness.note("I want ")

        XCTAssertFalse(harness.controller.observe(Self.key(48)))
        XCTAssertNil(harness.panel.selectedIndex)
    }

    func test_punctuationRightAfterAPick_goesBeforeThePickedSpace() {
        // #given "to " was just picked
        let harness = makeHarness(precedingText: "I want ")
        harness.note("I want ")
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        harness.focus.setPrecedingText("I want to ")

        // #when a period is typed
        let claimed = harness.controller.observe(CapturedInputEvent(kind: .textMutation, keyCode: 47, characters: ".", flags: []))
        let fence = expectation(description: "space moved")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { fence.fulfill() }
        wait(for: [fence], timeout: 1)

        // #then the space moves after the period
        XCTAssertTrue(claimed)
        XCTAssertEqual(harness.inserter.replacements.last?.deleteCount, 1)
        XCTAssertEqual(harness.inserter.replacements.last?.text, ". ")
    }

    func test_punctuationAfterAPick_withTheNextLetterAlreadyTyped_keepsThatLetter() {
        // #given "to " was just picked, and a period typed after it
        let harness = makeHarness(precedingText: "I want ")
        harness.note("I want ")
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        harness.focus.setPrecedingText("I want to ")
        _ = harness.controller.observe(CapturedInputEvent(kind: .textMutation, keyCode: 47, characters: ".", flags: []))

        // #when the writer types on before the period is in
        _ = harness.controller.observe(Self.typed("w"))
        harness.focus.setPrecedingText("I want to w")
        wait(0.2)

        // #then the space goes from in front of the letter, and the letter is typed again
        XCTAssertEqual(harness.inserter.replacements.last?.deleteCount, 2)
        XCTAssertEqual(harness.inserter.replacements.last?.text, ". w")
    }

    func test_punctuationAfterAPick_inAFieldThatGrewALine_isStillTyped() {
        // #given "to " was just picked, and a period typed after it
        let harness = makeHarness(precedingText: "I want ")
        harness.note("I want ")
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        harness.focus.setPrecedingText("I want to ")
        let claimed = harness.controller.observe(CapturedInputEvent(kind: .textMutation, keyCode: 47, characters: ".", flags: []))

        // #when the picked word wrapped and the message box grew, which gives the same field a
        // new number before the mark is typed
        harness.focus.publish(precedingText: "I want to ", focusChangeSequence: 2, sameElement: true)
        let fence = expectation(description: "space moved")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { fence.fulfill() }
        wait(for: [fence], timeout: 1)

        // #then the period, already taken from the app, is typed all the same
        XCTAssertTrue(claimed)
        XCTAssertEqual(harness.inserter.replacements.last?.text, ". ")
    }

    func test_punctuationAfterAPick_whenFocusMovedToAnotherField_isNotTypedThere() {
        // #given "to " was just picked, and a period typed after it
        let harness = makeHarness(precedingText: "I want ")
        harness.note("I want ")
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        harness.focus.setPrecedingText("I want to ")
        _ = harness.controller.observe(CapturedInputEvent(kind: .textMutation, keyCode: 47, characters: ".", flags: []))
        let typedBefore = harness.inserter.replacements.count + harness.inserter.insertedChunks.count

        // #when the writer clicks into another field before the mark is typed
        harness.focus.publish(precedingText: "", focusChangeSequence: 2)
        let fence = expectation(description: "mark dropped")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { fence.fulfill() }
        wait(for: [fence], timeout: 1)

        // #then nothing is typed into that field
        XCTAssertEqual(harness.inserter.replacements.count + harness.inserter.insertedChunks.count, typedBefore,
                       "\(harness.inserter.replacements) \(harness.inserter.insertedChunks)")
    }

    func test_punctuationAfterAPick_whenTheWriterClickedSince_isNotTyped() {
        // #given "to " was just picked, a period typed after it, and a field whose next read
        // will still be the old one (the tracker rests after a slow read)
        let harness = makeHarness(precedingText: "I want ")
        harness.note("I want ")
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        harness.focus.setPrecedingText("I want to ")
        _ = harness.controller.observe(CapturedInputEvent(kind: .textMutation, keyCode: 47, characters: ".", flags: []))
        let typedBefore = harness.inserter.replacements.count + harness.inserter.insertedChunks.count

        // #when the writer clicks somewhere before the mark is typed
        harness.controller.notePointerDown()
        let fence = expectation(description: "mark dropped")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { fence.fulfill() }
        wait(for: [fence], timeout: 1)

        // #then nothing is typed where the click put the caret
        XCTAssertEqual(harness.inserter.replacements.count + harness.inserter.insertedChunks.count, typedBefore)
    }

    func test_secondClosingMarkAfterAPick_goesAgainstTheFirst() {
        // #given "to " picked inside parentheses and closed, which leaves `to) `
        let harness = makeHarness(precedingText: "(I want ")
        harness.note("(I want ")
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        harness.focus.setPrecedingText("(I want to ")
        _ = harness.controller.observe(CapturedInputEvent(kind: .textMutation, keyCode: 29, characters: ")", flags: .maskShift))
        let first = expectation(description: "bracket moved")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { first.fulfill() }
        wait(for: [first], timeout: 1)
        harness.focus.setPrecedingText("(I want to) ")

        // #when the sentence is ended right after it
        let claimed = harness.controller.observe(CapturedInputEvent(kind: .textMutation, keyCode: 47, characters: ".", flags: []))
        let second = expectation(description: "period moved")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { second.fulfill() }
        wait(for: [second], timeout: 1)

        // #then the period stands against the bracket, not behind the space
        XCTAssertTrue(claimed)
        XCTAssertEqual(harness.inserter.replacements.suffix(2).map(\.text), [") ", ". "])
    }

    func test_spaceAfterAMarkMovedAgainstAPick_isSwallowed_once() {
        // #given "to " was picked and a period moved against it, which types `. `
        let harness = makeHarness(precedingText: "I want ")
        harness.note("I want ")
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        harness.focus.setPrecedingText("I want to ")
        _ = harness.controller.observe(CapturedInputEvent(kind: .textMutation, keyCode: 47, characters: ".", flags: []))
        let fence = expectation(description: "space moved")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { fence.fulfill() }
        wait(for: [fence], timeout: 1)
        harness.focus.setPrecedingText("I want to. ")

        // #when Space is pressed twice, the first from the habit of a space after a period
        let space = CapturedInputEvent(kind: .textMutation, keyCode: 49, characters: " ", flags: [])
        let taken = [harness.controller.observe(space), harness.controller.observe(space)]

        // #then the first would be a second space and is kept from the app; the next is typed
        XCTAssertEqual(taken, [true, false])
    }

    func test_spaceRightBehindAMark_beforeTheMarkIsMoved_losesNeither() {
        // #given "to " was just picked
        let harness = makeHarness(precedingText: "I want ")
        harness.note("I want ")
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        harness.focus.setPrecedingText("I want to ")

        // #when a comma and a Space follow within a few milliseconds
        let comma = CapturedInputEvent(kind: .textMutation, keyCode: 43, characters: ",", flags: [])
        let space = CapturedInputEvent(kind: .textMutation, keyCode: 49, characters: " ", flags: [])
        let taken = [harness.controller.observe(comma), harness.controller.observe(space)]
        wait(0.2)

        // #then both are kept from the app, and the comma takes the place of the pick's space
        XCTAssertEqual(taken, [true, true])
        XCTAssertEqual(harness.inserter.replacements.last?.text, ", ")
        XCTAssertEqual(harness.inserter.replacements.last?.deleteCount, 1)
    }

    func test_closingBracketRightAfterAPick_goesBeforeThePickedSpace() {
        // #given "to " was just picked inside parentheses
        let harness = makeHarness(precedingText: "(I want ")
        harness.note("(I want ")
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        harness.focus.setPrecedingText("(I want to ")

        // #when the parenthesis is closed
        let claimed = harness.controller.observe(
            CapturedInputEvent(kind: .textMutation, keyCode: 29, characters: ")", flags: .maskShift)
        )
        let fence = expectation(description: "space moved")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { fence.fulfill() }
        wait(for: [fence], timeout: 1)

        // #then the bracket stands against the word and the space follows it
        XCTAssertTrue(claimed)
        XCTAssertEqual(harness.inserter.replacements.last?.text, ") ")
    }

    func test_pickThatLeftATypedLetterInFront_isTypedAgain() {
        // #given `GE` picked as `Get` (letters in another case: the pick that still deletes), in an app that did not act on the pick's Backspace
        let harness = makeHarness(precedingText: "I want to GE")
        harness.note("I want to GE")
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        harness.focus.setPrecedingText("I want to GGet ")

        // #when the field is read after the pick
        harness.note("I want to GGet ")

        // #then the leftover letter and the word are deleted and the word is typed once more
        XCTAssertEqual(harness.inserter.edits, 2)
        XCTAssertEqual(harness.inserter.replacements.last?.deleteCount, 5)
        XCTAssertEqual(harness.inserter.replacements.last?.text, "Get ")
    }

    func test_secondPickBeforeAnyRead_doesNotDropTheCheckOfTheFirst() throws {
        // #given `gE` picked as `get` (letters in another case: the pick that still deletes) in an app that did not act on the Backspace, and the next
        // word picked from the strip that followed before the field was read once
        let harness = makeHarness(precedingText: "I want to gE")
        harness.note("I want to gE")
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        let second = try XCTUnwrap(harness.inserter.insertedChunks.last, "the second Tab typed no word")

        // #when the field is read, with the letter still in front of the first word
        harness.focus.setPrecedingText("I want to gget " + second)
        harness.note("I want to gget " + second)

        // #then the letter, both words and nothing else are deleted, and both are typed again
        XCTAssertEqual(harness.inserter.replacements.count, 2)
        XCTAssertEqual(harness.inserter.replacements.last?.deleteCount, 5 + second.count)
        XCTAssertEqual(harness.inserter.replacements.last?.text, "get " + second)
    }

    func test_thirdPickBeforeAnyRead_doesNotDropTheCheckOfTheFirst() throws {
        // #given `gE` picked as `get` (letters in another case: the pick that still deletes) in an app that did not act on the Backspace, and two more
        // words picked from the strips that followed before the field was read once
        let harness = makeHarness(precedingText: "I want to gE")
        harness.note("I want to gE")
        for _ in 0..<3 {
            _ = harness.controller.observe(Self.key(48))
            flushMainQueue()
        }
        try XCTSkipUnless(harness.inserter.insertedChunks.count == 2, "the strips after the pick offered no two words to chain")
        let later = harness.inserter.insertedChunks.joined()

        // #when the field is read, with the letter still in front of the first word
        harness.focus.setPrecedingText("I want to gget " + later)
        harness.note("I want to gget " + later)

        // #then the first pick is still checked: the letter and all three words are deleted,
        // and the words are typed again
        XCTAssertEqual(harness.inserter.replacements.count, 2)
        XCTAssertEqual(harness.inserter.replacements.last?.deleteCount, 5 + later.count)
        XCTAssertEqual(harness.inserter.replacements.last?.text, "get " + later)
    }

    func test_pickThatLanded_isNotTypedAgain() {
        // #given `g` picked as `go` and the field showing it
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        harness.focus.setPrecedingText("I want to go ")

        // #when the field is read after the pick
        harness.note("I want to go ")

        // #then nothing more is typed
        XCTAssertEqual(harness.inserter.edits, 1)
    }

    func test_keyAfterAPick_doesNotEndTheCheckForLeftoverLetters() {
        // #given `GE` picked as `Get`, a pick the app botched (it lost a Backspace), and the writer already typing on
        let harness = makeHarness(precedingText: "I want to GE")
        harness.note("I want to GE")
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        _ = harness.controller.observe(CapturedInputEvent(kind: .textMutation, keyCode: 0, characters: "a", flags: []))

        // #when the field is read before it shows the writer's letter
        harness.focus.setPrecedingText("I want to GGet ")
        harness.note("I want to GGet ")

        // #then nothing is typed yet: the next read is the one to judge
        XCTAssertEqual(harness.inserter.edits, 1)

        // #when the field shows the letter too
        harness.focus.setPrecedingText("I want to GGet a")
        harness.note("I want to GGet a")

        // #then the leftover, the word and the letter are deleted, and the word and the letter typed again
        XCTAssertEqual(harness.inserter.edits, 2)
        XCTAssertEqual(harness.inserter.replacements.last?.deleteCount, 6)
        XCTAssertEqual(harness.inserter.replacements.last?.text, "Get a")
    }

    func test_spaceRightAfterAPick_isSwallowed() {
        let harness = makeHarness(precedingText: "I want ")
        harness.note("I want ")
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        XCTAssertTrue(harness.controller.observe(CapturedInputEvent(kind: .textMutation, keyCode: 49, characters: " ", flags: [])))
        XCTAssertEqual(harness.controller.decideCaptureKey(InputMonitorKeyEvent(keyCode: 49)), .consume)
    }

    func test_punctuationAfterOtherTyping_isLeftAlone() {
        let harness = makeHarness(precedingText: "I want ")
        harness.note("I want ")
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        _ = harness.controller.observe(CapturedInputEvent(kind: .textMutation, keyCode: 17, characters: "t", flags: []))

        XCTAssertFalse(harness.controller.observe(CapturedInputEvent(kind: .textMutation, keyCode: 47, characters: ".", flags: [])))
    }

    func test_returnAlwaysReachesTheApp() {
        let harness = makeHarness(precedingText: "I want ")
        harness.note("I want ")

        XCTAssertFalse(harness.controller.observe(Self.key(36)))
        XCTAssertEqual(harness.controller.decideCaptureKey(InputMonitorKeyEvent(keyCode: 36)), .notHandled)
        XCTAssertTrue(harness.inserter.insertedChunks.isEmpty)
    }

    func test_shiftTabIsNotClaimed() {
        let harness = makeHarness(precedingText: "I want ")
        harness.note("I want ")

        XCTAssertFalse(harness.controller.observe(Self.key(48, flags: .maskShift)))
        XCTAssertEqual(harness.controller.decideCaptureKey(InputMonitorKeyEvent(keyCode: 48)), .notHandled)
    }

    func test_optionDigit_picksThatSlotAndReplacesThePrefix() {
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")

        XCTAssertTrue(harness.controller.observe(Self.key(19, flags: .maskAlternate)))
        flushMainQueue()

        XCTAssertEqual(harness.inserter.insertedChunks.first, "et ")
    }

    func test_escapeHidesUntilTheNextWord() {
        let harness = makeHarness(precedingText: "I want ")
        harness.note("I want ")

        XCTAssertFalse(harness.controller.observe(Self.key(53)))
        XCTAssertTrue(harness.panel.isHidden)
        harness.note("I want t")
        XCTAssertTrue(harness.panel.isHidden, "Still the same word, so the strip stays away")

        _ = harness.controller.observe(CapturedInputEvent(kind: .textMutation, keyCode: 49, characters: " ", flags: []))
        harness.note("I want to ")
        XCTAssertFalse(harness.panel.isHidden)
    }

    func test_typedLetter_updatesTheStripBeforeTheHostPublishes() {
        // #given a strip after "I want to "
        let harness = makeHarness(precedingText: "I want to ")
        harness.note("I want to ")

        // #when "g" is typed and the field has not been re-read yet
        _ = harness.controller.observe(CapturedInputEvent(kind: .textMutation, keyCode: 5, characters: "g", flags: []))

        // #then the strip already completes "g"
        XCTAssertEqual(harness.panel.words.first, "go")
        XCTAssertFalse(harness.panel.words.contains("be"))
    }

    func test_typedLetter_leavesTheStripAlone_whenTheSpellingGateOwnsTheWord() {
        // #given a strip after "I want to ", and a spelling fix already decided for the next key
        let harness = makeHarness(precedingText: "I want to ", isSpellingPending: { true })
        harness.note("I want to ")
        let before = harness.panel.words

        // #when a letter is typed
        _ = harness.controller.observe(CapturedInputEvent(kind: .textMutation, keyCode: 5, characters: "g", flags: []))

        // #then the strip is not redrawn for a word the gate is about to take over
        XCTAssertEqual(harness.panel.words, before)
    }

    // MARK: - Drawn from the keys

    func test_everyKeyBeforeARead_isFollowed() {
        // #given a strip after "I ", and a host that publishes nothing while the writer types on
        let harness = makeHarness(precedingText: "I ")
        harness.note("I ")

        // #when a whole word and its space are typed without one read of the field
        for character in "want " { _ = harness.controller.observe(Self.typed(String(character), keyCode: character == " " ? 49 : 0)) }

        // #then the strip is the one for the text those keys leave, not for the text last read
        XCTAssertFalse(harness.panel.isHidden)
        XCTAssertEqual(harness.panel.words.first, "to")
        XCTAssertTrue(harness.panel.words.contains("it"), "after `want`, not after `I`: \(harness.panel.words)")
    }

    func test_slashTypedAfterAWord_predictsTheNextWord_notTheWordBeforeIt() {
        // #given the strip completing the last word of "I want t"
        let harness = makeHarness(precedingText: "I want t")
        harness.note("I want t")
        XCTAssertEqual(harness.panel.words, ["to", "the"])

        // #when the word is finished and a slash typed, before the field is read again
        _ = harness.controller.observe(Self.typed("o"))
        _ = harness.controller.observe(Self.typed("/"))

        // #then the strip offers what follows "want to", and no longer completes the word before
        XCTAssertFalse(harness.panel.isHidden)
        XCTAssertEqual(Array(harness.panel.words.prefix(3)), ["go", "be", "get"])
    }

    func test_hyphenTypedAfterAWord_predictsTheNextWord_notTheWordBeforeIt() {
        let harness = makeHarness(precedingText: "I want t")
        harness.note("I want t")

        _ = harness.controller.observe(Self.typed("o"))
        _ = harness.controller.observe(Self.typed("-"))

        XCTAssertFalse(harness.panel.isHidden)
        XCTAssertEqual(Array(harness.panel.words.prefix(3)), ["go", "be", "get"])
    }

    func test_keyThatLeavesNothingToComplete_takesTheStripDown() {
        // #given the strip completing "t"
        let harness = makeHarness(precedingText: "I want t")
        harness.note("I want t")
        XCTAssertFalse(harness.panel.isHidden)

        // #when a comma is typed against the letter: no word is completed after a comma
        _ = harness.controller.observe(Self.typed(",", keyCode: 43))

        // #then the completions of the word before it do not stay up
        XCTAssertTrue(harness.panel.isHidden)
        XCTAssertFalse(harness.controller.isCapturing)
    }

    func test_keyAfterAStripWentDown_bringsItBackWithoutARead() {
        // #given no strip: nothing completes "to" in this table
        let harness = makeHarness(precedingText: "I want to")
        harness.note("I want to")
        XCTAssertTrue(harness.panel.isHidden)

        // #when Space is typed
        _ = harness.controller.observe(Self.typed(" ", keyCode: 49))

        // #then the next word is offered at once
        XCTAssertFalse(harness.panel.isHidden)
        XCTAssertEqual(harness.panel.words.first, "go")
    }

    func test_readThatConfirmsTheStripDrawnFromTheKey_doesNotDrawItAgain() {
        // #given a strip drawn from the key "g"
        let harness = makeHarness(precedingText: "I want to ")
        harness.note("I want to ")
        _ = harness.controller.observe(Self.typed("g"))
        let drawn = harness.panel.timesShown

        // #when the field is read and holds exactly that text
        harness.focus.setPrecedingText("I want to g")
        harness.note("I want to g")

        // #then nothing is drawn again, and Tab picks without the strip being thrown away
        XCTAssertEqual(harness.panel.timesShown, drawn)
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        XCTAssertEqual(harness.inserter.insertedChunks.first, "o ")
    }

    func test_readOfAnEarlierStateOfTheBurst_doesNotPutTheStripBack() {
        // #given a word and its space typed in one go; the strip is the one for the text they leave
        let harness = makeHarness(precedingText: "I ")
        harness.note("I ")
        for character in "want " { _ = harness.controller.observe(Self.typed(String(character), keyCode: character == " " ? 49 : 0)) }
        let afterTheKeys = harness.panel.words

        // #when a slow host's publish of the first letters arrives as if it were the text now
        XCTAssertTrue(harness.controller.isBehindTheKeys("I wa"))
        harness.note("I wa")

        // #then the strip is not taken back to the middle of the finished word
        XCTAssertEqual(harness.panel.words, afterTheKeys)
        XCTAssertFalse(harness.panel.isHidden)
    }

    func test_fieldAheadOfAKeyNotYetSeen_isRecognizedThroughABurst() {
        // #given `we` typed in one go after a read of an empty field, with no read in between
        let harness = makeHarness(precedingText: "")
        harness.note("")
        for character in "we" { _ = harness.controller.observe(Self.typed(String(character))) }

        // #then a field that already reads `we ` when the space key arrives shows that key
        XCTAssertEqual(harness.controller.alreadyShows(typed: " ", in: "we "), true)
    }

    func test_fieldStillBeforeTheKey_doesNotShowIt() {
        let harness = makeHarness(precedingText: "")
        harness.note("")
        for character in "we" { _ = harness.controller.observe(Self.typed(String(character))) }

        XCTAssertEqual(harness.controller.alreadyShows(typed: " ", in: "we"), false)
    }

    func test_textAfterKeys_isTheLastReadWithEveryKeySince_whileTheFieldIsOnlyBehind() {
        // #given three letters typed since a read, and a field that still shows the read
        let harness = makeHarness(precedingText: "I saw ")
        harness.note("I saw ")
        for character in "teh" { _ = harness.controller.observe(Self.typed(String(character))) }

        // #then the keys vouch for the text a space would leave
        XCTAssertEqual(harness.controller.textAfterKeys(typing: " "), "I saw teh ")
    }

    func test_textAfterKeys_isNotVouchedFor_whenTheFieldHoldsOtherText() {
        // #given the same keys, and a field that now reads something they did not leave
        let harness = makeHarness(precedingText: "I saw ")
        harness.note("I saw ")
        for character in "teh" { _ = harness.controller.observe(Self.typed(String(character))) }
        harness.focus.setPrecedingText("I saw the cat")

        XCTAssertNil(harness.controller.textAfterKeys(typing: " "))
    }

    func test_afterAFixIsNoted_theWordFromBeforeItIsTheFieldBeingBehind() {
        // #given `teh ` typed and fixed from the keys
        let harness = makeHarness(precedingText: "I saw ")
        harness.note("I saw ")
        for character in "teh " { _ = harness.controller.observe(Self.typed(String(character), keyCode: character == " " ? 49 : 0)) }
        harness.controller.noteFixTyped("the ", replacing: "teh ", after: "I saw ")

        // #then a late report of the unfixed word is an earlier state, not new text
        XCTAssertTrue(harness.controller.isBehindTheKeys("I saw teh "))
        XCTAssertFalse(harness.controller.isBehindTheKeys("I saw the "))
    }

    func test_fixWhoseCheckOutlivesItsTime_isGivenUpEvenWhileReadsShowTheWordBeforeIt() {
        // #given `teh ` fixed to `the ` from the keys, and a field that goes on showing `teh `
        let harness = makeHarness(precedingText: "I saw ")
        harness.note("I saw ")
        var notes: [TrainingNote] = []
        harness.controller.onNote = { notes.append($0) }
        for character in "teh " { _ = harness.controller.observe(Self.typed(String(character), keyCode: character == " " ? 49 : 0)) }
        harness.controller.noteFixTyped("the ", replacing: "teh ", after: "I saw ")
        RunLoop.main.run(until: Date().addingTimeInterval(3.1))

        // #when another read shows the word from before the fix
        harness.focus.setPrecedingText("I saw teh ")
        harness.note("I saw teh ")

        // #then the check is over: an open one kept the keys from catching up with the field
        XCTAssertEqual(notes.filter { $0.kind == "edit" }.map(\.how), ["unverified"])
    }

    func test_barPickTheAppNeverApplied_isNoticedAndTheKeysGoBackToTheField() {
        // #given the bar typed `the ` over `teh ` and the field still shows `teh ` well after
        let harness = makeHarness(precedingText: "I saw teh ")
        harness.note("I saw teh ")
        var notes: [TrainingNote] = []
        harness.controller.onNote = { notes.append($0) }
        let edit = PickLeftover.Pick(stem: "I saw ", prefix: "teh ", typed: "the ")
        harness.controller.notePickTyped(expectedText: "I saw the ", addedSpace: false, edit: edit)
        RunLoop.main.run(until: Date().addingTimeInterval(1.3))

        // #when the field is read
        harness.note("I saw teh ")

        // #then the pick is recorded as not landed, and the keys follow the field again
        XCTAssertEqual(notes.filter { $0.kind == "edit" }.map(\.how), ["notLanded"])
    }

    func test_barPickTheAppNeverApplied_leavesTheKeysOnTheFieldsText() {
        // #given the same bar pick, never applied
        let harness = makeHarness(precedingText: "I saw teh ")
        harness.note("I saw teh ")
        let edit = PickLeftover.Pick(stem: "I saw ", prefix: "teh ", typed: "the ")
        harness.controller.notePickTyped(expectedText: "I saw the ", addedSpace: false, edit: edit)
        RunLoop.main.run(until: Date().addingTimeInterval(1.3))

        // #when the field is read
        harness.note("I saw teh ")

        // #then the next strip and pick start from what the field holds, not from the fix
        XCTAssertEqual(harness.controller.textAfterKeys(typing: ""), "I saw teh ")
    }

    func test_barPickThatLanded_isRecordedAsLanded() {
        // #given the bar typed `the ` over `teh `
        let harness = makeHarness(precedingText: "I saw teh ")
        harness.note("I saw teh ")
        var notes: [TrainingNote] = []
        harness.controller.onNote = { notes.append($0) }
        let edit = PickLeftover.Pick(stem: "I saw ", prefix: "teh ", typed: "the ")
        harness.controller.notePickTyped(expectedText: "I saw the ", addedSpace: false, edit: edit)

        // #when the field shows it
        harness.focus.setPrecedingText("I saw the ")
        harness.note("I saw the ")

        // #then the record says it landed
        XCTAssertEqual(notes.filter { $0.kind == "edit" }.map(\.how), ["landed"])
    }

    func test_afterAFixIsNoted_theNextWordsStripIsDrawnAtOnce() {
        // #given `ot ` typed after `I want ` and fixed to `to ` from the keys
        let harness = makeHarness(precedingText: "I want ")
        harness.note("I want ")
        for character in "ot " { _ = harness.controller.observe(Self.typed(String(character), keyCode: character == " " ? 49 : 0)) }
        harness.controller.hidePredictions(because: "a test asked")

        // #when the strip hears of the fix, with the field not read again yet
        harness.controller.noteFixTyped("to ", replacing: "ot ", after: "I want ")

        // #then the word after the fixed one is offered without waiting for that read
        XCTAssertFalse(harness.panel.isHidden)
        XCTAssertEqual(harness.panel.words.first, "go")
    }

    func test_onlyAnEarlierStateOfTheKeys_countsAsBehind() {
        // #given the keys `want ` typed after `I `
        let harness = makeHarness(precedingText: "I ")
        harness.note("I ")
        for character in "want " { _ = harness.controller.observe(Self.typed(String(character), keyCode: character == " " ? 49 : 0)) }

        // #then the text those keys leave is not behind, nor is text that differs elsewhere
        XCTAssertFalse(harness.controller.isBehindTheKeys("I want "))
        XCTAssertFalse(harness.controller.isBehindTheKeys("I went "))
        XCTAssertFalse(harness.controller.isBehindTheKeys("You wan"))
        XCTAssertFalse(harness.controller.isBehindTheKeys("I want to"), "more text than the keys typed is not an earlier state")
        XCTAssertTrue(harness.controller.isBehindTheKeys("I want"))
        XCTAssertTrue(harness.controller.isBehindTheKeys("I "))
    }

    func test_afterBackspaces_theTextBeforeThemIsBehind() {
        // #given two letters deleted since the last read
        let harness = makeHarness(precedingText: "I want to go")
        harness.note("I want to go")
        _ = harness.controller.observe(CapturedInputEvent(kind: .textMutation, keyCode: 51, characters: "", flags: []))
        _ = harness.controller.observe(CapturedInputEvent(kind: .textMutation, keyCode: 51, characters: "", flags: []))

        // #then a field that still shows them is behind, and one that shows neither is not
        XCTAssertTrue(harness.controller.isBehindTheKeys("I want to go"))
        XCTAssertTrue(harness.controller.isBehindTheKeys("I want to g"))
        XCTAssertFalse(harness.controller.isBehindTheKeys("I want to "))
    }

    func test_keyWhileAnotherPanelIsUp_drawsNoStripUnderIt() {
        // #given the spelling bar on screen and no strip
        var barIsUp = true
        let harness = makeHarness(precedingText: "I want to", isAnotherPanelUp: { barIsUp })
        harness.note("I want to")

        // #when Space is typed
        _ = harness.controller.observe(Self.typed(" ", keyCode: 49))

        // #then no strip is drawn under the bar
        XCTAssertTrue(harness.panel.isHidden)

        // #when the bar is gone and the field is read
        barIsUp = false
        harness.focus.setPrecedingText("I want to ")
        harness.note("I want to ")

        // #then the strip is there
        XCTAssertEqual(harness.panel.words.first, "go")
    }

    // MARK: - Left alone

    func test_leftAlone_theStripGoesAway_andStaysAwayUntilAKey() {
        // #given a strip, and a writer who typed a moment ago
        let idle = InlinePanelIdleTimer(seconds: 0.05)
        let harness = makeHarness(precedingText: "I want ", idle: idle)
        harness.controller.tabGraceAfterIdleSeconds = 0.05
        idle.noteActivity()
        harness.note("I want ")
        XCTAssertFalse(harness.panel.isHidden)

        // #when no key follows for longer than the idle time and the moment Tab is still good for
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))

        // #then the strip is gone
        XCTAssertTrue(harness.panel.isHidden)
        XCTAssertFalse(harness.controller.isCapturing)

        // #when the same text is noted again without a key, as a redraw from elsewhere would
        harness.note("I want ")

        // #then it stays gone
        XCTAssertTrue(harness.panel.isHidden)

        // #when the writer types again
        idle.noteActivity()
        _ = harness.controller.observe(Self.typed("t"))

        // #then the strip is back, for the word being typed
        XCTAssertFalse(harness.panel.isHidden)
        XCTAssertEqual(harness.panel.words, ["to", "the"])
    }

    func test_tabJustAfterTheStripWasLeftAlone_stillTypesTheWord() {
        // #given a strip the idle timer has just taken from the screen
        let idle = InlinePanelIdleTimer(seconds: 0.05)
        let harness = makeHarness(precedingText: "I want to g", idle: idle)
        idle.noteActivity()
        harness.note("I want to g")
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertTrue(harness.panel.isHidden)

        // #then the tap that keeps Tab from the app is still wanted
        XCTAssertTrue(harness.controller.isCapturing)

        // #when the writer, who had been reading the words, presses Tab
        let taken = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then Tab is the strip's and the word the ring was on is typed
        XCTAssertTrue(taken)
        XCTAssertEqual(harness.inserter.insertedChunks, ["o "])
    }

    func test_tabJustAfterTheStripWasLeftAlone_stillTypesTheWord_whenTheFieldGotANewNumber() {
        // #given a strip the idle timer has just taken from the screen
        let idle = InlinePanelIdleTimer(seconds: 0.05)
        let harness = makeHarness(precedingText: "I want to g", idle: idle)
        idle.noteActivity()
        harness.note("I want to g")
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertTrue(harness.panel.isHidden)

        // #when the same field is given a new number (its frame changed) and Tab is pressed
        harness.focus.publish(precedingText: "I want to g", focusChangeSequence: 2, sameElement: true)
        harness.controller.noteTypedText("I want to g", caretRect: .zero, focusChangeSequence: 2)
        let taken = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then the word the ring was on is still typed
        XCTAssertTrue(taken)
        XCTAssertEqual(harness.inserter.insertedChunks, ["o "])
    }

    func test_optionDigitJustAfterTheStripWasLeftAlone_typesThatWord_notASymbol() {
        // #given a strip the idle timer has just taken from the screen
        let idle = InlinePanelIdleTimer(seconds: 0.05)
        let harness = makeHarness(precedingText: "I want to ", idle: idle)
        idle.noteActivity()
        harness.note("I want to ")
        let second = harness.panel.words[1]
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertTrue(harness.panel.isHidden)

        // #when Option+2 is pressed for the second word
        let taken = harness.controller.observe(Self.key(19, flags: .maskAlternate))
        flushMainQueue()

        // #then the key is the strip's and the second word is typed
        XCTAssertTrue(taken)
        XCTAssertEqual(harness.inserter.insertedChunks.last ?? harness.inserter.replacements.last?.text, second + " ")
    }

    func test_letterAfterTheStripWasLeftAlone_endsTheMomentForTab() {
        // #given the same strip, just taken from the screen
        let idle = InlinePanelIdleTimer(seconds: 0.05)
        let harness = makeHarness(precedingText: "I want to g", idle: idle)
        idle.noteActivity()
        harness.note("I want to g")
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))

        // #when the writer types a mark that starts no word, and then Tab
        _ = harness.controller.observe(Self.typed(","))
        let taken = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then Tab is the app's and nothing is typed
        XCTAssertFalse(taken)
        XCTAssertTrue(harness.typedNothing)
    }

    func test_tabSoonAfterTheStripWent_isRecordedWithTheReason() {
        // #given a strip another part of the app took down
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        var notes: [TrainingNote] = []
        harness.controller.onNote = { notes.append($0) }
        harness.controller.hidePredictions(because: "a test asked")

        // #when Tab is pressed a moment later
        let taken = harness.controller.observe(Self.key(48))

        // #then it goes to the app, and the record says which word the ring was on and why it went
        XCTAssertFalse(taken)
        XCTAssertEqual(notes.map(\.kind), ["tabPassed"])
        XCTAssertEqual(notes.first?.word, "go")
        XCTAssertEqual(notes.first?.how, "a test asked")
        // And where in the sentence, so the note can be put with its sentence.
        XCTAssertEqual(notes.first?.before, "I want to")
    }

    /// The writer's note: in the "what went wrong" box, no word came up, and on screen Tab then
    /// typed nothing there. That box reports itself as one line, but in Cotabby's own card Tab
    /// moves to nothing the writer wants while typing.
    func test_tabInCotabbysOwnOneLineBox_typesTheRingedWord() throws {
        // #given a strip in a one-line box of Cotabby's own
        let harness = makeHarness(precedingText: "I want to g")
        harness.focus.role = "AXTextField"
        harness.focus.bundleIdentifier = try XCTUnwrap(Bundle.main.bundleIdentifier)
        harness.focus.setPrecedingText("I want to g")
        harness.note("I want to g")
        let ringed = try XCTUnwrap(harness.panel.selectedIndex.map { harness.panel.words[$0] })

        // #when Tab is pressed
        let taken = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then Tab is taken and types the ringed word
        XCTAssertTrue(taken)
        XCTAssertEqual(harness.inserter.insertedChunks, [String(ringed.dropFirst("g".count)) + " "])
    }

    func test_tabWithAStripUpInAOneLineField_isRecordedAsNoRing() {
        // #given a strip drawn in a one-line field, where Tab is the field's own and no ring is drawn
        let harness = makeHarness(precedingText: "I want to g")
        harness.focus.role = "AXTextField"
        harness.focus.setPrecedingText("I want to g")
        harness.note("I want to g")
        var notes: [TrainingNote] = []
        harness.controller.onNote = { notes.append($0) }

        // #when Tab is pressed
        let taken = harness.controller.observe(Self.key(48))

        // #then it goes to the app, and the record says a word was on screen and why Tab was not its key
        XCTAssertFalse(taken)
        XCTAssertEqual(notes.map(\.how), ["noRing"])
        XCTAssertEqual(notes.first?.what, "singleLine")
        XCTAssertEqual(notes.first?.word, "go")
    }

    func test_tabWhileTheStripWaitsForTheLanguageModel_isRecordedAsHeld_notAsTheStripBefore() {
        // #given a strip another part of the app took down, and then one held for a model that never answers
        var isHeld = false
        let harness = makeHarness(precedingText: "I want to g", isLanguageModelPending: { _ in isHeld })
        harness.note("I want to g")
        harness.controller.hidePredictions(because: "a test asked")
        var notes: [TrainingNote] = []
        harness.controller.onNote = { notes.append($0) }
        isHeld = true
        harness.focus.setPrecedingText("I want to ge")
        harness.note("I want to ge")
        XCTAssertTrue(harness.panel.isHidden)

        // #when Tab is pressed during the wait
        _ = harness.controller.observe(Self.key(48))

        // #then the record names the held strip, with the word it would have shown
        XCTAssertEqual(notes.map(\.how), ["heldForModel"])
        XCTAssertEqual(notes.first?.before, "I want to")
    }

    func test_tapSwitchedOffByTheSystem_makesTheNextTabReadTheFieldFirst() {
        // #given a strip for `g`, and keys the app got while the tap was off: the field moved on
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        harness.focus.setPrecedingText("I want to be")
        harness.controller.noteKeysMayHaveGoneUnheard()
        XCTAssertFalse(harness.panel.isHidden)

        // #when Tab is pressed on the strip that still looks current
        _ = harness.controller.observe(Self.key(48))
        wait(0.3)

        // #then the word for the old letters is not typed over what the field holds
        XCTAssertTrue(harness.typedNothing)
    }

    func test_tapSwitchedOffByTheSystem_withTheFieldAsTheStripWasDrawnFor_tabTypesTheWord() {
        // #given a strip for `g`, and a tap the system switched off with nothing typed since
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        harness.controller.noteKeysMayHaveGoneUnheard()

        // #when Tab is pressed before the field has been quiet long enough to be trusted
        _ = harness.controller.observe(Self.key(48))
        wait(0.2)

        // #then the pick's second look finds the same text and the word is typed, whole: a
        // letter that went unheard would then be left in front of it, where it can be found
        XCTAssertEqual(harness.inserter.replacements.map(\.text), ["go "])
        XCTAssertEqual(harness.inserter.replacements.first?.deleteCount, 1)
        XCTAssertTrue(harness.inserter.insertedChunks.isEmpty)
    }

    func test_consumingTapSwitchedOff_leavesTheKeysAsTheyAre_andTabTypesOnlyTheRest() {
        // #given a strip for `g`, and the tap that takes keys (not the one that hears them) going off
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        harness.controller.noteTapSwitchedOff("accept")

        // #when Tab is pressed
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then no key went unheard: the pick types at once, and only the rest of the word
        XCTAssertEqual(harness.inserter.insertedChunks, ["o "])
    }

    func test_tapSwitchedOffByTheSystem_letterTypedRightAfterTab_doesNotLoseThePick() {
        // #given a strip for `g` and a tap the system switched off
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        harness.controller.noteKeysMayHaveGoneUnheard()

        // #when Tab is pressed and the next word is started 150 ms later
        XCTAssertTrue(harness.controller.observe(Self.key(48)))
        wait(0.15)
        _ = harness.controller.observe(Self.typed("t"))
        wait(0.3)

        // #then the picked word was typed before that letter arrived
        XCTAssertEqual(harness.inserter.replacements.first?.text, "go ")
    }

    func test_tapSwitchedOffByTheSystem_andALetterThatWentUnheard_isRepairedAfterThePick() {
        // #given a strip for `g`, a tap the system switched off, and a `g` typed meanwhile that
        // nobody heard and the app has not shown yet
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        harness.controller.noteKeysMayHaveGoneUnheard()
        _ = harness.controller.observe(Self.key(48))
        wait(0.2)
        XCTAssertEqual(harness.inserter.replacements.count, 1)

        // #when the field shows what the pick left: the letter nobody knew of, in front of the word
        harness.focus.setPrecedingText("I want to ggo ")
        harness.note("I want to ggo ")

        // #then it is taken out again
        XCTAssertEqual(harness.inserter.replacements.count, 2)
        XCTAssertEqual(harness.inserter.replacements.last?.text, "go ")
    }

    func test_outageNoticeAfterAPick_doesNotEndTheCheckForLeftoverLetters() {
        // #given `GE` picked as `Get`, and a tap that went off before the field was read
        let harness = makeHarness(precedingText: "I want to GE")
        harness.note("I want to GE")
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        let typed = harness.inserter.replacements.last?.text ?? ""
        harness.controller.noteKeysMayHaveGoneUnheard()

        // #when the field shows a letter the app's lost Backspace left in front of the word
        harness.focus.setPrecedingText("I want to G" + typed)
        harness.note("I want to G" + typed)

        // #then the pick is still checked and repaired
        XCTAssertEqual(harness.inserter.replacements.count, 2)
    }

    func test_keysKeepTheStripUpPastTheIdleTime() {
        // #given a strip and a short idle time
        let idle = InlinePanelIdleTimer(seconds: 0.15)
        let harness = makeHarness(precedingText: "I want ", idle: idle)
        idle.noteActivity()
        harness.note("I want ")

        // #when keys keep coming, each sooner than the idle time, for longer than it in all
        for _ in 0..<4 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.07))
            idle.noteActivity()
        }

        // #then the strip is still up
        XCTAssertFalse(harness.panel.isHidden)
    }

    // MARK: - The same field under a new number

    func test_fieldThatOnlyChangedItsFrame_keepsItsStrip_andAPickStillTypes() {
        // #given a strip in a message box
        let harness = makeHarness(precedingText: "I want ")
        harness.note("I want ")

        // #when the box grows a line: the same element, reported under a new number
        harness.focus.publish(precedingText: "I want ", focusChangeSequence: 2, sameElement: true)

        // #then the strip stays, and Tab types its first word
        XCTAssertFalse(harness.panel.isHidden)
        XCTAssertTrue(harness.controller.observe(Self.key(48)))
        flushMainQueue()
        XCTAssertEqual(harness.inserter.insertedChunks, ["to "])
    }

    func test_fieldThatOnlyChangedItsFrame_keepsTheTextTypedSoFar() {
        // #given a word begun, then the box grows a line
        let harness = makeHarness(precedingText: "I want ")
        harness.note("I want ")
        harness.focus.publish(precedingText: "I want ", focusChangeSequence: 2, sameElement: true)

        // #when the next letter is typed before the field is read again
        _ = harness.controller.observe(Self.typed("t"))

        // #then the strip follows the key, which it can only do if the text was not forgotten
        XCTAssertEqual(harness.panel.words, ["to", "the"])
    }

    func test_staleStrip_isRecomputedFromTheFieldOnTab() {
        // #given a strip for "I want " and a letter typed since
        let harness = makeHarness(precedingText: "I want ")
        harness.note("I want ")
        _ = harness.controller.observe(CapturedInputEvent(kind: .textMutation, keyCode: 17, characters: "t", flags: []))
        harness.focus.setPrecedingText("I want t")

        // #when Tab is pressed before the coordinator refreshed the strip
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then the pick completes the typed "t" instead of appending after it
        XCTAssertEqual(harness.inserter.insertedChunks.first, "o ")
    }

    // MARK: - Language model

    func test_languageModelAnswer_redrawsTheStripInItsOrder() {
        // #given the strip drawn from the table, before the language model has answered
        let answer = LanguageModelFixture.scores(textBefore: "I want to ", ["be": 0.6, "go": 0.2, "get": 0.05])
        var isReady = false
        let harness = makeHarness(precedingText: "I want to ", languageModel: { _ in isReady ? answer : nil })
        harness.note("I want to ")
        XCTAssertEqual(Array(harness.panel.words.prefix(2)), ["go", "be"])

        // #when the model's answer arrives
        isReady = true
        harness.controller.redrawWithLanguageModel()

        // #then the strip shows the model's order
        XCTAssertEqual(Array(harness.panel.words.prefix(3)), ["be", "go", "get"])
    }

    func test_languageModelAnswer_doesNotMoveWordsUnderAHighlightTheWriterMoved() {
        // #given the writer has stepped the highlight to the second word
        let answer = LanguageModelFixture.scores(textBefore: "I want to ", ["be": 0.6, "go": 0.2, "get": 0.05])
        var isReady = false
        let harness = makeHarness(precedingText: "I want to ", languageModel: { _ in isReady ? answer : nil })
        harness.note("I want to ")
        XCTAssertTrue(harness.controller.observe(Self.key(124)))
        XCTAssertEqual(harness.controller.decideCaptureKey(InputMonitorKeyEvent(keyCode: 124)), .consume)

        // #when the model's answer arrives
        isReady = true
        harness.controller.redrawWithLanguageModel()

        // #then the words stay where they were
        XCTAssertEqual(Array(harness.panel.words.prefix(2)), ["go", "be"])
    }

    func test_whileTheLanguageModelIsWorking_theStripWaitsForItsOrder() {
        // #given a model that is still working on its answer for this text
        let answer = LanguageModelFixture.scores(textBefore: "I want to ", ["be": 0.6, "go": 0.2, "get": 0.05])
        var isReady = false
        let harness = makeHarness(
            precedingText: "I want to ",
            languageModel: { _ in isReady ? answer : nil },
            isLanguageModelPending: { _ in !isReady }
        )

        // #when the text is noted
        harness.note("I want to ")

        // #then nothing is drawn yet: the table's order would only be replaced a moment later
        XCTAssertTrue(harness.panel.isHidden)

        // #when the answer arrives
        isReady = true
        harness.controller.redrawWithLanguageModel()

        // #then the strip appears once, in the model's order
        XCTAssertEqual(Array(harness.panel.words.prefix(3)), ["be", "go", "get"])
    }

    func test_languageModelTakingTooLong_showsTheTableOrderAfterTheWait() {
        // #given a model that never answers
        let harness = makeHarness(precedingText: "I want to ", isLanguageModelPending: { _ in true })

        // #when the text is noted and the wait runs out
        harness.note("I want to ")
        XCTAssertTrue(harness.panel.isHidden)
        RunLoop.main.run(until: Date().addingTimeInterval(0.12))

        // #then the table's list is shown after all
        XCTAssertEqual(Array(harness.panel.words.prefix(2)), ["go", "be"])
    }

    func test_languageModelAnswerThatLandsLongAfterTheTableOrderWasDrawn_isNotWhatATabPressedAtOnceTypes() {
        // #given a slow model: the wait ran out and the table's order has been on screen a while
        let answer = LanguageModelFixture.scores(textBefore: "I want to ", ["be": 0.6, "go": 0.2, "get": 0.05])
        var isReady = false
        let harness = makeHarness(
            precedingText: "I want to ",
            languageModel: { _ in isReady ? answer : nil },
            isLanguageModelPending: { _ in !isReady }
        )
        harness.note("I want to ")
        RunLoop.main.run(until: Date().addingTimeInterval(0.12))
        XCTAssertEqual(Array(harness.panel.words.prefix(2)), ["go", "be"])
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))

        // #when the model's answer changes the order, and Tab is pressed before anyone could have seen it
        isReady = true
        harness.controller.redrawWithLanguageModel()
        XCTAssertEqual(harness.panel.words.first, "be")
        XCTAssertTrue(harness.controller.observe(Self.key(48)))
        flushMainQueue()

        // #then Tab types the word the writer was reading
        XCTAssertEqual(harness.inserter.insertedChunks.first, "go ")
    }

    func test_languageModelAnswerThatLandedLate_isWhatTabTypes_onceItHasBeenSeen() {
        // #given the same late answer, on screen for half a second
        let answer = LanguageModelFixture.scores(textBefore: "I want to ", ["be": 0.6, "go": 0.2, "get": 0.05])
        var isReady = false
        let harness = makeHarness(
            precedingText: "I want to ",
            languageModel: { _ in isReady ? answer : nil },
            isLanguageModelPending: { _ in !isReady }
        )
        harness.note("I want to ")
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        isReady = true
        harness.controller.redrawWithLanguageModel()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))

        // #when Tab is pressed
        XCTAssertTrue(harness.controller.observe(Self.key(48)))
        flushMainQueue()

        // #then it types the word that stands first
        XCTAssertEqual(harness.inserter.insertedChunks.first, "be ")
    }

    func test_sentenceFinishedWhileTheWriterTypesOn_isNotLearnedUntilTheKeysRest() {
        // #given a finished sentence, learned 0.1 s after its full stop
        let sentence = "The rollout touched the scheduling service and the billing export"
        let harness = makeHarness(precedingText: sentence + ". ", learnDelay: 0.1)
        harness.note(sentence + ". ")

        // #when the next sentence is typed at five keys a second across that moment
        var text = sentence + ". "
        var learnedWhileTyping: [String] = []
        for letter in "and then we agreed ".map(String.init) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            _ = harness.controller.observe(Self.typed(letter))
            text += letter
            harness.focus.setPrecedingText(text)
            harness.note(text)
            learnedWhileTyping = harness.learned.values
        }

        // #then the work waits for the gap, not for the middle of a word
        XCTAssertEqual(learnedWhileTyping, [])
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        XCTAssertEqual(harness.learned.values, [sentence])
    }

    func test_lettersTypedInsideTheWaitForTheLanguageModel_doNotStartTheWaitOver() {
        // #given a model that never answers, and a strip held for it (the wait is 30 ms)
        let harness = makeHarness(precedingText: "I want to ", isLanguageModelPending: { _ in true })
        harness.note("I want to ")
        XCTAssertTrue(harness.panel.isHidden)

        // #when the writer types on inside the wait, and the wait runs out counted from the
        // first held key (it used to start again at the letter, 20 ms in)
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        _ = harness.controller.observe(Self.typed("g"))
        XCTAssertTrue(harness.panel.isHidden)
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))

        // #then the table's words for what is typed by now are on screen
        XCTAssertFalse(harness.panel.isHidden)
        XCTAssertEqual(harness.panel.words.first?.hasPrefix("g"), true)

        // #when the next letter of the same word is typed, the model still silent
        let drawsBefore = harness.panel.timesShown
        _ = harness.controller.observe(Self.typed("e"))

        // #then it is drawn at once: one wait per word, not one per letter
        XCTAssertEqual(harness.panel.timesShown, drawsBefore + 1)
        XCTAssertEqual(harness.panel.words.first?.hasPrefix("ge"), true)
    }

    func test_backspaceInsideAWordWhoseWaitHasRunOut_doesNotBringTheWaitBack() {
        // #given a model that never answers, and a word whose wait has run out: `ge` is on
        // screen in the table's order
        let harness = makeHarness(precedingText: "I want to ", isLanguageModelPending: { _ in true })
        harness.note("I want to ")
        _ = harness.controller.observe(Self.typed("g"))
        RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        _ = harness.controller.observe(Self.typed("e"))
        XCTAssertEqual(harness.panel.words.first?.hasPrefix("ge"), true)

        // #when a letter is deleted and another typed in its place
        var drawsBefore = harness.panel.timesShown
        _ = harness.controller.observe(Self.typed("\u{7F}", keyCode: 51))

        // #then each key is drawn at once, as for any letter of that word
        XCTAssertEqual(harness.panel.timesShown, drawsBefore + 1)
        drawsBefore = harness.panel.timesShown
        _ = harness.controller.observe(Self.typed("e"))
        XCTAssertEqual(harness.panel.timesShown, drawsBefore + 1)
        XCTAssertEqual(harness.panel.words.first?.hasPrefix("ge"), true)
    }

    func test_readOfTheSentLine_doesNotPullTheNewLinesStripBackToItsCaret() {
        // #given a field read as empty once (its caret is known), a line typed and sent
        let harness = makeHarness(precedingText: "", dictionary: ["wave"])
        harness.note("")
        harness.controller.noteFieldHasNoText()
        harness.focus.publish(precedingText: "I want to go", focusChangeSequence: 1, sameElement: true)
        harness.note("I want to go")
        _ = harness.controller.observe(Self.key(36))
        _ = harness.controller.observe(Self.typed("w"))
        XCTAssertFalse(harness.panel.isHidden)
        let drawsBefore = harness.panel.timesShown

        // #when the app, still behind, reports the sent line with the caret at its end
        harness.focus.publish(
            precedingText: "I want to go", focusChangeSequence: 1, sameElement: true,
            caretRect: CGRect(x: 400, y: 10, width: 2, height: 18)
        )

        // #then the strip stays where it was drawn
        XCTAssertEqual(harness.panel.timesShown, drawsBefore)
    }

    func test_languageModelNumbersChangingUnderAStripOnScreen_leaveItsOrderAlone() {
        // #given a strip on screen in the model's order
        var answer = LanguageModelFixture.scores(textBefore: "I want to ", ["be": 0.6, "go": 0.2, "get": 0.05])
        let harness = makeHarness(precedingText: "I want to ", languageModel: { _ in answer })
        harness.note("I want to ")
        XCTAssertEqual(harness.panel.words.first, "be")
        let drawsBefore = harness.panel.timesShown

        // #when the model's exact numbers land, which nobody is called back for, and the field
        // is read again with the same text
        answer = LanguageModelFixture.scores(textBefore: "I want to ", ["go": 0.6, "be": 0.2, "get": 0.05])
        harness.note("I want to ")

        // #then the words the writer is looking at have not moved
        XCTAssertEqual(harness.panel.words.first, "be")
        XCTAssertEqual(harness.panel.timesShown, drawsBefore)
    }

    func test_returnWhileTheStripWaitsForTheLanguageModel_dropsThatStrip() {
        // #given a strip held back for the model, with nothing on screen
        let harness = makeHarness(precedingText: "I want to ", isLanguageModelPending: { _ in true })
        harness.note("I want to ")

        // #when Return sends the line and the wait runs out
        let claimed = harness.controller.observe(CapturedInputEvent(kind: .dismissal, keyCode: 36, characters: "", flags: []))
        RunLoop.main.run(until: Date().addingTimeInterval(0.12))

        // #then Return went to the app and no strip came up over the sent message
        XCTAssertFalse(claimed)
        XCTAssertTrue(harness.panel.isHidden)
    }

    func test_escapeWhileTheStripWaitsForTheLanguageModel_silencesTheWord() {
        // #given a strip held back for the model
        var isPending = true
        let harness = makeHarness(precedingText: "I want to ", isLanguageModelPending: { _ in isPending })
        harness.note("I want to ")

        // #when Escape is pressed, and the field is read again with the model ready
        _ = harness.controller.observe(CapturedInputEvent(kind: .dismissal, keyCode: 53, characters: "", flags: []))
        isPending = false
        harness.note("I want to ")

        // #then the strip stays away, as after Escape on a strip that was up
        XCTAssertTrue(harness.panel.isHidden)
    }

    func test_heldKey_takesTheStripDownUntilItIsLetGo_andThenAsksForOneRead() {
        // #given a strip, and a count of the reads asked for
        let harness = makeHarness(precedingText: "I want to ")
        var readsAsked = 0
        harness.controller.onHeldKeyReleased = { readsAsked += 1 }
        harness.note("I want to ")
        XCTAssertFalse(harness.panel.isHidden)

        // #when Delete is held: macOS repeats the key-down, and the field is read in between
        var repeated = CapturedInputEvent(kind: .textMutation, keyCode: 51, characters: "", flags: [])
        repeated.isRepeat = true
        _ = harness.controller.observe(repeated)
        harness.focus.setPrecedingText("I want to")
        harness.note("I want to")
        _ = harness.controller.observe(repeated)
        harness.focus.setPrecedingText("I want t")
        harness.note("I want t")

        // #then no strip is drawn for the texts passed through
        XCTAssertTrue(harness.panel.isHidden)
        XCTAssertEqual(readsAsked, 0)

        // #when the key is let go
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))

        // #then one read is asked for, and it draws the strip again
        XCTAssertEqual(readsAsked, 1)
        harness.note("I want t")
        XCTAssertEqual(harness.panel.words.first, "to")
    }

    func test_isOffering_saysWhetherTheStripOnScreenListsAWord() {
        let harness = makeHarness(precedingText: "I want to ")
        XCTAssertFalse(harness.controller.isOffering("go"))

        harness.note("I want to ")

        XCTAssertTrue(harness.controller.isOffering("Go"))
        XCTAssertFalse(harness.controller.isOffering("zorvex"))
    }

    func test_languageModelAnswer_afterTheStripIsGone_showsNothing() {
        let answer = LanguageModelFixture.scores(textBefore: "I want to ", ["be": 0.6])
        let harness = makeHarness(precedingText: "I want to ", languageModel: { _ in answer })
        harness.note("I want to ")
        harness.controller.hidePredictions(because: "a test asked")

        harness.controller.redrawWithLanguageModel()

        XCTAssertTrue(harness.panel.isHidden)
    }

    func test_rightArrow_movesTheHighlightAndReturnTypesThatWord() {
        // #given the strip after "I want to " with the caret at the end of the line
        let harness = makeHarness(precedingText: "I want to ")
        harness.note("I want to ")
        XCTAssertEqual(Array(harness.panel.words.prefix(2)), ["go", "be"])

        // #when Right moves to the second word and Return takes it
        XCTAssertTrue(harness.controller.observe(Self.key(124)))
        XCTAssertEqual(harness.controller.decideCaptureKey(InputMonitorKeyEvent(keyCode: 124)), .consume)
        XCTAssertEqual(harness.panel.selectedIndex, 1)
        XCTAssertTrue(harness.controller.observe(Self.key(36)))
        flushMainQueue()

        // #then the second word is typed, not a new line
        XCTAssertEqual(harness.inserter.insertedChunks, ["be "])
    }

    func test_aBoxReadEmptyRightAfterReturn_isSaidToBeWhereTheCaretRests() {
        // #given a message being typed
        let harness = makeHarness(precedingText: "I want to go")
        harness.note("I want to go")
        var rests: [String] = []
        harness.controller.onCaretAtRest = { rests.append($0) }

        // #when Return sends it and the app shows its box empty at once
        _ = harness.controller.observe(Self.key(36))
        harness.focus.setPrecedingText("")
        harness.controller.noteFieldHasNoText()

        // #then the empty box is what the model is made ready for, not the message that was there
        XCTAssertEqual(rests, [""])
    }

    func test_rightArrow_saysWhatTheTextWillBeWithTheWordItRings() {
        // #given a strip for the first letters of a word, its second word another
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        guard harness.panel.words.count > 1 else { return XCTFail("the strip needs a second word") }
        let second = harness.panel.words[1]
        var foreseen: [String] = []
        harness.controller.onPickForeseen = { foreseen.append($0) }

        // #when Right moves to it
        _ = harness.controller.observe(Self.key(124))

        // #then the text the pick will leave is told before the pick, so its next strip can be ready
        XCTAssertEqual(foreseen, ["I want to " + second + " "])
    }

    func test_letterTypedAfterTheHighlightMoved_letsTheNextStripReplaceTheArrowedOne() {
        // #given the highlight moved to `be`, and a model still working on the next text
        var isReady = false
        let harness = makeHarness(precedingText: "I want to ", isLanguageModelPending: { $0.hasSuffix("g") && !isReady })
        harness.note("I want to ")
        XCTAssertTrue(harness.controller.observe(Self.key(124)))

        // #when a letter goes on to the app, and the model's answer for it arrives
        _ = harness.controller.observe(Self.typed("g"))
        isReady = true
        harness.controller.redrawWithLanguageModel()

        // #then the strip is for `g`, not the arrowed one for `I want to ` (with `be` on it):
        // typing on gave the arrowed word up
        XCTAssertFalse(harness.panel.words.contains("be"), "strip shows \(harness.panel.words)")
    }

    func test_wordFinishedWithNoStrip_isNotedWithTheReason() {
        // #given every word taken off the strip, so nothing can be offered and no strip is drawn
        let harness = makeHarness(precedingText: "I want to ", isNeverSuggested: { _ in true })
        var notes: [TrainingNote] = []
        harness.controller.onNote = { notes.append($0) }
        harness.note("I want to ")
        harness.note("I want to g")

        // #when the word is finished
        harness.note("I want to go ")

        // #then the record says a word went without a strip, and why, with no text
        XCTAssertEqual(notes.filter { $0.kind == "noStrip" }.map(\.how), ["nothing to predict for this text"])
    }

    func test_wordTakenOffTheStrip_isNotTypedByTheNextTab() {
        // #given a strip that leads with `go`, which the writer then says never to offer
        var neverOffered: Set<String> = []
        let harness = makeHarness(precedingText: "I want to ", isNeverSuggested: { neverOffered.contains($0) })
        harness.note("I want to ")
        XCTAssertEqual(harness.panel.words.first, "go")
        neverOffered.insert("go")

        // #when the strip hears of it, and Tab is pressed
        harness.controller.redrawAfterWordListChange()
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then the next word is typed, not the one taken off
        XCTAssertNotEqual(harness.inserter.insertedChunks.first, "go ")
    }

    func test_leftArrow_stepsBackOnlyAfterRightMovedTheHighlight() {
        let harness = makeHarness(precedingText: "I want to ")
        harness.note("I want to ")

        // Right twice, Left once: on the second word; Tab takes the highlighted word.
        _ = harness.controller.observe(Self.key(124))
        _ = harness.controller.observe(Self.key(124))
        XCTAssertTrue(harness.controller.observe(Self.key(123)))
        XCTAssertEqual(harness.panel.selectedIndex, 1)
        XCTAssertTrue(harness.controller.observe(Self.key(48)))
        flushMainQueue()

        XCTAssertEqual(harness.inserter.insertedChunks, ["be "])
    }

    func test_leftArrow_onTheFirstWordReachedByGoingRound_stepsToTheLastWord() {
        // #given the highlight taken round from the last word to the first with Right
        let harness = makeHarness(precedingText: "I want to ")
        harness.note("I want to ")
        let count = harness.panel.words.count
        XCTAssertGreaterThan(count, 1)
        for _ in 0..<count { XCTAssertTrue(harness.controller.observe(Self.key(124))) }
        XCTAssertEqual(harness.panel.selectedIndex, 0)

        // #when Left is pressed
        let taken = harness.controller.observe(Self.key(123))

        // #then it goes back the way the writer came, and the strip stays
        XCTAssertTrue(taken)
        XCTAssertEqual(harness.panel.selectedIndex, count - 1)
        XCTAssertFalse(harness.panel.isHidden)
    }

    func test_leftArrow_onTheFirstWordReachedByLeft_isStillCaretMovement() {
        // #given Right once and Left once: back on the first word, not by going round
        let harness = makeHarness(precedingText: "I want to ")
        harness.note("I want to ")
        _ = harness.controller.observe(Self.key(124))
        XCTAssertTrue(harness.controller.observe(Self.key(123)))
        XCTAssertEqual(harness.panel.selectedIndex, 0)

        // #then the next Left is the caret's
        XCTAssertFalse(harness.controller.observe(Self.key(123)))
    }

    func test_tabClaimedWhileTheConsumingTapIsOff_typesNothing() {
        // #given a strip, and the tap that keeps keys from the app switched off with no notice yet
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        harness.controller.isConsumingTapOff = { true }

        // #when Tab is pressed and the claim has its turn
        XCTAssertTrue(harness.controller.observe(Self.key(48)))
        flushMainQueue()
        wait(0.1)

        // #then the app has the Tab, and no word is typed on top of what it did with it
        XCTAssertTrue(harness.typedNothing)
    }

    func test_tabThatReachedTheApp_learnedAfterTheNextLetterWasHeard_typesNothing() {
        // #given Tab claimed and the next letter heard before the monitor's notice
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        XCTAssertTrue(harness.controller.observe(Self.key(48)))
        _ = harness.controller.observe(Self.typed("e"))

        // #when the monitor says the Tab reached the app, naming the key
        harness.controller.noteClaimedKeyReachedTheApp(keyCode: 48)
        flushMainQueue()
        wait(0.1)

        // #then the pick is given up
        XCTAssertTrue(harness.typedNothing)
    }

    func test_leftArrowFirst_isCaretMovement() {
        let harness = makeHarness(precedingText: "I want to ")
        harness.note("I want to ")

        XCTAssertFalse(harness.controller.observe(Self.key(123)))

        XCTAssertTrue(harness.panel.isHidden)
    }

    func test_rightArrowWithTextAfterTheCaret_isCaretMovement() {
        // #given the caret in the middle of a line, with a space after it (right in front of a
        // letter there would be no strip to step aside)
        let harness = makeHarness(precedingText: "I want to ", trailingText: " today")
        harness.note("I want to ")

        // #when Right is pressed
        let claimed = harness.controller.observe(Self.key(124))

        // #then the key is the app's, and the strip steps aside
        XCTAssertFalse(claimed)
        XCTAssertTrue(harness.panel.isHidden)
    }

    func test_rightArrowAtTheEndOfALineWithALineBelow_movesTheHighlight() {
        // #given the caret at the end of a line in a note, with another line under it
        let harness = makeHarness(precedingText: "I want to ", trailingText: "\nthe line below")
        harness.note("I want to ")

        // #when Right is pressed
        let claimed = harness.controller.observe(Self.key(124))

        // #then the strip takes it and the highlight is on the second word
        XCTAssertTrue(claimed)
        XCTAssertEqual(harness.controller.decideCaptureKey(InputMonitorKeyEvent(keyCode: 124)), .consume)
        XCTAssertEqual(harness.panel.selectedIndex, 1)
    }

    func test_rightArrowPastTheLastWord_withALineBelow_stepsTheCaretOntoThatLine() {
        // #given the highlight walked to the last word, in a note with a line below
        let harness = makeHarness(precedingText: "I want to ", trailingText: "\nthe line below")
        harness.note("I want to ")
        let words = harness.panel.words.count
        XCTAssertGreaterThan(words, 1)
        for _ in 1..<words { XCTAssertTrue(harness.controller.observe(Self.key(124))) }
        XCTAssertEqual(harness.panel.selectedIndex, words - 1)

        // #when Right is pressed once more
        let claimed = harness.controller.observe(Self.key(124))

        // #then the key is the app's and the strip steps aside: the caret is never held here
        XCTAssertFalse(claimed)
        XCTAssertTrue(harness.panel.isHidden)
    }

    func test_rightArrowPastTheLastWord_atTheEndOfTheField_goesRoundToTheFirst() {
        // #given the highlight on the last word, with nothing after the caret at all
        let harness = makeHarness(precedingText: "I want to ")
        harness.note("I want to ")
        let words = harness.panel.words.count
        for _ in 1..<words { _ = harness.controller.observe(Self.key(124)) }

        // #when Right is pressed once more
        let claimed = harness.controller.observe(Self.key(124))

        // #then the caret has nowhere to go, so the highlight goes round
        XCTAssertTrue(claimed)
        XCTAssertEqual(harness.panel.selectedIndex, 0)
    }

    func test_downAndUp_stepThroughTheWordsOnceRightHasMovedTheHighlight() {
        // #given Right has moved the highlight to the second word
        let harness = makeHarness(precedingText: "I want to ")
        harness.note("I want to ")
        XCTAssertGreaterThan(harness.panel.words.count, 2)
        _ = harness.controller.observe(Self.key(124))

        // #when Down and then Up are pressed
        let downClaimed = harness.controller.observe(Self.key(125))
        let afterDown = harness.panel.selectedIndex
        let upClaimed = harness.controller.observe(Self.key(126))

        // #then Down stepped forward and Up stepped back, and neither went to the app
        XCTAssertTrue(downClaimed)
        XCTAssertEqual(afterDown, 2)
        XCTAssertTrue(upClaimed)
        XCTAssertEqual(harness.panel.selectedIndex, 1)
    }

    func test_rightArrowWithOnlyASpaceBeforeTheLineBreak_movesTheHighlight() {
        // #given a strip on a line that ends in a space, with a line below
        let harness = makeHarness(precedingText: "I want to ", trailingText: " \nthe line below")
        harness.note("I want to ")
        XCTAssertGreaterThan(harness.panel.words.count, 1)

        // #when Right is pressed
        let taken = harness.controller.observe(Self.key(124))

        // #then the highlight steps: for the writer the caret is at the end of its line
        XCTAssertTrue(taken)
        XCTAssertEqual(harness.controller.arrowedSlot, 1)
    }

    func test_rightArrowPastTheLastWord_withOnlyBlankLinesBelow_stepsTheCaretOntoThem() {
        // #given a strip at the end of a line, in a note that ends in blank lines
        let harness = makeHarness(precedingText: "I want to ", trailingText: "\n\n")
        harness.note("I want to ")
        let words = harness.panel.words.count
        XCTAssertGreaterThan(words, 1)

        // #when Right is pressed through to the last word, and once more
        for _ in 1..<words { XCTAssertTrue(harness.controller.observe(Self.key(124))) }
        let taken = harness.controller.observe(Self.key(124))

        // #then that press is the caret's and the strip steps aside
        XCTAssertFalse(taken)
        XCTAssertTrue(harness.panel.isHidden)
    }

    func test_rightArrowPastTheLastWord_withOnlySpacesAfterTheCaret_goesRoundToTheFirst() {
        // #given a strip with nothing but spaces after the caret in the whole field
        let harness = makeHarness(precedingText: "I want to ", trailingText: "  ")
        harness.note("I want to ")
        let words = harness.panel.words.count
        XCTAssertGreaterThan(words, 1)

        // #when Right is pressed once for every word
        for _ in 0..<words { XCTAssertTrue(harness.controller.observe(Self.key(124))) }

        // #then the highlight is back on the first word: the caret has nowhere to go
        XCTAssertEqual(harness.controller.arrowedSlot, 0)
    }

    func test_leftOnTheFirstWord_afterSteppingBackToIt_givesTheCaretBack() {
        // #given Right then Left: the highlight is back on the first word
        let harness = makeHarness(precedingText: "I want to ")
        harness.note("I want to ")
        XCTAssertTrue(harness.controller.observe(Self.key(124)))
        XCTAssertTrue(harness.controller.observe(Self.key(123)))
        XCTAssertEqual(harness.controller.arrowedSlot, 0)

        // #when Left is pressed again
        let taken = harness.controller.observe(Self.key(123))

        // #then it is the caret's, and the strip steps aside
        XCTAssertFalse(taken)
        XCTAssertTrue(harness.panel.isHidden)
    }

    func test_downFirst_isCaretMovement() {
        // #given a strip no arrow has touched
        let harness = makeHarness(precedingText: "I want to ")
        harness.note("I want to ")

        // #when Down is pressed (in a chat box it may be picking from the app's own list)
        let claimed = harness.controller.observe(Self.key(125))

        // #then the key is the app's, and the strip steps aside
        XCTAssertFalse(claimed)
        XCTAssertTrue(harness.panel.isHidden)
    }

    func test_arrowTheStripTookThatReachedTheAppAsWell_takesTheStripDown() {
        // #given Right moved the highlight, but the tap that keeps keys from the app was off
        let harness = makeHarness(precedingText: "I want to ", trailingText: "\nthe line below")
        harness.note("I want to ")
        XCTAssertTrue(harness.controller.observe(Self.key(124)))
        harness.controller.noteClaimedKeyReachedTheApp()

        // #when the claim has its turn
        flushMainQueue()

        // #then the strip is gone: the caret moved in the app, and nothing was typed
        XCTAssertTrue(harness.panel.isHidden)
        XCTAssertTrue(harness.typedNothing)
    }

    func test_arrowThatReachedTheApp_learnedAfterTheClaimHadItsTurn_takesTheStripDown() {
        // #given Right moved the highlight and the claim has had its turn
        let harness = makeHarness(precedingText: "I want to ", trailingText: "\nthe line below")
        harness.note("I want to ")
        XCTAssertTrue(harness.controller.observe(Self.key(124)))
        flushMainQueue()
        XCTAssertFalse(harness.panel.isHidden)

        // #when the monitor learns only then that the app got the key too
        harness.controller.noteClaimedKeyReachedTheApp()

        // #then the strip is gone all the same
        XCTAssertTrue(harness.panel.isHidden)
    }

    func test_typingAfterArrowing_putsTheHighlightBackOnTheFirstWord() {
        let harness = makeHarness(precedingText: "I want to ")
        harness.note("I want to ")
        _ = harness.controller.observe(Self.key(124))
        XCTAssertEqual(harness.controller.arrowedSlot, 1)

        // The writer keeps typing instead: new words, highlight back at the start.
        _ = harness.controller.observe(Self.typed("g"))
        harness.focus.setPrecedingText("I want to g")
        harness.note("I want to g")

        XCTAssertNil(harness.controller.arrowedSlot)
        XCTAssertEqual(harness.panel.selectedIndex, 0)
    }

    func test_arrowsAreCaretMovement() {
        let harness = makeHarness(precedingText: "I want ")
        harness.note("I want ")

        XCTAssertFalse(harness.controller.observe(Self.key(126)))
        XCTAssertEqual(harness.controller.decideCaptureKey(InputMonitorKeyEvent(keyCode: 126)), .notHandled)
        XCTAssertTrue(harness.panel.isHidden)
    }

    func test_focusChange_hidesTheStrip() {
        let harness = makeHarness(precedingText: "I want ")
        harness.note("I want ")

        harness.focus.publish(precedingText: "", focusChangeSequence: 2)

        XCTAssertTrue(harness.panel.isHidden)
        XCTAssertFalse(harness.controller.isCapturing)
    }

    func test_finishedSentenceIsLearnedOnce() {
        let harness = makeHarness(precedingText: "We ship on Friday. ")
        harness.note("We ship on Friday. ")
        harness.note("We ship on Friday. ")
        flushMainQueue()

        XCTAssertEqual(harness.learned.values, ["We ship on Friday"])
    }

    func test_chatLineSentWithReturn_isLearnedAfterTheKey_andNotWhileTheWriterTypesOn() {
        // #given a line sent with Return (learning waits 50 ms here)
        let harness = makeHarness(precedingText: "see you at the gym", learnDelay: 0.05)
        harness.note("see you at the gym")
        _ = harness.controller.observe(Self.key(36))

        // #then nothing is learned inside the key
        XCTAssertTrue(harness.learned.values.isEmpty)

        // #when the writer starts the next message at once
        RunLoop.main.run(until: Date().addingTimeInterval(0.04))
        _ = harness.controller.observe(Self.typed("w"))
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))

        // #then learning stands back for the keys
        XCTAssertTrue(harness.learned.values.isEmpty)

        // #then it happens once they rest
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(harness.learned.values, ["see you at the gym"])
    }

    func test_chatLineSentWithReturn_isLearned() {
        let harness = makeHarness(precedingText: "see you at the gym")
        harness.note("see you at the gym")

        _ = harness.controller.observe(Self.key(36))

        XCTAssertEqual(harness.learned.values, ["see you at the gym"])
    }

    func test_pastedLineSentWithReturn_isNotLearned() {
        // #given a line pasted with Command+V, which is as often somebody else's sentence
        let harness = makeHarness(precedingText: "")
        harness.note("")
        _ = harness.controller.observe(Self.key(9, flags: .maskCommand))
        harness.note("the report is due on monday")

        // #when it is sent with Return
        _ = harness.controller.observe(Self.key(36))
        flushMainQueue()

        // #then it is not learned as the writer's own
        XCTAssertTrue(harness.learned.values.isEmpty)
    }

    func test_pastedLineThatStaysInTheFieldAfterReturn_isNotLearnedAtTheNextRead() {
        // #given a sentence pasted into an editor, where Return starts a new line
        let harness = makeHarness(precedingText: "")
        harness.note("")
        _ = harness.controller.observe(Self.key(9, flags: .maskCommand))
        harness.note("The report is due on Monday.")
        _ = harness.controller.observe(Self.key(36))

        // #when the field is read with the pasted line still in it
        harness.note("The report is due on Monday.\n")
        flushMainQueue()
        let fence = expectation(description: "learning delay")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { fence.fulfill() }
        wait(for: [fence], timeout: 1)

        // #then it is not learned as the writer's own
        XCTAssertTrue(harness.learned.values.isEmpty)
    }

    func test_lineTypedAfterAPastedLineWasSent_isLearned() {
        // #given a pasted line that was sent
        let harness = makeHarness(precedingText: "")
        harness.note("")
        _ = harness.controller.observe(Self.key(9, flags: .maskCommand))
        harness.note("the report is due on monday")
        _ = harness.controller.observe(Self.key(36))
        harness.note("")

        // #when the writer types a line of their own and sends it
        harness.note("we can do it")
        _ = harness.controller.observe(Self.key(36))
        flushMainQueue()

        // #then that one is learned
        XCTAssertEqual(harness.learned.values, ["we can do it"])
    }

    func test_chatLineEndingInAPeriod_sentWithReturn_isLearnedAndSettledAsWritten() {
        // #given a message that ends in a full stop, with no space after it
        let harness = makeHarness(precedingText: "Sure. That works for me.")
        var settled: [String] = []
        harness.controller.onSentenceSettled = { sentence, _ in settled.append(sentence) }
        harness.note("Sure. That works for me.")

        // #when it is sent and the field is cleared
        _ = harness.controller.observe(Self.key(36))
        harness.focus.setPrecedingText("")
        flushMainQueue()

        // #then its last sentence is learned, and settled with its full stop
        XCTAssertEqual(harness.learned.values, ["That works for me"])
        XCTAssertEqual(settled, ["That works for me."])
    }

    func test_sentenceSentBeforeTheDelayHasPassed_isStillLearned_once() {
        // #given a finished sentence (full stop and a space) whose delay is still running
        let harness = makeHarness(precedingText: "We ship on Friday. ")
        harness.note("We ship on Friday. ")

        // #when the line is sent, which clears the field before the delay is over
        _ = harness.controller.observe(Self.key(36))
        harness.focus.setPrecedingText("")
        flushMainQueue()

        // #then clearing the field by sending is not the writer taking the sentence back
        XCTAssertEqual(harness.learned.values, ["We ship on Friday"])
    }

    func test_returnInAnEditor_afterAFinishedSentence_learnsItOnce() {
        // #given an editor, where Return starts a new line and the sentence stays
        let harness = makeHarness(precedingText: "We ship on Friday.")
        harness.note("We ship on Friday.")

        _ = harness.controller.observe(Self.key(36))
        harness.focus.setPrecedingText("We ship on Friday.\n")
        harness.note("We ship on Friday.\n")
        flushMainQueue()

        XCTAssertEqual(harness.learned.values, ["We ship on Friday"])
    }

    func test_sentenceDeletedBeforeTheDelay_withoutSending_isNotLearned() {
        let harness = makeHarness(precedingText: "We ship on Friday. ")
        harness.note("We ship on Friday. ")
        harness.focus.setPrecedingText("")
        flushMainQueue()

        XCTAssertEqual(harness.learned.values, [])
    }

    func test_sentenceChangedBeforeTheDelay_isNotLearned() {
        // #given a finished sentence the sentence pass then fixes
        let harness = makeHarness(precedingText: "I went to the the store. ")
        harness.note("I went to the the store. ")
        harness.focus.setPrecedingText("I went to the store. ")
        flushMainQueue()

        // #then the mistaken version is never learned
        XCTAssertEqual(harness.learned.values, [])
    }

    // MARK: - Editing inside existing text

    func test_caretInsideAWord_showsNoStrip() {
        // #given the caret inside a word: `I want to g|old`
        let harness = makeHarness(precedingText: "I want to g", trailingText: "old")

        // #when the text settles
        harness.note("I want to g")

        // #then no strip: a pick would cut the word in two
        XCTAssertTrue(harness.panel.isHidden)
    }

    /// Types `letters` one key at a time at a caret that has `after` behind it, as the app
    /// shows it: the text before the caret grows, the text after it stays.
    func type(_ letters: String, after before: String, inFrontOf after: String, into harness: Harness) {
        var text = before
        for letter in letters {
            _ = harness.controller.observe(Self.typed(String(letter)))
            text.append(letter)
            harness.focus.setPrecedingText(text)
            harness.focus.setTrailingText(after)
            harness.note(text)
        }
        flushMainQueue()
    }

    func test_newWordTypedInFrontOfAnotherWord_showsTheStrip() {
        // #given the caret between `I want to ` and `home now`, put there by a click
        let harness = makeHarness(precedingText: "I want to ", trailingText: "home now")
        harness.note("I want to ")
        harness.controller.notePointerDown()

        // #when a new word is typed against the next one: `I want to g|home now`
        type("g", after: "I want to ", inFrontOf: "home now", into: harness)

        // #then the strip offers words for it: every letter before the caret was typed here
        XCTAssertFalse(harness.panel.isHidden)
    }

    func test_pickInFrontOfAnotherWord_typesTheWordAndASpace() {
        // #given a new word typed in front of `home`
        let harness = makeHarness(precedingText: "I want to ", trailingText: "home now")
        harness.note("I want to ")
        harness.controller.notePointerDown()
        type("g", after: "I want to ", inFrontOf: "home now", into: harness)
        XCTAssertEqual(harness.panel.words.first, "go")

        // #when Tab is pressed
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then the word is finished and kept apart from `home` by a space: `I want to go home now`
        XCTAssertEqual(harness.inserter.insertedChunks, ["o "])
    }

    func test_secondPickInFrontOfAnotherWord_typesItsWordToo() {
        // #given `go ` picked in front of `home now`, and the field showing it
        let harness = makeHarness(precedingText: "I want to ", trailingText: "home now")
        harness.note("I want to ")
        harness.controller.notePointerDown()
        type("g", after: "I want to ", inFrontOf: "home now", into: harness)
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        harness.focus.setPrecedingText("I want to go ")
        harness.focus.setTrailingText("home now")
        harness.note("I want to go ")
        let next = harness.panel.words.first ?? ""

        // #when Tab is pressed again
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then the next word goes in front of `home` as well, with its space
        XCTAssertEqual(harness.inserter.insertedChunks, ["o ", next + " "])
    }

    func test_newWordTypedInFrontOfAnotherWord_isTheSpellingSidesNewWordToo() {
        // #given `wrdo` typed after a click in front of `name`
        let harness = makeHarness(precedingText: "my ", trailingText: "name is here")
        harness.note("my ")
        harness.controller.notePointerDown()
        type("wrdo", after: "my ", inFrontOf: "name is here", into: harness)

        // #then the spelling side is told it is a new word, not the front of one
        XCTAssertTrue(harness.controller.isNewWordTyped(before: "my wrdo"))
    }

    func test_lettersInFrontOfTheCaretAfterAClickIntoAWord_areNotANewWord() {
        // #given a click into `brox|wn` and nothing typed since
        let harness = makeHarness(precedingText: "the brox", trailingText: "wn fox")
        harness.note("the brox")
        harness.controller.notePointerDown()

        // #then the letters before the caret are part of a word being edited
        XCTAssertFalse(harness.controller.isNewWordTyped(before: "the brox"))
    }

    func test_letterTypedInsideAWordAfterAClick_stillShowsNoStrip() {
        // #given a click into a word: `I want to g|old`
        let harness = makeHarness(precedingText: "I want to g", trailingText: "old")
        harness.note("I want to g")
        harness.controller.notePointerDown()

        // #when a letter is typed there: `I want to go|old`
        type("o", after: "I want to g", inFrontOf: "old", into: harness)

        // #then no strip: `go` was not all typed here, so this is an edit inside a word
        XCTAssertTrue(harness.panel.isHidden)
    }

    func test_caretBeforeAnApostropheInsideAWord_showsNoStrip() {
        // #given the caret before the apostrophe of a word: `I want to g|'s`
        let harness = makeHarness(precedingText: "I want to g", trailingText: "'s")

        // #when the text settles
        harness.note("I want to g")

        // #then no strip, as for any other place inside a word
        XCTAssertTrue(harness.panel.isHidden)
    }

    func test_pickBeforeAnExistingSpace_typesTheWordWithoutASpace() {
        // #given a word being finished in front of text that is already there: `I want to g| home`
        let harness = makeHarness(precedingText: "I want to g", trailingText: " home")
        harness.note("I want to g")

        // #when Tab is pressed
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then the word is typed alone; the space after it is already in the field
        XCTAssertEqual(harness.inserter.insertedChunks, ["o"])
    }

    func test_pickBeforeClosingPunctuation_typesTheWordWithoutASpace() {
        // #given a word being finished in front of a full stop: `I want to g|.`
        let harness = makeHarness(precedingText: "I want to g", trailingText: ".")
        harness.note("I want to g")

        // #when Tab is pressed
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then no space is put between the word and the full stop
        XCTAssertEqual(harness.inserter.insertedChunks, ["o"])
    }

    func test_pickAtTheEndOfALineWithLinesBelow_keepsItsSpace() {
        // #given the caret at the end of a line that has another line under it
        let harness = makeHarness(precedingText: "I want to g", trailingText: "\nNext line")
        harness.note("I want to g")

        // #when Tab is pressed
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then the pick ends in a space, as at the end of the text
        XCTAssertEqual(harness.inserter.insertedChunks, ["o "])
    }

    func test_spaceAfterAPickThatAddedNoSpace_reachesTheApp() {
        // #given a pick in front of existing text, which typed no space of its own
        let harness = makeHarness(precedingText: "I want to g", trailingText: ".")
        harness.note("I want to g")
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #when Space is pressed
        let claimed = harness.controller.observe(Self.typed(" ", keyCode: 49))

        // #then it is the writer's space; there is no picked space for it to double
        XCTAssertFalse(claimed)
    }

    func test_caretInsideAWordByTheTimeOfThePick_typesNothing() {
        // #given a strip drawn at the end of the text, and a field that now has letters after the caret
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        harness.focus.setTrailingText("old")

        // #when Tab is pressed
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then nothing is typed into the middle of the word
        XCTAssertTrue(harness.typedNothing)
    }

    // MARK: - A pick that must not come to nothing

    /// A strip on screen for `I want to g`, and a language model that will be asked about
    /// whatever is typed next: the strip for the next key is held back, and this one stays up.
    private func makeHarnessWithAStripHeldBackAfterTheNextKey(dictionary: Set<String> = []) -> Harness {
        let pending = StripCommitCounter()
        let harness = makeHarness(
            precedingText: "I want to g", isLanguageModelPending: { _ in pending.value > 0 }, dictionary: dictionary
        )
        harness.note("I want to g")
        pending.value = 1
        return harness
    }

    func test_tabOnTheFirstWordAfterALetterRuledItOut_typesTheFirstWordForThoseLetters() {
        // #given a strip that leads with `go`, held back for the language model, and an `e` typed
        // before it could be redrawn
        let harness = makeHarnessWithAStripHeldBackAfterTheNextKey()
        XCTAssertEqual(harness.panel.words.first, "go")
        _ = harness.controller.observe(Self.typed("e"))

        // #when Tab is pressed on the word still on screen
        XCTAssertTrue(harness.controller.observe(Self.key(48)))
        flushMainQueue()

        // #then `go` is not typed over `ge`: the word for the letters typed replaces both of
        // them, which is what a second Tab used to be needed for
        XCTAssertEqual(harness.inserter.insertedChunks.first, "t ")
    }

    func test_digitPickOfAWordTheNextLetterRuledOut_typesNothing_andKeepsTheStripForThoseLetters() {
        // #given the same strip and the same `e`
        let harness = makeHarnessWithAStripHeldBackAfterTheNextKey()
        _ = harness.controller.observe(Self.typed("e"))

        // #when the writer picks slot one by its number: that word, not "the best word"
        XCTAssertTrue(harness.controller.observe(Self.key(18, flags: .maskAlternate)))
        flushMainQueue()

        // #then no other word is typed in its place, and the strip offers what `ge` can become
        XCTAssertTrue(harness.typedNothing)
        XCTAssertFalse(harness.panel.isHidden)
        XCTAssertEqual(harness.panel.words, ["get"])
    }

    func test_stripHeldBackForTheModel_isNotDrawnOverTheStripThatFollowsAPick() {
        // #given the strip for the next word, a `g` whose strip is held back for the language
        // model, and a Tab on the word still on screen before that wait ran out
        let pending = StripCommitCounter()
        let harness = makeHarness(precedingText: "I want to ", isLanguageModelPending: { _ in pending.value > 0 })
        harness.note("I want to ")
        XCTAssertEqual(harness.panel.words.first, "go")
        pending.value = 1
        _ = harness.controller.observe(Self.typed("g"))
        XCTAssertTrue(harness.controller.observe(Self.key(48)))
        flushMainQueue()
        let afterThePick = harness.panel.words
        XCTAssertEqual(harness.inserter.insertedChunks, ["o "])

        // #when the wait for the model runs out
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))

        // #then the strip is still the one for the next word, not completions of `go` again
        XCTAssertEqual(harness.panel.words, afterThePick)
    }

    func test_tabWhileAnInputMethodComposes_isLeftToTheInputMethod() {
        // #given a strip on screen and an input method in the middle of composing
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        harness.controller.isComposingIME = { true }

        // #when Tab is pressed
        let claimed = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then the key is not taken and nothing is typed
        XCTAssertFalse(claimed)
        XCTAssertTrue(harness.typedNothing)
    }


    func test_pickingKeysWhileAnInputMethodComposes_areLeftToTheInputMethod() {
        // #given a strip on screen at the end of a line, and an input method composing
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        harness.controller.isComposingIME = { true }

        // #when Right, Option+1 and a click on a word arrive
        let arrowTaken = harness.controller.observe(Self.key(124))
        let digitTaken = harness.controller.observe(Self.key(18, flags: .maskAlternate))
        harness.panel.onSelectIndex?(0)
        flushMainQueue()

        // #then the keys are the input method's, and no word is typed into what it composes
        XCTAssertFalse(arrowTaken)
        XCTAssertFalse(digitTaken)
        XCTAssertTrue(harness.typedNothing)
    }

    func test_letterTypedWhileAnInputMethodComposes_takesTheStripDown() {
        // #given a strip on screen
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        XCTAssertFalse(harness.panel.isHidden)

        // #when an input method starts composing and the next letter is typed
        harness.controller.isComposingIME = { true }
        _ = harness.controller.observe(Self.typed("o"))

        // #then no strip is drawn for the letters being composed
        XCTAssertTrue(harness.panel.isHidden)
    }

    func test_optionDigitHeldUntilItRepeats_typesItsWordOnce_andTheRepeatNeverReachesTheApp() {
        // #given a strip listing `go` first
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")

        // #when Option+1 is held long enough for macOS to repeat the key
        XCTAssertTrue(harness.controller.observe(Self.key(18, flags: .maskAlternate)))
        var repeated = CapturedInputEvent(kind: .textMutation, keyCode: 18, characters: "¡", flags: .maskAlternate)
        repeated.isRepeat = true
        let repeatTaken = harness.controller.observe(repeated)
        flushMainQueue()

        // #then the repeat is kept from the app (it would type a symbol) and the word is typed once
        XCTAssertTrue(repeatTaken)
        XCTAssertEqual(harness.inserter.insertedChunks, ["o "])
    }

    func test_tabHeldUntilItRepeats_typesOneWord_andTheRepeatsNeverReachTheApp() {
        // #given a strip listing `go` first
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")

        // #when Tab is held long enough for macOS to repeat it, after the pick has been typed
        XCTAssertTrue(harness.controller.observe(Self.key(48)))
        flushMainQueue()
        harness.focus.setPrecedingText("I want to go ")
        var repeated = Self.key(48)
        repeated.isRepeat = true
        let repeatsTaken = [harness.controller.observe(repeated), harness.controller.observe(repeated)]
        flushMainQueue()

        // #then one word is typed, and no repeat picks another or types a tab into the app
        XCTAssertEqual(repeatsTaken, [true, true])
        XCTAssertEqual(harness.inserter.insertedChunks, ["o "])
    }

    func test_tabWhoseKeyReachedTheApp_typesNothing_andIsRecorded() {
        // #given a strip listing `go` first
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        var notes: [TrainingNote] = []
        harness.controller.onNote = { notes.append($0) }

        // #when Tab is taken, and the key monitor says the tap could not keep it from the app
        XCTAssertTrue(harness.controller.observe(Self.key(48)))
        harness.controller.noteClaimedKeyReachedTheApp()
        flushMainQueue()

        // #then the word is not typed on top of the tab, the strip goes, and the record says why
        XCTAssertTrue(harness.typedNothing)
        XCTAssertTrue(harness.panel.isHidden)
        XCTAssertEqual(notes.map(\.how), ["keyReachedTheApp"])
    }

    func test_noticeOfAKeyThatReachedTheApp_forAKeyTheStripDidNotTake_dropsNoLaterPick() {
        // #given a strip, and a notice that belongs to a key the strip let through
        let harness = makeHarness(precedingText: "I want to ")
        harness.note("I want to ")
        _ = harness.controller.observe(Self.typed("g"))
        harness.controller.noteClaimedKeyReachedTheApp()
        harness.focus.setPrecedingText("I want to g")
        harness.note("I want to g")

        // #when Tab is pressed afterwards
        XCTAssertTrue(harness.controller.observe(Self.key(48)))
        flushMainQueue()

        // #then it types its word
        XCTAssertEqual(harness.inserter.insertedChunks, ["o "])
    }

    func test_stripUpWhenAnInputMethodStartsComposing_comesDownAtTheNextKey() {
        // #given a strip on screen, and an input method switched on from the menu bar
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        harness.controller.isComposingIME = { true }

        // #when Tab is pressed
        let taken = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then Tab is the input method's, and the ring that promised a word for it is gone
        XCTAssertFalse(taken)
        XCTAssertTrue(harness.panel.isHidden)
        XCTAssertTrue(harness.typedNothing)
    }

    func test_fieldReadWhileAnInputMethodComposes_drawsNoStrip() {
        // #given an input method composing, which publishes its unfinished letters as text
        let harness = makeHarness(precedingText: "I want to ")
        harness.controller.isComposingIME = { true }

        // #when the field is read with those letters in it
        harness.note("I want to g")

        // #then no strip of words is drawn over the input method's own list
        XCTAssertTrue(harness.panel.isHidden)
    }

    func test_spaceAfterAPick_whileAnInputMethodComposes_reachesTheApp() {
        // #given `to ` was just picked, and an input method switched on since
        let harness = makeHarness(precedingText: "I want ")
        harness.note("I want ")
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        harness.focus.setPrecedingText("I want to ")
        harness.controller.isComposingIME = { true }

        // #when Space is pressed
        let taken = harness.controller.observe(CapturedInputEvent(kind: .textMutation, keyCode: 49, characters: " ", flags: []))

        // #then it is the input method's (it starts a conversion there), not swallowed
        XCTAssertFalse(taken)
    }

    func test_tabOnAWordAlreadyTypedWithADecomposedAccent_typesItsSpace() {
        // #given a word typed in full whose accent is its own character in the field, which
        // makes the Backspaces to delete it uncountable
        let text = "I want to cafe\u{301}"
        let harness = makeHarness(precedingText: text, dictionary: ["caf\u{E9}"])
        harness.note(text)
        XCTAssertEqual(harness.panel.words.first, "caf\u{E9}")

        // #when Tab is pressed on it
        XCTAssertTrue(harness.controller.observe(Self.key(48)))
        flushMainQueue()

        // #then nothing has to be deleted, so the space is typed
        XCTAssertEqual(harness.inserter.insertedChunks, [" "])
        XCTAssertTrue(harness.inserter.replacements.isEmpty)
    }

    func test_tabThatTypedNothing_writesNoNoteOfAWordPutInItsPlace() {
        // #given the strip for `g` on screen, an `r` typed since, and keys that cannot be sent
        let harness = makeHarnessWithAStripHeldBackAfterTheNextKey(dictionary: ["great"])
        var notes: [TrainingNote] = []
        harness.controller.onNote = { notes.append($0) }
        harness.inserter.shouldInsert = false
        _ = harness.controller.observe(Self.typed("r"))

        // #when Tab is pressed
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then the record has the miss, and no `pickTop` for a word that never arrived
        XCTAssertEqual(notes.map(\.kind), ["pickMiss"])
    }

    func test_tabWhileTheStripForTheLastLetterIsHeldBack_typesTheFirstWordForThoseLetters() {
        // #given the strip for `g` on screen (`go` first), and an `r` whose strip is held back
        // for the language model: no word on screen completes `gr`
        let harness = makeHarnessWithAStripHeldBackAfterTheNextKey(dictionary: ["great"])
        var notes: [TrainingNote] = []
        harness.controller.onNote = { notes.append($0) }
        _ = harness.controller.observe(Self.typed("r"))
        XCTAssertEqual(harness.panel.words.first, "go")

        // #when Tab is pressed in the same motion
        XCTAssertTrue(harness.controller.observe(Self.key(48)))
        flushMainQueue()

        // #then the key that was taken types the first word for `gr`, and the record says so
        XCTAssertEqual(harness.inserter.insertedChunks, ["eat "])
        XCTAssertEqual(notes.map(\.kind), ["pickTop"])
        // #and with the text before the word, which is what places the note in its sentence
        XCTAssertEqual(notes.first?.before, "I want to")
    }

    func test_tabAfterTheWordWasFinishedWithASpace_typesNoWordNobodyAskedFor() {
        // #given the strip for `g`, then `o` and a space typed before the strip caught up
        let harness = makeHarnessWithAStripHeldBackAfterTheNextKey()
        _ = harness.controller.observe(Self.typed("o"))
        _ = harness.controller.observe(Self.typed(" "))

        // #when Tab lands on what is still on screen
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then nothing for the next word is typed unseen
        XCTAssertTrue(harness.typedNothing)
    }

    func test_tabAfterTheSpaceWhileTheNextStripIsHeldBack_typesNothing_andIsRecordedAsItsOwnMiss() {
        // #given the strip for `t` on screen, then `o` and a space: the strip for the next word
        // is held back for the language model, so the one on screen is still the old word's
        let pending = StripCommitCounter()
        let harness = makeHarness(precedingText: "I want t", isLanguageModelPending: { _ in pending.value > 0 }, dictionary: ["to"])
        harness.note("I want t")
        XCTAssertEqual(harness.panel.words.first, "to")
        var notes: [TrainingNote] = []
        harness.controller.onNote = { notes.append($0) }
        pending.value = 1
        _ = harness.controller.observe(Self.typed("o"))
        _ = harness.controller.observe(Self.typed(" ", keyCode: 49))

        // #when Tab is pressed before that strip is drawn
        XCTAssertTrue(harness.controller.observe(Self.key(48)))
        flushMainQueue()

        // #then no word the writer never saw is typed, the strip for the next word is up for
        // the next key, and the record tells this miss from a word that was merely ruled out
        XCTAssertTrue(harness.typedNothing)
        XCTAssertEqual(harness.panel.words.first, "go")
        XCTAssertEqual(notes.map(\.how), ["wordFinished"])
    }

    /// The strip for the letters of `text` on screen, and the one for after its space held back for the model.
    private func makeHarnessWithTheNextStripHeldBack(
        after text: String, trailingText: String = "", dictionary: Set<String>, model: [String: Float], slips: [String: String] = [:]
    ) -> Harness {
        let pending = StripCommitCounter()
        let harness = makeHarness(
            precedingText: text, trailingText: trailingText,
            languageModel: { $0 == text ? LanguageModelFixture.scores(textBefore: text, model) : nil },
            isLanguageModelPending: { _ in pending.value > 0 }, dictionary: dictionary, slips: slips
        )
        harness.note(text)
        pending.value = 1
        return harness
    }

    func test_spaceAndTabInOneMotionOnASlip_typeTheWordTheStripStoodOn() {
        // #given `lonf`, which no list has, with `longer` first on its strip
        let harness = makeHarnessWithTheNextStripHeldBack(
            after: "I want to lonf", dictionary: ["longer"], model: ["longer": 0.6], slips: ["lonf": "longer"]
        )
        XCTAssertEqual(harness.panel.words.first, "longer")

        // #when Space and Tab come before the strip for the next word
        _ = harness.controller.observe(Self.typed(" ", keyCode: 49))
        XCTAssertTrue(harness.controller.observe(Self.key(48)))
        flushMainQueue()

        // #then the slip and its space give way to the word the writer was looking at
        XCTAssertEqual(harness.inserter.replacements.map(\.text), ["longer "])
        XCTAssertEqual(harness.inserter.replacements.map(\.deleteCount), ["lonf ".count])
    }

    func test_spaceAndTabInOneMotionOnARealWord_leaveItAlone() {
        // #given `long`, a word, with `longer` on its strip as well
        let harness = makeHarnessWithTheNextStripHeldBack(
            after: "I want to long", dictionary: ["long", "longer"], model: ["longer": 0.6, "long": 0.1]
        )
        XCTAssertTrue(harness.panel.words.contains("longer"))

        // #when Space and Tab come before the strip for the next word
        _ = harness.controller.observe(Self.typed(" ", keyCode: 49))
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then the word stays as it was finished
        XCTAssertTrue(harness.typedNothing)
    }

    func test_clickWhileAStripIsHeldBackForTheModel_dropsThatStrip() {
        // #given no strip on screen and one held back for the language model's answer
        let harness = makeHarness(precedingText: "I want to ", isLanguageModelPending: { _ in true })
        harness.note("I want to ")
        XCTAssertTrue(harness.panel.isHidden)

        // #when the writer clicks somewhere (the caret may have moved, or text is now selected)
        harness.controller.notePointerDown()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))

        // #then the strip for the old place is never drawn, so it cannot take a Tab
        XCTAssertTrue(harness.panel.isHidden)
        XCTAssertFalse(harness.controller.isCapturing)
    }

    func test_secondClickOfADoubleClick_picksNoSecondWord() {
        // #given a strip listing `go` and `get`
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")

        // #when a word is double-clicked
        harness.panel.onSelectIndex?(0)
        harness.panel.onSelectIndex?(0)
        flushMainQueue()

        // #then one word is typed
        XCTAssertEqual(harness.inserter.insertedChunks, ["o "])
    }

    func test_wordThatStillCompletesTheLetters_countsAsAskedFor_onTheStripOrNot() {
        XCTAssertTrue(WordPredictionController.completes("wh", with: "which"))
        XCTAssertTrue(WordPredictionController.completes("Wh", with: "which"))
        XCTAssertFalse(WordPredictionController.completes("wh", with: "with"))
        XCTAssertFalse(WordPredictionController.completes("which", with: "which"))
        XCTAssertFalse(WordPredictionController.completes("", with: "which"))
    }

    func test_secondTabBeforeTheFirstPickRan_typesTheWordOnce() {
        // #given a strip, and a main thread too busy to run the first pick before the next key
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")

        // #when Tab is pressed twice with nothing run in between
        XCTAssertTrue(harness.controller.observe(Self.key(48)))
        XCTAssertTrue(harness.controller.observe(Self.key(48)))
        flushMainQueue()

        // #then one word is typed and the strip for the word after it is still up
        XCTAssertEqual(harness.inserter.insertedChunks, ["o "])
        XCTAssertFalse(harness.panel.isHidden)
    }

    func test_tabAfterThePickRan_picksTheNextWord() {
        // #given a pick that has run
        let harness = makeHarness(precedingText: "I want ")
        harness.note("I want ")
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #when Tab is pressed again
        XCTAssertTrue(harness.controller.observe(Self.key(48)))
        flushMainQueue()

        // #then the next word is typed too: only a Tab ahead of its pick is dropped
        XCTAssertEqual(harness.inserter.insertedChunks.count, 2)
    }

    func test_spaceLongAfterAPick_isLeftToTheApp() {
        // #given a pick that typed a word and its space, and a writer who then did something else
        let harness = makeHarness(precedingText: "I want ", pickFollow: 0.05)
        harness.note("I want ")
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        // #when a Space is typed
        let taken = harness.controller.observe(Self.typed(" ", keyCode: 49))

        // #then it is theirs: only the Space right after a pick is the habit one
        XCTAssertFalse(taken)
    }

    func test_spaceRightAfterAPick_isStillSwallowed() {
        let harness = makeHarness(precedingText: "I want ")
        harness.note("I want ")
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        XCTAssertTrue(harness.controller.observe(Self.typed(" ", keyCode: 49)))
    }

    func test_clickWithNoStripUp_endsWhatTheKeysVouchFor() {
        // #given letters typed since the last read, with no strip for them
        let harness = makeHarness(precedingText: "I saw ")
        harness.note("I saw ")
        for character in "teh" { _ = harness.controller.observe(Self.typed(String(character))) }
        XCTAssertEqual(harness.controller.textAfterKeys(typing: " "), "I saw teh ")

        // #when the mouse goes down: the caret may be anywhere now
        harness.controller.notePointerDown()

        // #then nothing is typed from the keys until the field is read again
        XCTAssertNil(harness.controller.textAfterKeys(typing: " "))
    }

    func test_readAfterAClick_isWhatTheKeysVouchForAgain() {
        let harness = makeHarness(precedingText: "I saw ")
        harness.note("I saw ")
        harness.controller.notePointerDown()

        harness.note("I saw ")

        XCTAssertEqual(harness.controller.textAfterKeys(typing: "t"), "I saw t")
    }

    // MARK: - A field that is not what the strip was drawn for

    func test_pickWhileTheHostHasNotPublishedTheLastKey_isTypedFromTheKeysAtOnce() {
        // #given a strip for `I want to g`, an `e` typed since, and a host that still reports the old text
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        _ = harness.controller.observe(Self.typed("e"))
        XCTAssertEqual(harness.panel.words, ["get"])

        // #when Tab is pressed
        XCTAssertTrue(harness.controller.observe(Self.key(48)))
        flushMainQueue()

        // #then the pick is typed against the text the keys left, both letters deleted: one
        // backspace counted against the old read would have taken only the `e`
        XCTAssertEqual(harness.inserter.insertedChunks.first, "t ")
    }

    /// This used to type nothing: past 1.2 s the app was taken to have done something else with the
    /// letter. Two recorded days showed the other case, a chat app that had stopped reporting, in every
    /// Tab that ended that way. The writer has the text and the strip in front of them when they press it.
    func test_pickWhileTheHostHasNotPublishedALetterTypedAWhileAgo_isTypedFromTheKeys() {
        // #given the same, and a host that has still not shown the `e` more than a second later
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        _ = harness.controller.observe(Self.typed("e"))
        RunLoop.main.run(until: Date().addingTimeInterval(1.3))

        // #when Tab is pressed
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then the word on the strip is typed, once
        XCTAssertEqual(harness.inserter.insertedChunks, ["t "])
    }

    func test_pickTypedFromTheKeys_isNotTypedAgainWhenTheWriterTypesOn() {
        // #given a pick typed while the host was behind
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        _ = harness.controller.observe(Self.typed("e"))
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #when the writer types the next word's first letter, and the host then shows it all
        _ = harness.controller.observe(Self.typed("t"))
        harness.focus.setPrecedingText("I want to get t")
        harness.note("I want to get t")
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))

        // #then the one pick stands, and nothing was typed over the writer's letter
        XCTAssertEqual(harness.inserter.edits, 1)
    }

    func test_stripHeldBackWhileAKeyWasTyped_isPickedFromForTheTextTheKeysLeft() {
        // #given a strip held back for the language model, a key typed during the wait, and a host
        // that still reports the text before that key
        let harness = makeHarness(precedingText: "I want to g", isLanguageModelPending: { _ in true })
        harness.note("I want to g")
        _ = harness.controller.observe(Self.typed("e"))
        RunLoop.main.run(until: Date().addingTimeInterval(0.12))

        // #when Tab is pressed on the strip that was drawn after the wait
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then whatever is typed replaces both letters the keys left, never one counted
        // against the old read
    }

    func test_caretMovedWithinTheFieldSinceTheStripWasDrawn_pickTypesNothing() {
        // #given a strip for `I want ` and a caret the writer has since put elsewhere in the field
        let harness = makeHarness(precedingText: "I want ")
        harness.note("I want ")
        harness.focus.setPrecedingText("I w")

        // #when Tab is pressed
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then the word predicted for the old place is not typed at the new one
        XCTAssertTrue(harness.typedNothing)
    }

    func test_pickRightAfterAPick_beforeTheHostPublishes_isPlannedFromTheTextThePickLeaves() {
        // #given two picks in a row, the second before the host has published the first
        let harness = makeHarness(precedingText: "I want ")
        harness.note("I want ")
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        XCTAssertEqual(harness.inserter.insertedChunks, ["to ", "go "])
        harness.focus.setPrecedingText("I want to go ")

        // #when a full stop is typed
        _ = harness.controller.observe(Self.typed(".", keyCode: 47))
        let fence = expectation(description: "space moved")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { fence.fulfill() }
        wait(for: [fence], timeout: 1)

        // #then the controller knows what the field holds, and moves the picked space behind it
        XCTAssertEqual(harness.inserter.replacements.map(\.text), [". "])
    }

    func test_optionDigit_typesTheWordThatWasInTheSlotWhenPressed() {
        // #given Option+2 pressed on `be`, and the language model reordering the strip before the
        // pick is typed (it waits for Option to be let go)
        let answer = LanguageModelFixture.scores(textBefore: "I want to ", ["be": 0.6, "go": 0.2, "get": 0.05])
        var isReady = false
        let harness = makeHarness(precedingText: "I want to ", languageModel: { _ in isReady ? answer : nil })
        harness.note("I want to ")
        XCTAssertEqual(Array(harness.panel.words.prefix(2)), ["go", "be"])
        XCTAssertTrue(harness.controller.observe(Self.key(19, flags: .maskAlternate)))
        XCTAssertEqual(harness.controller.decideCaptureKey(InputMonitorKeyEvent(keyCode: 19)), .consume)

        // #when the model's answer puts another word in that slot
        isReady = true
        harness.controller.redrawWithLanguageModel()
        XCTAssertTrue(waitFor(timeout: 2) { !harness.inserter.insertedChunks.isEmpty })

        // #then the word the writer chose is typed, not the one that took its place
        XCTAssertEqual(harness.inserter.insertedChunks, ["be "])
    }

    // MARK: - Leaving a field

    func test_escapeInOneField_doesNotSilenceTheStripInTheNext() {
        // #given Escape pressed on the strip
        let harness = makeHarness(precedingText: "I want ")
        harness.note("I want ")
        _ = harness.controller.observe(Self.key(53))

        // #when the writer moves to another field and types there
        harness.focus.publish(precedingText: "I want ", focusChangeSequence: 2)
        harness.controller.noteTypedText("I want ", caretRect: .zero, focusChangeSequence: 2)

        // #then the strip is back for the first word
        XCTAssertFalse(harness.panel.isHidden)
    }

    func test_stripHeldBackForTheLanguageModel_isDroppedWhenFocusMoves() {
        // #given a strip held back while the language model works
        let harness = makeHarness(precedingText: "I want to ", isLanguageModelPending: { _ in true })
        harness.note("I want to ")

        // #when focus moves to another field before the wait runs out
        harness.focus.publish(precedingText: "", focusChangeSequence: 2)
        RunLoop.main.run(until: Date().addingTimeInterval(0.12))

        // #then the old field's strip is never drawn over the new one
        XCTAssertTrue(harness.panel.isHidden)
    }

    func test_spaceInAnotherFieldAfterAPick_isNotSwallowed() {
        // #given a pick, whose space would swallow a Space typed next
        let harness = makeHarness(precedingText: "I want ")
        harness.note("I want ")
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #when the writer moves to another field and presses Space there
        harness.focus.publish(precedingText: "", focusChangeSequence: 2)
        let claimed = harness.controller.observe(Self.typed(" ", keyCode: 49))

        // #then the key is theirs
        XCTAssertFalse(claimed)
    }

    func test_returnInAnotherField_learnsNothing() {
        // #given a line typed in one field and not sent
        let harness = makeHarness(precedingText: "see you at the gym")
        harness.note("see you at the gym")

        // #when Return is pressed in another field
        harness.focus.publish(precedingText: "", focusChangeSequence: 2)
        _ = harness.controller.observe(Self.key(36))

        // #then the first field's line is not learned as sent
        XCTAssertEqual(harness.learned.values, [])
    }

    func test_returnBeforeTheLastKeysWereRead_learnsTheLineWithItsLastLetters() {
        // #given a line whose last letters were typed after the field was last read, as when a
        // message ends with a word followed at once by Return in a host that publishes late
        let harness = makeHarness(precedingText: "see you at the gy")
        harness.note("see you at the gy")
        _ = harness.controller.observe(Self.typed("m"))

        // #when Return sends the line
        _ = harness.controller.observe(Self.key(36))

        // #then the line is learned whole: the key itself says which letter the field had not
        // reported yet
        XCTAssertEqual(harness.learned.values, ["see you at the gym"])
    }

    func test_shiftReturn_learnsTheLineItEnds() {
        // #given the first line of a message in a chat box
        let harness = makeHarness(precedingText: "see you at the gym")
        harness.note("see you at the gym")

        // #when Shift+Return starts the next line of the same message
        _ = harness.controller.observe(Self.key(36, flags: .maskShift))

        // #then the line it ended is learned, as one sent with Return would be
        XCTAssertEqual(harness.learned.values, ["see you at the gym"])
    }

    func test_dotInsideAFileName_doesNotStartTheSentenceThere() {
        // #given a line that names a file
        let harness = makeHarness(precedingText: "please open report.txt and read it")
        harness.note("please open report.txt and read it")

        // #when it is sent
        _ = harness.controller.observe(Self.key(36))

        // #then the whole line is learned, not the part after the dot
        XCTAssertEqual(harness.learned.values, ["please open report.txt and read it"])
    }

    func test_sentenceEndingInSeveralMarks_isLearned() {
        // #given a sentence finished with three exclamation marks and a space
        let harness = makeHarness(precedingText: "we finally shipped it!!! ")
        harness.note("we finally shipped it!!! ")
        flushMainQueue()

        // #then it is learned without them
        XCTAssertEqual(harness.learned.values, ["we finally shipped it"])
    }

    // MARK: - Harness

    @MainActor
    struct Harness {
        let controller: WordPredictionController
        let panel: RecordingStripPanel
        let focus: StripFocus
        let inserter: RigInserter
        let learned: LearnedSentences
        let commitCounter: StripCommitCounter

        var commits: Int { commitCounter.value }
        /// No pick reached the field, neither as an insertion nor as a replacement.
        var typedNothing: Bool { inserter.insertedChunks.isEmpty && inserter.replacements.isEmpty }

        func note(_ text: String) {
            controller.noteTypedText(text, caretRect: .zero, focusChangeSequence: 1)
        }
    }

    func makeHarness(
        precedingText: String,
        trailingText: String = "",
        isSpellingPending: @escaping () -> Bool = { false },
        languageModel: @escaping (String) -> LanguageModelScores? = { _ in nil },
        isLanguageModelPending: @escaping (String) -> Bool = { _ in false },
        isAnotherPanelUp: @escaping () -> Bool = { false },
        idle: InlinePanelIdleTimer? = nil,
        dictionary: Set<String> = [],
        slips: [String: String] = [:],
        pickFollow: TimeInterval = 5,
        learnDelay: TimeInterval = 0,
        isNeverSuggested: @escaping (String) -> Bool = { _ in false }
    ) -> Harness {
        let model = NextWordModelFixture.make([
            "": (100, [("the", 30), ("to", 20)]),
            "<s>": (50, [("we", 20), ("i", 10)]),
            "want": (40, [("to", 30), ("it", 5)]),
            "want to": (30, [("go", 12), ("be", 8), ("get", 4)]),
        ])
        var sources = NextWordPredictor.Sources(
            model: model,
            completions: { prefix, limit in Array(dictionary.filter { $0.hasPrefix(prefix) }.sorted().prefix(limit)) },
            personal: { _ in nil },
            languageModel: languageModel
        )
        sources.fuzzyCompletions = { prefix, _ in slips[prefix].map { [$0] } ?? [] }
        sources.generalCount = { dictionary.contains($0) ? 1 : 0 }
        sources.isKnownWord = { dictionary.contains($0) }
        sources.isNeverSuggested = isNeverSuggested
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
            isSpellingPending: isSpellingPending,
            learnDelay: learnDelay,
            isLanguageModelPending: isLanguageModelPending,
            languageModelWait: 0.03,
            isAnotherPanelUp: isAnotherPanelUp,
            idle: idle,
            heldKeyQuiet: 0.04,
            pickFollow: pickFollow
        )
        controller.onCommitted = { counter.value += 1 }
        controller.start()
        retained.append(contentsOf: [controller, panel, focus, inserter, learned, counter] as [AnyObject])
        return Harness(controller: controller, panel: panel, focus: focus, inserter: inserter, learned: learned, commitCounter: counter)
    }

    // MARK: - Tab keeps its promise, and typing over what was deleted

    private static let backspace = CapturedInputEvent(kind: .textMutation, keyCode: 51, characters: "", flags: [])
    private static let optionDelete = CapturedInputEvent(kind: .textMutation, keyCode: 51, characters: "", flags: .maskAlternate)

    private func wait(_ seconds: TimeInterval) {
        let fence = expectation(description: "waited")
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { fence.fulfill() }
        wait(for: [fence], timeout: seconds + 1)
    }

    func test_tabWhenTheAppCurledAnEarlierApostrophe_stillTypesTheWord() {
        // #given a strip, a letter typed since, and an app that shows the text with the
        // apostrophe of an earlier word curled: the field never reads as the keys left it
        let harness = makeHarness(precedingText: "I don't want to g")
        harness.note("I don't want to g")
        _ = harness.controller.observe(Self.typed("e"))
        harness.focus.setPrecedingText("I don\u{2019}t want to ge")

        // #when Tab is pressed
        XCTAssertTrue(harness.controller.observe(Self.key(48)))
        flushMainQueue()

        // #then the word is typed: the letters under the caret are the ones the writer typed
        XCTAssertEqual(harness.inserter.insertedChunks.first, "t ")
    }

    func test_tabWhenTheFieldEndsInAnotherWord_isStillNotTyped() {
        // #given the same, and a field whose last word is not the one the keys left
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        _ = harness.controller.observe(Self.typed("e"))
        harness.focus.setPrecedingText("I want to be")

        // #when Tab is pressed, and its second look at the field is over
        _ = harness.controller.observe(Self.key(48))
        wait(0.3)

        // #then nothing is typed over a word the writer did not type
        XCTAssertTrue(harness.typedNothing)
    }

    func test_tabOnAStripDrawnWithARing_isTaken_evenIfTheLastReadCallsTheFieldOneLine() {
        // #given a strip with the ring on its first word, in a message box
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        XCTAssertEqual(harness.panel.selectedIndex, 0)

        // #when a read comes back describing a one-line field (another element answered for
        // this one) and Tab is pressed
        harness.focus.role = "AXTextField"
        harness.focus.setPrecedingText("I want to g")
        let taken = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then Tab does what the ring on screen says
        XCTAssertTrue(taken)
        XCTAssertEqual(harness.inserter.insertedChunks, ["o "])
    }

    func test_letterTheFieldShowedBeforeItWasHeard_keepsTheStrip() {
        // #given a strip for `g`, and a read taken while the next letter was landing: the app has
        // the `e` and reports it, after a caret from before it, and Cotabby has not heard the key
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        harness.focus.setTrailingText("e")

        // #when the key is heard, late
        _ = harness.controller.observe(Self.typed("e"))

        // #then the letter is not taken for text that follows the caret: the strip stays, for `ge`
        XCTAssertFalse(harness.panel.isHidden)
        XCTAssertEqual(harness.panel.words, ["get"])
    }

    func test_tabOnAReadWithTheCaretBehindTheLastKey_typesTheSpaceToo() {
        // #given a letter typed, and a read that has the letter in the text but the caret from
        // before it: the letter stands "after the caret"
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        _ = harness.controller.observe(Self.typed("e"))
        harness.focus.setTrailingText("e")

        // #when Tab is pressed
        XCTAssertTrue(harness.controller.observe(Self.key(48)))
        flushMainQueue()

        // #then the word gets its space: that letter is not text of the line
        XCTAssertEqual(harness.inserter.insertedChunks, ["t "])
        XCTAssertFalse(harness.panel.isHidden)
    }

    func test_escapeThenDeletingTheWord_bringsTheStripBack() {
        // #given a strip dismissed with Escape while a word was being typed
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        _ = harness.controller.observe(Self.key(53))
        XCTAssertTrue(harness.panel.isHidden)

        // #when the writer deletes that word back to its space
        _ = harness.controller.observe(Self.backspace)

        // #then the silence ended with the word, and the next word has a strip
        XCTAssertFalse(harness.panel.isHidden)
        XCTAssertEqual(harness.panel.words.first, "go")
    }

    func test_escapeThenOptionDeleteOfTheWord_bringsTheStripBackForTheNextWord() {
        // #given a strip dismissed with Escape while a word was being typed
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        _ = harness.controller.observe(Self.key(53))

        // #when the writer cuts the word with Option+Delete and starts it again
        _ = harness.controller.observe(Self.optionDelete)
        _ = harness.controller.observe(Self.typed("g"))

        // #then the Escape went with the word it was for, and the keys still say what is left
        XCTAssertFalse(harness.panel.isHidden)
        XCTAssertEqual(harness.panel.words.first, "go")
    }

    func test_optionDelete_leavesTheTextKnown_onlyWhereEveryAppCutsTheSame() {
        // A plain word after a space or at the start goes, with the spaces after it.
        XCTAssertEqual(WordPredictionController.text(afterDeletingTheLastWordOf: "I want to"), "I want ")
        XCTAssertEqual(WordPredictionController.text(afterDeletingTheLastWordOf: "I want to  "), "I want ")
        XCTAssertEqual(WordPredictionController.text(afterDeletingTheLastWordOf: "to"), "")
        XCTAssertEqual(WordPredictionController.text(afterDeletingTheLastWordOf: "one\ntwo"), "one\n")
        // With a mark in the word, apps cut at different places: the next read says.
        for text in ["I don't", "well-known", "see you.", "a/b", "", "   "] {
            XCTAssertNil(WordPredictionController.text(afterDeletingTheLastWordOf: text), text)
        }
    }

    func test_firstWordAfterReturn_hasAStripFromItsFirstLetter_whileTheFieldStillShowsTheSentLine() {
        // #given a field that has been seen empty, then a line the writer sends with Return,
        // in an app that has not reported it yet
        let harness = makeHarness(precedingText: "")
        harness.note("")
        harness.controller.noteFieldHasNoText()
        harness.focus.setPrecedingText("I want to go")
        harness.note("I want to go")
        _ = harness.controller.observe(Self.key(36))

        // #when the first letter of the next message is typed
        _ = harness.controller.observe(Self.typed("w"))

        // #then the strip is drawn for that letter, at the start of a line
        XCTAssertFalse(harness.panel.isHidden)
        XCTAssertEqual(harness.panel.words.first?.lowercased().hasPrefix("w"), true)
        // A fix is not typed from the keys while the field has not said what Return did.
        XCTAssertNil(harness.controller.textAfterKeys(typing: "a"))

        // #when the field reads as empty: the line was sent
        harness.focus.setPrecedingText("")

        // #then the keys are known to be right, and a fix can go by them
        XCTAssertEqual(harness.controller.textAfterKeys(typing: "a"), "wa")
    }

    func test_firstWordAfterReturn_whereTheEmptyFieldsCaretIsNotKnown_waitsForTheRead() {
        // #given a field never seen empty: all that is known of the caret is the end of the line
        let harness = makeHarness(precedingText: "I want to go", dictionary: ["wave"])
        harness.note("I want to go")
        _ = harness.controller.observe(Self.key(36))

        // #when the first letter of the next message is typed before any read
        _ = harness.controller.observe(Self.typed("w"))

        // #then no strip is drawn at the end of the sent line
        XCTAssertTrue(harness.panel.isHidden)

        // #when the field reads as empty and the next letter is typed
        harness.focus.setPrecedingText("")
        harness.controller.noteFieldHasNoText()
        _ = harness.controller.observe(Self.typed("a"))

        // #then the strip is drawn, from the keys
        XCTAssertFalse(harness.panel.isHidden)
    }

    func test_afterASend_inAnAppAlwaysAKeyLate_theNextMessageHasAStrip() {
        // #given a field never seen empty and a message sent from it
        let harness = makeHarness(precedingText: "I want to go", dictionary: ["wave"])
        harness.note("I want to go")
        _ = harness.controller.observe(Self.key(36))
        _ = harness.controller.observe(Self.typed("w"))

        // #when the app shows the empty field only after the first letter, and nobody asks for
        // more: the spelling side waits for a read that has caught up
        harness.focus.publish(precedingText: "", focusChangeSequence: 1, sameElement: true)
        _ = harness.controller.observe(Self.typed("a"))

        // #then the second letter has its strip
        XCTAssertFalse(harness.panel.isHidden)
    }

    func test_afterReturn_aReadStillShortOfTheSentLine_saysNothingAboutWhatReturnDid() {
        // #given a Return, and a field that is still one letter behind the line before it
        let harness = makeHarness(precedingText: "I want to go")
        harness.note("I want to go")
        _ = harness.controller.observe(Self.key(36))
        _ = harness.controller.observe(Self.typed("w"))
        harness.focus.setPrecedingText("I want to g")

        // #then that read is from before the Return: no fix is typed from the keys on it
        XCTAssertNil(harness.controller.textAfterKeys(typing: "a"))
        XCTAssertNil(harness.controller.textAfterKeys(typing: "a"))
    }

    func test_typedRightAfterAClick_aReadOfPartOfTheBurst_isNotTakenForTheText() {
        // #given a click with no strip up, which leaves the text unknown, and `to` typed
        // before any read
        let harness = makeHarness(precedingText: "I want ")
        harness.note("I want ")
        _ = harness.controller.observe(Self.key(53))
        harness.controller.notePointerDown()
        _ = harness.controller.observe(Self.typed("t"))
        _ = harness.controller.observe(Self.typed("o"))

        // #when the app reports the first of the two letters
        harness.focus.setPrecedingText("I want t")

        // #then that read is behind the keys: nothing is settled on it
        XCTAssertTrue(harness.controller.isBehindTheKeys("I want t"))
        harness.note("I want t")
        XCTAssertNil(harness.controller.textAfterKeys(typing: ""))

        // #when the app has caught up
        harness.focus.setPrecedingText("I want to")
        XCTAssertFalse(harness.controller.isBehindTheKeys("I want to"))
        harness.note("I want to")

        // #then the text is known, whole
        XCTAssertEqual(harness.controller.textAfterKeys(typing: ""), "I want to")
    }

    func test_typedRightAfterAClick_inAnAppThatNeverCatchesUp_theNextKeyStillHasAStrip() {
        // #given a click with no strip up, and `to ` typed before any read
        let harness = makeHarness(precedingText: "I want ")
        harness.note("I want ")
        _ = harness.controller.observe(Self.key(53))
        harness.controller.notePointerDown()
        for letter in ["t", "o", " "] { _ = harness.controller.observe(Self.typed(letter)) }

        // #when the app reports those keys one read behind the writer, twice
        harness.focus.publish(precedingText: "I want t", focusChangeSequence: 1, sameElement: true)
        XCTAssertNil(harness.controller.textAfterKeys(typing: ""))
        harness.focus.publish(precedingText: "I want to", focusChangeSequence: 1, sameElement: true)
        XCTAssertTrue(harness.controller.isBehindTheKeys("I want to"))
        _ = harness.controller.observe(Self.typed("g"))
        flushMainQueue()

        // #then the text is known whole, and that letter has its strip
        XCTAssertEqual(harness.controller.textAfterKeys(typing: ""), "I want to g")
        XCTAssertFalse(harness.panel.isHidden)
        XCTAssertEqual(harness.panel.words.first, "go")
    }

    func test_longMessageTypedRightAfterAClick_inAnAppThatNeverCatchesUp_getsItsStripBackMidway() {
        // #given a click, then a long message typed before any read, as into a new chat message
        let harness = makeHarness(precedingText: "")
        harness.note("")
        _ = harness.controller.observe(Self.key(53))
        harness.controller.notePointerDown()
        let message = "numbers look better than last week, so now I want to"
        for letter in message { _ = harness.controller.observe(Self.typed(String(letter))) }

        // #when the app reports the keys two behind the writer, and one key later one behind
        harness.focus.publish(precedingText: String(message.dropLast(2)), focusChangeSequence: 1, sameElement: true)
        _ = harness.controller.observe(Self.typed(" "))
        harness.focus.publish(precedingText: String(message.dropLast(1)), focusChangeSequence: 1, sameElement: true)
        _ = harness.controller.observe(Self.typed("g"))
        flushMainQueue()

        // #then the text is known again and the strip is back: it used to stay down for the
        // whole message, spelling fixes with it, until the writer paused
        // (The last 32 keys, all that is kept, must not start with the letter the read adds,
        // `t`: "the first read showed none of the kept keys" would then fit as well, and that
        // pair of reads rightly decides nothing. In typing the next pair decides.)
        XCTAssertEqual(harness.controller.textAfterKeys(typing: ""), message + " g")
        XCTAssertFalse(harness.panel.isHidden)
        XCTAssertEqual(harness.panel.words.first, "go")
    }

    func test_typedRightAfterAClick_whereTheFieldEndedWithTheSameLetters_oneReadIsNotBuiltOn() {
        // #given a click at the end of `I want to`, and `tom` typed before any read
        let harness = makeHarness(precedingText: "I want to")
        harness.note("I want to")
        _ = harness.controller.observe(Self.key(53))
        harness.controller.notePointerDown()
        for letter in ["t", "o", "m"] { _ = harness.controller.observe(Self.typed(letter)) }

        // #when the app reports the field as it was, which ends with the first two typed letters
        harness.focus.publish(precedingText: "I want to", focusChangeSequence: 1, sameElement: true)

        // #then that read is not taken for one that shows two of the keys
        XCTAssertNil(harness.controller.textAfterKeys(typing: ""))
    }

    func test_lineSentByReturn_isKnownUntilTheFieldSaysItIsGone() {
        // #given a line sent with Return
        let harness = makeHarness(precedingText: "go there now")
        harness.note("go there now")
        _ = harness.controller.observe(Self.key(36))
        XCTAssertEqual(harness.controller.lineSentByReturn, "go there now")

        // #when the field reads as empty
        harness.focus.setPrecedingText("")
        harness.controller.noteFieldHasNoText()

        // #then the line is let go: the next message may start the same way, and its reads
        // are not reads of the old line
        XCTAssertNil(harness.controller.lineSentByReturn)
    }

    func test_lineSentByReturn_isForgottenByAClick() {
        // #given a line sent with Return, and no read since
        let harness = makeHarness(precedingText: "go there now")
        harness.note("go there now")
        _ = harness.controller.observe(Self.key(53))
        _ = harness.controller.observe(Self.key(36))

        // #when the writer clicks somewhere
        harness.controller.notePointerDown()

        // #then what Return did is no longer what the next empty read is about
        XCTAssertNil(harness.controller.lineSentByReturn)
    }

    func test_clickThenDeleteThenRetype_aReadWithOnlySomeOfTheDeletes_isNotTakenForTheText() {
        // #given a click at the end of `tehn`, and two Deletes before any read
        let harness = makeHarness(precedingText: "and tehn")
        harness.note("and tehn")
        _ = harness.controller.observe(Self.key(53))
        harness.controller.notePointerDown()
        _ = harness.controller.observe(Self.typed("\u{7F}", keyCode: 51))
        _ = harness.controller.observe(Self.typed("\u{7F}", keyCode: 51))

        // #when the app has shown one of the two
        harness.focus.setPrecedingText("and teh")

        // #then nothing is settled on that read
        XCTAssertTrue(harness.controller.isBehindTheKeys("and teh"))
        harness.note("and teh")
        XCTAssertNil(harness.controller.textAfterKeys(typing: ""))
    }

    func test_returnThatAddsALine_isSettledByTheNextRead() {
        // #given a Return in an editor, where it starts a new line under the old text
        let harness = makeHarness(precedingText: "I want to go")
        harness.note("I want to go")
        _ = harness.controller.observe(Self.key(36))

        // #when the field reports the old text with the line break
        harness.focus.setPrecedingText("I want to go\n")
        harness.note("I want to go\n")
        _ = harness.controller.observe(Self.typed("w"))

        // #then that read is believed at once, and the keys go on from it
        XCTAssertEqual(harness.controller.textAfterKeys(typing: "a"), "I want to go\nwa")
    }

    func test_shiftReturn_isALineBreak() {
        // #given Shift+Return, which adds a line wherever plain Return sends
        let harness = makeHarness(precedingText: "I want to go")
        harness.note("I want to go")
        _ = harness.controller.observe(Self.key(36, flags: .maskShift))
        _ = harness.controller.observe(Self.typed("w"))

        // #then the keys hold the old text, the break and the letter
        XCTAssertEqual(harness.controller.textAfterKeys(typing: "a"), "I want to go\nwa")
    }

    func test_returnInAOneLineField_leavesTheTextToTheNextRead() {
        // #given a search box, where Return submits and the text usually stays
        let harness = makeHarness(precedingText: "I want to go")
        harness.focus.role = "AXSearchField"
        harness.focus.setPrecedingText("I want to go")
        harness.note("I want to go")
        _ = harness.controller.observe(Self.key(36))

        // #when a letter follows
        _ = harness.controller.observe(Self.typed("w"))

        // #then nothing is assumed about the text
        XCTAssertNil(harness.controller.textAfterKeys(typing: "a"))
    }

    func test_rightAfterAClick_theLineFromBeforeIt_placesNoEdit() {
        // #given a line typed, and a click somewhere else in it
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        harness.panel.onClickOutside?()
        harness.controller.notePointerDown()

        // #then a read of the old line is not where the next edit goes
        XCTAssertFalse(harness.controller.canPlaceAnEdit(on: "I want to g"))
        XCTAssertTrue(harness.controller.isBehindTheKeys("I want to g"))
    }

    func test_twoDeletesRightAfterReturn_doNotBringTheOldLineBack() {
        // #given a line ended with Return
        let harness = makeHarness(precedingText: "that is good")
        harness.note("that is good")
        _ = harness.controller.observe(Self.key(36))

        // #when Delete takes the line break and the last letter, and the app shows only the first
        (0..<2).forEach { _ in _ = harness.controller.observe(Self.backspace) }
        harness.focus.setPrecedingText("that is good")

        // #then no edit is placed on the line one letter too long
        XCTAssertFalse(harness.controller.canPlaceAnEdit(on: "that is good"))
    }

    func test_twoLinesTypedIntoASlowApp_aReadOfTheFirstPlacesNoEditOnTheSecond() {
        // #given a note, a line typed under it, Return, and a word on the line after
        let harness = makeHarness(precedingText: "Really necessary ")
        harness.note("Really necessary ")
        _ = harness.controller.observe(Self.key(36))
        "on after".forEach { _ = harness.controller.observe(Self.typed(String($0))) }
        _ = harness.controller.observe(Self.key(36))
        "could ".forEach { _ = harness.controller.observe(Self.typed(String($0))) }

        // #then the app showing the first line is behind, and nothing may be typed for it
        XCTAssertFalse(harness.controller.canPlaceAnEdit(on: "Really necessary \non "))
        XCTAssertTrue(harness.controller.isBehindTheKeys("Really necessary \non "))
        // and a read that ends with the new line is the one to go by
        XCTAssertTrue(harness.controller.canPlaceAnEdit(on: "Really necessary \non after\ncould "))
    }

    func test_clickAfterEscape_endsTheSilence() {
        // #given a strip dismissed with Escape
        let harness = makeHarness(precedingText: "I want to ")
        harness.note("I want to ")
        _ = harness.controller.observe(Self.key(53))

        // #when the writer clicks somewhere and types there
        harness.controller.notePointerDown()
        _ = harness.controller.observe(Self.typed("g"))
        harness.focus.setPrecedingText("I want to g")
        harness.note("I want to g")

        // #then the word typed there has a strip
        XCTAssertFalse(harness.panel.isHidden)
    }

    func test_firstLetterAfterALineWasSent_hasAStripAtTheKey() {
        // #given a message sent with Return, and a field the app has emptied since
        let harness = makeHarness(precedingText: "I want to go")
        harness.note("I want to go")
        _ = harness.controller.observe(Self.key(36))
        harness.focus.setPrecedingText("")
        harness.controller.noteFieldHasNoText()
        wait(0.5)

        // #when the first letter of the next message is typed, before any read of it
        _ = harness.controller.observe(Self.typed("w"))

        // #then the strip is drawn from the key
        XCTAssertFalse(harness.panel.isHidden)
        XCTAssertEqual(harness.panel.words.first?.lowercased(), "we")
    }

    func test_fieldThatChangesWhileNobodyTypes_isWhatTheNextKeyStartsFrom() {
        // #given the caret moved with an arrow, the keys started again from the quiet field
        let harness = makeHarness(precedingText: "I want it")
        harness.note("I want it")
        _ = harness.controller.observe(Self.key(123))
        wait(0.5)

        // #when the field changes with no key (the app finished publishing), and a letter follows
        harness.focus.publish(precedingText: "I want to ", focusChangeSequence: 1, sameElement: true)
        _ = harness.controller.observe(Self.typed("g"))

        // #then the strip is for the letter after the text the field held last
        XCTAssertEqual(harness.panel.words.first, "go")
    }

    func test_deleteThenReturnAtOnce_theLineOneLetterLonger_doesNotSayWhatReturnDid() {
        // #given a letter deleted and Return pressed, in an app that still shows that letter
        let harness = makeHarness(precedingText: "we could")
        harness.note("we could")
        _ = harness.controller.observe(Self.backspace)
        _ = harness.controller.observe(Self.key(36))

        // #when the spelling side asks what the keys left
        XCTAssertNil(harness.controller.textAfterKeys(typing: ""))

        // #then Return is still unconfirmed, and a Delete reaches into text nobody knows
        XCTAssertEqual(harness.controller.lineSentByReturn, "we coul")
        _ = harness.controller.observe(Self.backspace)
        XCTAssertFalse(harness.controller.canPlaceAnEdit(on: "we coul"))
        XCTAssertNil(harness.controller.textAfterKeys(typing: ""))
    }

    func test_clickAfterASlip_noEditIsPlacedUntilTheNextKey() {
        // #given a slip with its Space, then a click, in an app that froze before the click
        let harness = makeHarness(precedingText: "the calende")
        harness.note("the calende")
        _ = harness.controller.observe(Self.typed("r"))
        _ = harness.controller.observe(Self.typed(" "))
        harness.controller.notePointerDown()
        harness.focus.setPrecedingText("the calender ")
        wait(0.6)

        // #then the text it shows may be the text before the click, however quiet it is
        XCTAssertFalse(harness.controller.canPlaceAnEdit(on: "the calender "))

        // #and the writer typing on ends that
        _ = harness.controller.observe(Self.typed("i"))
        harness.focus.setPrecedingText("the calender i")
        XCTAssertTrue(harness.controller.canPlaceAnEdit(on: "the calender i"))
    }

    func test_appFrozenInTheMiddleOfAWord_isNotTrustedForBeingQuiet() {
        // #given an arrow, then letters typed into an app that stops before the last of them
        let harness = makeHarness(precedingText: "should please")
        harness.note("should please")
        _ = harness.controller.observe(Self.key(123))
        "untill wi".forEach { _ = harness.controller.observe(Self.typed(String($0))) }
        harness.focus.setPrecedingText("should puntill w")

        // #when nothing happens for longer than a quiet field is waited for
        wait(0.6)

        // #then no edit is counted on what it shows: the `i` is still on its way
        XCTAssertFalse(harness.controller.canPlaceAnEdit(on: "should puntill w"))
        XCTAssertTrue(harness.controller.isBehindTheKeys("should puntill w"))

        // #and it is trusted once it shows the last letter, and the keys go on from there
        harness.focus.setPrecedingText("should puntill wi")
        wait(0.6)
        XCTAssertTrue(harness.controller.canPlaceAnEdit(on: "should puntill wi"))
    }

    func test_appThatNeverShowsTheLastLetter_isTrustedInTheEnd() {
        // #given an app that takes a letter for something else and never shows it
        let harness = makeHarness(precedingText: "should please")
        harness.note("should please")
        _ = harness.controller.observe(Self.key(123))
        "untill wi".forEach { _ = harness.controller.observe(Self.typed(String($0))) }
        harness.focus.setPrecedingText("should puntill w")

        // #then, once no app can still be behind, what it shows is the text
        wait(1.9)
        XCTAssertTrue(harness.controller.canPlaceAnEdit(on: "should puntill w"))
    }

    func test_wordSelectedAndDeleted_nothingBeforeItIsCountedAsDeleted() {
        // #given a word selected with a double click, and the field read while it is
        let harness = makeHarness(precedingText: "our calendar today")
        harness.note("our calendar today")
        harness.controller.notePointerDown()
        harness.focus.select("today", after: "our calendar ")
        harness.note("our calendar ")
        XCTAssertTrue(harness.panel.isHidden)

        // #when Delete takes the selection, and a word is begun in its place
        _ = harness.controller.observe(Self.backspace)
        harness.focus.setPrecedingText("our calendar ")
        wait(0.5)
        _ = harness.controller.observe(Self.typed("a"))

        // #then the text is the one before the selection and the letter
        XCTAssertTrue(harness.controller.canPlaceAnEdit(on: "our calendar a"))
        XCTAssertFalse(harness.controller.canPlaceAnEdit(on: "our calendar "))
    }

    func test_deleteHeld_thenReturnAndALetterAtOnce_readOfTheOldLine_isBehind() {
        // #given Delete held through part of a line, then Return and an `i` within the hold's last moment
        let harness = makeHarness(precedingText: "a question, really friends")
        harness.note("a question, really friends")
        var repeated = Self.backspace
        repeated.isRepeat = true
        (0..<5).forEach { _ in _ = harness.controller.observe(repeated) }
        _ = harness.controller.observe(Self.key(36))
        _ = harness.controller.observe(Self.typed("i"))
        wait(0.2)

        // #then the old line on its way out is behind, although it ends in an `i`
        harness.focus.setPrecedingText("a question, really fri")
        XCTAssertTrue(harness.controller.isBehindTheKeys("a question, really fri"))

        // #and the new line is not
        harness.focus.setPrecedingText("i")
        XCTAssertFalse(harness.controller.isBehindTheKeys("i"))
    }

    func test_fixThatLeftALetter_isNotFixedOnceMoreFromAnOldRead() {
        // #given a fix in an app that loses one of its Backspaces, and a Delete right after it
        let harness = makeHarness(precedingText: "it acheive")
        harness.note("it acheive")
        harness.controller.noteFixTyped("achieve ", replacing: "acheive", after: "it ")
        _ = harness.controller.observe(Self.backspace)
        wait(0.2)
        harness.focus.setPrecedingText("it aachieve ")
        harness.note("it aachieve ")

        // #then the spelling side may not count an edit on the read that shows the leftover
        XCTAssertFalse(harness.controller.canPlaceAnEdit(on: "it aachieve "))
        XCTAssertTrue(harness.controller.canPlaceAnEdit(on: "it achieve"))
    }

    func test_letterTypedBehindAWordEndingInIt_readFromBeforeTheLetter_isBehind() {
        // #given the caret moved with an arrow to the end of `right`, in an app that is behind
        let harness = makeHarness(precedingText: "the righ")
        harness.focus.setTrailingText("t one")
        harness.note("the righ")
        _ = harness.controller.observe(Self.key(124))

        // #when a `t` is typed there, and the app shows only the arrow
        _ = harness.controller.observe(Self.typed("t"))
        harness.focus.setPrecedingText("the right")
        harness.focus.setTrailingText(" one")

        // #then that read is from before the letter, although it ends in it
        XCTAssertTrue(harness.controller.isBehindTheKeys("the right"))
        XCTAssertFalse(harness.controller.canPlaceAnEdit(on: "the right"))

        // #and the read that shows the letter is the text now
        harness.focus.setPrecedingText("the rightt")
        harness.focus.setTrailingText(" one")
        XCTAssertFalse(harness.controller.isBehindTheKeys("the rightt"))
    }

    func test_waitBegunForAnOlderKey_doesNotTrustAReadFromBeforeTheNewest() {
        // #given an arrow, a read that tells the text, and a letter typed a moment later
        let harness = makeHarness(precedingText: "I want it")
        harness.controller.start()
        harness.note("I want it")
        _ = harness.controller.observe(Self.key(123))
        wait(0.2)
        harness.focus.setPrecedingText("I want to ")
        harness.note("I want to ")
        wait(0.1)
        _ = harness.controller.observe(Self.typed("g"))

        // #when the field is gone for one poll as the arrow's wait ends, and comes back without the letter
        harness.focus.loseTheField()
        harness.focus.textAtTheNextRefresh = "I want to "
        harness.focus.tellsOfRefreshes = true
        wait(0.15)

        // #then that read is still taken for one that is behind
        XCTAssertFalse(harness.controller.canPlaceAnEdit(on: "I want to "))
        XCTAssertTrue(harness.controller.isBehindTheKeys("I want to "))
    }

    func test_boxGoneForOneRead_thenACaretALetterBack_noEditIsCountedOnThatRead() {
        // #given a slip typed in a reply box that is no text field for one read, before the last letter
        let harness = makeHarness(precedingText: "we have beginin")
        harness.controller.start()
        harness.note("we have beginin")
        harness.focus.loseTheField()
        _ = harness.controller.observe(Self.typed("g"))
        harness.focus.publish(precedingText: "we have begining", focusChangeSequence: 1)
        harness.note("we have begining")

        // #when the next read has the caret from before that letter
        harness.focus.publish(precedingText: "we have beginin", focusChangeSequence: 1, trailingText: "g")
        harness.note("we have beginin")

        // #then nothing is fixed on it: a letter too few would go (`bbegin in`)
        XCTAssertFalse(harness.controller.canPlaceAnEdit(on: "we have beginin"))
        XCTAssertNotEqual(harness.controller.textAfterKeys(typing: " "), "we have beginin ")

        // #and the read that has every letter is the text again
        harness.focus.publish(precedingText: "we have begining", focusChangeSequence: 1)
        XCTAssertEqual(harness.controller.textAfterKeys(typing: " "), "we have begining ")
    }

    func test_lineDeleted_andTheNextTypedInASlowApp_noEditIsCountedOnAnOldRead() {
        // #given a line deleted with Command+Delete, and the next typed before the app shows its first word
        let harness = makeHarness(precedingText: "an old line")
        harness.controller.start()
        harness.note("an old line")
        _ = harness.controller.observe(Self.key(51, flags: .maskCommand))
        "under from".forEach { _ = harness.controller.observe(Self.typed(String($0))) }
        for read in ["unde", "under"] { harness.focus.publish(precedingText: read, focusChangeSequence: 1) }

        // #when a read has the caret a letter back from there
        harness.focus.publish(precedingText: "unde", focusChangeSequence: 1, trailingText: "r")
        harness.note("unde")

        // #then the text is not that read with the next key behind it, and no edit is counted on it (`underUnder`)
        XCTAssertFalse(harness.controller.canPlaceAnEdit(on: "unde"))
        XCTAssertNotEqual(harness.controller.textAfterKeys(typing: " "), "unde ")
    }

    func test_theTextIsFoundAgainWhileTheWriterPauses_theStripIsDrawnThen() {
        // #given letters typed after the box was gone for one read, in an app that is behind
        let harness = makeHarness(precedingText: "I ")
        harness.controller.start()
        harness.note("I ")
        harness.focus.loseTheField()
        "want to g".forEach { _ = harness.controller.observe(Self.typed(String($0))) }
        XCTAssertTrue(harness.panel.isHidden)

        // #when two reads tell what the text is, and the last one has the caret a letter back
        for read in ["I want t", "I want to", "I want to g"] { harness.focus.publish(precedingText: read, focusChangeSequence: 1) }
        harness.focus.publish(precedingText: "I want to ", focusChangeSequence: 1, trailingText: "g")
        harness.note("I want to ")

        // #then the writer looks at the strip for what they typed, and need not press a key for it
        XCTAssertFalse(harness.panel.isHidden)
        XCTAssertEqual(harness.panel.words.first, "go")
        XCTAssertEqual(harness.controller.textAfterKeys(typing: ""), "I want to g")
    }

    func test_twoDeletesInASlowApp_aCaretALetterBackIsNotTheFirstOfThem() {
        // #given Delete pressed behind `other. ` in an app that has not acted on it, and a read with the caret a
        // letter back: before the caret it has just what the Delete leaves, and the space still stands behind it
        let harness = makeHarness(precedingText: "weird \nother. ")
        harness.controller.start()
        harness.note("weird \nother. ")
        _ = harness.controller.observe(Self.backspace)
        harness.focus.publish(precedingText: "weird \nother.", focusChangeSequence: 1, trailingText: " ")
        XCTAssertTrue(harness.controller.isBehindTheKeys("weird \nother."))
        harness.note("weird \nother.")

        // #when Delete is pressed again, and the app still shows the text from before both
        _ = harness.controller.observe(Self.backspace)
        harness.focus.publish(precedingText: "weird \nother. ", focusChangeSequence: 1)
        harness.note("weird \nother. ")

        // #then that is an old text: a capital counted on it went two letters too far (`weirdOther. `)
        XCTAssertFalse(harness.controller.canPlaceAnEdit(on: "weird \nother. "))
        XCTAssertEqual(harness.controller.textAfterKeys(typing: ""), "weird \nother")
    }

    func test_aDeleteTheAppHasActedOn_isTheTextNow() {
        // #given
        let harness = makeHarness(precedingText: "so other. ", trailingText: "then")
        harness.controller.start()
        harness.note("so other. ")
        _ = harness.controller.observe(Self.backspace)

        // #when the read shows the space gone
        harness.focus.publish(precedingText: "so other.", focusChangeSequence: 1, trailingText: "then")

        // #then
        XCTAssertFalse(harness.controller.isBehindTheKeys("so other."))
    }

    func test_quietFieldNotReadSinceTheKey_isReadBeforeItIsTrusted() {
        // #given a key that changed the text, on a Mac too busy to read the field after it
        let harness = makeHarness(precedingText: "I want it")
        harness.note("I want it")
        _ = harness.controller.observe(Self.key(123))
        harness.focus.textAtTheNextRefresh = "I want to "

        // #when the field has been quiet long enough, and a letter follows
        wait(0.5)
        _ = harness.controller.observe(Self.typed("g"))

        // #then the letter is counted on what the field holds, not on the read from before the key
        XCTAssertEqual(harness.panel.words.first, "go")
    }

    func test_heldBackspaceLetGo_readOfWhatIsLeft_drawsAStripOnceTheFieldHasBeenQuiet() {
        // #given Backspace held for three repeats in an app that deleted two characters
        let harness = makeHarness(precedingText: "I want to go")
        harness.note("I want to go")
        var repeated = Self.backspace
        repeated.isRepeat = true
        (0..<3).forEach { _ in _ = harness.controller.observe(repeated) }
        harness.focus.setPrecedingText("I want to ")
        wait(0.1)

        // #when the field is read right after the key was let go
        harness.note("I want to ")

        // #then it is not believed yet: text left beyond what the repeats add up to is also
        // what an app shows while it is still working through the Deletes
        XCTAssertTrue(harness.panel.isHidden)

        // #when the field has been quiet for as long as the slowest app takes, and is read again
        wait(0.5)
        harness.note("I want to ")

        // #then that read counts: the repeats were never a count of what the app deleted
        XCTAssertFalse(harness.panel.isHidden)
        XCTAssertEqual(harness.panel.words.first, "go")
    }

    func test_heldBackspaceLetGo_readThatShowsEveryDelete_drawsAStripAtOnce() {
        // #given Backspace held for two repeats in an app that deleted a character for each
        let harness = makeHarness(precedingText: "I want to go")
        harness.note("I want to go")
        var repeated = Self.backspace
        repeated.isRepeat = true
        (0..<2).forEach { _ in _ = harness.controller.observe(repeated) }
        harness.focus.setPrecedingText("I want to ")
        wait(0.1)

        // #when the field is read after the key was let go
        harness.note("I want to ")

        // #then the strip is drawn with no wait
        XCTAssertFalse(harness.panel.isHidden)
        XCTAssertEqual(harness.panel.words.first, "go")
    }

    func test_backspaceBetweenAMarkAndItsMove_leavesTheWordWhole() {
        // #given a pick, a period typed right after it, and a Backspace before the period lands
        let harness = makeHarness(precedingText: "I want to g")
        harness.note("I want to g")
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        XCTAssertEqual(harness.inserter.insertedChunks, ["o "])
        _ = harness.controller.observe(CapturedInputEvent(kind: .textMutation, keyCode: 47, characters: ".", flags: []))
        _ = harness.controller.observe(Self.backspace)
        harness.focus.setPrecedingText("I want to go")

        // #when the period is typed
        wait(0.2)

        // #then it is typed as it is: the Backspace already took the space, and moving the mark
        // "against the word" deleted the word's last letter
        XCTAssertEqual(harness.inserter.insertedChunks.last, ".")
        XCTAssertTrue(harness.inserter.replacements.isEmpty)
    }

    func test_stripHeldBackWhileTheWriterArrowed_doesNotTakeTheRingBack() {
        // #given a strip on screen, the next one held back for the language model, and the ring
        // moved to the second word meanwhile
        let harness = makeHarnessWithAStripHeldBackAfterTheNextKey()
        let shown = harness.panel.words
        _ = harness.controller.observe(Self.typed("e"))
        XCTAssertTrue(harness.controller.observe(Self.key(124)))
        XCTAssertEqual(harness.panel.selectedIndex, 1)

        // #when the wait for the model runs out
        wait(0.1)

        // #then the strip the writer is choosing from stays
        XCTAssertEqual(harness.panel.words, shown)
        XCTAssertEqual(harness.panel.selectedIndex, 1)
    }

    func test_stripAfterAPick_isNotReorderedOnceItCouldHaveBeenRead() {
        // #given the strip that follows a pick, on screen for a quarter of a second
        let answer = LanguageModelFixture.scores(textBefore: "I want to ", ["be": 0.6, "go": 0.2, "get": 0.05])
        var isReady = false
        let harness = makeHarness(precedingText: "I want ", languageModel: { _ in isReady ? answer : nil })
        harness.note("I want ")
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        XCTAssertEqual(Array(harness.panel.words.prefix(2)), ["go", "be"])
        wait(0.25)

        // #when the language model's answer arrives
        isReady = true
        harness.controller.redrawWithLanguageModel()

        // #then the first word does not change under the writer's eyes
        XCTAssertEqual(Array(harness.panel.words.prefix(2)), ["go", "be"])
    }

    func test_lineSentWithCommandReturn_isLearned() {
        // #given a line typed in an app where Command+Return sends
        let harness = makeHarness(precedingText: "we can do it")
        harness.note("we can do it")

        // #when it is sent
        _ = harness.controller.observe(Self.key(36, flags: .maskCommand))
        flushMainQueue()

        // #then it is learned like a line sent with Return
        XCTAssertEqual(harness.learned.values, ["we can do it"])
    }

    func test_shortLineAfterAPastedLineWasSent_isLearnedOnceTheFieldReadEmpty() {
        // #given a pasted line that was sent, and the read that shows the field empty, which is
        // reported apart from the reads of text
        let harness = makeHarness(precedingText: "")
        harness.note("")
        _ = harness.controller.observe(Self.key(9, flags: .maskCommand))
        harness.note("the report is due on monday")
        _ = harness.controller.observe(Self.key(36))
        harness.controller.noteFieldHasNoText()

        // #when the writer types a short line of their own and sends it
        harness.note("we can do it")
        _ = harness.controller.observe(Self.key(36))
        flushMainQueue()

        // #then it is learned
        XCTAssertEqual(harness.learned.values, ["we can do it"])
    }

    // MARK: - The whole strip with the real model, no screen
    //
    // The live typing test needs an unlocked screen. These run the same path without one: the
    // production predictor (bundled table, the dictionary as the app loads it, the word lists, the
    // American spellings) and the real model service behind the real controller, with only the
    // text field, the panel and the key injector stood in. They need a model file, so they run when
    // TEST_RUNNER_WORD_LM_FILE names one, like `WordLanguageModelLiveTests`.

    private func makeRealHarness(text: String = "") throws -> (harness: Harness, service: WordLanguageModelService) {
        guard let modelPath = ProcessInfo.processInfo.environment["WORD_LM_FILE"] else {
            throw XCTSkip("Set TEST_RUNNER_WORD_LM_FILE to run the strip against a real model")
        }
        let corrector = try Self.appDictionary()
        let service = WordLanguageModelService(
            modelURL: URL(fileURLWithPath: modelPath), wordListURLs: WordLanguageModelService.bundledWordListURLs()
        )
        let predict = WordPredictionController.makePredictor(
            model: try XCTUnwrap(NextWordModel.bundled()),
            symSpellCorrector: corrector,
            phrases: PersonalPhraseModel(fileURL: nil),
            languageModel: service,
            americanSpellings: try XCTUnwrap(AmericanSpellings.preferredOnThisMac(region: "US"))
        )
        let panel = RecordingStripPanel()
        let focus = StripFocus(precedingText: text)
        let inserter = RigInserter()
        let learned = LearnedSentences()
        let counter = StripCommitCounter()
        let controller = WordPredictionController(
            panel: panel,
            focusModel: focus,
            inserter: inserter,
            predict: predict,
            isEnabled: { true },
            learn: { learned.values.append($0) },
            isSpellingPending: { false },
            learnDelay: 0,
            isLanguageModelPending: { service.isAnswerPending(forTextBefore: $0) },
            languageModelWait: 0.05
        )
        service.onReady = { [weak controller] in controller?.redrawWithLanguageModel() }
        controller.onCommitted = { counter.value += 1 }
        controller.start()
        service.warmUp()
        retained.append(contentsOf: [controller, panel, focus, inserter, learned, counter, service] as [AnyObject])
        return (Harness(controller: controller, panel: panel, focus: focus, inserter: inserter, learned: learned, commitCounter: counter), service)
    }

    /// The spelling dictionary with everything the app adds to it, built once for all tests.
    private static var sharedAppDictionary: SymSpellCorrector?
    private static func appDictionary() throws -> SymSpellCorrector {
        if let sharedAppDictionary { return sharedAppDictionary }
        let url = try XCTUnwrap(Bundle.main.url(forResource: "frequency_dictionary_en_82_765", withExtension: "txt"))
        let corrector = SymSpellCorrector(preloadLanguage: nil)
        corrector.loadForTesting(
            contents: try String(contentsOf: url, encoding: .utf8) + "\n" + SymSpellCorrector.englishOverrides()
                + "\n" + SymSpellCorrector.englishSupplement() + "\n" + TechnicalVocabulary.spellingLines()
        )
        sharedAppDictionary = corrector
        return corrector
    }

    /// Types `added` after `existing` one key at a time, as the app sees it: the field's text
    /// changes, then the controller is told.
    private func type(_ added: String, after existing: String, into harness: Harness) {
        var text = existing
        harness.focus.setPrecedingText(text)
        for character in added {
            text.append(character)
            harness.focus.setPrecedingText(text)
            harness.note(text)
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    /// Lets the main thread run until `condition` holds; false after `timeout`.
    private func waitFor(timeout: TimeInterval = 20, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        return condition()
    }

    func test_realModel_pastTense_putsThePastFormFirst_andTabTypesIt() throws {
        // #given a past-tense sentence typed up to the letters every form of the verb shares
        let (harness, _) = try makeRealHarness()
        type("Yesterday we walk", after: "", into: harness)

        // #then the strip leads with the past form once the model has answered
        XCTAssertTrue(waitFor { harness.panel.words.first == "walked" }, "strip shows \(harness.panel.words)")

        // #when Tab is pressed once the writer can have seen that word
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        XCTAssertTrue(harness.controller.observe(Self.key(48)))
        flushMainQueue()

        // #then the rest of the word and its space are typed after the four letters
        XCTAssertEqual(harness.inserter.insertedChunks.first, "ed ")
        XCTAssertTrue(harness.inserter.replacements.isEmpty)
    }

    func test_realModel_nameAlreadyInTheText_isOfferedWithItsCapital_andTyped() throws {
        // #given a text that has named someone, and the first letters of the name typed in lowercase
        let (harness, _) = try makeRealHarness()
        let before = "I asked Priyanka about the launch plan on Monday. Then I sent the notes to "
        type("pri", after: before, into: harness)

        // #then the name is offered, capitalized as the writer wrote it
        XCTAssertTrue(waitFor { harness.panel.words.contains("Priyanka") }, "strip shows \(harness.panel.words)")
        // A model that cannot take a piece back out of its memory (Qwen 3.5) gets no exact pass, so
        // it ranks the name among dictionary words by a rough estimate and need not put it first.
        guard try modelHasExactPass() else { return }
        XCTAssertTrue(waitFor { harness.panel.words.first == "Priyanka" }, "strip shows \(harness.panel.words)")

        // #when Tab is pressed, the three letters become the name
        XCTAssertTrue(harness.controller.observe(Self.key(48)))
        flushMainQueue()
        XCTAssertEqual(harness.inserter.replacements.first?.deleteCount, 3)
        XCTAssertEqual(harness.inserter.replacements.first?.text, "Priyanka ")
    }

    private func modelHasExactPass() throws -> Bool {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["WORD_LM_FILE"])
        return try XCTUnwrap(WordLanguageModelCore(
            modelURL: URL(fileURLWithPath: path), wordListURLs: WordLanguageModelService.bundledWordListURLs()
        )).canRollBack
    }

    func test_realModel_americanWordsTheDictionaryLacked_areOffered_inOneSpelling() throws {
        // #given a sentence heading for `neighbor`, which the dictionary only has as `neighbour`
        let (harness, _) = try makeRealHarness()
        type("My mom and my neigh", after: "", into: harness)

        // #then the American word leads and the British spelling is not shown beside it
        XCTAssertTrue(waitFor { harness.panel.words.first == "neighbor" }, "strip shows \(harness.panel.words)")
        XCTAssertFalse(harness.panel.words.contains("neighbour"))

        // #and the same for a word with a doubled letter in British spelling
        type("Next week I am trav", after: "", into: harness)
        XCTAssertTrue(waitFor { harness.panel.words.first == "traveling" }, "strip shows \(harness.panel.words)")
        XCTAssertFalse(harness.panel.words.contains("travelling"))
    }

    func test_realModel_engineeringTerms_areOfferedWhereTheTextCallsForThem_withTheirCapitals() throws {
        // #given sentences about software, heading for terms the general dictionary lacks
        let (harness, _) = try makeRealHarness()
        type("We deploy the service to kube", after: "", into: harness)
        XCTAssertTrue(waitFor { harness.panel.words.first == "Kubernetes" }, "strip shows \(harness.panel.words)")

        type("The API returns js", after: "", into: harness)
        XCTAssertTrue(waitFor { harness.panel.words.first == "JSON" }, "strip shows \(harness.panel.words)")

        // #and an ordinary sentence is not given a programming language for a word about weather
        type("The spring is here and the weather is sw", after: "", into: harness)
        XCTAssertTrue(waitFor { !harness.panel.words.isEmpty && harness.panel.words.allSatisfy { $0.hasPrefix("sw") } })
        XCTAssertFalse(harness.panel.words.contains { $0.lowercased() == "swift" }, "strip shows \(harness.panel.words)")
    }

    func test_realModel_finishedWord_hasTheNextListReadyAtTheSpace() throws {
        // #given a model that can look ahead, and a whole word typed with a moment to spare
        let (harness, service) = try makeRealHarness()
        type("Yesterday we walked", after: "", into: harness)
        guard waitFor(timeout: 10, { service.lookAheadText == "Yesterday we walked" }) else {
            throw XCTSkip("this model does not look ahead (it cannot wind its memory back)")
        }

        // #when the space is typed
        type(" ", after: "Yesterday we walked", into: harness)

        // #then the list for the next word is there without waiting for the model
        XCTAssertFalse(service.isAnswerPending(forTextBefore: "Yesterday we walked "))
        XCTAssertFalse(harness.panel.words.isEmpty)
    }

    func test_realModel_longDocument_keepsPredicting_andReadsOnlyItsEnd() throws {
        // #given a text several times the model's reach, ending in a past-tense sentence
        let (harness, service) = try makeRealHarness()
        let filler = (0..<120).map { "Note \($0) says the team met and agreed on the plan." }.joined(separator: " ")
        let before = filler + " Yesterday we "
        XCTAssertGreaterThan(before.utf8.count, 3 * LanguageModelContext.Reach.standard.maximumCharacters)
        type("walk", after: before, into: harness)

        // #then the strip still follows the tense, and what the model read fits its reach
        XCTAssertTrue(waitFor { harness.panel.words.first == "walked" }, "strip shows \(harness.panel.words)")
        let read = try XCTUnwrap(service.scores(forTextBefore: before + "walk")?.key.text)
        XCTAssertLessThanOrEqual(read.utf8.count, LanguageModelContext.Reach.standard.maximumCharacters)
        XCTAssertTrue(read.hasSuffix("Yesterday we"))
    }

    func test_realModel_pickAfterPick_buildsASentence() throws {
        // #given a strip after a sentence start
        let (harness, _) = try makeRealHarness()
        type("I would like ", after: "", into: harness)
        XCTAssertTrue(waitFor { !harness.panel.words.isEmpty })

        // #when Tab is pressed three times, the field taking each pick
        var text = "I would like "
        for _ in 0..<3 {
            XCTAssertTrue(waitFor { !harness.panel.words.isEmpty && !harness.panel.isHidden })
            let before = harness.inserter.insertedChunks.count
            XCTAssertTrue(harness.controller.observe(Self.key(48)))
            flushMainQueue()
            XCTAssertEqual(harness.inserter.insertedChunks.count, before + 1)
            text += harness.inserter.insertedChunks.last ?? ""
            harness.focus.setPrecedingText(text)
            harness.note(text)
        }

        // #then three words and their spaces were typed, each a real word
        XCTAssertEqual(harness.inserter.insertedChunks.count, 3)
        XCTAssertTrue(harness.inserter.insertedChunks.allSatisfy { $0.hasSuffix(" ") && $0.count > 1 })
        XCTAssertEqual(harness.commits, 3)
    }

    func flushMainQueue() {
        let fence = expectation(description: "flush main queue")
        DispatchQueue.main.async { fence.fulfill() }
        wait(for: [fence], timeout: 1)
    }

    static func key(_ keyCode: CGKeyCode, flags: CGEventFlags = []) -> CapturedInputEvent {
        CapturedInputEvent(kind: .navigation, keyCode: keyCode, characters: "", flags: flags)
    }

    /// A key that types `characters`. The key code only matters for Space and the closing marks,
    /// which the controller tells apart by it; any letter can use the default.
    static func typed(_ characters: String, keyCode: CGKeyCode = 0) -> CapturedInputEvent {
        CapturedInputEvent(kind: .textMutation, keyCode: keyCode, characters: characters, flags: [])
    }
}

@MainActor
final class StripCommitCounter {
    var value = 0
}

@MainActor
final class LearnedSentences {
    var values: [String] = []
}

@MainActor
final class RecordingStripPanel: CandidateListPanelPresenting {
    var onSelectIndex: ((Int) -> Void)?
    var onClickOutside: (() -> Void)?
    private(set) var isHidden = true
    private(set) var words: [String] = []
    /// How many times a strip was drawn: a redraw is a round trip to the window server.
    private(set) var timesShown = 0
    /// Where the strip was last placed.
    private(set) var caretRect: CGRect?

    func show(offer: CandidateOffer, selectedIndex: Int, acceptKeyLabel: String) {}
    func setSelectedIndex(_ index: Int) { selectedIndex = index }
    private(set) var selectedIndex: Int?

    func showWordStrip(words: [String], selectedIndex: Int?, caretRect: CGRect) {
        isHidden = false
        timesShown += 1
        self.words = words
        self.caretRect = caretRect
        self.selectedIndex = selectedIndex
    }
    func showFlash(typo: String, correction: String, caretRect: CGRect) {}
    func showSentenceFix(segments: [SentenceFixSegment], caretRect: CGRect, acceptKeyLabel: String) {}
    func showSentenceFlash(segments: [SentenceFixSegment], caretRect: CGRect) {}
    func showSentenceReview(_ review: SentenceReviewPresentation, caretRect: CGRect, acceptKeyLabel: String) {}
    func hide() {
        isHidden = true
    }
}

@MainActor
final class StripFocus: SuggestionFocusProviding {
    private(set) var snapshot: FocusSnapshot
    private let subject = PassthroughSubject<FocusSnapshot, Never>()
    var snapshotPublisher: AnyPublisher<FocusSnapshot, Never> { subject.eraseToAnyPublisher() }
    var millisecondsSinceLastCapture: Int? { 0 }

    var role = "AXTextArea"
    var bundleIdentifier = "com.test.app"

    init(precedingText: String, trailingText: String = "") {
        snapshot = Self.make(
            precedingText: precedingText,
            trailingText: trailingText,
            focusChangeSequence: 1,
            role: "AXTextArea",
            bundleIdentifier: "com.test.app"
        )
    }

    /// What the field turns out to hold when it is read again on demand, for a test whose
    /// last snapshot is not what the field holds (a read the app answered in part).
    var textAtTheNextRefresh: String?
    private(set) var refreshes = 0
    /// Whether a read on demand reaches the subscribers too, as the tracker's does.
    var tellsOfRefreshes = false
    /// The snapshot is one the tracker kept because it did not believe its latest read.
    var lastReadWasNotBelieved = false

    func refreshNow() {
        refreshes += 1
        guard let text = textAtTheNextRefresh else { return }
        textAtTheNextRefresh = nil
        setPrecedingText(text)
        if tellsOfRefreshes { subject.send(snapshot) }
    }

    func invalidateTransientCaretCaches() {}

    func setPrecedingText(_ text: String) {
        snapshot = Self.make(precedingText: text, focusChangeSequence: 1, role: role, bundleIdentifier: bundleIdentifier)
    }

    /// A read the app answered in part: `text` is what came back before the caret, and the
    /// snapshot says its text reads were not all answered.
    func setPrecedingTextOfAReadWithAHole(_ text: String) {
        snapshot = Self.make(
            precedingText: text, focusChangeSequence: 1, role: role, bundleIdentifier: bundleIdentifier, textIsWhole: false
        )
    }

    /// `selected` is selected, with `text` in front of it.
    func select(_ selected: String, after text: String) {
        snapshot = FocusSnapshot(
            applicationName: "TestApp", bundleIdentifier: "com.test.app", capability: .supported,
            context: CotabbyTestFixtures.focusedInputSnapshot(
                bundleIdentifier: bundleIdentifier, elementIdentifier: "field-1", role: role, precedingText: text,
                selection: NSRange(location: (text as NSString).length, length: (selected as NSString).length), focusChangeSequence: 1
            )
        )
    }

    /// Puts `text` after the caret and leaves the text before it as it is.
    func setTrailingText(_ text: String) {
        snapshot = Self.make(
            precedingText: snapshot.context?.precedingText ?? "",
            trailingText: text,
            focusChangeSequence: 1,
            role: role,
            bundleIdentifier: bundleIdentifier
        )
    }

    /// One poll that finds no text field, as happens between two good reads.
    func loseTheField() {
        snapshot = FocusSnapshot(
            applicationName: "TestApp", bundleIdentifier: "com.test.app",
            capability: .unsupported("not a text field just now"), context: nil
        )
        subject.send(snapshot)
    }

    /// Another field unless `sameElement` says the field only got a new number (its frame changed).
    func publish(
        precedingText: String, focusChangeSequence: UInt64, sameElement: Bool = false, caretRect: CGRect? = nil,
        inputFrameRect: CGRect? = nil, trailingText: String = ""
    ) {
        snapshot = Self.make(
            precedingText: precedingText, trailingText: trailingText, focusChangeSequence: focusChangeSequence, role: role, bundleIdentifier: bundleIdentifier,
            elementIdentifier: sameElement ? "field-1" : "field-\(focusChangeSequence)"
        )
        if let caretRect, let context = snapshot.context {
            snapshot = FocusSnapshot(
                applicationName: "TestApp", bundleIdentifier: "com.test.app", capability: .supported,
                context: CotabbyTestFixtures.focusedInputSnapshot(
                    bundleIdentifier: bundleIdentifier, elementIdentifier: context.elementIdentifier, role: role,
                    caretRect: caretRect, inputFrameRect: inputFrameRect, precedingText: precedingText,
                    focusChangeSequence: focusChangeSequence
                )
            )
        }
        subject.send(snapshot)
    }

    private static func make(
        precedingText: String,
        trailingText: String = "",
        focusChangeSequence: UInt64,
        role: String,
        bundleIdentifier: String,
        elementIdentifier: String = "field-1",
        textIsWhole: Bool = true
    ) -> FocusSnapshot {
        FocusSnapshot(
            applicationName: "TestApp",
            bundleIdentifier: "com.test.app",
            capability: .supported,
            context: CotabbyTestFixtures.focusedInputSnapshot(
                bundleIdentifier: bundleIdentifier,
                elementIdentifier: elementIdentifier,
                role: role,
                precedingText: precedingText,
                trailingText: trailingText,
                focusChangeSequence: focusChangeSequence,
                textIsWhole: textIsWhole
            )
        )
    }
}
