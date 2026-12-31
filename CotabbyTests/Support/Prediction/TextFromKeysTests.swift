import XCTest
@testable import Cotabby

/// Locks down how a read of the field is placed against the keys typed since the last read: the
/// text now, an earlier state of it (a host that is behind), or other text.
final class TextFromKeysTests: XCTestCase {
    /// `line` sent with Return, then `next` typed, which the keys take to stand in an emptied box.
    private func keysAfterSending(_ line: String, typing next: String) -> TextFromKeys {
        var keys = TextFromKeys()
        keys.settle(on: line)
        keys.apply { _ in "" }
        for letter in next { keys.apply { $0 + String(letter) } }
        return keys
    }

    func test_afterSending_aReadWithoutTheFirstLetters_isTheText_andTheLaterKeysGoOnFromIt() {
        // #given a chat app that was still emptying its box when `yes` was typed, and lost it
        var keys = keysAfterSending("see you tomorrow ", typing: "yes adn i will")

        // #when a read shows the rest, one letter behind the keys
        XCTAssertTrue(keys.loseTheStart(shownIn: " adn i wil"))

        // #then the text is what the field will hold, and the read is one the keys passed through
        XCTAssertEqual(keys.text, " adn i will")
        XCTAssertTrue(keys.isEarlierState(" adn i wil"))
    }

    func test_afterSending_aReadThatIsOnlyLate_losesNothing() {
        // #given the next message typed at once, starting as the sent one ends
        var keys = keysAfterSending("ok yes", typing: "yes ok yes")

        // #then neither the start of the new message, nor the sent line still shown, is a loss
        for read in ["", "yes", "yes ok", "ok yes", "es"] { XCTAssertFalse(keys.loseTheStart(shownIn: read), read) }
        XCTAssertEqual(keys.text, "yes ok yes")
    }

    func test_afterSendingALineNobodyKnew_twoReadsWithoutTheFirstLetters_areTheText() {
        // #given Return in a box whose text was not known, and `yes` lost while it was emptied
        var keys = TextFromKeys()
        keys.settle(on: nil)
        keys.noteReturnIntoTheUnknown()
        for letter in "yes adn i will" { keys.apply { $0 + String(letter) } }

        // #then one read could be the old line, and the next, grown by what was typed, is not
        XCTAssertFalse(keys.loseTheStart(shownIn: " adn i"))
        _ = keys.catchUp(with: " adn i")
        XCTAssertTrue(keys.loseTheStart(shownIn: " adn i wi"))
        XCTAssertEqual(keys.text, " adn i will")
    }

    func test_withNothingSent_aReadThatIsTheEndOfTheText_losesNothing() {
        // #given a line typed on from what the field held, not from an emptied box
        var keys = TextFromKeys()
        keys.settle(on: "we can ")
        for letter in "talk" { keys.apply { $0 + String(letter) } }

        // #then the end of it alone says nothing
        XCTAssertFalse(keys.loseTheStart(shownIn: "can talk"))
        XCTAssertEqual(keys.text, "we can talk")
    }

    func test_aDeleteThatTellsNothing_keepsTheTextBeforeItAsAStateToWaitOut() {
        // #given a line typed a key at a time, and Command+Delete, whose effect the keys cannot tell
        var keys = TextFromKeys()
        keys.settle(on: "I can'")
        keys.apply { $0 + "t" }
        keys.apply(keepingStatesWhenUnknown: true) { _ in nil }

        // #then the line as it was, and the state before it, may still be shown by a late app,
        // and a line the keys never passed through is not one of them
        XCTAssertNil(keys.text)
        XCTAssertTrue(keys.isShortOfTheKeys("I can't"))
        XCTAssertTrue(keys.isShortOfTheKeys("I can'"))
        XCTAssertFalse(keys.isShortOfTheKeys(""))
        XCTAssertFalse(keys.isEarlierState("I can't"), "with no text known, nothing is an earlier state of it")
    }

    func test_aDeleteThatTellsNothing_thenTheSameLettersRetyped_aReadShowingThemIsBelieved() {
        // #given `ok` typed from an empty line, then Command+Delete, then `o` again
        var keys = TextFromKeys()
        keys.settle(on: "")
        keys.apply { $0 + "o" }
        keys.apply { $0 + "k" }
        keys.apply(keepingStatesWhenUnknown: true) { _ in nil }
        XCTAssertFalse(keys.isShortOfTheKeys(""), "the empty line is what the shortcut leaves")
        keys.apply { $0 + "o" }

        // #then a read that shows it is the app caught up, though the line held `o` before too
        XCTAssertFalse(keys.isShortOfTheKeys("o"))
        XCTAssertTrue(keys.isShortOfTheKeys("ok"), "the old line does not end with the letter typed since")
    }

    func test_afterAHeldDelete_aReadWithANoBreakSpaceOrACapital_isStillShortOfTheKeys() {
        // #given a held Delete that left `hello `, in an app that shows the space its own way
        var keys = TextFromKeys()
        keys.settle(on: "hello world")
        for _ in 0..<5 { keys.apply { String($0.dropLast()) } }
        keys.settleAfterAHeldKey()

        // #then a read from the middle of the Deletes is turned away however the app spells it
        XCTAssertTrue(keys.isShortOfTheKeys("hello\u{00A0}wor"))
        XCTAssertTrue(keys.isShortOfTheKeys("Hello wor"))
    }

    func test_heldDelete_withTheTextAlreadyUnknown_keepsWhatWasKnownOfIt() {
        // #given a click (the text is unknown) and a Delete held from there
        var keys = TextFromKeys()
        keys.settle(on: nil)
        keys.apply { String($0.dropLast()) }
        keys.settleAfterAHeldKey()

        // #then a read still waits for the pause: how many Deletes it shows cannot be told
        XCTAssertTrue(keys.isShortOfTheKeys("hello wor"))
    }

    func test_afterAHeldDelete_aReadThatStillHoldsSomeOfTheDeletedText_isShortOfTheKeys() {
        // #given a line with five Delete repeats applied, and the key let go
        var keys = TextFromKeys()
        keys.settle(on: "hello world")
        for _ in 0..<5 { keys.apply { String($0.dropLast()) } }
        keys.settleAfterAHeldKey()

        // #then an app that has shown only some of the Deletes is behind, and one that caught
        // up, or deleted more than was counted, is believed
        XCTAssertTrue(keys.isShortOfTheKeys("hello wor"))
        XCTAssertFalse(keys.isShortOfTheKeys("hello "))
        XCTAssertFalse(keys.isShortOfTheKeys("hel"))
    }

    func test_afterAHeldDelete_aReadIsBelievedAgain_onceTheFieldHasBeenSettledOn() {
        // #given a held Delete let go, and a field that never showed the text the repeats added up to
        var keys = TextFromKeys()
        keys.settle(on: "hello world")
        for _ in 0..<5 { keys.apply { String($0.dropLast()) } }
        keys.settleAfterAHeldKey()

        // #when the guess is dropped (the field has been quiet long enough)
        keys.settle(on: nil)

        // #then the same read is no longer turned away
        XCTAssertFalse(keys.isShortOfTheKeys("hello wor"))
    }

    func test_aReadOfTheTextNow_thatTheTextHasBeenAtBefore_keepsTheStatesAfterThatVisit() {
        // #given `ab`, then c, Delete, c, typed before the app showed any of them
        var keys = TextFromKeys()
        keys.settle(on: "ab")
        keys.apply { $0 + "c" }
        keys.apply { String($0.dropLast()) }
        keys.apply { $0 + "c" }

        // #when the app shows the first c, which is also the text now
        keys.settle(on: "abc")

        // #then the Delete it has still to show is a state to wait out, however often the app is
        // read before it moves on
        XCTAssertTrue(keys.isEarlierState("ab"))
        keys.settle(on: "abc")
        XCTAssertTrue(keys.isEarlierState("ab"))

        // #and once it shows a text that was not there before, nothing is left to wait for
        keys.apply { $0 + "d" }
        keys.settle(on: "abcd")
        XCTAssertFalse(keys.isEarlierState("ab"))
    }

