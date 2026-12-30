import CoreGraphics
import XCTest
@testable import Cotabby

/// The first word in a code block of a chat box that has just scrolled. The frames are the ones a work chat
/// app gave: the block's title 25 points above its first line.
final class DrawnCodeAtCaretTests: XCTestCase {
    private func piece(_ text: String, y: CGFloat, isCode: Bool) -> DrawnCodeAtCaret.Piece {
        DrawnCodeAtCaret.Piece(text: text, frame: CGRect(x: 779, y: y, width: 200, height: 17), isCode: isCode)
    }

    private func caret(y: CGFloat) -> CGRect { CGRect(x: 813, y: y, width: 2, height: 17) }

    func test_theCaretsPlaceIsNowOnTheBlocksTitle_theWordIsStillCode() {
        // #given the text moved down a line after the last read, so the caret's old place is on the title
        let title = piece("Plain Text", y: 776, isCode: false), code = piece("def", y: 801, isCode: true)

        // #then the word is found in the block
        XCTAssertTrue(DrawnCodeAtCaret.isCode(word: "def", hit: title, others: { [title, code] }, caret: caret(y: 776)))
        XCTAssertTrue(DrawnCodeAtCaret.isCode(word: "def", hit: nil, others: { [code] }, caret: caret(y: 776)))
    }

    func test_theWordIsAtTheCaretsPlace_nothingElseIsRead() {
        // #given the usual case: the place is right
        let code = piece("def total", y: 801, isCode: true), prose = piece("look at the total", y: 740, isCode: false)

        // #then the one piece found there answers
        XCTAssertTrue(DrawnCodeAtCaret.isCode(word: "total", hit: code, others: { XCTFail("read"); return [] }, caret: caret(y: 801)))
        XCTAssertFalse(DrawnCodeAtCaret.isCode(word: "total", hit: prose, others: { XCTFail("read"); return [] }, caret: caret(y: 740)))
    }

    func test_theWordStandsInTheProseToo_theNearerOneIsMeant() {
        let prose = piece("the total", y: 700, isCode: false), code = piece("total", y: 801, isCode: true)
        XCTAssertTrue(DrawnCodeAtCaret.isCode(word: "total", hit: nil, others: { [prose, code] }, caret: caret(y: 780)))
        XCTAssertFalse(DrawnCodeAtCaret.isCode(word: "total", hit: nil, others: { [prose, code] }, caret: caret(y: 710)))
    }

    func test_theWordIsNowhere_isNotCode() {
        XCTAssertFalse(DrawnCodeAtCaret.isCode(word: "total", hit: nil, others: { [] }, caret: caret(y: 700)))
        XCTAssertFalse(DrawnCodeAtCaret.isCode(word: "", hit: nil, others: { [] }, caret: caret(y: 700)))
    }
}
