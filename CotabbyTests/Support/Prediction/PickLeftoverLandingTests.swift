import XCTest
@testable import Cotabby

/// Locks down how a read of the field is judged against an edit typed blind: landed, a leftover of
/// some of the replaced letters, the app still on its way, or something else. Also the repair counts.
final class PickLeftoverLandingTests: XCTestCase {
    private let pick = PickLeftover.Pick(stem: "I saw the ", prefix: "rep", typed: "report ")
    private let bare = PickLeftover.Pick(stem: "I saw the ", prefix: "", typed: "report ")
    private let fix = PickLeftover.Pick(stem: "I said ", prefix: "teh ", typed: "the ")

    private func readAfterLeftover(of pick: PickLeftover.Pick, kept: Int, tail: String = "") -> String {
        pick.stem + String(pick.prefix.prefix(kept)) + pick.typed + tail
    }

    // MARK: statesOnTheWay

    func test_statesOnTheWay_listsEachBackspaceThenEachTypedLetter_forAPickWithLetters() {
        // #given a pick of `report ` after the typed letters `rep`
        // #when the in-between states are listed
        let states = pick.statesOnTheWay

        // #then the Backspaces come first, then the word grows without its final space
        XCTAssertEqual(
            states,
            [
                "I saw the re", "I saw the r", "I saw the ",
                "I saw the r", "I saw the re", "I saw the rep", "I saw the repo", "I saw the repor", "I saw the report",
                // The same word arriving behind one letter that was not deleted, then behind two.
                "I saw the rr", "I saw the rre", "I saw the rrep", "I saw the rrepo", "I saw the rrepor", "I saw the rreport",
                "I saw the rer", "I saw the rere", "I saw the rerep", "I saw the rerepo", "I saw the rerepor", "I saw the rereport"
            ]
        )
    }

    func test_statesOnTheWay_holdTheWordArrivingBehindALeftoverLetter_soTheCheckStaysOpen() {
        // #given a fix that lost a Backspace, in an app that shows the word a letter at a time
        // #then the read with the leftover and the first letter is the app on its way, and the
        // read with the whole word behind the leftover is still judged a leftover
        XCTAssertTrue(fix.statesOnTheWay.contains("I said tt"))
        XCTAssertTrue(fix.statesOnTheWay.contains("I said tth"))
        XCTAssertFalse(fix.statesOnTheWay.contains(readAfterLeftover(of: fix, kept: 1)))
    }

    func test_statesOnTheWay_hasOnlyTheTypedLetters_forAPickWithNoLetters() {
        // #given a word picked before any letter was typed
        // #when the in-between states are listed
        let states = bare.statesOnTheWay

        // #then there are no Backspace states
        XCTAssertEqual(
            states,
            ["I saw the r", "I saw the re", "I saw the rep", "I saw the repo", "I saw the repor", "I saw the report"]
        )
    }

    func test_statesOnTheWay_coversTheMisspelledWordAndItsSpace_forAFix() {
        // #given `teh ` replaced by `the `
        // #when the in-between states are listed
        let states = fix.statesOnTheWay

        // #then four Backspaces go, then `the` grows letter by letter
        XCTAssertEqual(
            states,
            [
                "I said teh", "I said te", "I said t", "I said ", "I said t", "I said th", "I said the",
                "I said tt", "I said tth", "I said tthe", "I said tet", "I said teth", "I said tethe"
            ]
        )
    }

    // MARK: landing without a tail

    func test_landing_isLanded_whenTheFieldHoldsTheWholeWord() {
        // #given a read that holds what the pick meant to leave
        // #then it landed
        XCTAssertEqual(PickLeftover.landing(of: pick, in: "I saw the report ", followedBy: ""), .landed)
    }

    func test_landing_countsTheLeftoverLetters_forEveryLetterLeft() {
        // #given reads with one, two or all three typed letters left in front of the word
        // #then each is a leftover of exactly that many
        for kept in 1...pick.prefix.count {
            XCTAssertEqual(
                PickLeftover.landing(of: pick, in: readAfterLeftover(of: pick, kept: kept)),
                .leftover(kept)
            )
        }
    }

    func test_landing_countsTheLeftoverLetters_forAFix() {
        // #given a fix of `teh ` into `the ` that lost its first Backspaces
        // #then each read is a leftover of the characters still standing
        for kept in 1...fix.prefix.count {
            XCTAssertEqual(
                PickLeftover.landing(of: fix, in: readAfterLeftover(of: fix, kept: kept)),
                .leftover(kept)
            )
        }
    }

    func test_landing_isLanded_forAFixThatWorked() {
        // #given the misspelling is gone
        // #then the fix landed
        XCTAssertEqual(PickLeftover.landing(of: fix, in: "I said the "), .landed)
    }