    func test_appThatCapitalizes_itsOldStatesAreKnownForWhatTheyAre() {
        // #given `al` typed and replaced by a pick, in an app that shows it as `Al`
        var keys = TextFromKeys()
        keys.settle(on: "")
        for letter in "al" { keys.apply { $0 + String(letter) } }
        keys.jump(to: "Always ", through: ["a", "", "A", "Al", "Alw", "Alwa", "Alway", "Always"])

        // #then the read from before the pick is no news for its capital
        XCTAssertTrue(keys.isEarlierState("AL"))

        // #and the text now with another capital is news, not the past
        XCTAssertFalse(keys.isEarlierState("always "))
    }

    func test_appThatCapitalizes_theLineFromBeforeATab_isNoNews() {
        // #given `to` typed, shown as `To`, and a Tab that may have gone anywhere
        var keys = TextFromKeys()
        keys.settle(on: "")
        for letter in "to" { keys.apply { $0 + String(letter) } }
        keys.apply { _ in nil }

        // #then
        XCTAssertTrue(keys.isFromBeforeTheUnknown("To"))
        XCTAssertFalse(keys.isFromBeforeTheUnknown("To\t"))
    }

    func test_heldDelete_intoLettersTypedSinceAClick_leavesThemAGuess() {
        // #given a click, `friend` typed, and Delete held over it: three repeats sent, two acted on
        var keys = TextFromKeys()
        keys.settle(on: nil)
        for letter in "friend" { keys.apply { $0 + String(letter) } }
        for _ in 0..<3 { keys.apply { String($0.dropLast()) } }
        keys.settleAfterAHeldKey()

        // #then a read that ends like the guess is no better than one that does not
        XCTAssertTrue(keys.isShortOfTheKeys("my fri"))
        XCTAssertTrue(keys.isShortOfTheKeys("my frie"))
    }

    func test_slipPutRightInsideABurst_isStillToBeShown_whenTwoReadsTellTheText() {
        // #given a click, and `dons`, Delete, `t` typed into an app that is behind
        var keys = TextFromKeys()
        keys.settle(on: nil)
        for letter in "dons" { keys.apply { $0 + String(letter) } }
        keys.apply { String($0.dropLast()) }
        keys.apply { $0 + "t" }

        // #when two reads grow by the first letters and tell the text
        XCTAssertFalse(keys.catchUp(with: "I d"))
        XCTAssertTrue(keys.catchUp(with: "I do"))

        // #then the slip, which the app shows on its way there, is no news
        XCTAssertEqual(keys.text, "I dont")
        XCTAssertTrue(keys.isEarlierState("I dons"))
    }

    func test_twoReadsGrownByTheKeys_theNewestShowingEveryKey_tellTheText() {
        // #given everything deleted, and the first letter of a new message typed
        var keys = TextFromKeys()
        keys.settle(on: nil)
        keys.deleteIntoTheUnknown()
        keys.apply { $0 + "C" }

        // #when a read from before the letter, then one that grew by it
        XCTAssertFalse(keys.catchUp(with: ""))
        let caughtUp = keys.catchUp(with: "C")

        // #then the text is known, without waiting for a pass over the field that a writer this
        // fast never leaves time for
        XCTAssertTrue(caughtUp)
        XCTAssertEqual(keys.text, "C")
    }

    func test_twoReadsGrownByTheKeys_newestShowingEveryKey_moreThanOnePointFitting_tellNothing() {
        // #given a text that ends in `a`, made unknown, and `aa` typed
        var keys = TextFromKeys()
        keys.settle(on: nil)
        keys.apply { $0 + "a" }
        keys.apply { $0 + "a" }

        // #when the reads grow by one `a`, which can be either key
        XCTAssertFalse(keys.catchUp(with: "ha"))
        let caughtUp = keys.catchUp(with: "haa")

        // #then
        XCTAssertFalse(caughtUp)
    }

    func test_lineMarkTheAppTookAway_twoReadsGrownByTheKeysStillTellTheText() {
        // #given everything deleted, and `> the` typed into a chat box that draws `> ` as a
        // quote and takes the `>` out, so no read will ever end with every key typed
        var keys = TextFromKeys()
        keys.settle(on: nil)
        for character in "> th" { keys.apply { $0 + String(character) } }

        // #when two reads grow by the keys typed between them
        XCTAssertFalse(keys.catchUp(with: " t"))
        let caughtUp = keys.catchUp(with: " th")

        // #then the text is known from them, with the `>` gone
        XCTAssertTrue(caughtUp)
        XCTAssertEqual(keys.text, " th")
    }

    func test_lineMarkTheAppTookAway_readStillBehind_keepsTheKeysStillToShow() {
        // #given the same quote, with one more key typed than the second read shows
        var keys = TextFromKeys()
        keys.settle(on: nil)
        for character in "> the" { keys.apply { $0 + String(character) } }

        // #when the reads grow by the keys typed between them, one key behind
        XCTAssertFalse(keys.catchUp(with: " t"))
        _ = keys.catchUp(with: " th")

        // #then the key still to come is kept
        XCTAssertEqual(keys.text, " the")
    }

    func test_twoReadsThatDoNotGrowByTheKeys_tellNothing() {
        // #given `> th` typed with the text unknown
        var keys = TextFromKeys()
        keys.settle(on: nil)
        for character in "> th" { keys.apply { $0 + String(character) } }

        // #when the second read grew by something nobody typed
        XCTAssertFalse(keys.catchUp(with: " t"))
        let caughtUp = keys.catchUp(with: " tx")

        // #then the text stays unknown
        XCTAssertFalse(caughtUp)
    }

    func test_slipPutRightBeforeTheFieldWentAway_isStillToBeShown() {
        // #given the same slip put right, and the field gone for a moment right after
        var keys = TextFromKeys()
        keys.settle(on: "I ")
        for letter in "dons" { keys.apply { $0 + String(letter) } }
        keys.apply { String($0.dropLast()) }
        keys.apply { $0 + "t" }
        keys.loseTheField()

        // #when two reads of the new box tell the text
        XCTAssertFalse(keys.catchUp(with: "I d"))
        XCTAssertTrue(keys.catchUp(with: "I do"))

        // #then
        XCTAssertTrue(keys.isEarlierState("I dons"))
    }

    func test_aReadOfTheTextNow_thatIsNew_forgetsEveryState() {
        // #given a word typed a letter at a time
        var keys = TextFromKeys()
        keys.settle(on: "I w")
        keys.apply { $0 + "a" }
        keys.apply { $0 + "n" }

        // #when the app shows it
        keys.settle(on: "I wan")

        // #then no earlier state is waited for
        XCTAssertFalse(keys.isEarlierState("I wa"))
        XCTAssertFalse(keys.isEarlierState("I w"))
    }

    func test_aKeyThatTellsNothing_otherThanADelete_forgetsTheStatesAsBefore() {
        // #given a line and an arrow key, which leaves the text as it is
        var keys = TextFromKeys()
        keys.settle(on: "I can't")
        keys.apply { _ in nil }

        // #then a read of that same line is not a state to wait out: it is the text
        XCTAssertFalse(keys.isEarlierState("I can't"))
    }

    private func typed(_ added: String, after read: String) -> TextFromKeys {
        var keys = TextFromKeys()
        keys.settle(on: read)
        for character in added { keys.apply { $0 + String(character) } }
        return keys
    }

    private func typedWithTheTextUnknown(_ added: String) -> TextFromKeys {
        var keys = TextFromKeys()
        keys.settle(on: nil)
        for character in added { keys.apply { $0 + String(character) } }
        return keys
    }

    func test_textUnknown_aReadWithoutTheLastKeys_isShortOfThem() {
        // #given a click, and then `too` typed before any read
        let keys = typedWithTheTextUnknown("too")

        // #then a host that has published two of the three letters is behind, and the read
        // that ends with all three is the one to believe
        XCTAssertTrue(keys.isShortOfTheKeys("I want to"))
        XCTAssertTrue(keys.isShortOfTheKeys("I want "))
        XCTAssertFalse(keys.isShortOfTheKeys("I want too"))
    }

    func test_textUnknown_withNothingTypedSince_anyReadIsBelieved() {
        XCTAssertFalse(typedWithTheTextUnknown("").isShortOfTheKeys("I want to"))
    }

    func test_textKnown_noReadIsShortOfTheKeys() {
        XCTAssertFalse(typed("o", after: "I want to").isShortOfTheKeys("I want to"))
    }

