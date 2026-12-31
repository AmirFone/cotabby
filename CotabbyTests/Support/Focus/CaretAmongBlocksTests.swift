import XCTest
@testable import Cotabby

/// The texts are as a work chat app told them for a reply with a quote, with other words in them.
final class CaretAmongBlocksTests: XCTestCase {
    private let shownQuote = "SAM RIVERA\n12/29/26 8:40 PM\n\nsee you there\n\u{2060}"
    /// With a placeholder for something drawn in the quote, which the caret's count leaves out like the breaks.
    private let countedQuote = "SAM RIVERA12/29/26 8:40 PM\u{FFFC}see you there\u{2060}"

    private func length(_ text: String) -> Int { (text as NSString).length }

    /// The caret as the app counts it, put where it belongs: what then stands before it.
    private func before(_ typed: String, caretBehind: String) -> String? {
        CaretAmongBlocks.offset(length(countedQuote + caretBehind) - 1, in: countedQuote + typed, shownAs: shownQuote + typed)
            .map { ((shownQuote + typed) as NSString).substring(to: $0) }
    }

    func test_replyUnderAQuote_caretAtTheEnd_isAtTheEnd() {
        XCTAssertEqual(before("yeah it works", caretBehind: "yeah it works"), shownQuote + "yeah it works")
    }

    func test_replyUnderAQuote_caretInsideTheReply_isThere() {
        XCTAssertEqual(before("yeah it works", caretBehind: "yeah it "), shownQuote + "yeah it ")
    }

    func test_anEmptyReplyUnderAQuote_caretIsBehindTheQuote() {
        XCTAssertEqual(before("", caretBehind: ""), shownQuote)
    }

    func test_severalLinesUnderAQuote_theirOwnBreaksAreCounted() {
        // #given breaks the writer typed, which both versions have
        XCTAssertEqual(before("one\n\ntwo", caretBehind: "one\n\ntw"), shownQuote + "one\n\ntw")
    }

    func test_aReplyWhoseLineWasClearedOnce_hasNoJoinerInFrontOfIt() {
        // #given the text as it was told after the reply's line had been deleted and typed again
        let shown = "SAM RIVERA\n12/29/26 8:40 PM\n\nsee you there\nit is reall"
        let counted = "SAM RIVERA12/29/26 8:40 PM\u{FFFC}see you thereit is reall"

        // #then the caret, told 4 characters short of the end, is at the end
        XCTAssertEqual(CaretAmongBlocks.offset(length(shown) - 4, in: counted, shownAs: shown), length(shown))
    }

    func test_aReplyThatWasCleared_caretIsOnItsEmptyLine_notBehindTheQuotesLastWord() {
        // #given the text as told after a reply of several lines was selected and deleted
        let shown = "SAM RIVERA\n12/29/26 8:40 PM\n\nsee you there\n"
        let counted = "SAM RIVERA12/29/26 8:40 PM\u{FFFC}see you there\n"

        // #then the caret, told in front of the last break, is behind it: the quote cannot be typed in
        XCTAssertEqual(CaretAmongBlocks.offset(length(counted) - 2, in: counted, shownAs: shown), length(shown))
    }

    func test_anEmptyLineBelowTheReply_doesNotMoveTheCaretFromTheLineAbove() {
        // #given a reply with an empty line below it, for which the app tells the same caret on both lines
        let shown = "SAM RIVERA\n12/29/26 8:40 PM\n\nsee you there\nyes\n"
        let counted = "SAM RIVERA12/29/26 8:40 PM\u{FFFC}see you thereyes\n"

        // #then it stays where the app tells it, until a letter shows which line it is
        XCTAssertEqual(CaretAmongBlocks.offset(length(counted) - 2, in: counted, shownAs: shown), length(shown) - 1)
    }

    func test_aPlaceholderBothVersionsHave_isCounted() {
        // #given a picture in the reply itself
        XCTAssertEqual(CaretAmongBlocks.offset(5, in: "ab\u{FFFC}cd", shownAs: "ab\n\u{FFFC}cd"), 6)
    }

    func test_aPlainMessage_isLeftAlone() {
        XCTAssertNil(CaretAmongBlocks.offset(5, in: "one\ntwo", shownAs: "one\ntwo"))
    }

    func test_aSpaceThatDoesNotBreak_isASpace() {
        XCTAssertEqual(before("it works\u{A0}", caretBehind: "it works\u{A0}"), shownQuote + "it works\u{A0}")
        XCTAssertEqual(CaretAmongBlocks.offset(4, in: "ab c d", shownAs: "ab\n\u{A0}c d"), 5)
    }

    func test_textsThatDifferInMoreThanBreaks_sayNothing() {
        // #given a text that changed between the two reads
        XCTAssertNil(CaretAmongBlocks.offset(6, in: "one two", shownAs: "one\nthree two"))
        XCTAssertNil(CaretAmongBlocks.offset(7, in: "one two", shownAs: "one\ntwo three"))
        XCTAssertNil(CaretAmongBlocks.offset(9, in: "one two", shownAs: "one\n two"))
    }

    // MARK: - A quote the app cut

