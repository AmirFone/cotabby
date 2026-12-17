import Combine
import CoreGraphics
import XCTest
@preconcurrency @testable import Cotabby

/// Locks down the candidate list's key ownership and commit path: which keys it swallows, that a
/// commit is deferred off the tap callback, that a stale word is never overwritten, and that picks
/// feed the writer's correction history.
@MainActor
final class CandidateListControllerTests: XCTestCase {
    private var retained: [AnyObject] = []

    override func tearDown() {
        retained.removeAll()
        super.tearDown()
    }

    func test_presentChoices_showsListAndClaimsNavigationKeys() {
        // #given a visible spelling list
        let harness = makeHarness(precedingText: "I think wich ")
        harness.controller.presentChoices(harness.spellingOffer(typo: "wich", candidates: ["which", "with"]))

        // #when Down is pressed
        let involved = harness.controller.observe(Self.key(125))

        // #then the key is consumed and the selection moves
        XCTAssertTrue(involved)
        XCTAssertEqual(harness.controller.decideCaptureKey(InputMonitorKeyEvent(keyCode: 125)), .consume)
        XCTAssertEqual(harness.panel.selectedIndex, 1)
        XCTAssertTrue(harness.controller.isCapturing)
    }

    func test_returnCommitsSelectedSpellingAfterRunloopTick() {
        let harness = makeHarness(precedingText: "I think wich ")
        harness.controller.presentChoices(harness.spellingOffer(typo: "wich", candidates: ["which", "with"]))
        _ = harness.controller.observe(Self.key(125))

        XCTAssertTrue(harness.controller.observe(Self.key(36)))
        XCTAssertTrue(harness.inserter.replacements.isEmpty, "The replace must be deferred off the tap callback")
        flushMainQueue()

        XCTAssertEqual(harness.inserter.replacements.first?.text, "with ")
        XCTAssertEqual(harness.inserter.replacements.first?.deleteCount, 5)
        XCTAssertEqual(harness.memory.acceptedReplacements(for: "wich"), ["with": 1])
        XCTAssertTrue(harness.panel.isHidden)
        XCTAssertEqual(harness.commits, 1)
    }

    func test_midWordPickAddsTheFinishingSpace() {
        let harness = makeHarness(precedingText: "the questoi")
        harness.controller.presentChoices(harness.spellingOffer(typo: "questoi", candidates: ["questions", "question"]))

        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        XCTAssertEqual(harness.inserter.replacements.first?.text, "questions ")
        XCTAssertEqual(harness.inserter.replacements.first?.deleteCount, 7)
    }

    func test_commitSkipsWhenTheWordChangedUnderTheList() {
        let harness = makeHarness(precedingText: "I think wich ")
        harness.controller.presentChoices(harness.spellingOffer(typo: "wich", candidates: ["which", "with"]))
        harness.focus.setPrecedingText("I think which ")

        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        XCTAssertTrue(harness.inserter.replacements.isEmpty)
    }

    func test_typingLettersKeepsListAndPassesKeysThrough() {
        let harness = makeHarness(precedingText: "the questo")
        harness.controller.presentChoices(harness.spellingOffer(typo: "questo", candidates: ["question", "questions"]))

        let involved = harness.controller.observe(CapturedInputEvent(kind: .textMutation, keyCode: 34, characters: "i", flags: []))

        XCTAssertFalse(involved)
        XCTAssertEqual(harness.controller.decideCaptureKey(InputMonitorKeyEvent(keyCode: 34)), .notHandled)
        XCTAssertFalse(harness.panel.isHidden)
    }

    func test_backspaceOnTheWordTheBarIsAbout_takesTheBarDown() {
        // #given the spelling bar for a word
        let harness = makeHarness(precedingText: "the questo")
        harness.controller.presentChoices(harness.spellingOffer(typo: "questo", candidates: ["question", "questions"]))

        // #when the writer starts deleting that word
        let involved = harness.controller.observe(CapturedInputEvent(kind: .textMutation, keyCode: 51, characters: "", flags: []))

        // #then the key is the app's, and the bar does not stand over letters that are gone
        XCTAssertFalse(involved)
        XCTAssertTrue(harness.panel.isHidden)
        XCTAssertFalse(harness.controller.observe(Self.key(48)), "Tab must not be taken by a bar that is no longer up")
    }

    func test_barShownAgainInANewOrder_keepsTheWordTheWriterMovedTo() {
        // #given a bar on which the writer has moved down to the third word
        let harness = makeHarness(precedingText: "I think teh ")
        harness.controller.presentChoices(harness.spellingOffer(typo: "teh", candidates: ["the", "ten", "tea"]))
        _ = harness.controller.observe(Self.key(125))
        _ = harness.controller.observe(Self.key(125))

        // #when the same bar comes back with its words in another order
        harness.controller.presentChoices(harness.spellingOffer(typo: "teh", candidates: ["the", "tea", "ten"]))
        XCTAssertTrue(harness.controller.observe(Self.key(36)))
        flushMainQueue()

        // #then Return still picks the word they had moved to, and does not go to the app
        XCTAssertEqual(harness.inserter.replacements.first?.text, "tea ")
    }

    func test_escapeClosesAndIsConsumed() {
        let harness = makeHarness(precedingText: "I think wich ")
        harness.controller.presentChoices(harness.spellingOffer(typo: "wich", candidates: ["which", "with"]))

        XCTAssertTrue(harness.controller.observe(Self.key(53)))

        XCTAssertEqual(harness.controller.decideCaptureKey(InputMonitorKeyEvent(keyCode: 53)), .consume)
        XCTAssertTrue(harness.panel.isHidden)
        XCTAssertFalse(harness.controller.isCapturing)
    }

