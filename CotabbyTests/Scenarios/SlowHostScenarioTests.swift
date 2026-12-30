import Combine
import CoreGraphics
import XCTest
@preconcurrency @testable import Cotabby

/// The word strip in apps that report text late (Electron, Chromium, a busy chat app): reads that
/// lag several keys behind the keys, reads that skip states, reads that step back, reads that
/// already show a key Cotabby has not heard yet, and keys that went unheard. The strip has to
/// follow the writer's keys through all of it, without freezing, hiding, or drawing words for
/// text the writer has moved past.
@MainActor
final class SlowHostScenarioTests: XCTestCase {
    private var retained: [AnyObject] = []

    override func tearDown() {
        retained.removeAll()
        super.tearDown()
    }

    // MARK: - Reads that lag behind a burst

    func test_sentenceTypedInOneBurst_withEveryReadOneKeyBehind_endsWithTheStripForTheLastLetter() {
        // #given a field that reads `I ` and a writer who types `want to g` in one go, the app
        // reporting each key only after the next one was typed
        let harness = makeHarness(precedingText: "I ")
        harness.note("I ")
        var shown = "I "
        for character in "want to g" {
            type(character, into: harness)
            harness.focus.setPrecedingText(shown)
            harness.note(shown)
            shown.append(character)
        }

        // #then the strip is for the text the keys left, not the text the app last reported
        XCTAssertEqual(harness.panel.words.first, "go")
    }

    func test_wordFixedWithBackspaces_whileTheAppShowsTheOldLetters_stripFollowsTheRetypedWord() {
        // #given `I want ot` and a writer who deletes the slip and retypes `to ` at once, in an
        // app whose reads come two keys behind
        let harness = makeHarness(precedingText: "I want ot")
        harness.note("I want ot")
        let keys: [CapturedInputEvent] = [Self.backspace, Self.backspace, Self.typed("t"), Self.typed("o"), Self.typed(" ", keyCode: 49)]
        let lateReads = ["I want ot", "I want ot", "I want o", "I want ", "I want t"]
        for (key, read) in zip(keys, lateReads) {
            _ = harness.controller.observe(key)
            harness.focus.setPrecedingText(read)
            harness.note(read)
        }

        // #then the strip is for the word after the fixed one
        XCTAssertEqual(harness.panel.words.first, "go")
    }

    func test_readsThatSkipStatesMidBurst_leaveTheKeysOnTheTextTheyTyped() {
        // #given `want to g` typed after `I ` in one go
        let harness = makeHarness(precedingText: "I ")
        harness.note("I ")
        for character in "want to g" { type(character, into: harness) }

        // #when the app reports two scattered states of that burst, skipping the ones between
        for read in ["I wa", "I want t"] {
            harness.focus.setPrecedingText(read)
            harness.note(read)
        }

        // #then the keys still hold the whole burst for the next key to build on
        harness.focus.setPrecedingText("I want t")
        XCTAssertEqual(harness.controller.textAfterKeys(typing: ""), "I want to g")
    }

    func test_paragraphLongerThanTheRememberedStates_readSeveralKeysBehind_doesNotTakeTheStripBack() {
        // #given a whole paragraph typed in one go, longer than the states the keys remember
        let harness = makeHarness(precedingText: "")
        harness.note("")
        let sentence = "the numbers look a lot better than they did last week, we went through all of them on the phone "
        let paragraph = String(repeating: sentence, count: TextFromKeys.mostEarlierStates / sentence.count + 1)
            + "with the others, and after the call today I want to g"
        XCTAssertGreaterThan(paragraph.count, TextFromKeys.mostEarlierStates)
        for character in paragraph { type(character, into: harness) }

        // #when the app's report of the text three keys back arrives
        let lateRead = String(paragraph.dropLast(3))
        harness.focus.setPrecedingText(lateRead)
        harness.note(lateRead)

        // #then the strip is still for the last letter typed
        XCTAssertEqual(harness.panel.words.first, "go")
    }

    func test_wordTakenBackWithOptionDelete_andRetyped_whileTheAppLags_keysHoldTheNewWord() {
        // #given `I want to fo`, the word cut with Option+Delete and `go` typed at once
        let harness = makeHarness(precedingText: "I want to fo")
        harness.note("I want to fo")
        _ = harness.controller.observe(Self.optionDelete)
        type("g", into: harness)
        type("o", into: harness)

        // #when the app reports the cut word, then the cut, then the first new letter
        for read in ["I want to fo", "I want to ", "I want to g"] {
            harness.focus.setPrecedingText(read)
            harness.note(read)
        }

        // #then the keys hold the retyped word
        XCTAssertEqual(harness.controller.textAfterKeys(typing: ""), "I want to go")
    }

    // MARK: - Reads that step back or run ahead

    /// Once a read has shown the text the keys left, the app has caught up with them, and lag
    /// cannot explain an older read after it (`TextFromKeys.settle`). Such a read is a field that
    /// something else changed, and it is believed.
    func test_readThatStepsBackAfterTheSpaceWasShown_isBelievedAsAFieldSomethingElseChanged() {
        // #given `want ` typed after `I `, and the app's read of `I want ` already believed
        let harness = makeHarness(precedingText: "I ")
        harness.note("I ")
        for character in "want " { type(character, into: harness) }
        harness.focus.setPrecedingText("I want ")
        harness.note("I want ")

        // #when a read without the space comes in, with no key in between
        harness.focus.setPrecedingText("I want")
        harness.note("I want")

        // #then the keys go on from that read
        XCTAssertEqual(harness.controller.textAfterKeys(typing: ""), "I want")
    }