    func test_textUnknown_aHostThatCapitalizesOrCurlsAQuote_hasStillCaughtUp() {
        XCTAssertFalse(typedWithTheTextUnknown("hi").isShortOfTheKeys("Hi"))
        XCTAssertFalse(typedWithTheTextUnknown("don't ").isShortOfTheKeys("don\u{2019}t\u{00A0}"))
    }

    func test_textUnknown_deleteTakesBackATypedLetter_andOneMoreReachesIntoTheUnknown() {
        // #given two letters and one Delete
        var keys = typedWithTheTextUnknown("to")
        keys.apply { String($0.dropLast()) }

        // #then one letter is still expected of a read
        XCTAssertTrue(keys.isShortOfTheKeys("I want "))
        XCTAssertFalse(keys.isShortOfTheKeys("I want t"))

        // #when two more Deletes go past the typed letter into text nobody knows
        keys.apply { String($0.dropLast()) }
        keys.apply { String($0.dropLast()) }

        // #then no read can be told from one that shows only some of the Deletes
        XCTAssertTrue(keys.isShortOfTheKeys("I wan"))

        // #when a letter is typed, and a read ends with it
        keys.apply { $0 + "d" }

        // #then that read has caught up
        XCTAssertTrue(keys.isShortOfTheKeys("I wan"))
        XCTAssertFalse(keys.isShortOfTheKeys("I wad"))
    }

    func test_textUnknown_longBurst_twoReadsAKeyApart_stillTellTheText() {
        // #given a click, then a long run of typing in an app that shows each key two keys late
        let burst = "the quarterly numbers look better than expected so far"
        var keys = typedWithTheTextUnknown(burst)
        XCTAssertFalse(keys.catchUp(with: "Notes: " + burst.dropLast(2)))

        // #when one more key is typed and the next read shows one more of them
        keys.apply { $0 + "!" }
        let caughtUp = keys.catchUp(with: "Notes: " + burst.dropLast(1))

        // #then the text is known again, as it is in a short burst: past 32 keys every key
        // used to throw the first read away, and the strip stayed down until a pause
        XCTAssertTrue(caughtUp)
        XCTAssertEqual(keys.text, "Notes: " + burst + "!")
    }

    func test_textUnknown_twoReadsThatGrowByTheKeys_tellTheText() {
        // #given a click, and `too ` typed before the host has shown any of it
        var keys = typedWithTheTextUnknown("too ")
        XCTAssertFalse(keys.catchUp(with: "I want "))

        // #when the host has published two of the four keys
        XCTAssertTrue(keys.catchUp(with: "I want to"))

        // #then the text is that read and the keys it does not show yet, and the reads on
        // the way there are a host that is behind
        XCTAssertEqual(keys.text, "I want too ")
        XCTAssertTrue(keys.isEarlierState("I want to"))
        XCTAssertTrue(keys.isEarlierState("I want too"))
        XCTAssertTrue(keys.holds("I want too "))
    }

    func test_textUnknown_oneReadAlone_tellsNothing() {
        // #given a field that ended in `to` before the click, and `tomorrow` typed after it
        var keys = typedWithTheTextUnknown("tomorrow")

        // #then a read ending in `to` shows none of the keys, however much it looks like two
        XCTAssertFalse(keys.catchUp(with: "I want to"))
        XCTAssertNil(keys.text)
    }

    func test_textUnknown_theFieldEndedWithTheFirstTypedLetters_theSecondReadPlacesThemRight() {
        // #given the same field, read once with none of `tomorrow` shown
        var keys = typedWithTheTextUnknown("tomorrow")
        XCTAssertFalse(keys.catchUp(with: "I want to"))

        // #when the host shows the first three keys
        XCTAssertTrue(keys.catchUp(with: "I want totom"))

        // #then the letters that were there before the click are not taken for typed ones
        XCTAssertEqual(keys.text, "I want totomorrow")
    }

    func test_textUnknown_aReadThatShowsEveryKey_isTakenForAllOfThem() {
        // #given `haha` typed after a click, whose start is also its end
        var keys = typedWithTheTextUnknown("haha")
        XCTAssertFalse(keys.catchUp(with: "x "))

        // #when a read shows all four keys
        _ = keys.catchUp(with: "x haha")

        // #then it is not taken for one that shows two, with two still to come
        XCTAssertEqual(keys.text, "x haha")
    }

    func test_textUnknown_aSecondReadThatFitsTwoPlaces_tellsNothing() {
        // #given a field that ends in `a`, and `aaa` typed after a click
        var keys = typedWithTheTextUnknown("aaa")
        XCTAssertFalse(keys.catchUp(with: "banana"))

        // #then one more `a` is the first key or the second, and is not built on
        XCTAssertFalse(keys.catchUp(with: "bananaa"))
        XCTAssertNil(keys.text)
    }

    func test_textUnknown_aSecondReadOfOtherText_tellsNothing() {
        // #given a read from before the caret moved, and `too` typed
        var keys = typedWithTheTextUnknown("too")
        XCTAssertFalse(keys.catchUp(with: "somewhere else"))

        // #then a read that is not that one grown by the keys is not built on
        XCTAssertFalse(keys.catchUp(with: "I want to"))
        XCTAssertNil(keys.text)
    }

    func test_textUnknown_aDeleteBetweenTheReads_startsTheMeasureOver() {
        // #given a read, then a typed letter taken back and another typed
        var keys = typedWithTheTextUnknown("to")
        XCTAssertFalse(keys.catchUp(with: "I want "))
        keys.apply { String($0.dropLast()) }
        keys.apply { $0 + "a" }

        // #then the next read is not measured against the one from before the Delete
        XCTAssertFalse(keys.catchUp(with: "I want t"))
        XCTAssertNil(keys.text)
    }

    func test_textUnknown_aHostThatCapitalizesTheFirstTypedLetter_isStillMeasured() {
        // #given `hi there` typed into an empty field the host capitalizes
        var keys = typedWithTheTextUnknown("hi there")
        XCTAssertFalse(keys.catchUp(with: ""))

        // #when the host shows `Hi`
        XCTAssertTrue(keys.catchUp(with: "Hi"))

        // #then the text is the host's own letters and the keys after them
        XCTAssertEqual(keys.text, "Hi there")
    }

    func test_textKnown_catchUpChangesNothing() {
        var keys = typed("too", after: "I want ")

        XCTAssertFalse(keys.catchUp(with: "I want to"))
        XCTAssertEqual(keys.text, "I want too")
    }

    func test_textUnknown_aKeyWhoseEffectIsNotKnown_startsOver() {
        var keys = typedWithTheTextUnknown("to")
        keys.apply { _ in nil }

        XCTAssertFalse(keys.isShortOfTheKeys("anything"))
    }

    func test_everyKeyIsApplied() {
        // #given a read and five keys
        let keys = typed("want ", after: "I ")

        // #then the text is the read with all five
        XCTAssertEqual(keys.text, "I want ")
        XCTAssertTrue(keys.holds("I want "))
    }

    func test_statesOnTheWay_areEarlierStates() {
        // #given a burst the host publishes one key at a time
        let keys = typed("want ", after: "I ")

        // #then each state before the last is one the field may still show
        for state in ["I ", "I w", "I wa", "I wan", "I want"] {
            XCTAssertTrue(keys.isEarlierState(state), state)
        }
    }

    func test_fieldThatShowsTheNextKeyAlready_isAhead() {
        // #given `we` typed, and a host that was told about the space before this model was
        let keys = typed("we", after: "")

        // #then the field with the space is one key ahead
        XCTAssertEqual(keys.isAhead("we ", by: " "), true)
    }

    func test_fieldThatDoesNotShowTheNextKeyYet_isNotAhead() {
        let keys = typed("we", after: "")

        XCTAssertEqual(keys.isAhead("we", by: " "), false)
    }

    func test_doubledLetter_aFieldOneKeyBehind_isNotAhead() {
        // #given `al` typed and a second `l` on its way: the field still reads `al`
        let keys = typed("l", after: "a")

        // #then that is the field before the key, although it ends with the key's letter
        XCTAssertEqual(keys.isAhead("al", by: "l"), false)
    }

    func test_whenTheTextIsNotKnown_aheadIsNotKnownEither() {
        // #given a key whose effect the key alone does not tell
        var keys = typed("we", after: "")
        keys.apply { _ in nil }

        XCTAssertNil(keys.isAhead("we ", by: " "))
    }

