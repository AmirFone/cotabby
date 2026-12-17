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
        XCTAssertEqual(tracker.observe("", sentLine: "the "), [.init(kind: .confirmed, typo: "teh", fix: "the")])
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

    func test_oneEarlierWordEdited_stillSettlesTheFix() {
        // #given a fix, and an earlier word changed where it stood (by the writer or the app)
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "teh", fix: "the", precedingText: "I saw teh ")

        // #then the fix is judged where it now stands
        XCTAssertEqual(tracker.observe("We saw the cat "), [.init(kind: .confirmed, typo: "teh", fix: "the")])
        XCTAssertEqual(tracker.pendingCount, 0)
    }

    func test_appAutocorrectOfAnEarlierWord_stillSettlesTheFix() {
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "teh", fix: "the", precedingText: "im sure teh ")
        XCTAssertEqual(tracker.observe("im sure the "), [])

        XCTAssertEqual(tracker.observe("I'm sure the cat "), [.init(kind: .confirmed, typo: "teh", fix: "the")])
    }

    func test_undoingTheFirstOfTwoFixes_settlesBoth() {
        // #given two fixes to two words in a row, the first seen in the field
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "teh", fix: "the", precedingText: "I saw teh ")
        XCTAssertEqual(tracker.observe("I saw the "), [])
        tracker.noteAutoFix(typo: "wich", fix: "which", precedingText: "I saw the wich ")

        // #when the writer puts the first slip back and types on
        let outcomes = tracker.observe("I saw teh which is ")

        // #then the first is undone and the second, still standing, is confirmed
        XCTAssertEqual(outcomes, [
            .init(kind: .reverted, typo: "teh", fix: "the"), .init(kind: .confirmed, typo: "wich", fix: "which")
        ])
    }

    func test_editWithTheCaretBackAtTheEarlierWord_waits() {
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "teh", fix: "the", precedingText: "I saw teh ")
        XCTAssertEqual(tracker.observe("I saw the "), [])

        // #when the caret is at the earlier word being changed
        XCTAssertEqual(tracker.observe("I sat", trailingText: " the cat "), [])
        XCTAssertEqual(tracker.pendingCount, 1)

        // #then the read with the caret back at the end settles the fix
        XCTAssertEqual(tracker.observe("I sat the cat "), [.init(kind: .confirmed, typo: "teh", fix: "the")])
    }

    func test_pasteOverAnEarlierWord_dropsTheFixWithoutAVerdict() {
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "teh", fix: "the", precedingText: "I saw teh ")
        XCTAssertEqual(tracker.observe("I saw the "), [])

        XCTAssertEqual(tracker.observe("I pasted a whole line here the "), [])
        XCTAssertEqual(tracker.pendingCount, 0)
    }

    func test_wordInsertedBeforeTheFix_dropsItWithoutAVerdict() {
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "teh", fix: "the", precedingText: "I saw teh ")
        XCTAssertEqual(tracker.observe("I saw the "), [])

        XCTAssertEqual(tracker.observe("I really saw the cat "), [])
        XCTAssertEqual(tracker.pendingCount, 0)
    }

    func test_fixJoinedOntoTheWordBefore_isNoVerdict() {
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "teh", fix: "the", precedingText: "I saw teh ")
        XCTAssertEqual(tracker.observe("I saw the "), [])

        XCTAssertEqual(tracker.observe("I sawthe cat "), [])
        XCTAssertEqual(tracker.pendingCount, 0)
    }

    func test_slipStillStandingAfterAnEarlierEdit_beforeTheFixWasSeen_isNoVerdict() {
        // #given a fix no read has shown yet
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "teh", fix: "the", precedingText: "I saw teh ")

        // #then the slip in a read with an earlier word edited is the text from before the fix
        XCTAssertEqual(tracker.observe("I sat teh "), [])
    }

    func test_readShortOfTheTextBeforeTheFix_keepsTheFixWaiting() {
        // #given a fix typed from the keys, and an app that has not reported the line yet
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "teh", fix: "the", precedingText: "I saw teh ")

        // #when a read shows less than the text before the fix
        XCTAssertEqual(tracker.observe("I saw"), [])

        // #then the fix is still waiting, and is settled by the reads that follow
        XCTAssertEqual(tracker.pendingCount, 1)
        XCTAssertEqual(tracker.observe("I saw the cat "), [.init(kind: .confirmed, typo: "teh", fix: "the")])
    }

    func test_backspaceHeldPastTheFix_thenTheSlipRetyped_isTheFixUndone() {
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "teh", fix: "the", precedingText: "I saw teh ")
        XCTAssertEqual(tracker.observe("I saw the "), [])

        XCTAssertEqual(tracker.observe("I sa"), [])
        XCTAssertEqual(tracker.observe("I saw teh "), [.init(kind: .reverted, typo: "teh", fix: "the")])
    }

    func test_lineSentWithTheFixAsItsLastWord_confirmsIt() {
        // #given a fix to the last word of a message, seen in the field
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "tomorow", fix: "tomorrow", precedingText: "see you tomorow ")
        XCTAssertEqual(tracker.observe("see you tomorrow "), [])

        // #when the message is sent
        let outcomes = tracker.observe("", sentLine: "see you tomorrow ")

        // #then the fix stood to the end, and is confirmed
        XCTAssertEqual(outcomes, [.init(kind: .confirmed, typo: "tomorow", fix: "tomorrow")])
        XCTAssertEqual(tracker.pendingCount, 0)
    }

    func test_fieldEmptiedWithoutALineSent_isNoVerdict() {
        // #given a fix to the last word, seen in the field
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "tomorow", fix: "tomorrow", precedingText: "see you tomorow ")
        XCTAssertEqual(tracker.observe("see you tomorrow "), [])

        // #when the field reads as empty and no Return was pressed (Select All and Delete)
        let outcomes = tracker.observe("")

        // #then the fix is forgotten, and not counted as kept
        XCTAssertEqual(outcomes, [])
        XCTAssertEqual(tracker.pendingCount, 0)
    }

    func test_lineSentAfterTheFixWasHalfDeleted_isNoVerdict() {
        // #given a fix seen standing, and then a read from Backspace held into the text before it
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "tomorow", fix: "tomorrow", precedingText: "see you tomorow ")
        XCTAssertEqual(tracker.observe("see you tomorrow "), [])
        XCTAssertEqual(tracker.observe("see yo"), [])

        // #then a line sent from there does not confirm a fix that is no longer in it
        XCTAssertEqual(tracker.observe("", sentLine: "see yo"), [])
    }

    func test_lineSentWithoutTheFixInIt_isNoVerdict() {
        // #given a fix seen standing, deleted before any read showed it
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "tomorow", fix: "tomorrow", precedingText: "see you tomorow ")
        XCTAssertEqual(tracker.observe("see you tomorrow "), [])

        // #then the line the keys say was sent decides, and the fix is not in it
        XCTAssertEqual(tracker.observe("", sentLine: "see you tom"), [])
    }

    func test_neighbourOfTheFixReworded_isNotTheFixReplaced() {
        // #given a fix seen standing after `most`
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "fo", fix: "of", precedingText: "most fo ")
        XCTAssertEqual(tracker.observe("most of "), [])

        // #when the writer deletes both words and writes something else
        var outcomes = tracker.observe("more ")
        outcomes += tracker.observe("more for ")

        // #then `for` is not what they meant by `fo`
        XCTAssertEqual(outcomes, [])
        XCTAssertEqual(tracker.pendingCount, 0)
    }

    func test_wordInsertedBeforeTheFix_isNotTheFixReplaced() {
        // #given a fix seen standing after `is in`
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "teh", fix: "the", precedingText: "is in teh ")
        XCTAssertEqual(tracker.observe("is in the "), [])

        // #when a word is typed in earlier, which moves everything after it
        let outcomes = tracker.observe("is it in the box ")

        // #then the word now in the fix's old place is not a replacement for it
        XCTAssertEqual(outcomes, [])
        XCTAssertEqual(tracker.pendingCount, 0)
    }

    func test_deletedBackPastTheWordBeforeTheFix_thenTheSlipAgain_isANewSlip() {
        // #given a fix seen standing
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "tihnk", fix: "think", precedingText: "well I tihnk ")
        XCTAssertEqual(tracker.observe("well I think "), [])

        // #when the writer deletes back two words to reword, and makes the slip again
        var outcomes = tracker.observe("well")
        outcomes += tracker.observe("well I tihnk ")

        // #then that is not the first fix undone
        XCTAssertEqual(outcomes, [])
    }

    func test_appCapitalizesTheFirstWord_beforeTheFixIsShown_theFixIsStillAwaited() {
        // #given a fix typed from the keys that no read has shown yet
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "teh", fix: "the", precedingText: "i saw teh ")

        // #when the app's late read has its own capital and still the slip
        XCTAssertEqual(tracker.observe("I saw teh "), [])

        // #then that slip is known to have its fix on the way
        XCTAssertTrue(tracker.isAwaitingFix(in: "I saw teh "))
    }

    func test_lineClearedWhileTheFixWasBeingRetyped_isNoVerdict() {
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "teh", fix: "the", precedingText: "I saw teh ")
        XCTAssertEqual(tracker.observe("I saw the "), [])
        XCTAssertEqual(tracker.observe("I saw th"), [])

        XCTAssertEqual(tracker.observe(""), [])
        XCTAssertEqual(tracker.pendingCount, 0)
    }

    func test_lineSentBeforeTheFixWasEverSeen_isNoVerdict() {
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "teh", fix: "the", precedingText: "I saw teh ")

        XCTAssertEqual(tracker.observe(""), [])
        XCTAssertEqual(tracker.pendingCount, 0)
    }

    func test_caretAtTheStartOfALineThatStillHasText_isNotTheLineSent() {
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "teh", fix: "the", precedingText: "I saw teh ")
        XCTAssertEqual(tracker.observe("I saw the "), [])

        XCTAssertEqual(tracker.observe("", trailingText: "I saw the cat"), [])
        XCTAssertEqual(tracker.pendingCount, 1)
    }

    func test_fixThatMakesTwoWordsOfOne_isConfirmedByTypingOn() {
        // #given `alot ` made into `a lot `
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "alot", fix: "a lot", precedingText: "thanks alot ")
        XCTAssertEqual(tracker.observe("thanks a lot "), [])

        // #then the next finished word confirms it, like any fix
        XCTAssertEqual(tracker.observe("thanks a lot for "), [.init(kind: .confirmed, typo: "alot", fix: "a lot")])
    }

    func test_fixThatMakesTwoWordsOfOne_secondWordBeingRetyped_isNotReplaced() {
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "alot", fix: "a lot", precedingText: "thanks alot ")
        XCTAssertEqual(tracker.observe("thanks a lot "), [])

        // #when the writer backspaces into the second word
        XCTAssertEqual(tracker.observe("thanks a "), [])
        XCTAssertEqual(tracker.pendingCount, 1)

        // #then the one word put back is the fix undone
        XCTAssertEqual(tracker.observe("thanks alot "), [.init(kind: .reverted, typo: "alot", fix: "a lot")])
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

        // #then it goes on waiting, and is confirmed once the writer types on past it
        XCTAssertEqual(tracker.pendingCount, 1)
        XCTAssertEqual(tracker.observe("I saw a the cat "), [.init(kind: .confirmed, typo: "teh", fix: "the")])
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

    // MARK: - A capital added to a word spelled right

    func test_capitalTakenBack_revertsIt() {
        // #given `yeah ` made `Yeah `, seen standing
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "yeah", fix: "Yeah", precedingText: "yeah ")
        XCTAssertEqual(tracker.observe("Yeah "), [])

        // #when the writer's lowercase word is back, finished
        let outcomes = tracker.observe("yeah ")

        // #then the capital was taken back
        XCTAssertEqual(outcomes, [.init(kind: .reverted, typo: "yeah", fix: "yeah")])
    }

    func test_capitalFromBeforeTheFixStillShown_isNoVerdict() {
        // #given `yeah ` made `Yeah `, and a read of the field from before the fix
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "yeah", fix: "Yeah", precedingText: "yeah ")

        // #when it is read as it was typed
        let outcomes = tracker.observe("yeah ")

        // #then nothing is settled, and the capital later taken back still is
        XCTAssertEqual(outcomes, [])
        XCTAssertEqual(tracker.observe("Yeah "), [])
        XCTAssertEqual(tracker.observe("yeah "), [.init(kind: .reverted, typo: "yeah", fix: "yeah")])
    }

    func test_capitalStanding_isSettledWithNoVerdictWhenTheWriterTypesOn() {
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "yeah", fix: "Yeah", precedingText: "yeah ")

        XCTAssertEqual(tracker.observe("Yeah that works "), [])
        XCTAssertEqual(tracker.observe("yeah that works "), [])
    }

    func test_pronounAndShiftSlipFixes_areNotTracked() {
        var tracker = AutoFixOutcomeTracker()
        tracker.noteAutoFix(typo: "i", fix: "I", precedingText: "so i ")
        tracker.noteAutoFix(typo: "i'm", fix: "I'm", precedingText: "so i'm ")
        tracker.noteAutoFix(typo: "THe", fix: "The", precedingText: "THe ")

        XCTAssertEqual(tracker.observe("so I "), [])
        XCTAssertEqual(tracker.observe("so i "), [])
        XCTAssertEqual(tracker.observe("The "), [])
        XCTAssertEqual(tracker.observe("THe "), [])
    }
}