    func test_landing_isOnItsWay_whenTheOldTextEndsInTheNewOne() {
        // #given a word changed behind the next one, where the old text is `que` and then the new text
        let pick = PickLeftover.Pick(stem: "ausase. ", prefix: "quealways think thi", typed: "always think thi")

        // #then a read of the old text is the app not showing the edit yet, not three letters left over
        XCTAssertEqual(PickLeftover.landing(of: pick, in: "ausase. quealways think thi"), .onItsWay)
        XCTAssertEqual(PickLeftover.landing(of: pick, in: "ausase. qalways think thi"), .leftover(1))
    }

    func test_landing_isOnItsWay_whenAWordPutInIsNotShownYet() {
        // #given a word typed with no letters replaced
        // #then the text without it is the app not showing it yet
        XCTAssertEqual(PickLeftover.landing(of: bare, in: "I saw the "), .onItsWay)
    }

    func test_landing_isLanded_whenTheWordReplacedItself() {
        // #given a pick of the word as it stood
        let same = PickLeftover.Pick(stem: "I saw the ", prefix: "report ", typed: "report ")

        // #then the old text is the new one too
        XCTAssertEqual(PickLeftover.landing(of: same, in: "I saw the report "), .landed)
    }

    func test_landing_isOther_whenTheReadEndsInTheWordButHasOtherTextInFront() {
        // #given text of the writer's own that happens to end in the picked word
        // #then it is neither landed nor a leftover
        XCTAssertEqual(PickLeftover.landing(of: pick, in: "I read the report "), .other)
        XCTAssertEqual(PickLeftover.landing(of: pick, in: "We saw the report "), .other)
        XCTAssertEqual(PickLeftover.landing(of: pick, in: "I saw the xreport "), .other)
    }

    func test_landing_isOther_whenTheLettersInFrontAreNotTheOnesReplaced() {
        // #given letters in front of the word that do not start the replaced characters
        // #then the edit is not touched
        XCTAssertEqual(PickLeftover.landing(of: pick, in: "I saw the prreport "), .other)
        XCTAssertEqual(PickLeftover.landing(of: pick, in: "I saw the reprep"), .other)
    }

    func test_landing_isOther_whenTheLeftoverIsLongerThanTheReplacedCharacters() {
        // #given more letters in front of the word than the pick replaced
        // #then it does not read as a lost Backspace
        XCTAssertEqual(PickLeftover.landing(of: pick, in: "I saw the repreportreport "), .other)
        XCTAssertEqual(PickLeftover.landing(of: pick, in: "I saw the reprreport "), .other)
    }

    func test_landing_isOther_forAnEmptyRead() {
        // #given an empty read
        // #then it is something else altogether
        XCTAssertEqual(PickLeftover.landing(of: pick, in: ""), .other)
    }

    // MARK: no letters typed

    func test_landing_isLanded_forAPickWithNoLetters() {
        // #given a word picked before any letter was typed
        // #then the read with the word landed
        XCTAssertEqual(PickLeftover.landing(of: bare, in: "I saw the report "), .landed)
    }

    func test_landing_isNeverLeftover_forAPickWithNoLetters() {
        // #given any extra letters in front of a word picked with none typed
        for read in ["I saw the rreport ", "I saw the repreport ", "I saw the xreport ", "I saw the report report "] {
            // #then nothing was replaced, so nothing can be left
            XCTAssertEqual(PickLeftover.landing(of: bare, in: read), .other, read)
            XCTAssertNil(PickLeftover.lettersLeft(in: read, after: bare), read)
        }
    }

    // MARK: in-between states

    func test_landing_isNeverLeftover_forTheInBetweenStatesOfAPick() {
        // #given every state the field passes through while the pick lands
        for state in pick.statesOnTheWay {
            // #then none reads as a leftover, with no tail or with the writer's keys after
            XCTAssertNil(PickLeftover.lettersLeft(in: state, after: pick), state)
            XCTAssertNil(PickLeftover.lettersLeft(in: state, after: pick, followedBy: "x"), state)
            XCTAssertNil(PickLeftover.lettersLeft(in: state, after: pick, followedBy: "and so"), state)
        }
    }

    func test_landing_isNeverLeftover_forTheInBetweenStatesOfAFix() {
        // #given every state the field passes through while the fix lands
        for state in fix.statesOnTheWay {
            // #then none reads as a leftover
            XCTAssertNil(PickLeftover.lettersLeft(in: state, after: fix), state)
            XCTAssertNil(PickLeftover.lettersLeft(in: state, after: fix, followedBy: "an"), state)
        }
    }

    // MARK: with a tail