    func test_readWithTheCaretFromBeforeTheLastKeys_isNotACaretInsideAWord() {
        // #given `re` typed after `the `, and a read with the caret from before the `e`
        let keys = typed("re", after: "the ")

        // #then the `e` after that caret is the key just typed
        XCTAssertTrue(keys.isCaretBehindItsText(before: "the r", after: "e"))
    }

    func test_readThatIsBehindTheKeys_withACaretFromEvenEarlier_isNotACaretInsideAWord() {
        // #given `rep` typed, and a host that has shown `re` so far
        let keys = typed("rep", after: "the ")

        // #then a read of `re` with the caret from before both letters is a read taken while
        // keys were landing, like one that shows all three
        XCTAssertTrue(keys.isCaretBehindItsText(before: "the ", after: "re"))
        XCTAssertTrue(keys.isCaretBehindItsText(before: "the r", after: "e"))
    }

    func test_letterDeletedInFrontOfTheSameLetter_leavesARealCaretInsideAWord() {
        // #given `wro` typed in front of `old`, and the `o` deleted again
        var keys = typed("wro", after: "Please ")
        keys.apply { String($0.dropLast()) }

        // #then `wr` followed by `old` is the field as it stands: the state `wro` came before
        // the one the caret is in, not after it
        XCTAssertFalse(keys.isCaretBehindItsText(before: "Please wr", after: "old"))
    }

    func test_keyBeingHeardNow_countsAsTyped() {
        // #given `g` typed; the field shows the next letter before its key is heard
        let keys = typed("g", after: "to ")

        // #then judged with that key, the letter is the key's own; without it, text after the caret
        XCTAssertTrue(keys.isCaretBehindItsText(before: "to g", after: "e", textNow: "to ge"))
        XCTAssertFalse(keys.isCaretBehindItsText(before: "to g", after: "e"))
    }

    func test_caretReallyInsideAWord_staysOne() {
        // #given the same keys, and a caret with other letters after it
        let keys = typed("re", after: "the ")

        XCTAssertFalse(keys.isCaretBehindItsText(before: "the re", after: "port"))
        XCTAssertFalse(keys.isCaretBehindItsText(before: "the r", after: "x"))
    }

    func test_nothingAfterTheCaret_isNoSuchRead() {
        let keys = typed("re", after: "the ")

        XCTAssertFalse(keys.isCaretBehindItsText(before: "the r", after: ""))
    }

    func test_theTextNow_isNotAnEarlierState() {
        let keys = typed("want ", after: "I ")

        XCTAssertFalse(keys.isEarlierState("I want "))
    }

    func test_textTheKeysNeverLeft_isNotAnEarlierState() {
        // #given the same burst
        let keys = typed("want ", after: "I ")

        // #then other text is not "behind", whether it differs inside, is shorter than the read
        // the keys started from, or is longer than what they typed
        XCTAssertFalse(keys.isEarlierState("I went"))
        XCTAssertFalse(keys.isEarlierState(""))
        XCTAssertFalse(keys.isEarlierState("I"))
        XCTAssertFalse(keys.isEarlierState("I want to"))
    }

    func test_deletedLetters_areStillShownByAHostThatIsBehind() {
        // #given two letters deleted since the read
        var keys = TextFromKeys()
        keys.settle(on: "I want to go")
        keys.apply { String($0.dropLast()) }
        keys.apply { String($0.dropLast()) }

        // #then the text with them is an earlier state, and the text now is not
        XCTAssertEqual(keys.text, "I want to ")
        XCTAssertTrue(keys.isEarlierState("I want to go"))
        XCTAssertTrue(keys.isEarlierState("I want to g"))
        XCTAssertFalse(keys.isEarlierState("I want to "))
    }

    func test_typedThenDeleted_theTextNowWinsOverTheSameEarlierState() {
        // #given a letter typed and deleted again: the text now equals a state it passed through
        var keys = TextFromKeys()
        keys.settle(on: "I want")
        keys.apply { $0 + "x" }
        keys.apply { String($0.dropLast()) }

        // #then a field that reads it is up to date, not behind
        XCTAssertTrue(keys.holds("I want"))
        XCTAssertFalse(keys.isEarlierState("I want"))
        XCTAssertTrue(keys.isEarlierState("I wantx"))
    }

    func test_aKeyWithAnUnknownEffect_endsWhatIsKnown() {
        // #given a burst, then a key whose effect the key does not tell
        var keys = typed("want", after: "I ")
        keys.apply { _ in nil }

        // #then nothing is known: no text, and no read is "behind"
        XCTAssertNil(keys.text)
        XCTAssertFalse(keys.isEarlierState("I wa"))
        XCTAssertFalse(keys.holds("I want"))

        // #when further keys follow before a read
        keys.apply { $0 + "x" }

        // #then still nothing is known
        XCTAssertNil(keys.text)
    }

    func test_aRead_forgetsTheStatesBeforeIt() {
        // #given a burst and then a read of the field
        var keys = typed("want", after: "I ")
        keys.settle(on: "I want")

        // #then states from before the read are no longer "behind": a field that shows one now
        // was changed by something else
        XCTAssertFalse(keys.isEarlierState("I wa"))
    }

    func test_aPick_remembersTheStatesItsOwnKeysPassThrough() {
        // #given `rep` typed and `report ` picked: three letters go, seven characters come
        var keys = typed("rep", after: "the ")
        keys.jump(to: "the report ", through: ["the re", "the r", "the ", "the r", "the re", "the rep", "the repo", "the repor", "the report"])

        // #then the field on its way there is behind, and the end is the text now
        XCTAssertTrue(keys.isEarlierState("the rep"))
        XCTAssertTrue(keys.isEarlierState("the "))
        XCTAssertTrue(keys.isEarlierState("the repor"))
        XCTAssertTrue(keys.holds("the report "))
    }

    // MARK: - Return that added a line

    func test_aReadShowingTheNewLineUnderTheOldOne_isPlacedAmongTheKeys() {
        // #given a line typed after Return, followed as if the field had been emptied
        var keys = typed("untill", after: "")

        // #when a read shows the whole note, one key behind
        XCTAssertTrue(keys.placeNewLine(in: "First line.\nuntil", below: "First line."))

        // #then the keys hold the note with every letter, and that read is only behind
        XCTAssertEqual(keys.text, "First line.\nuntill")
        XCTAssertTrue(keys.isEarlierState("First line.\nuntil"))
        XCTAssertFalse(keys.isEarlierState("First line.\nunt"), "a state from before that read is not one to wait out")
    }

    func test_aReadTwoKeysBehind_leavesTheStatesStillToCome() {
        // #given a word typed on the new line
        var keys = typed("report", after: "")

        // #when the read has four of its letters
        XCTAssertTrue(keys.placeNewLine(in: "ok\nrepo", below: "ok"))

        // #then the one between is a state the app has still to show
        XCTAssertTrue(keys.isEarlierState("ok\nrepor"))
        XCTAssertTrue(keys.holds("ok\nreport"))
    }

    func test_aReadOfTheEmptyNewLine_isBehindTheFirstLetter() {
        // #given the first character of a new line
        var keys = typed("-", after: "")

        // #when the app shows the line break and not yet the character
        XCTAssertTrue(keys.placeNewLine(in: "ok\n", below: "ok"))

        // #then that read is waited out, not taken for the text
        XCTAssertEqual(keys.text, "ok\n-")
        XCTAssertTrue(keys.isEarlierState("ok\n"))
    }

    func test_aListMarkerTheAppPutThere_staysInTheText() {
        // #given an editor that goes on with the list by itself
        var keys = typed("milk", after: "")

        // #when the read shows its marker in front of the typed letters
        XCTAssertTrue(keys.placeNewLine(in: "- eggs\n- mil", below: "- eggs"))

        // #then
        XCTAssertEqual(keys.text, "- eggs\n- milk")
    }

    func test_aMarkerTheWriterTyped_isNotCountedTwice() {
        // #given a writer who types the marker
        var keys = typed("- milk", after: "")

        // #when
        XCTAssertTrue(keys.placeNewLine(in: "- eggs\n- milk", below: "- eggs"))

        // #then
        XCTAssertEqual(keys.text, "- eggs\n- milk")
    }