    func test_escapeOnTheSpellingBar_reportsTheDismissal() {
        let harness = makeHarness(precedingText: "I think wich ")
        var dismissals = 0
        harness.controller.onDismissedByEscape = { dismissals += 1 }
        harness.controller.presentChoices(harness.spellingOffer(typo: "wich", candidates: ["which", "with"]))

        _ = harness.controller.observe(Self.key(53))

        XCTAssertEqual(dismissals, 1)
    }

    func test_shiftArrow_closesTheBarAndReachesTheApp() {
        let harness = makeHarness(precedingText: "I think wich ")
        harness.controller.presentChoices(harness.spellingOffer(typo: "wich", candidates: ["which", "with"]))

        let handled = harness.controller.observe(
            CapturedInputEvent(kind: .navigation, keyCode: 123, characters: "", flags: .maskShift)
        )

        XCTAssertFalse(handled)
        XCTAssertFalse(harness.controller.isCapturing)
    }

    func test_armedAlternates_openOnlyOnDownAndInsertWholeChoice() {
        let harness = makeHarness(precedingText: "Can we meet ")
        harness.controller.armChoices(CandidateOffer(
            source: .continuation,
            candidates: ["tomorrow morning", "next week"],
            scores: [],
            caretRect: .zero,
            focusChangeSequence: 1
        ))
        XCTAssertTrue(harness.panel.isHidden, "An armed offer stays invisible")

        XCTAssertTrue(harness.controller.observe(Self.key(125)))
        XCTAssertFalse(harness.panel.isHidden)
        _ = harness.controller.observe(Self.key(125))
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        XCTAssertEqual(harness.inserter.insertedChunks, ["next week"])
        XCTAssertEqual(harness.metrics.counters.alternatesOpened, 1)
        XCTAssertEqual(harness.metrics.counters.alternatesPicked, 1)
    }

    func test_armedAlternates_disarmOnAnyOtherKey() {
        let harness = makeHarness(precedingText: "Can we meet ")
        harness.controller.armChoices(CandidateOffer(
            source: .continuation, candidates: ["a", "b"], scores: [], caretRect: .zero, focusChangeSequence: 1
        ))

        XCTAssertFalse(harness.controller.observe(Self.key(48)))
        XCTAssertFalse(harness.controller.observe(Self.key(125)), "Down after disarming must move the caret")
        XCTAssertTrue(harness.panel.isHidden)
    }

    func test_focusUpdateWithTheCaretInPlace_doesNotPlaceTheBarAgain() {
        // #given a bar that has followed the caret once
        let harness = makeHarness(precedingText: "I think wich")
        harness.controller.presentChoices(harness.spellingOffer(typo: "wich", candidates: ["wich", "which", "with"]))
        harness.focus.publish(precedingText: "I think wich", focusChangeSequence: 1)
        let showsAfterTheMove = harness.panel.showCount

        // #when the same caret position is published again (most focus updates are repeats)
        harness.focus.publish(precedingText: "I think wich", focusChangeSequence: 1)

        // #then the panel is not asked to place itself again
        XCTAssertEqual(harness.panel.showCount, showsAfterTheMove)
        XCTAssertFalse(harness.panel.isHidden)
    }

    func test_focusChangeClosesTheList() {
        let harness = makeHarness(precedingText: "I think wich ")
        harness.controller.presentChoices(harness.spellingOffer(typo: "wich", candidates: ["which", "with"]))

        harness.focus.publish(precedingText: "other field", focusChangeSequence: 2)

        XCTAssertTrue(harness.panel.isHidden)
        XCTAssertFalse(harness.controller.isCapturing)
    }

