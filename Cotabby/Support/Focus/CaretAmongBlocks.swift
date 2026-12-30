import Foundation

/// File overview:
/// Where the caret really is in the text of a web field that counts it in another version of that text.
///
/// Chromium reports a rich text box as one string (`AXValue`) with a line break put in wherever one block
/// ends and the next begins, and the caret (`AXSelectedTextRange`) as a count of characters without those
/// breaks and without a place for what is drawn among them. In a plain message the two agree. With a quoted message in the box, as in every reply in a work
/// chat app, the quote brings four such breaks, and the caret is told four characters too early for as long
/// as the quote is there. Typed `it works tomo`, the field read as `it works ` with `tomo` after the caret:
/// inside a word, so no strip and no Tab, and a fix counted from there replaced the word before it.
///
/// The same app hands out the other version too, through its text markers, so the place is found and not
/// guessed: both are walked side by side, and the breaks only one of them has are stepped over.
///
/// Pure. `AXHelper` reads the two strings; `FocusSnapshotResolver` uses the answer in place of the caret told.
nonisolated enum CaretAmongBlocks {
    /// - Parameters:
    ///   - offset: the caret as told, in UTF-16 units of `counted`.
    ///   - counted: the text without breaks between blocks.
    ///   - shown: the text with them.
    /// - Returns: the caret in `shown`, or nil when it is where it was told to be, or when the two texts
    ///   differ in more than line breaks and nothing can be said.
    static func offset(_ offset: Int, in counted: String, shownAs shown: String) -> Int? {
        let shownUnits = Array(shown.utf16)
        guard offset >= 0 else { return nil }
        // How far each of the two has been read: `told` in the caret's count, `place` in the text shown.
        var told = 0, place = 0, rest = Array(counted.utf16)[...]
        // Where the quoted message began, until the end of its block is passed: nil outside one.
        var quoteStart: Int?
        /// Steps over what only one of the two has. False where they part.
        func meet() -> Bool {
            while let unit = rest.first {
                if place < shownUnits.count, isSame(shownUnits[place], unit) { return true }
                if unit == placeholder, shownUnits[place...].first(where: { $0 != lineBreak }) != placeholder {
                    rest.removeFirst()
                    quoteStart = told
                } else if place < shownUnits.count, shownUnits[place] == lineBreak {
                    place += 1
                    if let start = quoteStart, told > start { quoteStart = nil }
                } else {
                    return false
                }
            }
            return shownUnits[place...].allSatisfy { $0 == lineBreak }
        }
        while told < offset {
            guard meet(), !rest.isEmpty else { return nil }
            rest.removeFirst()
            (told, place) = (told + 1, place + 1)
        }
        // Behind the last character, the breaks that are left close the blocks the caret is in the last of.
        if rest.allSatisfy({ $0 == placeholder }) {
            guard shownUnits[place...].allSatisfy({ $0 == lineBreak }) else { return nil }
            place = shownUnits.count
        }
        // A reply that was cleared is an empty line, and the caret is told in front of its break: behind the
        // quote's last word, where nobody can type. The strip offered endings for that word.
        if quoteStart != nil, Array(rest) == [lineBreak], Array(shownUnits[place...]) == [lineBreak] { place += 1 }
        return place == offset ? nil : place
    }

    /// Stands for something drawn among the text (a picture, a button). The caret's count leaves it out
    /// where the text shown does.
    private static let placeholder: UInt16 = 0xFFFC
    private static let lineBreak: UInt16 = 0x0A

    /// A space at a line's end is told as one that does not break in one version and not always in the other.
    private static func isSame(_ one: UInt16, _ other: UInt16) -> Bool {
        one == other || isSpace(one) && isSpace(other)
    }

    private static func isSpace(_ unit: UInt16) -> Bool { unit == 0x20 || unit == 0xA0 }
}