    func test_aReadThatIsNotTheOldLineAndANewOne_isNotPlaced() {
        // #given a line typed after Return
        var keys = typed("then", after: "")

        // #then the emptied field, another text and the line going on are not taken for it
        XCTAssertFalse(keys.placeNewLine(in: "the", below: "See you"))
        XCTAssertFalse(keys.placeNewLine(in: "Something else\nthe", below: "See you"))
        XCTAssertFalse(keys.placeNewLine(in: "See you the", below: "See you"))
        XCTAssertEqual(keys.text, "then")
    }

    func test_inALongDocument_textsAreComparedByTheirEnds() {
        // #given a document longer than the part compared, read through a window that slid by one
        // character when a key was typed
        let body = String(repeating: "word ", count: 100)
        let keys = typed("x", after: body)

        // #then the reading with its first character pushed out still holds the text
        XCTAssertTrue(keys.holds(String(body.dropFirst()) + "x"))
        XCTAssertTrue(keys.isEarlierState(String(body.dropFirst())))
    }

    func test_onlySoManyStatesAreKept() {
        // #given more keys than states are kept for
        let count = TextFromKeys.mostEarlierStates + 10
        let text = String((0..<count).map { "\($0) " }.joined().prefix(count))
        let keys = typed(text, after: "b")

        // #then the oldest are forgotten and the newest kept
        XCTAssertFalse(keys.isEarlierState("b"))
        XCTAssertTrue(keys.isEarlierState("b" + text.dropLast()))
    }

    func test_theFieldGoneForAMoment_aReadFromBeforeTheLastKeys_isStillShortOfThem() {
        // #given a word typed, and the app redrawing its box right after
        var keys = typed("tomm", after: "see you ")
        keys.loseTheField()

        // #then the new box is believed once it shows every letter typed, not before
        XCTAssertTrue(keys.isShortOfTheKeys("see you to"))
        XCTAssertFalse(keys.isShortOfTheKeys("see you tomm"))
    }

    func test_theFieldGoneForAMoment_withNothingTyped_isBelievedAsItIsRead() {
        // #given a field that was only read
        var keys = TextFromKeys()
        keys.settle(on: "see you ")
        keys.loseTheField()

        // #then the same text in the new box is the text
        XCTAssertFalse(keys.isShortOfTheKeys("see you "))
        XCTAssertFalse(keys.isFromBeforeTheUnknown("see you "))
    }

    func test_afterAnArrow_theLineFromBeforeIt_isNoNews() {
        // #given text typed, and then an arrow key, which leaves the caret nobody knows where
        var keys = typed("now", after: "right ")
        keys.apply { _ in nil }

        // #then a read of the line as it was can be from before the arrow, and any other cannot
        XCTAssertTrue(keys.isFromBeforeTheUnknown("right now"))
        XCTAssertTrue(keys.isFromBeforeTheUnknown("right no"))
        XCTAssertFalse(keys.isFromBeforeTheUnknown("righ"))
    }

    func test_unknownOnceMore_afterKeysTypedIntoTheUnknown_everyReadCanBeFromBefore() {
        // #given a click, a word typed before any read, and then a key that tells nothing (Return)
        var keys = typedWithTheTextUnknown("good")
        keys.apply { _ in nil }

        // #then a read from the middle of that word is not taken for where the caret is now
        XCTAssertTrue(keys.isFromBeforeTheUnknown("was. goo"))

        // #when the field was quiet long enough to be read
        keys.settle(on: "was. good\n")

        // #then nothing is left over for the next time
        keys.apply { _ in nil }
        XCTAssertFalse(keys.isFromBeforeTheUnknown("was. goo"))
    }

    func test_aDeleteInsideABurstIntoTheUnknown_leavesTheLongerTextToCome() {
        // #given a click, `slip ` typed, and the space deleted again
        var keys = typedWithTheTextUnknown("slip ")
        keys.apply { String($0.dropLast()) }

        // #when the app, a few keys behind, shows the word for the first time
        keys.settle(on: "a slip")

        // #then the text with the space is a state it has still to pass through, not news
        XCTAssertTrue(keys.isEarlierState("a slip "))
        XCTAssertTrue(keys.holds("a slip"))
    }

    func test_aTextThatEveryReadContradicts_isStartedAgainFromTheLettersTyped() {
        // #given keys that went on from an old line, because a frozen app still showed it after a click
        var keys = typed("adr", after: "the old line ")

        // #when the app shows another line, two letters of the three typed there
        keys.doubt(with: "house time, ad")

        // #then the wrong text is dropped, and that read is known to be a letter short
        XCTAssertNil(keys.text)
        XCTAssertTrue(keys.isShortOfTheKeys("house time, ad"))
        XCTAssertFalse(keys.isShortOfTheKeys("house time, adr"))
    }

    func test_aReadALetterBack_afterTheFieldWasGoneForAMoment_isNotTheText() {
        // #given a box that was no text field for one read, and shows the whole word again
        var keys = typed("beginin", after: "we have ")
        keys.loseTheField()
        keys.apply { $0 + "g" }
        keys.settle(on: "we have begining")

        // #when the next read tells the caret from before the last key
        keys.doubt(with: "we have beginin")

        // #then no edit is counted on it
        XCTAssertEqual(keys.text, "we have begining")
        XCTAssertTrue(keys.isEarlierState("we have beginin"))
    }

    func test_aReadALetterBack_afterTwoReadsToldTheText_isNotTheText() {
        // #given a line deleted with a shortcut, and two reads that show how far the app has got
        var keys = typed("old", after: "")
        keys.apply(keepingStatesWhenUnknown: true) { _ in nil }
        for letter in "under fr" { keys.apply { $0 + String(letter) } }
        XCTAssertFalse(keys.catchUp(with: "un"))
        XCTAssertTrue(keys.catchUp(with: "und"))

        // #when the next read tells the caret from before the last letter shown
        keys.doubt(with: "un")

        // #then
        XCTAssertEqual(keys.text, "under fr")
        XCTAssertTrue(keys.isEarlierState("un"))
    }

    func test_theAppTookAMarkOutOfTheLine_onlyTheLettersItShowsAreHeldAgainstLaterReads() {
        // #given `> quit me` typed into an app that draws the `> ` as a quote, and two reads that tell the text
        var keys = typed("old", after: "")
        keys.apply { _ in nil }
        for letter in "> quit me" { keys.apply { $0 + String(letter) } }
        XCTAssertFalse(keys.catchUp(with: "above\nqui"))
        XCTAssertTrue(keys.catchUp(with: "above\nquit"))
        XCTAssertEqual(keys.text, "above\nquit me")

        // #when the box is gone for one read
        keys.loseTheField()

        // #then the read with all the app will ever show has caught up
        XCTAssertFalse(keys.isShortOfTheKeys("above\nquit me"))
        XCTAssertTrue(keys.isShortOfTheKeys("above\nquit m"))
    }

    func test_aContradictingReadWithEveryLetterTyped_isTheText() {
        // #given
        var keys = typed("adr", after: "the old line ")

        // #when
        keys.doubt(with: "house time, adr")

        // #then
        XCTAssertEqual(keys.text, "house time, adr")
    }

    func test_aReadThatIsOnlyLateOrAhead_castsNoDoubt() {
        // #given
        var keys = typed("adr", after: "house time, ")

        // #when the app is a letter behind, has caught up, or shows a key not heard here yet
        for read in ["house time, ad", "house time, adr", "house time, adre"] { keys.doubt(with: read) }

        // #then the text stands
        XCTAssertEqual(keys.text, "house time, adr")
    }

    func test_deleteIntoTheUnknown_leavesNoReadToBelieveUntilThePause() {
        // #given Return, followed as an empty text, and then Delete
        var keys = typed("", after: "good")
        keys.settle(on: "")
        keys.deleteIntoTheUnknown()

        // #then the old line is not taken for the text: a second Delete may be on its way
        XCTAssertNil(keys.text)
        XCTAssertTrue(keys.isShortOfTheKeys("good"))
    }

    func test_letterAfterReturnIntoUnknownText_onlyCountsAtTheStartOfALine() {
        // #given text nobody knows (Delete was held down), Return, and an `i`
        var keys = TextFromKeys()
        keys.settle(on: nil)
        keys.noteReturnIntoTheUnknown()
        keys.apply { $0 + "i" }

        // #then the old line, on its way out, is not the new one for ending in an `i`
        XCTAssertTrue(keys.isShortOfTheKeys("a question, really fri"))

        // #and a box just emptied, a new line, and a list item the app began itself are
        XCTAssertFalse(keys.isShortOfTheKeys("i"))
        XCTAssertFalse(keys.isShortOfTheKeys("a question\ni"))
        XCTAssertFalse(keys.isShortOfTheKeys("- a question\n- i"))
    }