    func test_leftAlone_theBarCloses_andStaysClosedUntilAKey() {
        // #given a spelling bar, and a writer who typed a moment ago
        let idle = InlinePanelIdleTimer(seconds: 0.05)
        let harness = makeHarness(precedingText: "I think wich ", idle: idle)
        let offer = harness.spellingOffer(typo: "wich", candidates: ["which", "with"])
        idle.noteActivity()
        harness.controller.presentChoices(offer)
        XCTAssertFalse(harness.panel.isHidden)

        // #when no key follows for longer than the idle time
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))

        // #then the bar is closed and takes no keys
        XCTAssertTrue(harness.panel.isHidden)
        XCTAssertFalse(harness.controller.isCapturing)

        // #when the same offer is made again without a key, as a re-run of the spelling gate would
        harness.controller.presentChoices(offer)

        // #then it stays closed
        XCTAssertTrue(harness.panel.isHidden)

        // #when the writer presses a key and the gate offers again
        idle.noteActivity()
        harness.controller.presentChoices(offer)

        // #then the bar is back
        XCTAssertFalse(harness.panel.isHidden)
        XCTAssertTrue(harness.controller.isCapturing)
    }

    func test_fieldThatOnlyChangedItsFrame_keepsItsBar_andAPickStillTypes() {
        // #given a spelling bar in a message box
        let harness = makeHarness(precedingText: "I think wich ")
        harness.controller.presentChoices(harness.spellingOffer(typo: "wich", candidates: ["wich", "which", "with"]))

        // #when the box grows a line: the same element, reported under a new number
        harness.focus.publish(precedingText: "I think wich ", focusChangeSequence: 2, sameElement: true)

        // #then the bar is still up and still takes a pick
        XCTAssertFalse(harness.panel.isHidden)
        XCTAssertTrue(harness.controller.isCapturing)
        _ = harness.controller.observe(Self.key(125))
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        XCTAssertEqual(harness.inserter.replacements.first?.text, "which ")
    }

    func test_spellingBar_opensOnBestFixAndTabTakesIt() {
        // #given the iPhone-style bar: typed word, best fix, runner-up
        let harness = makeHarness(precedingText: "I think wich ")
        harness.controller.presentChoices(harness.barOffer(typo: "wich", fixes: ["which", "with"]))
        XCTAssertEqual(harness.panel.selectedIndex, 1)

        // #when Tab is pressed
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then the middle slot is typed
        XCTAssertEqual(harness.inserter.replacements.first?.text, "which ")
    }

    func test_spellingBar_everyKeyThatPicks_isKeptFromTheApp() {
        let tab = Self.key(48), afterAnArrow = Self.key(36)
        let optionTwo = CapturedInputEvent(kind: .textMutation, keyCode: 19, characters: "\u{2122}", flags: .maskAlternate)
        for (name, keys) in [("Tab", [tab]), ("Return", [Self.key(124), afterAnArrow]), ("Option+2", [optionTwo])] {
            // #given the bar up over a slip
            let harness = makeHarness(precedingText: "I think wich ")
            harness.controller.presentChoices(harness.barOffer(typo: "wich", fixes: ["which", "with"]))

            // #when it is picked from
            for key in keys { _ = harness.controller.observe(key) }
            let decision = harness.controller.decideCaptureKey(InputMonitorKeyEvent(keyCode: keys[keys.count - 1].keyCode))

            // #then the app does not get the key too: a Return there sends the message
            XCTAssertEqual(decision, .consume, name)
        }
    }

    func test_spellingBar_aKeyTakenAndNeverAskedAbout_doesNotTakeTheNextOne() {
        // #given a Tab that picked, with nobody asking whether to keep it
        let harness = makeHarness(precedingText: "I think wich ")
        harness.controller.presentChoices(harness.barOffer(typo: "wich", fixes: ["which", "with"]))
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #when Tab is pressed again with the bar gone
        _ = harness.controller.observe(Self.key(48))

        // #then that one is the app's
        XCTAssertEqual(harness.controller.decideCaptureKey(InputMonitorKeyEvent(keyCode: 48)), .notHandled)
    }

    func test_spellingBar_tabWithTheNextWordBegun_fixesTheWordAndKeepsTheLetters() {
        // #given a bar for a word, and two letters of the next one typed before the bar went
        let harness = makeHarness(precedingText: "I think wich ho")
        harness.controller.presentChoices(harness.barOffer(typo: "wich", fixes: ["which", "with"]))

        // #when Tab picks
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then the word is fixed and the two letters are typed again behind it, with no space of the pick's own
        XCTAssertEqual(harness.inserter.replacements.first?.deleteCount, 7)
        XCTAssertEqual(harness.inserter.replacements.first?.text, "which ho")
    }

    func test_spellingBar_leftAndRightMoveAlongTheBar() {
        // #given a bar opened on the middle slot
        let harness = makeHarness(precedingText: "I think wich ")
        harness.controller.presentChoices(harness.barOffer(typo: "wich", fixes: ["which", "with"]))

        // #when Right, then Tab
        XCTAssertTrue(harness.controller.observe(Self.key(124)))
        XCTAssertEqual(harness.controller.decideCaptureKey(InputMonitorKeyEvent(keyCode: 124)), .consume)
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then the right-hand slot is typed
        XCTAssertEqual(harness.inserter.replacements.first?.text, "with ")
    }

    func test_spellingBar_arrowThatReachedTheAppAsWell_takesTheBarDown_andReturnIsTheApps() {
        // #given a bar, and a Left it took while the tap that keeps keys back was off
        let harness = makeHarness(precedingText: "I think wich ")
        harness.controller.presentChoices(harness.barOffer(typo: "wich", fixes: ["which", "with"]))
        XCTAssertTrue(harness.controller.observe(Self.key(123)))

        // #when the key monitor says the app got that key too
        harness.controller.noteClaimedKeyReachedTheApp()

        // #then the bar is gone, and Return is not taken for a pick
        XCTAssertTrue(harness.panel.isHidden)
        XCTAssertFalse(harness.controller.observe(Self.key(36)))
        XCTAssertTrue(harness.inserter.replacements.isEmpty)
    }

    func test_spellingBar_returnWithoutNavigating_reachesTheApp() {
        let harness = makeHarness(precedingText: "I think wich ")
        harness.controller.presentChoices(harness.barOffer(typo: "wich", fixes: ["which", "with"]))

        let involved = harness.controller.observe(Self.key(36))

        XCTAssertFalse(involved)
        XCTAssertEqual(harness.controller.decideCaptureKey(InputMonitorKeyEvent(keyCode: 36)), .notHandled)
        XCTAssertTrue(harness.panel.isHidden)
        XCTAssertTrue(harness.inserter.replacements.isEmpty)
    }

    func test_spellingBar_returnWithAModifierAfterNavigating_reachesTheAppAndPicksNothing() {
        for flags: CGEventFlags in [.maskShift, .maskAlternate] {
            // #given a bar the writer arrowed along, which makes a plain Return pick
            let harness = makeHarness(precedingText: "I think wich ")
            harness.controller.presentChoices(harness.barOffer(typo: "wich", fixes: ["which", "with"]))
            XCTAssertTrue(harness.controller.observe(Self.key(123)))

            // #when the writer presses Return with Shift or Option held: a new line in a chat box
            let involved = harness.controller.observe(
                CapturedInputEvent(kind: .navigation, keyCode: 36, characters: "", flags: flags)
            )
            flushMainQueue()

            // #then the app gets the key and no word is typed
            XCTAssertFalse(involved, "Return with flags \(flags.rawValue) was taken by the bar")
            XCTAssertTrue(harness.panel.isHidden)
            XCTAssertTrue(harness.inserter.replacements.isEmpty)
        }
    }

    func test_spellingBar_optionDigitPicksSlotDirectly() {
        let harness = makeHarness(precedingText: "I think wich ")
        harness.controller.presentChoices(harness.barOffer(typo: "wich", fixes: ["which", "with"]))

        XCTAssertTrue(harness.controller.observe(CapturedInputEvent(kind: .textMutation, keyCode: 20, characters: "£", flags: .maskAlternate)))
        flushMainQueue()

        XCTAssertEqual(harness.inserter.replacements.first?.text, "with ")
    }

    func test_spellingBar_pickKeyHeldUntilItRepeats_neverReachesTheApp() {
        // #given a fix picked with Option+2, and the keys held a moment too long
        let harness = makeHarness(precedingText: "I think wich ")
        harness.controller.presentChoices(harness.barOffer(typo: "wich", fixes: ["which", "with"]))
        var optionTwo = CapturedInputEvent(kind: .textMutation, keyCode: 20, characters: "£", flags: .maskAlternate)
        _ = harness.controller.observe(optionTwo)
        flushMainQueue()

        // #when macOS repeats the key
        optionTwo.isRepeat = true
        let taken = harness.controller.observe(optionTwo)
        let decision = harness.controller.decideCaptureKey(InputMonitorKeyEvent(keyCode: 20, flags: .maskAlternate))

        // #then the repeat is kept from the app, where it would type the symbol Option makes
        XCTAssertTrue(taken)
        XCTAssertEqual(decision, .consume)
        XCTAssertEqual(harness.inserter.replacements.count, 1)
    }

    func test_spellingBar_pickWhoseKeyReachedTheApp_typesNothing() {
        // #given a bar, and a Tab that the app got as well because the consuming tap was off
        let harness = makeHarness(precedingText: "I think wich ")
        harness.controller.presentChoices(harness.barOffer(typo: "wich", fixes: ["which", "with"]))
        var notes: [TrainingNote] = []
        harness.controller.onNote = { notes.append($0) }

        // #when the key monitor says so before the pick has run
        _ = harness.controller.observe(Self.key(48))
        harness.controller.noteClaimedKeyReachedTheApp()
        flushMainQueue()

        // #then no fix is typed after the Tab the app acted on, and the record says why
        XCTAssertTrue(harness.inserter.replacements.isEmpty)
        XCTAssertEqual(notes.map(\.how), ["keyReachedTheApp"])
    }

    func test_spellingBar_whileAnInputMethodComposes_leavesTabToIt() {
        // #given a bar still up when an input method starts composing
        let harness = makeHarness(precedingText: "I think wich ")
        harness.controller.presentChoices(harness.barOffer(typo: "wich", fixes: ["which", "with"]))
        harness.controller.isComposingIME = { true }

        // #when Tab is pressed
        let taken = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then the key is the input method's and nothing is typed
        XCTAssertFalse(taken)
        XCTAssertTrue(harness.inserter.replacements.isEmpty)
    }

    func test_spellingBar_keepingTheTypedWordRemembersIt() {
        // #given a mid-word bar
        let harness = makeHarness(precedingText: "ask Kubernets")
        harness.controller.presentChoices(harness.barOffer(typo: "Kubernets", fixes: ["Kubernetes"]))

        // #when the quoted slot is picked
        _ = harness.controller.observe(Self.key(126))
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then only a space is typed and the word is no longer flagged
        XCTAssertTrue(harness.inserter.replacements.isEmpty)
        XCTAssertEqual(harness.inserter.insertedChunks, [" "])
        XCTAssertTrue(harness.memory.isKept("kubernets"))
    }

    func test_keepingTheTypedWordMidWord_announcesTheSpaceItTypes() {
        // #given a mid-word bar
        let harness = makeHarness(precedingText: "ask Kubernets")
        var announced: [String] = []
        harness.controller.onPickTyped = { text, addedSpace, _ in if addedSpace { announced.append(text) } }
        harness.controller.presentChoices(harness.barOffer(typo: "Kubernets", fixes: ["Kubernetes"]))

        // #when the quoted slot is picked
        _ = harness.controller.observe(Self.key(126))
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then the strip hears of the space, so the writer's own Space is not a second one
        XCTAssertEqual(announced, ["ask Kubernets "])
    }

    // MARK: - The space a pick types

    func test_pickBeforeExistingPunctuation_typesNoSpace() {
        // #given the caret right after a slip, with a period and more text already after it
        let harness = makeHarness(precedingText: "Call my dady", trailingText: ". Then")
        harness.controller.presentChoices(harness.barOffer(typo: "dady", fixes: ["dad", "day"]))

        // #when the best fix is picked
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then only the word is typed: `Call my dad. Then`, not `Call my dad . Then`
        XCTAssertEqual(harness.inserter.replacements.map(\.text), ["dad"])
    }

    func test_pickOnAWordFollowedByAJoiningMark_keepsTheMarkAndTypesNoSpace() {
        for (written, fixes, expected) in [
            ("send recieve/", ["receive", "relieve"], "receive/"),
            ("the teh-", ["the", "ten"], "the-"),
            ("the teh\u{2014}", ["the", "ten"], "the\u{2014}"),
            ("the teh\u{2013}", ["the", "ten"], "the\u{2013}")
        ] {
            // #given a slip with a slash, hyphen or dash right after it, and nothing after the caret
            let harness = makeHarness(precedingText: written)
            let typo = String(written.dropFirst(written.hasPrefix("send") ? 5 : 4).dropLast())
            harness.controller.presentChoices(harness.barOffer(typo: typo, fixes: fixes))

            // #when the best fix is picked
            _ = harness.controller.observe(Self.key(48))
            flushMainQueue()

            // #then the mark stays and no space is typed: the next word joins it, as the writer meant
            XCTAssertEqual(harness.inserter.replacements.map(\.text), [expected], written)
        }
    }

    func test_pickOnAWordFollowedByAComma_stillTypesTheFinishingSpace() {
        // #given a slip finished by a comma with nothing after the caret
        let harness = makeHarness(precedingText: "send recieve,")
        harness.controller.presentChoices(harness.barOffer(typo: "recieve", fixes: ["receive", "relieve"]))

        // #when the best fix is picked
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then the clause is finished the way a Space after the comma would
        XCTAssertEqual(harness.inserter.replacements.map(\.text), ["receive, "])
    }

    func test_pickBeforeAnExistingSpace_doesNotTypeASecondOne() {
        // #given the caret between a slip and the space before the next word
        let harness = makeHarness(precedingText: "my dady", trailingText: " and more")
        harness.controller.presentChoices(harness.barOffer(typo: "dady", fixes: ["dad", "day"]))

        // #when the best fix is picked
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then the field reads `my dad and more`
        XCTAssertEqual(harness.inserter.replacements.map(\.text), ["dad"])
    }

    func test_pickAtTheEndOfALineWithTextBelow_stillTypesTheSpace() {
        // #given a slip at the end of its line; the next paragraph is not text after the word
        let harness = makeHarness(precedingText: "my dady", trailingText: "\nNext paragraph")
        harness.controller.presentChoices(harness.barOffer(typo: "dady", fixes: ["dad", "day"]))

        // #when the best fix is picked
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then the word is finished with a space, as at the end of the field
        XCTAssertEqual(harness.inserter.replacements.map(\.text), ["dad "])
    }

    func test_pickForANewWordTypedInFrontOfAnother_endsInASpace() {
        // #given a slip typed as a new word straight in front of `and`, as the strip counted it
        let harness = makeHarness(precedingText: "my dady", trailingText: "and more")
        harness.controller.isNewWordTyped = { $0.hasSuffix("dady") }
        harness.controller.presentChoices(harness.barOffer(typo: "dady", fixes: ["dad", "day"]))

        // #when the best fix is picked
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then the two words are kept apart: `my dad and more`
        XCTAssertEqual(harness.inserter.replacements.map(\.text), ["dad "])
    }

    func test_pickWithTextAfterTheCaret_doesNotAnnounceASpaceItDidNotType() {
        // #given a listener for "the pick typed its own space" and a caret in front of a comma
        let harness = makeHarness(precedingText: "I saw my dady", trailingText: ", and left")
        var announced: [String] = []
        harness.controller.onPickTyped = { text, addedSpace, _ in if addedSpace { announced.append(text) } }
        harness.controller.presentChoices(harness.barOffer(typo: "dady", fixes: ["dad", "day"]))

        // #when the best fix is picked
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then nothing is announced, so the word strip does not swallow the writer's next Space
        XCTAssertEqual(announced, [])
    }

    func test_pickAfterTheWritersOwnSpace_tellsTheStripTheTextItLeaves() {
        // #given a bar answered after the word's Space, which is the usual case
        let harness = makeHarness(precedingText: "I saw my dady ")
        var told: [String] = []
        var spaces: [Bool] = []
        harness.controller.onPickTyped = { text, addedSpace, _ in
            told.append(text)
            spaces.append(addedSpace)
        }
        harness.controller.presentChoices(harness.barOffer(typo: "dady", fixes: ["dad", "day"]))

        // #when the best fix is picked
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then the strip hears what the field holds now, and that the space was the writer's
        XCTAssertEqual(told, ["I saw my dad "])
        XCTAssertEqual(spaces, [false])
    }

    func test_pickWhileTheFieldIsBehindTheWritersSpace_countsItsBackspacesOnTheKeys() {
        // #given a bar for a slip, a Space typed since, and an app that has not published it
        let harness = makeHarness(precedingText: "see teh")
        harness.controller.isBehindTheKeys = { $0 == "see teh" }
        harness.controller.textTheKeysLeft = { _ in "see teh " }
        harness.controller.presentChoices(harness.barOffer(typo: "teh", fixes: ["the"]))

        // #when the fix is picked
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then the space is deleted with the word and typed back, never `tthe `
        XCTAssertEqual(harness.inserter.replacements.map(\.deleteCount), [4])
        XCTAssertEqual(harness.inserter.replacements.map(\.text), ["the "])
    }

    func test_pickWhileTheFieldIsBehindKeysThatDoNotTellTheText_typesNothing() {
        // #given a bar for a slip, and a read that is behind keys whose effect nobody knows
        let harness = makeHarness(precedingText: "see teh")
        var notes: [TrainingNote] = []
        harness.controller.onNote = { notes.append($0) }
        harness.controller.isBehindTheKeys = { _ in true }
        harness.controller.presentChoices(harness.barOffer(typo: "teh", fixes: ["the"]))

        // #when the fix is picked, and every second look has been taken
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        latePickRunMainLoop(for: 0.4)

        // #then nothing is counted against a text that may not be there, and the record says why
        XCTAssertTrue(harness.inserter.replacements.isEmpty)
        XCTAssertEqual(notes.filter { $0.kind == "pickMiss" }.map(\.how), ["fieldBehind"])
    }

    func test_midWordPickAtTheEndOfTheField_announcesTheTextItLeaves() {
        // #given a listener and a mid-word slip with an emoji earlier in the field
        let harness = makeHarness(precedingText: "👍🏽 my dady")
        var announced: [String] = []
        harness.controller.onPickTyped = { text, addedSpace, _ in if addedSpace { announced.append(text) } }
        harness.controller.presentChoices(harness.barOffer(typo: "dady", fixes: ["dad", "day"]))

        // #when the best fix is picked
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then the announced text is the field as the keys leave it
        XCTAssertEqual(announced, ["👍🏽 my dad "])
    }

    func test_keepingTheTypedWordBeforeExistingText_typesNothing() {
        // #given a mid-word bar on a name, inside brackets the host closed for the writer
        let harness = makeHarness(precedingText: "ask (Kubernets", trailingText: ")")
        harness.controller.presentChoices(harness.barOffer(typo: "Kubernets", fixes: ["Kubernetes"]))

        // #when the quoted slot is picked
        _ = harness.controller.observe(Self.key(126))
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then no space lands between the word and the bracket
        XCTAssertEqual(harness.inserter.insertedChunks, [])
    }

    func test_pickAfterANonBreakingSpace_keepsItAndAddsNoSecondSpace() {
        // #given a finished slip whose space the host stored as U+00A0
        let harness = makeHarness(precedingText: "my dady\u{00A0}")
        harness.controller.presentChoices(harness.barOffer(typo: "dady", fixes: ["dad", "day"]))

        // #when the best fix is picked
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then the word and the same space are typed back, nothing more
        XCTAssertEqual(harness.inserter.replacements.map(\.text), ["dad\u{00A0}"])
    }

    // MARK: - Harness

    @MainActor
    private struct Harness {
        let controller: CandidateListController
        let panel: RecordingCandidatePanel
        let focus: MutableFocus
        let inserter: RigInserter
        let memory: PersonalCorrectionMemory
        let metrics: SuggestionQualityMetricsStore
        let commitCounter: CommitCounter

        var commits: Int { commitCounter.value }

        func barOffer(typo: String, fixes: [String]) -> CandidateOffer {
            var offer = spellingOffer(typo: typo, candidates: [typo] + fixes)
            offer.preferredIndex = 1
            return offer
        }

        func spellingOffer(typo: String, candidates: [String]) -> CandidateOffer {
            CandidateOffer(
                source: .spelling(typo: typo),
                candidates: candidates,
                scores: candidates.map { _ in 0.8 },
                caretRect: .zero,
                focusChangeSequence: 1
            )
        }
    }

    private func makeHarness(precedingText: String, trailingText: String = "", idle: InlinePanelIdleTimer? = nil) -> Harness {
        let suite = "CandidateListControllerTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let panel = RecordingCandidatePanel()
        let focus = MutableFocus(precedingText: precedingText, trailingText: trailingText)
        let inserter = RigInserter()
        let memory = PersonalCorrectionMemory(userDefaults: defaults)
        let metrics = SuggestionQualityMetricsStore(userDefaults: defaults)
        let counter = CommitCounter()
        let controller = CandidateListController(
            panel: panel,
            focusModel: focus,
            inserter: inserter,
            isWordAcceptKey: { $0.keyCode == 48 },
            acceptKeyLabel: { "Tab" },
            correctionMemory: memory,
            qualityMetricsStore: metrics,
            idle: idle
        )
        controller.onCommitted = { counter.value += 1 }
        controller.start()
        let owned: [AnyObject] = [controller, panel, focus, inserter, memory, metrics, counter]
        retained.append(contentsOf: owned)
        // The app's own waits add up to over a second; three short ones test the same path.
        controller.pickRereadWaits = [0.06, 0.06, 0.06]
        return Harness(
            controller: controller,
            panel: panel,
            focus: focus,
            inserter: inserter,
            memory: memory,
            metrics: metrics,
            commitCounter: counter
        )
    }

    private func flushMainQueue() {
        let fence = expectation(description: "flush main queue")
        DispatchQueue.main.async { fence.fulfill() }
        wait(for: [fence], timeout: 1)
    }

    private static func key(_ keyCode: CGKeyCode) -> CapturedInputEvent {
        CapturedInputEvent(kind: .navigation, keyCode: keyCode, characters: "", flags: [])
    }

    // MARK: - A bar the writer has typed past

    private func type(_ text: String, into harness: Harness) {
        for letter in text.map(String.init) {
            _ = harness.controller.observe(CapturedInputEvent(kind: .textMutation, keyCode: 0, characters: letter, flags: []))
        }
    }

    func test_barTheWriterTypedTwoWordsPast_closes_andLeavesTabToTheApp() {
        // #given the bar for a finished slip, in an app that has not told of any key since
        let harness = makeHarness(precedingText: "send teh ")
        harness.controller.presentChoices(harness.barOffer(typo: "teh", fixes: ["the", "ten"]))

        // #when two more words are typed, a second opinion on the old word comes in, and Tab is pressed
        type("another", into: harness)
        harness.controller.presentChoices(harness.barOffer(typo: "teh", fixes: ["ten", "the"]))
        type(" was ", into: harness)
        let isTaken = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then the bar is gone and the key is the app's
        XCTAssertFalse(isTaken)
        XCTAssertFalse(harness.controller.isCapturing)
        XCTAssertTrue(harness.inserter.replacements.isEmpty)
    }

    func test_barWithTheNextWordBegun_staysUp() {
        // #given the bar for a finished slip
        let harness = makeHarness(precedingText: "send teh ")
        harness.controller.presentChoices(harness.barOffer(typo: "teh", fixes: ["the", "ten"]))

        // #when the next word is typed
        type("another", into: harness)

        // #then a pick can still reach the slip, so the bar stays
        XCTAssertTrue(harness.controller.isCapturing)
    }

    // MARK: - A pick that finds the field behind

    private func latePickRunMainLoop(for seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    func test_pickWhileTheFieldIsBehind_typesOnceTheLastLetterArrives() {
        // #given a bar for "teh" while the app has only published "te"
        let harness = makeHarness(precedingText: "I saw te")
        var notes: [TrainingNote] = []
        harness.controller.onNote = { notes.append($0) }
        harness.controller.presentChoices(harness.barOffer(typo: "teh", fixes: ["the", "ten"]))

        // #when Tab is pressed, and the last letter shows up right after the first try
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        XCTAssertTrue(harness.inserter.replacements.isEmpty)
        harness.focus.setPrecedingText("I saw teh")
        latePickRunMainLoop(for: 0.25)

        // #then the fix is typed once, over the whole word, and no miss is recorded
        XCTAssertEqual(harness.inserter.replacements.map(\.text), ["the "])
        XCTAssertEqual(harness.inserter.replacements.first?.deleteCount, 3)
        XCTAssertTrue(notes.isEmpty)
        XCTAssertEqual(harness.commits, 1)
    }

    func test_pickRefusedWhileAnotherEditIsLanding_isTypedOnceThatEditHasLanded() {
        // #given a bar for "teh", and keys that cannot be posted yet (an edit from a moment ago)
        let harness = makeHarness(precedingText: "I saw teh")
        var notes: [TrainingNote] = []
        harness.controller.onNote = { notes.append($0) }
        harness.controller.presentChoices(harness.barOffer(typo: "teh", fixes: ["the", "ten"]))
        harness.inserter.shouldInsert = false

        // #when Tab is pressed, and the keys can be posted by the time of the next try
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        XCTAssertEqual(harness.commits, 0)
        harness.inserter.shouldInsert = true
        latePickRunMainLoop(for: 0.25)

        // #then the pick is typed on a later try, once: the Tab was taken, so it must not come
        // to nothing. (How many tries were refused first depends on how long the flush took.)
        XCTAssertEqual(harness.inserter.replacements.last?.text, "the ")
        XCTAssertTrue(notes.isEmpty)
        XCTAssertEqual(harness.commits, 1)
    }

    func test_pickRefusedEveryTime_recordsOneMiss() {
        let harness = makeHarness(precedingText: "I saw teh")
        var notes: [TrainingNote] = []
        harness.controller.onNote = { notes.append($0) }
        harness.controller.presentChoices(harness.barOffer(typo: "teh", fixes: ["the", "ten"]))
        harness.inserter.shouldInsert = false

        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        latePickRunMainLoop(for: 0.4)

        XCTAssertEqual(notes.map(\.kind), ["pickMiss"])
        XCTAssertEqual(notes.first?.how, "notTyped")
        XCTAssertEqual(harness.commits, 0)
    }

    func test_pickWhileTheFieldNeverCatchesUp_typesNothingAndRecordsOneMiss() {
        // #given a bar for "teh" and a field that stays at "te"
        let harness = makeHarness(precedingText: "I saw te")
        var notes: [TrainingNote] = []
        harness.controller.onNote = { notes.append($0) }
        harness.controller.presentChoices(harness.barOffer(typo: "teh", fixes: ["the", "ten"]))

        // #when Tab is pressed and every re-read finds the same text
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        latePickRunMainLoop(for: 0.4)

        // #then nothing is typed and the miss is written down once
        XCTAssertTrue(harness.inserter.replacements.isEmpty)
        XCTAssertEqual(notes.count, 1)
        XCTAssertEqual(notes.first?.kind, "pickMiss")
        XCTAssertEqual(notes.first?.how, "wordChanged")
        XCTAssertEqual(notes.first?.what, "bar")
        XCTAssertEqual(notes.first?.word, "the")
        XCTAssertEqual(harness.commits, 0)
    }

    func test_pickWhenTheWriterTypedOn_typesNothingOverTheirWord() {
        // #given a bar for "teh" and a field that is behind at the moment of the pick
        let harness = makeHarness(precedingText: "I saw te")
        var notes: [TrainingNote] = []
        harness.controller.onNote = { notes.append($0) }
        harness.controller.presentChoices(harness.barOffer(typo: "teh", fixes: ["the", "ten"]))

        // #when the writer carries on to "tehx" before a re-read can succeed
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        harness.focus.setPrecedingText("I saw tehx")
        latePickRunMainLoop(for: 0.4)

        // #then the word is left alone and one miss is recorded
        XCTAssertTrue(harness.inserter.replacements.isEmpty)
        XCTAssertEqual(notes.count, 1)
        XCTAssertEqual(notes.first?.kind, "pickMiss")
    }

    func test_pickWhenTheWriterTypedOn_andTheFieldShowsOnlyTheWordSoFar_typesNothing() {
        // #given a bar for "teh" and a field that is behind at the moment of the pick
        let harness = makeHarness(precedingText: "I saw te")
        var notes: [TrainingNote] = []
        harness.controller.onNote = { notes.append($0) }
        harness.controller.presentChoices(harness.barOffer(typo: "teh", fixes: ["the", "ten"]))

        // #when the writer types on, and the field catches up with the word but not yet with
        // what they typed after it
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        _ = harness.controller.observe(CapturedInputEvent(kind: .textMutation, keyCode: 7, characters: "x", flags: []))
        harness.focus.setPrecedingText("I saw teh")
        latePickRunMainLoop(for: 0.4)

        // #then no plan is made from that read: it would delete the letters typed since
        XCTAssertTrue(harness.inserter.replacements.isEmpty)
        XCTAssertEqual(notes.map(\.how), ["keyFollowed"])
        XCTAssertEqual(harness.commits, 0)
    }

    func test_pickWhenTheFieldIsAlreadyRight_typesAtOnceWithoutANote() {
        // #given a bar for "teh" and a field that already ends in it
        let harness = makeHarness(precedingText: "I saw teh")
        var notes: [TrainingNote] = []
        harness.controller.onNote = { notes.append($0) }
        harness.controller.presentChoices(harness.barOffer(typo: "teh", fixes: ["the", "ten"]))

        // #when Tab is pressed and only one main-queue turn passes
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #then the fix is already typed, with no wait and no note
        XCTAssertEqual(harness.inserter.replacements.map(\.text), ["the "])
        XCTAssertEqual(harness.inserter.replacements.first?.deleteCount, 3)
        XCTAssertTrue(notes.isEmpty)
        latePickRunMainLoop(for: 0.2)
        XCTAssertEqual(harness.inserter.replacements.count, 1)
        XCTAssertTrue(notes.isEmpty)
    }

    func test_pickThatNeverCatchesUp_withoutANoteListener_doesNotCrash() {
        // #given a bar with no onNote listener and a field that stays behind
        let harness = makeHarness(precedingText: "I saw te")
        harness.controller.presentChoices(harness.barOffer(typo: "teh", fixes: ["the", "ten"]))

        // #when Tab is pressed and the re-reads run out
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        latePickRunMainLoop(for: 0.4)

        // #then nothing is typed and nothing goes wrong
        XCTAssertTrue(harness.inserter.replacements.isEmpty)
        XCTAssertEqual(harness.commits, 0)
    }

    func test_retryIsAbandoned_whenANewBarComesUpMeanwhile() {
        // #given a pick whose first try found the field behind
        let harness = makeHarness(precedingText: "I saw te")
        var notes: [TrainingNote] = []
        harness.controller.onNote = { notes.append($0) }
        harness.controller.presentChoices(harness.barOffer(typo: "teh", fixes: ["the", "ten"]))
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()

        // #when a new bar comes up before the re-read, and the field would now match
        harness.controller.presentChoices(harness.barOffer(typo: "wich", fixes: ["which", "with"]))
        harness.focus.setPrecedingText("I saw teh")
        latePickRunMainLoop(for: 0.4)

        // #then the old pick is dropped quietly and the new bar is untouched
        XCTAssertTrue(harness.inserter.replacements.isEmpty)
        XCTAssertTrue(notes.isEmpty)
        XCTAssertTrue(harness.controller.isCapturing)
    }

    func test_keepingTheTypedWord_neverRetriesAndRecordsNoMiss() {
        // #given a bar whose quoted slot is picked while the field does not end in the word
        let harness = makeHarness(precedingText: "I saw te")
        var notes: [TrainingNote] = []
        harness.controller.onNote = { notes.append($0) }
        harness.controller.presentChoices(harness.barOffer(typo: "teh", fixes: ["the", "ten"]))

        // #when the quoted slot is chosen
        _ = harness.controller.observe(Self.key(126))
        _ = harness.controller.observe(Self.key(48))
        flushMainQueue()
        latePickRunMainLoop(for: 0.3)

        // #then it is settled on the first try: counted once, nothing typed, no miss
        XCTAssertEqual(harness.commits, 1)
        XCTAssertTrue(harness.inserter.replacements.isEmpty)
        XCTAssertTrue(notes.isEmpty)
    }
}

