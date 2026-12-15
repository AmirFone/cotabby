import XCTest
@testable import Cotabby

/// Locks down how a read of the field is placed against the keys typed since the last read: the
/// text now, an earlier state of it (a host that is behind), or other text.
final class TextFromKeysTests: XCTestCase {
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

        // #then the Delete it has still to show is a state to wait out, and once the app has
        // caught up nothing is left to wait for
        XCTAssertTrue(keys.isEarlierState("ab"))
        keys.settle(on: "abc")
        XCTAssertFalse(keys.isEarlierState("ab"))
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

    func test_textUnknown_aReadThatShowsEveryKey_isLeftToTheOrdinaryRule() {
        // #given `haha` typed after a click, whose start is also its end
        var keys = typedWithTheTextUnknown("haha")
        XCTAssertFalse(keys.catchUp(with: "x "))

        // #then the read with all four keys is not taken for one that shows two
        XCTAssertFalse(keys.catchUp(with: "x haha"))
        XCTAssertNil(keys.text)
        XCTAssertFalse(keys.isShortOfTheKeys("x haha"))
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
        let keys = typed(String(repeating: "a", count: TextFromKeys.mostEarlierStates + 10), after: "b")

        // #then the oldest are forgotten and the newest kept
        XCTAssertFalse(keys.isEarlierState("b"))
        XCTAssertTrue(keys.isEarlierState("b" + String(repeating: "a", count: TextFromKeys.mostEarlierStates + 9)))
    }
}
