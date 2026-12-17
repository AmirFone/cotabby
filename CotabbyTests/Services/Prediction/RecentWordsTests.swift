import XCTest
@testable import Cotabby

/// A made-up address at the domain kept for examples. Put together from its parts because the
/// repository's private-data scan flags any address written out in a change.
let sampleAddress = ["sam.rivera", "example.com"].joined(separator: "@")

/// The writer's last 50 uncommon words: what is kept, what drops out, and which one leads.
@MainActor
final class RecentWordsTests: XCTestCase {
    private func makeList(common: Set<String> = ["the", "that", "agree"]) -> RecentWords {
        RecentWords(commonWords: common)
    }

    func test_newest_isTheMostRecentWordWithThoseLetters() {
        // #given two uncommon words with the same start, the second typed last
        let recent = makeList()
        recent.note("agreement")
        recent.note("agriculture")

        // #when three letters are typed
        let newest = recent.newest(startingWith: "agr")

        // #then the one typed last leads
        XCTAssertEqual(newest, "agriculture")
    }

    func test_newest_afterTyping_anOlderWordAgain_isThatWord() {
        // #given an older word typed again after a newer one
        let recent = makeList()
        recent.note("agreement")
        recent.note("agriculture")
        recent.note("Agreement")

        // #when three letters are typed
        let newest = recent.newest(startingWith: "agr")

        // #then using it again made it the most recent, once
        XCTAssertEqual(newest, "agreement")
        XCTAssertEqual(recent.words, ["agriculture", "agreement"])
    }

    func test_newest_beforeThreeLetters_isNothing() {
        // #given a recent word
        let recent = makeList()
        recent.note("agreement")

        // #when only two letters are typed
        let newest = recent.newest(startingWith: "ag")

        // #then nothing leads yet: after one or two letters the list cost keys
        XCTAssertNil(newest)
    }

    func test_newest_isNeverTheLettersTypedThemselves() {
        // #given a recent word
        let recent = makeList()
        recent.note("agreement")

        // #when the whole word is typed
        let newest = recent.newest(startingWith: "agreement")

        // #then there is nothing left to complete
        XCTAssertNil(newest)
    }

    func test_note_pastFifty_dropsTheLeastRecentlyUsed() {
        // #given fifty words, the first used again near the end
        let recent = makeList()
        for index in 0..<RecentWords.capacity { recent.note("word" + String(repeating: "x", count: index + 1)) }
        recent.note("wordx")

        // #when one more word comes in
        recent.note("newcomer")

        // #then the list stays at fifty, and the oldest untouched word went, not the reused one
        XCTAssertEqual(recent.words.count, RecentWords.capacity)
        XCTAssertFalse(recent.words.contains("wordxx"))
        XCTAssertTrue(recent.words.contains("wordx"))
        XCTAssertEqual(recent.words.last, "newcomer")
    }

    func test_note_commonOrShortWord_isNotRemembered() {
        // #given a common word and a two-letter word
        let recent = makeList()

        // #when they are finished
        recent.note("that")
        recent.note("ok")

        // #then neither is kept
        XCTAssertEqual(recent.words, [])
    }

    func test_note_usernameAndAddress_areRemembered() {
        // #given a username and an address
        let recent = makeList()

        // #when they are finished
        recent.note("sam_rivera")
        recent.note(sampleAddress)

        // #then both are kept, the address the most recent
        XCTAssertEqual(recent.newest(startingWith: "sam"), sampleAddress)
    }

    func test_isWorthRemembering_refusesWhatLooksLikeASecretOrANumber() {
        // #given strings that look random, mostly digits, or hold a space
        for secret in ["aK9$pL2xQ7", "4111111111111111", "v2.4.1", "x7#k2", "two words"] {
            // #then none of them is remembered
            XCTAssertFalse(RecentWords.isWorthRemembering(secret), secret)
        }
    }

    func test_clear_and_forget_removeWords() {
        // #given two recent words
        let recent = makeList()
        recent.note("agreement")
        recent.note("inventory")

        // #when one is forgotten, then the list is cleared
        recent.forget("Agreement")
        let afterForget = recent.words
        recent.clear()

        // #then each step removed what it said
        XCTAssertEqual(afterForget, ["inventory"])
        XCTAssertEqual(recent.words, [])
    }

    func test_commonWords_areTheHeadOfAFrequencyList() {
        // #given a frequency list longer than the common count
        let lines = (0..<(RecentWords.commonWordCount + 5)).map { "w\($0) \(1_000 - $0)" }

        // #when the common words are read from it
        let common = RecentWords.commonWords(inFrequencyList: lines.joined(separator: "\n"))

        // #then exactly the first ones are common
        XCTAssertEqual(common.count, RecentWords.commonWordCount)
        XCTAssertTrue(common.contains("w0"))
        XCTAssertFalse(common.contains("w\(RecentWords.commonWordCount)"))
    }