    func test_readThatShowsALetterBeforeItsKeyIsHeard_doesNotDoubleThatLetterInTheKeys() {
        // #given `g` typed after `I want to `
        let harness = makeHarness(precedingText: "I want to ")
        harness.note("I want to ")
        type("g", into: harness)

        // #when the app already has the writer's `o` in a read that Cotabby handles before it
        // hears the `o` key itself, and then hears it
        harness.focus.setPrecedingText("I want to go")
        harness.note("I want to go")
        type("o", into: harness)

        // #then the keys hold one `o`, as the field does
        XCTAssertEqual(harness.controller.textAfterKeys(typing: ""), "I want to go")
    }

    func test_readThatShowsALetterBeforeItsKeyIsHeard_spellingSideIsToldTheFieldShowsTheKey() {
        // #given `g` typed after `I want to `, and a read that already shows the writer's `o`
        let harness = makeHarness(precedingText: "I want to ")
        harness.note("I want to ")
        type("g", into: harness)
        harness.focus.setPrecedingText("I want to go")
        harness.note("I want to go")

        // #when the spelling side asks at the `o` key, before the strip has heard it
        let shows = harness.controller.alreadyShows(typed: "o", in: "I want to go")

        // #then the field is the text with that key, not one key short of `goo`
        XCTAssertEqual(shows, true)
    }

    // MARK: - Keys that went unheard

    func test_keysUnheardWhileTheTapWasOff_firstReadThatShowsTheKeysTypedSince_isTheText() {
        // #given a strip after `I want to `, the listening tap off while `go` was typed, and a
        // space heard once it was back on
        let harness = makeHarness(precedingText: "I want to ")
        harness.note("I want to ")
        harness.controller.noteTapSwitchedOff("observer")
        type(" ", into: harness)

        // #when the app reports one read without the space, then one with it
        harness.focus.setPrecedingText("I want to go")
        harness.note("I want to go")
        harness.focus.setPrecedingText("I want to go ")
        harness.note("I want to go ")

        // #then the keys go on from the field, unheard letters and all
        XCTAssertEqual(harness.controller.textAfterKeys(typing: ""), "I want to go ")
    }

    func test_keysUnheardMidBurst_inAnAppThatNeverCatchesUp_theNextLetterHasItsStrip() {
        // #given keys that may have gone unheard after `I want `, then `to g` typed without a
        // pause
        let harness = makeHarness(precedingText: "I want ")
        harness.note("I want ")
        harness.controller.noteKeysMayHaveGoneUnheard()
        for character in "to " { type(character, into: harness) }

        // #when the app publishes two reads, each behind the writer
        harness.focus.publish(precedingText: "I want t", focusChangeSequence: 1, sameElement: true)
        type("g", into: harness)
        harness.focus.publish(precedingText: "I want to", focusChangeSequence: 1, sameElement: true)
        type("o", into: harness)
        flushMainQueue()

        // #then the keys know the text again before the writer pauses
        XCTAssertEqual(harness.controller.textAfterKeys(typing: ""), "I want to go")
    }

    // MARK: - Harness

    @MainActor
    struct Harness {
        let controller: WordPredictionController
        let panel: RecordingStripPanel
        let focus: StripFocus

        func note(_ text: String) {
            controller.noteTypedText(text, caretRect: .zero, focusChangeSequence: 1)
        }
    }

    private func makeHarness(precedingText: String) -> Harness {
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
        let focus = StripFocus(precedingText: precedingText)
        let inserter = RigInserter()
        let controller = WordPredictionController(
            panel: panel,
            focusModel: focus,
            inserter: inserter,
            predict: { NextWordPredictor.predict(textBefore: $0, sources: sources) },
            isEnabled: { true },
            learn: { _ in },
            learnDelay: 0,
            languageModelWait: 0.03,
            heldKeyQuiet: 0.04
        )
        controller.start()
        retained.append(contentsOf: [controller, panel, focus, inserter] as [AnyObject])
        return Harness(controller: controller, panel: panel, focus: focus)
    }

    private func type(_ character: Character, into harness: Harness) {
        _ = harness.controller.observe(Self.typed(String(character), keyCode: character == " " ? 49 : 0))
    }

    private func flushMainQueue() {
        let fence = expectation(description: "flush main queue")
        DispatchQueue.main.async { fence.fulfill() }
        wait(for: [fence], timeout: 1)
    }

    private static let backspace = CapturedInputEvent(kind: .textMutation, keyCode: 51, characters: "", flags: [])
    private static let optionDelete = CapturedInputEvent(kind: .textMutation, keyCode: 51, characters: "", flags: .maskAlternate)

    private static func typed(_ characters: String, keyCode: CGKeyCode = 0) -> CapturedInputEvent {
        CapturedInputEvent(kind: .textMutation, keyCode: keyCode, characters: characters, flags: [])
    }
}
