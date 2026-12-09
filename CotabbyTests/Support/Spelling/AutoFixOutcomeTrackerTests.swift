import XCTest
@testable import Cotabby

/// An auto-fix teaches the personal history only once the writer's next keystrokes settle it.
final class AutoFixOutcomeTrackerTests: XCTestCase {
    func test_typingPastTheFix_confirmsIt() {
        // #given "teh " auto-fixed to "the "
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "teh", fix: "the", precedingText: "I saw teh ")

        // #when the writer finishes another word
        XCTAssertEqual(tracker.observe("I saw the ca"), [])
        let outcomes = tracker.observe("I saw the cat ")

        // #then the fix is confirmed
        XCTAssertEqual(outcomes, [.init(kind: .confirmed, typo: "teh", fix: "the")])
        XCTAssertEqual(tracker.pendingCount, 0)
    }

    func test_originalSpellingComingBack_revertsIt() {
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "Kubernets", fix: "Kubernetes", precedingText: "deploy to Kubernets ")
        XCTAssertEqual(tracker.observe("deploy to Kubernetes "), [])

        let outcomes = tracker.observe("deploy to Kubernets ")

        XCTAssertEqual(outcomes, [.init(kind: .reverted, typo: "kubernets", fix: "kubernetes")])
    }

    func test_sameSlipInTheNextMessage_isNotTheFirstFixUndone() {
        // #given a fix at the very start of a chat message, seen in the field
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "teh", fix: "the", precedingText: "teh ")
        XCTAssertEqual(tracker.observe("the "), [])

        // #when the message is sent (the field is empty) and the next one starts with the slip
        XCTAssertEqual(tracker.observe(""), [])
        let outcomes = tracker.observe("teh ")

        // #then nothing was undone: the first fix went with its message
        XCTAssertEqual(outcomes, [])
        XCTAssertEqual(tracker.pendingCount, 0)
    }

    func test_emptyReadOfAnotherField_keepsTheFixWaiting() {
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "teh", fix: "the", precedingText: "teh ", field: 1)

        _ = tracker.observe("", field: 2)

        XCTAssertEqual(tracker.pendingCount, 1)
    }

    func test_textInAnotherField_isNotAVerdictOnTheFix() {
        // #given a fix of the first word in one field (nothing stands before it)
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "teh", fix: "the", precedingText: "teh ", field: 7)

        // #when another field happens to begin with the fixed word and goes on
        let elsewhere = tracker.observe("the meeting is at noon ", field: 8)

        // #then that says nothing about the fix, and it is no longer waited for
        XCTAssertEqual(elsewhere, [])
        XCTAssertEqual(tracker.pendingCount, 0)
    }

    func test_typoStillStandingBeforeTheFixWasEverSeen_isNotAnUndo() {
        // #given a fix whose keys have not reached the field yet, or never did
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "recieve", fix: "receive", precedingText: "did you recieve ")

        // #when the field is read and still holds what was typed
        let early = tracker.observe("did you recieve ")

        // #then nothing is concluded: the writer undid nothing, and the slip must not be marked
        // as a word they meant
        XCTAssertEqual(early, [])
        XCTAssertEqual(tracker.pendingCount, 1)

        // #and once the fix shows up and is typed past, it counts as kept
        XCTAssertEqual(tracker.observe("did you receive "), [])
        XCTAssertEqual(tracker.observe("did you receive it today ").first?.kind, .confirmed)
    }

    func test_backspacingIntoTheFix_waits() {
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "teh", fix: "the", precedingText: "I saw teh ")

        XCTAssertEqual(tracker.observe("I saw th"), [])
        XCTAssertEqual(tracker.observe("I saw teh"), [], "the retyped word is not finished yet")
        XCTAssertEqual(tracker.observe("I saw teh ").first?.kind, .reverted)
    }

    func test_editingEarlierText_dropsTheFixWithoutAVerdict() {
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "teh", fix: "the", precedingText: "I saw teh ")

        XCTAssertEqual(tracker.observe("We saw the cat "), [])
        XCTAssertEqual(tracker.pendingCount, 0)
    }

    func test_capitalizationFix_isNotTracked() {
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "it", fix: "It", precedingText: "Done. it ")

        XCTAssertEqual(tracker.pendingCount, 0)
        XCTAssertEqual(tracker.observe("Done. It "), [])
    }

    func test_mismatchedTypo_isIgnored() {
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "teh", fix: "the", precedingText: "I saw it ")

        XCTAssertEqual(tracker.pendingCount, 0)
    }

    func test_wordTypedInFrontOfAFixThatStillStands_isNotAReplacedFix() {
        // #given `teh ` fixed to `the `, seen in the field
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "teh", fix: "the", precedingText: "I saw teh ")
        XCTAssertEqual(tracker.observe("I saw the "), [])

        // #when the writer moves the caret to in front of the fix and types a word there
        XCTAssertEqual(tracker.observe("I saw ", trailingText: "the "), [])
        let outcomes = tracker.observe("I saw a ", trailingText: "the ")

        // #then the fix, still standing after the caret, is not reported as replaced
        XCTAssertEqual(outcomes, [])
        XCTAssertEqual(tracker.pendingCount, 0)
    }

    func test_longerWordAfterTheCaret_doesNotHideAReplacedFix() {
        // #given `teh ` fixed to `the ` in front of the word `them`, seen in the field
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "teh", fix: "the", precedingText: "I saw teh ")
        XCTAssertEqual(tracker.observe("I saw the ", trailingText: "them"), [])

        // #when the writer replaces the fix with another word
        let outcomes = tracker.observe("I saw they ", trailingText: "them")

        // #then `them` after the caret is not the fix still standing
        XCTAssertEqual(outcomes.map(\.kind), [.replaced])
    }

    func test_slipTypedInFrontOfAFixThatStillStands_isNotAnUndoneFix() {
        // #given `teh ` fixed to `the `, seen in the field
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "teh", fix: "the", precedingText: "I saw teh ")
        XCTAssertEqual(tracker.observe("I saw the "), [])

        // #when the caret is moved to in front of the fix and the slip is typed there
        let outcomes = tracker.observe("I saw teh ", trailingText: "the cat")

        // #then the fix was not undone: it stands behind the caret
        XCTAssertEqual(outcomes, [])
    }

    func test_fixInAFieldThatGotANewNumber_isStillSettled() {
        // #given a fix in a message box, which then grows a line and is numbered anew
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "teh", fix: "the", precedingText: "We went to teh ", field: 5, element: "box")
        XCTAssertEqual(tracker.observe("We went to the ", field: 5, element: "box"), [])

        // #when the writer undoes the fix under the new number
        let outcomes = tracker.observe("We went to teh ", field: 6, element: "box")

        // #then the undo is heard
        XCTAssertEqual(outcomes.map(\.kind), [.reverted])
    }

    func test_thirdWordWhereTheFixWas_isAReplacedFix() {
        // #given `thay ` fixed to `they `, seen in the field
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "thay", fix: "they", precedingText: "I think thay ")
        XCTAssertEqual(tracker.observe("I think they "), [])

        // #when the writer deletes the fix and types another word
        XCTAssertEqual(tracker.observe("I think the"), [])
        XCTAssertEqual(tracker.observe("I think tha"), [])
        let outcomes = tracker.observe("I think that ")

        // #then the fix is reported as replaced, with the word that was meant
        XCTAssertEqual(outcomes, [.init(kind: .replaced, typo: "thay", fix: "they", replacement: "that")])
        XCTAssertEqual(tracker.pendingCount, 0)
    }

    func test_thirdWordBeforeTheFixWasEverSeen_isNoVerdict() {
        // #given a fix that the field has not shown yet
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "thay", fix: "they", precedingText: "I think thay ")

        // #then other text in that place settles nothing
        XCTAssertEqual(tracker.observe("I think that "), [])
        XCTAssertEqual(tracker.pendingCount, 1)
    }

    func test_wordStillBeingRetyped_isNotAReplacementYet() {
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "thay", fix: "they", precedingText: "I think thay ")
        XCTAssertEqual(tracker.observe("I think they "), [])

        XCTAssertEqual(tracker.observe("I think tha"), [])
        XCTAssertEqual(tracker.pendingCount, 1)
    }
}