@MainActor
private final class CommitCounter {
    var value = 0
}

@MainActor
private final class RecordingCandidatePanel: CandidateListPanelPresenting {
    var onSelectIndex: ((Int) -> Void)?
    var onClickOutside: (() -> Void)?
    private(set) var isHidden = true
    private(set) var selectedIndex = 0
    private(set) var showCount = 0

    func show(offer: CandidateOffer, selectedIndex: Int, acceptKeyLabel: String) {
        showCount += 1
        isHidden = false
        self.selectedIndex = selectedIndex
    }

    func setSelectedIndex(_ index: Int) {
        selectedIndex = index
    }

    func showFlash(typo: String, correction: String, caretRect: CGRect) {}

    func showWordStrip(words: [String], selectedIndex: Int?, caretRect: CGRect) {}

    func showSentenceFlash(segments: [SentenceFixSegment], caretRect: CGRect) {}

    func showSentenceReview(_ review: SentenceReviewPresentation, caretRect: CGRect, acceptKeyLabel: String) {
        isHidden = false
    }

    func showSentenceFix(segments: [SentenceFixSegment], caretRect: CGRect, acceptKeyLabel: String) {
        isHidden = false
    }

    func hide() {
        isHidden = true
    }
}

@MainActor
private final class MutableFocus: SuggestionFocusProviding {
    private(set) var snapshot: FocusSnapshot
    private let subject = PassthroughSubject<FocusSnapshot, Never>()
    var snapshotPublisher: AnyPublisher<FocusSnapshot, Never> { subject.eraseToAnyPublisher() }