    func test_spaceAfterAnArrow_readOfTheOldLineEndingInASpace_isShortOfTheKeys() {
        // #given a line ending in a space, an arrow, and a Space
        var keys = TextFromKeys()
        keys.settle(on: "they should ")
        keys.apply { _ in nil }
        keys.apply { $0 + " " }

        // #then the old line is from before the Space, and one with more in it is not
        XCTAssertTrue(keys.isShortOfTheKeys("they should "))
        XCTAssertFalse(keys.isShortOfTheKeys("they should 👩‍👩‍👧‍👦 "))
    }

    func test_aLongRunOfOneMarkIntoUnknownText_waitsForTheNextOtherLetter() {
        // #given more dashes than are kept, typed after a click, in an app a few keys behind
        var keys = TextFromKeys()
        let dashes = String(repeating: "-", count: 140)
        for dash in dashes { keys.apply { $0 + String(dash) } }

        // #then a read of any number of them says nothing about how many have arrived
        XCTAssertTrue(keys.isShortOfTheKeys("notes" + dashes.dropLast(4)))
        XCTAssertTrue(keys.isShortOfTheKeys("notes" + dashes))

        // #when another letter follows, a read that ends with it has caught up
        keys.apply { $0 + "x" }
        XCTAssertFalse(keys.isShortOfTheKeys("notes" + dashes + "x"))
        XCTAssertTrue(keys.isShortOfTheKeys("notes" + dashes))
    }

    func test_aDividerOfDashesIntoUnknownText_isBelievedOnceItIsWhole() {
        // #given the forty dashes of a divider, typed after a click
        var keys = TextFromKeys()
        let dashes = String(repeating: "-", count: 40)
        for dash in dashes { keys.apply { $0 + String(dash) } }

        // #then every one of them is waited for, and nothing more
        XCTAssertTrue(keys.isShortOfTheKeys("notes\n" + dashes.dropLast(4)))
        XCTAssertFalse(keys.isShortOfTheKeys("notes\n" + dashes))
    }

    func test_aRunLongerThanWhatIsCompared_keepsTheCountOfTheKeys() {
        // #given 250 dashes typed into an empty field
        var keys = TextFromKeys()
        keys.settle(on: "")
        for _ in 0..<250 { keys.apply { $0 + "-" } }

        // #when the app, four keys behind, is read: its last characters are those of the text now
        keys.settle(on: String(repeating: "-", count: 246))

        // #then
        XCTAssertEqual(keys.text?.count, 250)
    }

    // MARK: - Each rule by itself

    private static let arrow: (String) -> String? = { _ in nil }

    private func keys(on text: String?, typing letters: String = "") -> TextFromKeys {
        var keys = TextFromKeys()
        keys.settle(on: text)
        for letter in letters { keys.apply { $0 + String(letter) } }
        return keys
    }

    func test_letterDeletedRightAfterTheBoxIsRedrawn_theNewBoxWithThatLetter_isNotBelieved() {
        // #given a letter typed, the box redrawn, and the letter deleted at once
        var keys = keys(on: "I ", typing: "t")
        keys.loseTheField()
        keys.apply { String($0.dropLast()) }

        // #then a read of the new box that still has the letter may be from before the Delete
        XCTAssertTrue(keys.isFromBeforeTheUnknown("I t"))
        // #and one without it shows the Delete
        XCTAssertFalse(keys.isFromBeforeTheUnknown("We "))
    }

    func test_letterTypedAndDeletedAfterAClick_isStillToBeShown() {
        // #given a click, `a` typed and deleted, and a read that shows neither key or both
        var keys = keys(on: nil, typing: "a")
        keys.apply { String($0.dropLast()) }
        XCTAssertFalse(keys.isFromBeforeTheUnknown("fo"))
        keys.settle(on: "fo")

        // #then the letter, when the app shows it after all, is on its way out
        XCTAssertTrue(keys.isEarlierState("foa"))
    }

    func test_boxRedrawnAfterAPick_aStateOfThatPick_isNotBelieved() {
        // #given a pick typed over `re`, and the box redrawn right after it
        var keys = keys(on: "the ", typing: "re")
        keys.jump(to: "the report ", through: ["the r", "the ", "the r", "the re", "the rep"])
        keys.loseTheField()

        // #then the new box can show the pick half typed, and the whole of it is believed
        XCTAssertTrue(keys.isFromBeforeTheUnknown("the rep"))
        XCTAssertFalse(keys.isFromBeforeTheUnknown("the report "))
    }

    func test_twoArrows_theReadAfterThem_isBelieved() {
        // #given two arrows, nothing typed between them
        var keys = keys(on: "the report")
        keys.apply(Self.arrow)
        keys.apply(Self.arrow)

        // #then the old place is no news, and a new one is
        XCTAssertTrue(keys.isFromBeforeTheUnknown("the report"))
        XCTAssertFalse(keys.isFromBeforeTheUnknown("the repo"))
    }

    func test_fieldLostOnceMoreWithLettersTypedIntoIt_noReadIsBelievedAtOnce() {
        // #given a click, two letters typed, and the text unknown once more for another reason
        var byAClick = keys(on: nil, typing: "ab"), byAnArrow = keys(on: nil, typing: "ab")
        byAClick.settle(on: nil)
        byAnArrow.apply(Self.arrow)

        // #then any read can be one of the states nobody knew
        XCTAssertTrue(byAClick.isFromBeforeTheUnknown("the a"))
        XCTAssertTrue(byAnArrow.isFromBeforeTheUnknown("the a"))
    }

    func test_lineDeletedAfterAnArrow_noReadIsBelievedAtOnce() {
        // #given an arrow, and Command+Delete before any read of the new place
        var keys = keys(on: "the report")
        keys.apply(Self.arrow)
        keys.apply(keepingStatesWhenUnknown: true, Self.arrow)

        // #then the line at the new place can still be on its way out
        XCTAssertTrue(keys.isShortOfTheKeys("the re"))
    }

    func test_lineDeletedThenUndone_theOldLine_isNotShortOfTheKeys() {
        // #given Command+Delete, then a key that may have brought the line back
        var keys = keys(on: "the report")
        keys.apply(keepingStatesWhenUnknown: true, Self.arrow)
        XCTAssertTrue(keys.isShortOfTheKeys("the report"))

        // #when
        keys.settle(on: nil)

        // #then
        XCTAssertFalse(keys.isShortOfTheKeys("the report"))
    }

    func test_returnThenAnArrow_whatIsTypedNext_needNotStartALine() {
        // #given Return into unknown text, and an arrow after it
        var keys = keys(on: nil)
        keys.noteReturnIntoTheUnknown()
        keys.apply(Self.arrow)
        keys.apply { $0 + "a" }

        // #then
        XCTAssertFalse(keys.isShortOfTheKeys("in the middle of a"))
    }

    func test_returnThenALongLine_isStillBelievedOnceItIsWhole() {
        // #given Return into unknown text and more typed than is kept
        var keys = keys(on: nil)
        keys.noteReturnIntoTheUnknown()
        let line = String(repeating: "a long line ", count: 12)
        for letter in line { keys.apply { $0 + String(letter) } }

        // #then where the line began cannot be asked any more
        XCTAssertFalse(keys.isShortOfTheKeys("above\n" + line))
    }

    func test_returnThenALetter_onlyAMarkMayStandInFrontOfIt() {
        // #given Return into unknown text, and a letter
        var keys = keys(on: nil)
        keys.noteReturnIntoTheUnknown()
        keys.apply { $0 + "a" }

        // #then a list marker is the app's own, and letters or a row of dashes are the old line
        XCTAssertFalse(keys.isShortOfTheKeys("above\n  12. a"))
        XCTAssertTrue(keys.isShortOfTheKeys("above\nof a"))
        XCTAssertTrue(keys.isShortOfTheKeys("above\n---------a"))
    }