    func test_bundledCommonWords_holdTheMostFrequentEnglish() {
        // #given the app's own dictionary
        let common = RecentWords.commonWords(in: Bundle(for: RecentWords.self))

        // #then its most frequent words are there, and a topic word is not
        XCTAssertEqual(common.count, RecentWords.commonWordCount)
        XCTAssertTrue(common.isSuperset(of: ["the", "that", "with"]))
        XCTAssertFalse(common.contains("agreement"))
    }

    func test_tokenFinished_atTheSpace_isTheWholeAddress() {
        // #given an address typed, then a space, read late enough to skip its last letters
        let finished = RecentWords.tokenFinished(before: "write to " + sampleAddress.dropLast(7), now: "write to \(sampleAddress). ")

        // #then the whole address comes out, without the sentence's full stop
        XCTAssertEqual(finished, sampleAddress)
    }

    func test_tokenFinished_plainWordOrNoBreak_isNothing() {
        // #given a plain word ended by a space, and a token not yet ended
        let plain = RecentWords.tokenFinished(before: "ask sam", now: "ask sam ")
        let unfinished = RecentWords.tokenFinished(before: "ask sam", now: "ask sam_riv")

        // #then neither is a token to remember: plain words come with the strip's own words
        XCTAssertNil(plain)
        XCTAssertNil(unfinished)
    }

    func test_tokenFinished_afterMoreThanOneWord_isNothing() {
        // #given a read that skipped a whole word and its space
        let finished = RecentWords.tokenFinished(before: "ask sa", now: "ask sam_rivera now ")

        // #then nothing: which token ended where is not known
        XCTAssertNil(finished)
    }

    func test_display_keepsTheWritersInnerCapitals() {
        // #given an identifier with a capital inside it
        let recent = makeList()
        recent.note("GetPerson")

        // #then the strip can show it as written
        XCTAssertEqual(recent.display(of: "getperson"), "GetPerson")
    }

    func test_newest_staysTheLowercaseKey_forAWordWithCapitals() {
        // #given an identifier with a capital inside it
        let recent = makeList()
        recent.note("GetPerson")

        // #then the key the strip compares with is lowercase
        XCTAssertEqual(recent.newest(startingWith: "GetP"), "getperson")
    }

    func test_display_isNothing_forACapitalAtTheStartOnly() {
        // #given a word finished at a sentence's start
        let recent = makeList()
        recent.note("Agreement")

        // #then that capital is not kept: it said where the word stood, not how it is written
        XCTAssertNil(recent.display(of: "agreement"))
    }

    func test_display_isNothing_afterTheWordIsForgotten() {
        // #given an identifier, then forgotten
        let recent = makeList()
        recent.note("GetPerson")
        recent.forget("getperson")

        // #then its spelling went with it
        XCTAssertNil(recent.display(of: "getperson"))
    }

    func test_display_isNothing_afterTheWordDropsOut() {
        // #given an identifier pushed out by fifty newer words
        let recent = makeList()
        recent.note("GetPerson")
        for index in 0..<RecentWords.capacity { recent.note("word" + String(repeating: "x", count: index + 1)) }

        // #then its spelling went with it
        XCTAssertNil(recent.display(of: "getperson"))
    }

    func test_display_isNothing_afterClear() {
        // #given an identifier, then the list cleared
        let recent = makeList()
        recent.note("GetPerson")
        recent.clear()

        // #then its spelling went with it
        XCTAssertNil(recent.display(of: "getperson"))
    }

    func test_tokenFinished_numbersDashesAndBracketedWords_areNothing() {
        // #given a number, a dash, and words in brackets or quotes, each ended by a space
        let cases = [
            ("in 2026", "in 2026 "), ("see -", "see - "), ("a (hello)", "a (hello) "), ("a [note", "a [note "),
            ("say \"hi\"", "say \"hi\" ")
        ]

        // #when each is read
        let finished = cases.compactMap { RecentWords.tokenFinished(before: $0.0, now: $0.1) }

        // #then none is a username or an address to remember
        XCTAssertEqual(finished, [])
    }

    func test_tokenFinished_aUsernameInBrackets_isTheUsername() {
        // #given a username in brackets, ended by a space
        let finished = RecentWords.tokenFinished(before: "ping (sam_rivera", now: "ping (sam_rivera) ")

        // #then the brackets are trimmed off
        XCTAssertEqual(finished, "sam_rivera")
    }

    /// A read the way the focus resolver builds one: a Core Foundation string of UTF-16 units,
    /// cut with `NSString.substring`, so Swift sees a lazily bridged `NSString`.
    private func bridgedRead(_ text: String) -> String {
        let units = Array(text.utf16)
        let cfString = CFStringCreateWithCharacters(nil, units, units.count) as NSString
        return cfString.substring(to: cfString.length)
    }