    init(precedingText: String, trailingText: String = "") {
        snapshot = Self.make(precedingText: precedingText, trailingText: trailingText, focusChangeSequence: 1)
    }

    func refreshNow() {}

    func setPrecedingText(_ text: String) {
        snapshot = Self.make(precedingText: text, focusChangeSequence: 1)
    }

    /// Another field unless `sameElement` says the field only got a new number (its frame changed).
    func publish(precedingText: String, focusChangeSequence: UInt64, sameElement: Bool = false) {
        snapshot = Self.make(
            precedingText: precedingText, focusChangeSequence: focusChangeSequence,
            elementIdentifier: sameElement ? "field-1" : "field-\(focusChangeSequence)"
        )
        subject.send(snapshot)
    }

    private static func make(
        precedingText: String, trailingText: String = "", focusChangeSequence: UInt64, elementIdentifier: String = "field-1"
    ) -> FocusSnapshot {
        FocusSnapshot(
            applicationName: "TestApp",
            bundleIdentifier: "com.test.app",
            capability: .supported,
            context: CotabbyTestFixtures.focusedInputSnapshot(
                elementIdentifier: elementIdentifier,
                precedingText: precedingText,
                trailingText: trailingText,
                focusChangeSequence: focusChangeSequence
            )
        )
    }
}
