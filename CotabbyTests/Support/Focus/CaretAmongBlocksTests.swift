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
}