/// The global auto-fix bar rises only for a writer who keeps undoing auto-fixes.
final class AdaptiveAutoApplyThresholdTests: XCTestCase {
    func test_fewAutoFixes_keepTheBaseBar() {
        XCTAssertEqual(TypoGate.Settings.adaptedAutoApplyMinimumScore(autoApplied: 10, reverted: 5), 1.12)
    }

    func test_rareUndos_keepTheBaseBar() {
        XCTAssertEqual(TypoGate.Settings.adaptedAutoApplyMinimumScore(autoApplied: 100, reverted: 2), 1.12)
    }

    func test_frequentUndos_raiseTheBarWithACap() {
        let tenPercent = TypoGate.Settings.adaptedAutoApplyMinimumScore(autoApplied: 100, reverted: 10)
        let half = TypoGate.Settings.adaptedAutoApplyMinimumScore(autoApplied: 100, reverted: 50)

        XCTAssertEqual(tenPercent, 1.40, accuracy: 0.001)
        XCTAssertEqual(half, 1.72, accuracy: 0.001)
    }
}

final class SentenceFixOutcomeTrackerTests: XCTestCase {
    func test_wordChanges_ignoreCaseAndPunctuationFixes() {
        let changes = SentenceFixOutcomeTracker.wordChanges(original: "i saw teh cat", corrected: "I saw the cat.")

        XCTAssertEqual(changes.map { "\($0.typed)>\($0.fixed)" }, ["teh>the"])
    }