    func test_landing_isLanded_whenTheTailIsAllThere() {
        // #given a one character tail and a several character tail, all in the read
        // #then the edit landed
        XCTAssertEqual(PickLeftover.landing(of: pick, in: "I saw the report x", followedBy: "x"), .landed)
        XCTAssertEqual(PickLeftover.landing(of: pick, in: "I saw the report and so", followedBy: "and so"), .landed)
    }

    func test_landing_isLanded_whenTheTailHoldsAnEmoji() {
        // #given a tail with an emoji in it
        // #then the whole tail is matched
        XCTAssertEqual(PickLeftover.landing(of: pick, in: "I saw the report a\u{1F600}", followedBy: "a\u{1F600}"), .landed)
    }

    func test_landing_countsTheLeftover_whenTheTailIsAllThere() {
        // #given a leftover followed by tails of one and of several characters
        for tail in ["x", "and so"] {
            for kept in 1...pick.prefix.count {
                // #then the leftover is counted past the tail
                XCTAssertEqual(
                    PickLeftover.landing(of: pick, in: readAfterLeftover(of: pick, kept: kept, tail: tail), followedBy: tail),
                    .leftover(kept),
                    "kept \(kept) tail \(tail)"
                )
            }
        }
    }

    func test_landing_countsTheLeftover_forAFixWithATail() {
        // #given the first letter of `teh ` left in front of `the ` and two typed letters after
        // #then it is a leftover of one
        XCTAssertEqual(PickLeftover.landing(of: fix, in: "I said tthe an", followedBy: "an"), .leftover(1))
    }

    func test_landing_isOnItsWay_whenTheReadHoldsOnlyPartOfTheTail_forALandedEdit() {
        // #given the word has landed and the app has published only some of the writer's keys
        let tail = "and so"
        for shown in 0..<tail.count {
            // #then the read is the edit on its way, whatever part of the tail shows
            let read = "I saw the report " + String(tail.prefix(shown))
            XCTAssertEqual(PickLeftover.landing(of: pick, in: read, followedBy: tail), .onItsWay, read)
        }
    }

    func test_landing_isOnItsWay_whenTheReadHoldsOnlyPartOfTheTail_forALeftover() {
        // #given a leftover and the app has published only some of the writer's keys
        let tail = "and so"
        for shown in 0..<tail.count {
            // #then the verdict waits for the next read
            let read = "I saw the rreport " + String(tail.prefix(shown))
            XCTAssertEqual(PickLeftover.landing(of: pick, in: read, followedBy: tail), .onItsWay, read)
        }
    }

    func test_landing_isOther_whenTheReadIsAnInBetweenStateAndThereIsATail() {
        // #given the word half typed and keys the app has not shown
        // #then it is not judged as on its way, because the word itself has not landed
        XCTAssertEqual(PickLeftover.landing(of: pick, in: "I saw the rep", followedBy: "x"), .other)
    }

    func test_landing_isOther_whenTheTailDoesNotMatch() {
        // #given a read that ends in different letters than the writer's keys
        // #then it is something else
        XCTAssertEqual(PickLeftover.landing(of: pick, in: "I saw the report z", followedBy: "x"), .other)
        XCTAssertEqual(PickLeftover.landing(of: pick, in: "I saw the rreport z", followedBy: "x"), .other)
    }

    func test_landing_isOther_whenOtherTextIsInFrontAndTheTailIsThere() {
        // #given the word and tail with other text in front
        // #then it is left alone
        XCTAssertEqual(PickLeftover.landing(of: pick, in: "I read the report and so", followedBy: "and so"), .other)
    }

    func test_landing_isLanded_forAPickWithNoLettersAndATail() {
        // #given a pick with no letters typed and the writer's keys after it
        // #then it landed, and a partial tail is on its way
        XCTAssertEqual(PickLeftover.landing(of: bare, in: "I saw the report an", followedBy: "an"), .landed)
        XCTAssertEqual(PickLeftover.landing(of: bare, in: "I saw the report a", followedBy: "an"), .onItsWay)
    }

    // MARK: long documents

    private var longStem: String { String(repeating: "z", count: 50) + String(repeating: "x", count: 449) + " " }

    func test_landing_comparesOnlyTheLastTwoHundredCharacters_forALandedEdit() {
        // #given a 500 character stem and a read whose far beginning differs
        let long = PickLeftover.Pick(stem: longStem, prefix: "rep", typed: "report ")
        let read = String(repeating: "w", count: 50) + String(longStem.dropFirst(50)) + "report "

        // #then the difference outside the compared tail does not matter
        XCTAssertEqual(longStem.count, 500)
        XCTAssertEqual(PickLeftover.landing(of: long, in: read), .landed)
        XCTAssertEqual(PickLeftover.landing(of: long, in: longStem + "report "), .landed)
    }