    func test_newLine_isOnlyPlacedBelowItsOwnLine() {
        // #given `a` typed on the line below `above`
        let typed = keys(on: "", typing: "a")
        func places(_ read: String, below line: String) -> Bool {
            var keys = typed
            return keys.placeNewLine(in: read, below: line)
        }

        // #then a list marker may stand in front of it; letters, a row of dashes, another line may not
        XCTAssertTrue(places("above\n- a", below: "above"))
        XCTAssertFalse(places("above\nof a", below: "above"))
        XCTAssertFalse(places("above\n---------a", below: "above"))
        XCTAssertFalse(places("something\na", below: "above"))
        XCTAssertFalse(places("something\na", below: "  "))
    }

    func test_returnTakenBackAndPressedAgain_theLineWithoutItsBreak_isNoNews() {
        // #given a new line with `x` on it, both deleted, Return again and `a`
        var keys = keys(on: "above\n", typing: "x")
        keys.apply { String($0.dropLast()) }
        keys.apply { String($0.dropLast()) }
        keys.jump(to: "")
        keys.apply { $0 + "a" }

        // #when the app shows the first Return
        XCTAssertTrue(keys.placeNewLine(in: "above\n", below: "above"))
        XCTAssertEqual(keys.text, "above\na")

        // #then the letter and the Deletes are still to be shown
        XCTAssertTrue(keys.isEarlierState("above\nx"))
        XCTAssertTrue(keys.isEarlierState("above"))
    }

    func test_newLine_isNotMeasuredByTextsFromBeforeReturn() {
        // #given a message that began with a space, Return, and `a` in an app that starts a list
        var keys = keys(on: "", typing: " x")
        keys.jump(to: "")
        keys.apply { $0 + "a" }

        // #when the app shows its list marker and not the letter
        XCTAssertTrue(keys.placeNewLine(in: " x\n- ", below: " x"))

        // #then the marker's space is the app's, not that first one
        XCTAssertEqual(keys.text, " x\n- a")
    }

    func test_heldDelete_onlyALongerReadOfTheSameText_isShort() {
        // #given Delete held over `the report`, let go at `the`
        var keys = keys(on: "the report")
        for _ in 0..<7 { keys.apply { String($0.dropLast()) } }
        keys.settleAfterAHeldKey()

        // #then
        XCTAssertTrue(keys.isShortOfTheKeys("the rep"))
        XCTAssertFalse(keys.isShortOfTheKeys("another box"))
    }

    func test_doubt_hasOnlyTheLettersTypedLastToGoBy() {
        // #given `report` typed and cut with Option+Delete
        var cut = keys(on: "the ", typing: "report")
        cut.apply { _ in "the " }
        // #then nothing typed stands at the caret, and a strange read changes nothing
        cut.doubt(with: "something else")
        XCTAssertEqual(cut.text, "the ")

        // #given a letter deleted, and Escape, which changes no text
        var deleted = keys(on: "the ", typing: "rep")
        deleted.apply { String($0.dropLast()) }
        deleted.apply { $0 }
        // #then the letters left are found again in another text
        deleted.doubt(with: "a longer text re")
        XCTAssertEqual(deleted.text, "a longer text re")
    }

    func test_doubt_ofTheTextItself_forgetsNothing() {
        // #given
        var keys = keys(on: "the ", typing: "re")

        // #when the read is the text
        keys.doubt(with: "the re")

        // #then the states on the way are still known
        XCTAssertTrue(keys.isEarlierState("the r"))
    }

    func test_stateSeenWhileTheTextIsUnknown_isNotKept() {
        // #given a read noted while nothing is known
        var keys = keys(on: nil)
        keys.alsoPassed("the old text")

        // #when Cotabby types something
        keys.jump(to: "new ")

        // #then
        XCTAssertFalse(keys.isEarlierState("the old text"))
    }

    func test_catchUp_inARunOfOneLetter_takesNoReadForAnother() {
        // #given more of one letter than is compared, and `ab` typed after a click
        var keys = keys(on: nil, typing: "ab")
        let run = String(repeating: "a", count: 240)

        // #when the same text is read twice
        XCTAssertFalse(keys.catchUp(with: run))

        // #then that tells nothing
        XCTAssertFalse(keys.catchUp(with: run))
        XCTAssertNil(keys.text)
    }

    func test_catchUp_inABurstLongerThanIsKept_remembersWhatIsStillToCome() {
        // #given 140 letters typed after a click, the last three not shown yet
        let letters = (0..<140).map { String(UnicodeScalar(0x4E00 + $0)!) }
        var keys = keys(on: nil, typing: letters.joined())

        // #when two reads tell the text
        XCTAssertFalse(keys.catchUp(with: "x" + letters[..<136].joined()))
        XCTAssertTrue(keys.catchUp(with: "x" + letters[..<137].joined()))

        // #then
        XCTAssertEqual(keys.text, "x" + letters.joined())
        XCTAssertTrue(keys.isEarlierState("x" + letters[..<138].joined()))
        XCTAssertTrue(keys.isEarlierState("x" + letters[..<139].joined()))
    }

    func test_readThatEndsWithAllThatWasTyped_doesNotStopInTheMiddle() {
        // #given `haha` after a click: its end is its beginning too
        let keys = keys(on: nil, typing: "haha")

        // #then
        XCTAssertFalse(keys.stopsInTheMiddleOfTheTyped("she said haha"))
        XCTAssertTrue(keys.stopsInTheMiddleOfTheTyped("she said hah"))
    }

    func test_onceTheTextIsKnown_noReadStopsInTheMiddleOfWhatWasTyped() {
        // #given `abc` after a click, and the text known again: by two reads, and by an edit
        var byReads = keys(on: nil, typing: "abc"), byAnEdit = keys(on: nil, typing: "abc")
        _ = byReads.catchUp(with: "x")
        XCTAssertTrue(byReads.catchUp(with: "xa"))
        byAnEdit.jump(to: "xabc")

        // #then
        XCTAssertFalse(byReads.stopsInTheMiddleOfTheTyped("xab"))
        XCTAssertFalse(byAnEdit.stopsInTheMiddleOfTheTyped("xab"))
    }

    func test_wordRetypedWithACapital_theOldOneIsAnEarlierState() {
        // #given `w` deleted and `W` typed in its place
        var keys = keys(on: "", typing: "w")
        keys.apply { String($0.dropLast()) }
        keys.apply { $0 + "W" }

        // #then the small one is what the app showed before
        XCTAssertTrue(keys.isEarlierState("w"))
    }

    func test_caretInFrontOfLettersDeletedBeforeIt_isWhereItSays() {
        // #given `wro` typed in front of `old`, and two letters deleted again
        var keys = keys(on: "", typing: "wro")
        keys.apply { String($0.dropLast()) }
        keys.apply { String($0.dropLast()) }

        // #then `wr` in front of `old` is the first Delete shown, not a caret behind its text
        XCTAssertFalse(keys.isCaretBehindItsText(before: "wr", after: "old"))
    }

    func test_readTrustedForBeingQuiet_thatLacksTheLetters_hasNoStatesToShow() {
        // #given a word finished and its Space deleted after a click, in an app that took the keys for
        // something else
        var keys = keys(on: nil, typing: "begining ")
        keys.apply { String($0.dropLast()) }
        keys.settle(on: "x")

        // #then the word is no state of that text
        XCTAssertFalse(keys.isEarlierState("begining "))
    }

    /// Found by typing at random into an app 400 ms late (session 15): `for` became `Other`.
    func test_readsFromBeforeAnArrow_thatGrowByALetterTypedSince_areNotTheAppCatchingUp() {
        // #given `other` typed, an arrow, and `for, ` typed, in an app still showing the first word
        var keys = typed("other", after: "See ")
        keys.settle(on: nil)
        for character in "for, " { keys.apply { $0 + String(character) } }

        // #when it shows that word's last two states, the second one letter longer, and that letter is in `for`
        XCTAssertFalse(keys.catchUp(with: "See othe", isAtTheEnd: true))
        XCTAssertFalse(keys.catchUp(with: "See other", isAtTheEnd: true))

        // #then the text is not made up from them
        XCTAssertNil(keys.text)

        // #when it gets to the letters typed since: the whole first word was the text at the arrow
        XCTAssertTrue(keys.catchUp(with: "See otherfo", isAtTheEnd: true))

        // #then it is
        XCTAssertEqual(keys.text, "See otherfor, ")
    }