    func test_wordChanges_skipMergedWords() {
        XCTAssertTrue(SentenceFixOutcomeTracker.wordChanges(original: "a lot of", corrected: "alot of").isEmpty)
    }

    func test_sentenceFix_isUndoneOnlyAfterItWasSeenInTheField() {
        // #given a sentence fix just sent to the field
        var tracker = SentenceFixOutcomeTracker()
        tracker.noteApplied(original: "Did you recieve it.", corrected: "Did you receive it.")

        // #when the next read still shows the sentence as typed (the fix has not landed, or was lost)
        XCTAssertEqual(tracker.observe("Did you recieve it. "), [])

        // #then it is undone only if it lands and the original then comes back
        XCTAssertEqual(tracker.observe("Did you receive it. "), [])
        XCTAssertEqual(
            tracker.observe("Did you recieve it. "),
            [.reverted(original: "Did you recieve it.", corrected: "Did you receive it.")]
        )
    }

    func test_sentenceFixThatNeverLanded_isNeverCalledUndone() {
        var tracker = SentenceFixOutcomeTracker()
        tracker.noteApplied(original: "Did you recieve it.", corrected: "Did you receive it.")

        for text in ["Did you recieve it. ", "Did you recieve it. And", "Did you recieve it. And then some more."] {
            XCTAssertEqual(tracker.observe(text), [], text)
        }
    }

    func test_removedSentence_isDroppedWithoutAVerdict() {
        var tracker = SentenceFixOutcomeTracker()
        tracker.noteApplied(original: "I saw teh cat.", corrected: "I saw the cat.")

        XCTAssertEqual(tracker.observe("I saw the cat. "), [])
        XCTAssertEqual(tracker.observe(""), [])
        XCTAssertEqual(tracker.observe("I saw the cat. and much more text"), [])
    }

    // MARK: - A fix on its way