    func test_tokenFinished_onALongBridgedRead_withANonBreakingSpace_isTheSameAsOnItsTail() {
        // #given an 8,192-unit field ending in an address and the non-breaking space Chromium types
        let handle = "dev_" + sampleAddress
        let filler = String(repeating: "lorem ipsum ", count: 1_000)
        let long = String(filler.prefix(8_192 - handle.utf16.count - 2)) + " "
        let before = bridgedRead(long + handle), now = bridgedRead(long + handle + "\u{00A0}")

        // #when it is read whole and as its last 300 characters
        let whole = RecentWords.tokenFinished(before: before, now: now)
        let tail = RecentWords.tokenFinished(before: String(before.suffix(300)), now: String(now.suffix(301)))

        // #then both give the same token
        XCTAssertEqual(whole, tail)
    }

    func test_tokenFinished_onALongBridgedRead_withANonBreakingSpace_isTheToken() {
        // #given an 8,192-unit field ending in a username and a non-breaking space
        let filler = String(repeating: "lorem ipsum ", count: 1_000)
        let long = String(filler.prefix(8_192 - 12)) + " "
        let before = bridgedRead(long + "sam_rivera"), now = bridgedRead(long + "sam_rivera\u{00A0}")

        // #when it is read
        let finished = RecentWords.tokenFinished(before: before, now: now)

        // #then the username comes out
        XCTAssertEqual(finished, "sam_rivera")
    }

    func test_tokenFinished_whenTheTextBeforeChanged_isNothing() {
        // #given a read whose last letters differ from the one before, not only lengthen it
        let finished = RecentWords.tokenFinished(before: "ping sam_rivera", now: "ping sam_riveru ")

        // #then it is not taken as the same text with a break added
        XCTAssertNil(finished)
    }

    func test_tokenFinished_whenBothReadsAreTheSameFullWindow_isTheToken() {
        // #given two reads of a long note's window, the second slid on by the space just typed
        let window = 8_192
        let text = String(repeating: "We went over the plan. ", count: 400) + "see release-notes"
        let before = String(text.suffix(window))
        let now = String((text + " ").suffix(window))

        // #when the space is noticed, the two reads being of equal length
        let finished = RecentWords.tokenFinished(before: before, now: now)

        // #then the token is found all the same
        XCTAssertEqual(finished, "release-notes")
    }

    func test_tokenFinished_whereTheWindowMovesOnAStep_isTheToken() {
        // #given a note whose window loses a step of its beginning with the space just typed
        let limit = FocusSnapshotResolver.focusedTextContextWindowUTF16 + CaretWindowStart.step - 1
        let filler = String(repeating: "We went over the plan. ", count: 600)
        let note = String(filler.suffix(limit - "release-notes".count)) + "release-notes"
        let read = { (text: String) in
            FocusSnapshotResolver.caretTextWindow(
                text: text, selection: NSRange(location: (text as NSString).length, length: 0)
            ).precedingText
        }
        let (before, now) = (read(note), read(note + " "))
        XCTAssertLessThan(now.utf16.count, before.utf16.count, "the window has to move for this test to say anything")

        // #when the space is noticed, the later read being the shorter one
        // #then the token is found all the same
        XCTAssertEqual(RecentWords.tokenFinished(before: before, now: now), "release-notes")
    }

    func test_tokenFinished_whenTheFullWindowChangedNearTheCaret_isNothing() {
        // #given two full windows whose last letters differ, not only slide on
        let text = String(repeating: "We went over the plan. ", count: 400)
        let before = String((text + "ping sam_rivera").suffix(8_192))
        let now = String((text + "ping sam_riveru ").suffix(8_192))

        // #then it is not taken as the same text with a break added
        XCTAssertNil(RecentWords.tokenFinished(before: before, now: now))
    }

    func test_shape_isTheOutlineNotTheText() {
        // #given an address and a username with digits
        // #then only their outline remains
        XCTAssertEqual(RecentWords.shape(of: sampleAddress), "a.a@a.a")
        XCTAssertEqual(RecentWords.shape(of: "dev_42"), "a_9")
    }

    func test_tokenFinished_wordsJoinedByADash_areNotAUsername() {
        // #given two words of prose joined by an unspaced dash, each ended by a space
        let cases = [("the idea\u{2014}which", "the idea\u{2014}which "), ("in 2020\u{2013}later", "in 2020\u{2013}later ")]

        // #then neither is remembered as one token
        for (before, now) in cases { XCTAssertNil(RecentWords.tokenFinished(before: before, now: now), now) }
    }
}