    /// A long quote is cut to two lines on the screen. The mark drawn there stands in both texts, in front of
    /// the rest of the quote, and the caret's count passes over it. The one at the end is a letter like any other.
    private let cutShown = "SAM RIVERA\n9:56 AM\n\nThe trouble is that only a handful of files (around 10) have that label. "
        + "I would like to add it …through the settings, but I think it would take more over…\n"
    private let cutCounted = "SAM RIVERA9:56 AM\u{FFFC}The trouble is that only a handful of files (around 10) have that label. "
        + "I would like to add it …through the settings, but I think it would take more over…"

    /// What stands before the caret in a reply to that quote, told one short for the placeholder and one for the mark.
    private func beforeInACutQuote(_ typed: String, caretBehind: String, joiner: String = "\u{2060}") -> String? {
        let shown = cutShown + joiner + typed
        return CaretAmongBlocks.offset(length(cutCounted + joiner + caretBehind) - 2, in: cutCounted + joiner + typed, shownAs: shown)
            .map { (shown as NSString).substring(to: $0) }
    }

    func test_replyUnderACutQuote_caretAtTheEnd_isAtTheEnd() {
        for typed in ["", "w", "would it be ", "would it be possible"] {
            XCTAssertEqual(beforeInACutQuote(typed, caretBehind: typed), cutShown + "\u{2060}" + typed, typed)
        }
    }

    func test_replyUnderACutQuote_caretInsideTheReply_isThere() {
        XCTAssertEqual(beforeInACutQuote("would it be", caretBehind: "would "), cutShown + "\u{2060}would ")
    }

    func test_replyUnderACutQuote_clearedAndTypedAgain() {
        // #given the reply's line deleted once, after which it has no joiner in front of it
        XCTAssertEqual(beforeInACutQuote("would it", caretBehind: "would it", joiner: ""), cutShown + "would it")

        // #then the empty line is behind the quote's last word too, where `w` was glued to `over`
        let caret = CaretAmongBlocks.offset(length(cutCounted) - 2, in: cutCounted + "\n", shownAs: cutShown)
        XCTAssertEqual(caret, length(cutShown))
    }

    func test_threeDotsSomeoneTypedInAQuote_areCounted() {
        // #given a quote with the same character as part of its text, which the caret's count has
        let shown = "SAM RIVERA\n9:56 AM\n\nI love …that garden\n\u{2060}me too"
        let counted = "SAM RIVERA9:56 AM\u{FFFC}I love …that garden\u{2060}me too"

        XCTAssertEqual(CaretAmongBlocks.offset(length(counted) - 1, in: counted, shownAs: shown), length(shown))
    }

    func test_threeDotsInTheReplyItself_areCounted() {
        XCTAssertEqual(before("well …maybe so", caretBehind: "well …maybe "), shownQuote + "well …maybe ")
    }

    // MARK: - A caret told short for a reason nobody knows

    func test_textThatGrowsBehindTheCaret_showsHowFarTheCaretIsShort() {
        // #given an app that tells the caret two characters early, whatever is typed
        let shortfall = CaretShortfall()
        let typed = Array("A quote here\nyes it works")
        var placed: [Int] = []

        // #when the writer types at the end, one key at a time
        for count in 16...typed.count {
            placed.append(shortfall.corrected(count - 2, in: String(typed.prefix(count))))
        }

        // #then after a few keys the caret is put at the end, and stays there
        XCTAssertEqual(placed.suffix(5), [21, 22, 23, 24, 25].suffix(5))
        // #and a step to the left is a step to the left
        XCTAssertEqual(shortfall.corrected(typed.count - 5, in: String(typed)), typed.count - 3)
    }

    func test_aCaretInTheMiddleOfTheText_isNeverMoved() {
        // #given a writer who types in front of the last two characters
        let shortfall = CaretShortfall()
        for word in ["A quote here\ny?!", "A quote here\nye?!", "A quote here\nyes?!", "A quote here\nyes ?!", "A quote here\nyes i?!"] {
            // #then the caret stays where it was told
            XCTAssertEqual(shortfall.corrected(length(word) - 2, in: word), length(word) - 2)
        }
    }

    func test_aCaretThatOnlyComesLate_isLeftAlone_onceItIsToldAtTheEnd() {
        // #given reads taken between a letter and its caret
        let shortfall = CaretShortfall()
        for count in 14...19 { _ = shortfall.corrected(count - 1, in: String("A quote here\nyes it works".prefix(count))) }

        // #when one read tells the caret at the end
        XCTAssertEqual(shortfall.corrected(20, in: String("A quote here\nyes it works".prefix(20))), 20)

        // #then nothing is added any more
        XCTAssertEqual(shortfall.corrected(18, in: String("A quote here\nyes it works".prefix(20))), 18)
    }

    func test_anotherMessage_startsWithoutTheCorrection() {
        let shortfall = CaretShortfall()
        for count in 14...20 { _ = shortfall.corrected(count - 1, in: String("A quote here\nyes it works".prefix(count))) }

        // #when the box holds another message
        XCTAssertEqual(shortfall.corrected(3, in: "Something else"), 3)
    }
}