    func test_wordWhoseFixIsOnItsWay_isAwaitingIt() {
        // #given a fix typed for `wich`, which no read of the field has shown yet
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "wich", fix: "which", precedingText: "I know wich ", field: 7)

        // #then the app's late report of the unfixed word is recognized
        XCTAssertTrue(tracker.isAwaitingFix(in: "I know wich ", field: 7))
    }

    func test_fixThatWasSeen_isNoLongerAwaited() {
        // #given the same fix, seen in the field, and then undone by the writer
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "wich", fix: "which", precedingText: "I know wich ", field: 7)
        _ = tracker.observe("I know which ", field: 7)

        // #then the typo standing there again is the writer's doing
        XCTAssertFalse(tracker.isAwaitingFix(in: "I know wich ", field: 7))
    }

    func test_sameSlipSomewhereElse_isNotAwaitingThatFix() {
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "wich", fix: "which", precedingText: "I know wich ", field: 7)

        XCTAssertFalse(tracker.isAwaitingFix(in: "I know which one and wich ", field: 7))
        XCTAssertFalse(tracker.isAwaitingFix(in: "I know wich ", field: 8))
    }

    // MARK: - A fix made before a comma or a period

    func test_fixBeforeAPeriod_isTrackedAndConfirmed() {
        // #given `teh. ` fixed to `the. `: the period stays where it is
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "teh", fix: "the", precedingText: "I saw teh. ")

        // #then the fix is waited for, and typing on confirms it
        XCTAssertEqual(tracker.pendingCount, 1)
        XCTAssertEqual(tracker.observe("I saw the. "), [])
        XCTAssertEqual(tracker.observe("I saw the. Then we "), [.init(kind: .confirmed, typo: "teh", fix: "the")])
    }

    func test_fixBeforeAComma_undone_isReportedAsReverted() {
        // #given a fix before a comma that the field has shown
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "wich", fix: "which", precedingText: "the one wich, ")
        XCTAssertEqual(tracker.observe("the one which, "), [])

        // #when the writer undoes it
        let outcomes = tracker.observe("the one wich, ")

        // #then the undo is learned from
        XCTAssertEqual(outcomes, [.init(kind: .reverted, typo: "wich", fix: "which")])
    }

    func test_fixBeforeSeveralMarks_isTracked() {
        // #given a fix in front of a closing quote and a period
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "teh", fix: "the", precedingText: "he said \"teh\". ")

        // #then it is waited for
        XCTAssertEqual(tracker.pendingCount, 1)
    }

    func test_wordThatIsNotTheSlip_isStillNotTracked() {
        // #given text that does not end in the slip at all
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "teh", fix: "the", precedingText: "I saw them. ")

        // #then nothing is waited for
        XCTAssertEqual(tracker.pendingCount, 0)
    }

    func test_fixInABoxThatGotANewElementAndThenANewNumber_isStillFollowed() {
        // #given a fix in a box the app then rebuilt: a new element under the same number
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "teh", fix: "the", precedingText: "I saw teh ", field: 7, element: "first")
        XCTAssertEqual(tracker.observe("I saw the ", field: 7, element: "second"), [])

        // #when the box then gets a new number as well (it grew a line) and the writer types on
        let outcomes = tracker.observe("I saw the cat ", field: 8, element: "second")

        // #then the fix is still followed, and counted as kept
        XCTAssertEqual(outcomes, [.init(kind: .confirmed, typo: "teh", fix: "the")])
    }

    func test_fixBeforeAPeriodOnItsWay_isAwaited() {
        // #given a fix typed for `wich.`, which no read of the field has shown yet
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "wich", fix: "which", precedingText: "I know wich. ", field: 7)

        // #then the app's late report of the unfixed word and its period is recognized, and not
        // fixed a second time
        XCTAssertTrue(tracker.isAwaitingFix(in: "I know wich. ", field: 7))
        XCTAssertFalse(tracker.isAwaitingFix(in: "I know wich. Then ", field: 7))
    }
}
