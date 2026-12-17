import Foundation
import XCTest
@testable import Cotabby

/// Tests `FocusSnapshotResolver.caretTextWindow`, the step that cuts a field read down to the text
/// around the caret, without a live field: each read is a `CFString` built by hand, the shape
/// Accessibility hands the resolver.
///
/// Three promises are pinned. The cut is the same, unit for unit, as the one the resolver made when
/// it sliced through `NSString` (kept below as `legacyWindow`, the oracle). Its beginning stays put
/// while the writer types on (`CaretWindowStart`). And the strings it
/// returns are native Swift strings, not wrappers over the CF object: on a wrapper every
/// `Character` operation downstream runs many times slower (see `nativeSlice`).
final class FocusSnapshotResolverTextWindowTests: XCTestCase {
    private static let window = FocusSnapshotResolver.focusedTextContextWindowUTF16
    private static let emoji = "\u{1F600}"

    /// A UTF-16 `CFString` (CF picks UTF-16 storage because it holds non-ASCII) of `window + 600`
    /// units: words and newlines, a U+00A0 where a web editor leaves the space just typed, and an
    /// emoji placed so the far edge of a window for a caret at the end lands inside it.
    private static func utf16Read() -> (text: String, emojiAt: Int) {
        var head = ""
        var index = 0
        while head.utf16.count < 520 {
            head += index % 9 == 8 ? "line\n" : "word\u{00A0}"
            index += 1
        }
        let emojiAt = head.utf16.count
        var tail = ""
        while tail.utf16.count < window + 600 - emojiAt - 2 {
            tail += index % 11 == 10 ? "\u{2022} item\n" : "text "
            index += 1
        }
        let units = Array((head + emoji + tail).utf16)
        let text = CFStringCreateWithCharacters(nil, units, units.count) as String
        return (text, emojiAt)
    }

    private static func cfASCIIRead(_ ascii: String) -> String {
        let bytes = Array(ascii.utf8)
        return CFStringCreateWithBytes(nil, bytes, bytes.count, CFStringBuiltInEncodings.ASCII.rawValue, false)
            as String
    }

    /// The resolver's slicing as of 696514e, through `NSString.substring`, kept as the oracle.
    private static func legacyWindow(text: String, selection: NSRange) -> CaretTextWindow {
        let nsText = text as NSString
        guard nsText.length > 0 else {
            return CaretTextWindow(precedingText: "", trailingText: "", selection: NSRange(location: 0, length: 0))
        }
        let safeLocation = min(max(selection.location, 0), nsText.length)
        let safeEnd = min(max(selection.location + selection.length, safeLocation), nsText.length)
        let beforeStart = CaretWindowStart.offset(caret: safeLocation, limit: window)
        let afterEnd = min(nsText.length, safeEnd + window)
        let composed = nsText.rangeOfComposedCharacterSequences(
            for: NSRange(location: beforeStart, length: afterEnd - beforeStart)
        )
        let windowText = nsText.substring(with: composed) as NSString
        let location = max(0, safeLocation - composed.location)
        let length = min(safeEnd - safeLocation, max(0, composed.length - location))
        return CaretTextWindow(
            precedingText: windowText.substring(to: location),
            trailingText: windowText.substring(from: location + length),
            selection: NSRange(location: location, length: length)
        )
    }

    /// Native strings bridge back to Objective-C as Swift's own storage class; a string that
    /// wraps a CF object bridges back as that object (`__NSCFString`). Unlike a contiguity check,
    /// this also tells an all-ASCII CF wrapper from a native string.
    private static func isNative(_ text: String) -> Bool {
        let storage = NSStringFromClass(type(of: text as NSString as AnyObject))
        let contiguous = text.utf8.withContiguousStorageIfAvailable { _ in true } ?? false
        return storage.hasPrefix("Swift.") && contiguous
    }

    func test_caretTextWindow_cutsAUTF16ReadExactlyAsTheNSStringSlicingDid() {
        // #given a UTF-16 read and carets at its ends, beside and inside the emoji, and where the
        // far edge of the window falls on, inside or just past the emoji
        let (text, emojiAt) = Self.utf16Read()
        let length = (text as NSString).length
        let carets = [
            0, 1, emojiAt - 1, emojiAt, emojiAt + 1, emojiAt + 2, 4_000,
            emojiAt + Self.window - 1, emojiAt + Self.window, emojiAt + Self.window + 1,
            emojiAt + Self.window + 2, length - 1, length
        ]
        let selections = carets.flatMap { [NSRange(location: $0, length: 0), NSRange(location: $0, length: 7)] }
            + [NSRange(location: emojiAt - 3, length: 4), NSRange(location: length - 2, length: 50)]

        for selection in selections {
            // #when
            let cut = FocusSnapshotResolver.caretTextWindow(text: text, selection: selection)
            let legacy = Self.legacyWindow(text: text, selection: selection)

            // #then
            XCTAssertEqual(cut, legacy, "selection \(selection)")
            XCTAssertEqual(cut.precedingText.utf16.count, legacy.precedingText.utf16.count, "selection \(selection)")
            XCTAssertEqual(cut.trailingText.utf16.count, legacy.trailingText.utf16.count, "selection \(selection)")
        }
    }

