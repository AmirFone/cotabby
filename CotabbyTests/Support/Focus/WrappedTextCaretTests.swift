import AppKit
import XCTest
@testable import Cotabby

/// The strip's place in a message that wrapped, in an app that tells only the frame of the whole text.
/// The frames are the ones Teams gave for a reply of three lines under a quote: 769 points wide and 56
/// tall. The expected places come from laying the same text out with TextKit in another font size.
@MainActor
final class WrappedTextCaretTests: XCTestCase {
    private let message = "Ok i will receive it and I think I can you before tomorrow send the report and then we can go "
        + "over the numbers together because the last time we looked at them nobody was sure which table they came "
        + "from and it took an hour to find out so please write it down this time and then we go to the end of it"

    /// Draws `text` as an app would and tells what the app tells (the frame) and what it does not (the caret).
    private func drawn(_ text: String, size: CGFloat, lineHeight: CGFloat, width: CGFloat) -> (frame: CGRect, caret: (Int) -> CGRect) {
        let paragraph = NSMutableParagraphStyle()
        (paragraph.minimumLineHeight, paragraph.maximumLineHeight) = (lineHeight, lineHeight)
        let storage = NSTextStorage(string: text, attributes: [.font: NSFont.systemFont(ofSize: size), .paragraphStyle: paragraph])
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        let used = manager.usedRect(for: container)
        let frame = CGRect(x: 700, y: 300, width: used.width, height: used.height)
        return (frame, { offset in
            _ = storage
            let box = manager.boundingRect(forGlyphRange: NSRange(location: offset - 1, length: 1), in: container)
            return CGRect(x: frame.minX + box.maxX, y: frame.maxY - box.maxY, width: 2, height: box.height)
        })
    }

    private func assertSamePlace(
        _ text: String, at offset: Int, size: CGFloat = 14, lineHeight: CGFloat = 56 / 3, width: CGFloat = 775,
        lineWasSeen: Bool = false, line: UInt = #line
    ) throws {
        let app = drawn(text, size: size, lineHeight: lineHeight, width: width)
        let first = drawn(String(text.prefix(30)), size: size, lineHeight: lineHeight, width: width)
        let seen = lineWasSeen ? WrappedTextCaret.SeenLine(text: String(text.prefix(30)), frame: first.frame) : nil
        let caret = try XCTUnwrap(WrappedTextCaret.rect(at: offset, in: text, frame: app.frame, seen: seen), line: line)
        XCTAssertEqual(caret.minX, app.caret(offset).minX, accuracy: 6, line: line)
        XCTAssertEqual(caret.minY, app.caret(offset).minY, accuracy: 2, line: line)
        XCTAssertEqual(caret.height, lineHeight, accuracy: 0.5, line: line)
    }

    func test_atTheEndOfThreeLines_isOnTheLastLineBehindTheLastLetter() throws {
        try assertSamePlace(message, at: message.utf16.count)
    }

    func test_whileTheMessageGrows_isAtTheEndOfItAtEveryLength() throws {
        // #given the message at each word's end, from one line to three
        let ends = message.utf16.enumerated().filter { $0.element == 0x20 }.map(\.offset)
        // #then it never jumps to another line
        for end in ends where end > 60 {
            try assertSamePlace(String(message.prefix(end)), at: end)
        }
    }

    func test_inTheMiddleOfTheMessage_isOnThatLine() throws {
        for offset in [12, 80, 150, 171, 260] { try assertSamePlace(message, at: offset) }
    }

    func test_inAnAppThatDrawsLargerOrTighterLines_theLineSeenBeforeItWrappedTells() throws {
        try assertSamePlace(message, at: message.utf16.count, size: 16, lineHeight: 24, width: 600, lineWasSeen: true)
        try assertSamePlace(message, at: message.utf16.count, size: 13, lineHeight: 16, width: 420, lineWasSeen: true)
    }

    func test_aLongMessage_isOnTheRightLineInTheMiddleOfItToo() throws {
        // #given a message of a dozen lines, where one line more or less can no longer be told from the frame
        let long = Array(repeating: message, count: 4).joined(separator: " and ")
        // #then the height of the line it started as tells how many there are
        for offset in stride(from: 100, to: long.utf16.count, by: 97) { try assertSamePlace(long, at: offset, lineWasSeen: true) }
    }

    func test_onOneLine_isWhereTheTextEnds() throws {
        try assertSamePlace("Ok i will receive it and I think I can", at: 38)
    }

    func test_aFrameThatIsNotThisTexts_tellsNothing() {
        // #given a short text in the frame of a whole page
        XCTAssertNil(WrappedTextCaret.rect(at: 5, in: "short", frame: CGRect(x: 0, y: 0, width: 800, height: 900)))
        XCTAssertNil(WrappedTextCaret.rect(at: 0, in: "", frame: CGRect(x: 0, y: 0, width: 800, height: 20)))
        XCTAssertNil(WrappedTextCaret.rect(at: 9, in: "short", frame: CGRect(x: 0, y: 0, width: 40, height: 20)))
    }
}