    func test_landing_findsTheLeftover_inALongDocument() {
        // #given a leftover in a long document, with and without a tail
        let long = PickLeftover.Pick(stem: longStem, prefix: "rep", typed: "report ")

        // #then it is counted
        XCTAssertEqual(PickLeftover.landing(of: long, in: longStem + "rreport "), .leftover(1))
        XCTAssertEqual(PickLeftover.landing(of: long, in: longStem + "repreport "), .leftover(3))
    }

    func test_landing_isOther_whenTheLastTwoHundredCharactersDiffer() {
        // #given a change inside the compared tail of a long document
        let long = PickLeftover.Pick(stem: longStem, prefix: "rep", typed: "report ")
        let changed = String(longStem.dropLast(100)) + "q" + String(longStem.suffix(99)) + "report "

        // #then it is something else
        XCTAssertEqual(PickLeftover.landing(of: long, in: changed), .other)
    }

    func test_landing_isOnItsWay_inALongDocument() {
        // #given a long document and a tail only partly shown
        let long = PickLeftover.Pick(stem: longStem, prefix: "rep", typed: "report ")

        // #then it waits
        XCTAssertEqual(PickLeftover.landing(of: long, in: longStem + "report a", followedBy: "ab"), .onItsWay)
    }

    // MARK: lettersLeft

    func test_lettersLeft_isNil_whenTheEditLanded() {
        // #given a landed edit, with and without a tail
        // #then nothing is left
        XCTAssertNil(PickLeftover.lettersLeft(in: "I saw the report ", after: pick))
        XCTAssertNil(PickLeftover.lettersLeft(in: "I saw the report an", after: pick, followedBy: "an"))
    }

    func test_lettersLeft_isNil_whenTheAppIsStillOnItsWay() {
        // #given a leftover whose tail is only partly shown
        // #then the count waits for the next read
        XCTAssertNil(PickLeftover.lettersLeft(in: "I saw the rreport a", after: pick, followedBy: "an"))
    }

    func test_lettersLeft_countsTheLeftover_withATail() {
        // #given two letters left and a tail of two
        // #then the count is two
        XCTAssertEqual(PickLeftover.lettersLeft(in: "I saw the rereport an", after: pick, followedBy: "an"), 2)
    }

    func test_lettersLeft_isNil_forOtherText() {
        // #given text the edit did not leave
        // #then there is no count
        XCTAssertNil(PickLeftover.lettersLeft(in: "Something else entirely", after: pick))
    }

    // MARK: backspaces

    func test_backspaces_countsTheLeftoverAndTheWord() {
        // #given one letter left in front of `report ` (seven characters)
        // #then eight Backspaces clear the way
        XCTAssertEqual(PickLeftover.backspaces(removing: 1, of: pick), 8)
        XCTAssertEqual(PickLeftover.backspaces(removing: 3, of: pick), 10)
    }

    func test_backspaces_includesTheTail() {
        // #given a tail of two letters after the word
        // #then two more Backspaces take it out too
        XCTAssertEqual(PickLeftover.backspaces(removing: 1, of: pick, followedBy: "an"), 10)
        XCTAssertEqual(PickLeftover.backspaces(removing: 2, of: pick, followedBy: "and so"), 15)
    }

    func test_backspaces_countsAnEmojiInTheTailAsOneKey() {
        // #given a tail of a letter and an emoji
        // #then the emoji is one key although it is two UTF-16 units
        XCTAssertEqual(PickLeftover.backspaces(removing: 1, of: pick, followedBy: "a\u{1F600}"), 10)
    }

    func test_backspaces_countsAFixLeftover() {
        // #given one character left in front of `the `
        // #then five Backspaces clear it
        XCTAssertEqual(PickLeftover.backspaces(removing: 1, of: fix), 5)
    }

    func test_backspaces_isNil_forADecomposedAccentInTheLeftover() {
        // #given a replaced first letter that is `e` plus a combining accent
        let accented = PickLeftover.Pick(stem: "at ", prefix: "e\u{301}c", typed: "ecole ")

        // #then the key count depends on the app, so nothing is repaired
        XCTAssertNil(PickLeftover.backspaces(removing: 1, of: accented))
        XCTAssertNil(PickLeftover.backspaces(removing: 2, of: accented))
    }

    func test_backspaces_isNil_forADecomposedAccentInTheTail() {
        // #given a tail with a decomposed accent
        // #then the count is unknown
        XCTAssertNil(PickLeftover.backspaces(removing: 1, of: pick, followedBy: "e\u{301}"))
    }

    func test_longestTail_isTwentyFour() {
        // #given the limit on how much typing is allowed after an edit
        // #then it is 24 characters
        XCTAssertEqual(PickLeftover.longestTail, 24)
    }
}