    func test_caretTextWindow_widensAWindowEdgeThatFallsInsideAnEmoji() {
        // #given an emoji whose second half is where the window of a caret further on starts
        let start = CaretWindowStart.step
        let text = String(repeating: "a", count: start - 1) + Self.emoji + String(repeating: "b", count: Self.window)
        let caret = NSRange(location: start + Self.window, length: 0)

        // #when
        let cut = FocusSnapshotResolver.caretTextWindow(text: text, selection: caret)

        // #then the whole emoji is kept, one unit past the window
        XCTAssertTrue(cut.precedingText.hasPrefix(Self.emoji))
        XCTAssertEqual(cut.precedingText.utf16.count, Self.window + 1)
    }

    func test_caretTextWindow_keepsItsBeginningWhileTheWriterTypesOn() {
        // #given a text longer than the window, its every word different
        let text = (0..<4_000).map { "word\($0)" }.joined(separator: " ")
        let carets = (Self.window + 1)..<(Self.window + 3 * CaretWindowStart.step)

        // #when it is cut for each caret in turn
        let cuts = carets.map { FocusSnapshotResolver.caretTextWindow(text: text, selection: NSRange(location: $0, length: 0)).precedingText }

        // #then each cut is the one before and a letter, but for one move of the beginning per step
        let moves = zip(cuts, cuts.dropFirst()).filter { !$1.hasPrefix($0) }.count
        XCTAssertEqual(moves, 2)
        XCTAssertTrue(cuts.allSatisfy { (Self.window..<Self.window + CaretWindowStart.step).contains($0.utf16.count) })
    }

    func test_caretTextWindow_readsHalfAnEmojiAsOneReplacementCharacter() {
        // #given a caret between the two halves of the emoji, which no host should report
        let (text, emojiAt) = Self.utf16Read()

        // #when
        let cut = FocusSnapshotResolver.caretTextWindow(text: text, selection: NSRange(location: emojiAt + 1, length: 0))

        // #then each half stands as U+FFFD, one unit long, so offsets still match the field
        XCTAssertEqual(cut.precedingText.unicodeScalars.last, "\u{FFFD}")
        XCTAssertEqual(cut.trailingText.unicodeScalars.first, "\u{FFFD}")
        XCTAssertEqual(cut.precedingText.utf16.count, emojiAt + 1)
    }

    func test_caretTextWindow_returnsNativeStringsForAUTF16Read() {
        // #given a UTF-16 read with text on both sides of each caret
        let (text, emojiAt) = Self.utf16Read()
        let carets = [40, emojiAt, emojiAt + 2, 5_000, (text as NSString).length - 40]

        for caret in carets {
            // #when
            let cut = FocusSnapshotResolver.caretTextWindow(text: text, selection: NSRange(location: caret, length: 0))

            // #then
            XCTAssertTrue(Self.isNative(cut.precedingText), "preceding at \(caret)")
            XCTAssertTrue(Self.isNative(cut.trailingText), "trailing at \(caret)")
        }
    }

    func test_caretTextWindow_returnsNativeStringsForAnASCIIRead() {
        // #given an all-ASCII read, which CF stores as bytes Swift can already see contiguously
        let text = Self.cfASCIIRead(String(repeating: "plain ascii words ", count: 40))

        // #when
        let cut = FocusSnapshotResolver.caretTextWindow(text: text, selection: NSRange(location: 300, length: 0))

        // #then it is copied all the same
        XCTAssertTrue(Self.isNative(cut.precedingText))
        XCTAssertTrue(Self.isNative(cut.trailingText))
    }

    func test_caretTextWindow_emptyReadHasAnEmptyWindowAtZero() {
        // #given / #when
        let cut = FocusSnapshotResolver.caretTextWindow(text: "", selection: NSRange(location: 0, length: 0))

        // #then
        XCTAssertEqual(cut, CaretTextWindow(precedingText: "", trailingText: "", selection: NSRange(location: 0, length: 0)))
    }
}