    /// The same session, where the first word was typed into a text that was unknown already.
    func test_readsOfAWordTypedIntoAnUnknownText_andLostAgainWithAnArrow_areNotTheAppCatchingUp() {
        // #given `other. ` typed after a click, an arrow, and `for, ` typed
        var keys = TextFromKeys()
        keys.settle(on: nil)
        for character in "other. " { keys.apply { $0 + String(character) } }
        keys.apply { _ in nil }
        for character in "for, " { keys.apply { $0 + String(character) } }

        // #when the app shows the first word growing by a letter that `for` has too
        for read in ["\noth", "\nothe", "\nother", "\nother."] { XCTAssertFalse(keys.catchUp(with: read, isAtTheEnd: true), read) }

        // #then the text is still unknown
        XCTAssertNil(keys.text)
    }

    // MARK: - A doubt that was wrong

    func test_oneOddRead_thenAReadOfWhatTheKeysLeft_bringsTheTextBack_withTheKeysSince() {
        // #given a text in doubt after a read it never was, and a letter typed since
        var keys = typed("tomo", after: "See you ")
        keys.doubt(with: "See tom")
        XCTAssertNil(keys.text)
        keys.apply { $0 + "r" }

        // #when a read shows the text a letter ago
        XCTAssertTrue(keys.catchUp(with: "See you tom"))

        // #then the odd read was the wrong one
        XCTAssertEqual(keys.text, "See you tomor")
        XCTAssertTrue(keys.isEarlierState("See you tomo"))
    }

    func test_aTextStartedFromAnOldRead_doesNotComeBackWhenThatReadDoes() {
        // #given a text begun from the line before a click, letters typed, and a read that contradicts it
        var keys = typed("ad", after: "old line ")
        keys.doubt(with: "the new place a")
        XCTAssertNil(keys.text)

        // #when the old line is read once more, as it stood
        _ = keys.catchUp(with: "old line ")

        // #then that says nothing for it
        XCTAssertNotEqual(keys.text, "old line ad")
    }

    // MARK: - Blank lines

    /// The writer's chat app tells of one line break where two were typed.
    func test_aBlankLineToldAsOneLineBreak_isTheSameText() {
        // #given a word typed under a blank line
        var keys = typed("\n\nafter", after: "Second line too ")

        // #when a read shows some of its letters under a single break
        XCTAssertTrue(keys.followTheApp(shownBy: "Second line too \naft"))

        // #then the app tells blank lines so, and the text is told its way from here on
        XCTAssertEqual(keys.text, "Second line too \nafter")
        XCTAssertTrue(keys.isEarlierState("Second line too \naft"))
        for next in ["\n", "\n", "x"] { keys.jump(to: (keys.text ?? "") + next) }
        XCTAssertEqual(keys.text, "Second line too \nafter\nx")
    }

    func test_aBlankLineUnderAQuote_leavesTheQuotesOwnBreaksAlone() {
        // #given a reply under a quoted message, whose blocks the app does tell two breaks between
        let quote = "SAM RIVERA\n12/29/26 8:40 PM\n\nsee you there\n\n"
        var keys = typed("\n\ntehn", after: quote + "The first part ")
        XCTAssertTrue(keys.followTheApp(shownBy: quote + "The first part \nteh"))

        // #when the writer types on
        keys.apply { $0 + " " }

        // #then the next reads are the text and the states on the way to it
        XCTAssertTrue(keys.isEarlierState(quote + "The first part \ntehn"))
        XCTAssertTrue(keys.holds(quote + "The first part \ntehn "))
    }

    func test_blankLinesInALongText_doNotShiftWhatIsCompared() {
        // #given a text longer than what is compared, with blank lines in it
        let body = (0..<30).map { "Paragraph \($0) ends here.\n\n" }.joined()
        var keys = typed("so", after: body)
        var others = keys

        // #then the same text with single breaks is the same, and one with other lines is not
        XCTAssertFalse(others.followTheApp(shownBy: String(repeating: "Another line.\n", count: 30) + "so"))
        XCTAssertTrue(keys.followTheApp(shownBy: body.replacingOccurrences(of: "\n\n", with: "\n") + "so"))
    }

    func test_twoReturnsInALateApp_areTwoStates() {
        // #given a blank line typed in an app that tells every break, but late
        var keys = typed("\n\n1", after: "Steps:")

        // #then the read with one break is the app being behind, not the text and not another way to tell it
        XCTAssertFalse(keys.holds("Steps:\n"))
        XCTAssertTrue(keys.isEarlierState("Steps:\n"))
        XCTAssertFalse(keys.followTheApp(shownBy: "Steps:\n"))
    }

    // MARK: - The caret moving through the text

    func test_readsThatGrowByLettersTheCaretPassed_areNotTheAppCatchingUp() {
        // #given Right pressed in `however |n `, and `freind until` typed since, in an app far behind
        func keysAfterTheArrows() -> TextFromKeys {
            var keys = TextFromKeys()
            keys.settle(on: "we would however ")
            keys.settle(on: nil)
            for letter in "freind until" { keys.apply { $0 + String(letter) } }
            return keys
        }

        // #then its reads of the caret moving tell nothing, though `n` and a space were typed as well
        var keys = keysAfterTheArrows()
        XCTAssertFalse(keys.catchUp(with: "we would however n", hasOnlyMoved: true))
        XCTAssertFalse(keys.catchUp(with: "we would however n ", hasOnlyMoved: true))
        XCTAssertNil(keys.text)

        // #and the first one that shows typing does
        XCTAssertTrue(keys.catchUp(with: "we would however n fre"))
        XCTAssertEqual(keys.text, "we would however n freind until")
    }

    func test_oneLetterInCommon_whileOlderReadsAreStillComing_isNotTheAppCatchingUp() {
        // #given a word typed with the text unknown, an arrow, and `more` typed, in an app 400 ms behind
        var keys = TextFromKeys()
        keys.settle(on: nil)
        for letter in "tomorow was. " { keys.apply { $0 + String(letter) } }
        keys.settle(on: nil)
        for letter in "more" { keys.apply { $0 + String(letter) } }

        // #then the first word still on its way, which grows by an `m` too, tells nothing
        XCTAssertFalse(keys.catchUp(with: "we will to"))
        XCTAssertFalse(keys.catchUp(with: "we will tom"))
        XCTAssertNil(keys.text)

        // #and three letters of the new one do
        _ = keys.catchUp(with: "we will tomorow was. ")
        XCTAssertTrue(keys.catchUp(with: "we will tomorow was. mor"))
        XCTAssertEqual(keys.text, "we will tomorow was. more")
    }

    func test_aSpaceAlone_whileOlderReadsAreStillComing_isNotTheAppCaughtUp() {
        // #given a word and its space typed with the text unknown, an arrow, and one more space
        var keys = TextFromKeys()
        keys.settle(on: nil)
        for letter in "would " { keys.apply { $0 + String(letter) } }
        keys.settle(on: nil)
        keys.apply { $0 + " " }

        // #then the first space, shown late, is not taken for the second, and a letter behind it settles it
        XCTAssertTrue(keys.isShortOfTheKeys("would "))
        keys.apply { $0 + "x" }
        XCTAssertFalse(keys.isShortOfTheKeys("would  x"))
    }

    // MARK: - The app's own autocorrect

    func test_anEarlierWordCorrectedByTheAppWhileTheWriterTypesOn_isTheText() {
        // #given a chat app with a spell check of its own, and a slip with more typed behind it
        var keys = typed("tehn we relea", after: "first test it\n")

        // #when a read shows the word corrected, one letter behind the keys
        XCTAssertTrue(keys.followTheApp(shownBy: "first test it\nthen we rele"))

        // #then the text has the app's word, and the last letter is still to come
        XCTAssertEqual(keys.text, "first test it\nthen we relea")
        XCTAssertTrue(keys.isEarlierState("first test it\nthen we rele"))
    }

    func test_aReadThatDiffersInMoreThanAWord_isNotTheAppsCorrection() {
        var keys = typed("tehn we relea", after: "first test it\n")
        for read in ["then they relea", "first try it\nthen we relea", "first test it\nwe relea", "first test it\ntehn we rela"] {
            XCTAssertFalse(keys.followTheApp(shownBy: read), read)
        }
        XCTAssertEqual(keys.text, "first test it\ntehn we relea")
    }
}
