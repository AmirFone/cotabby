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
/// A long quote is cut to two lines, and in some versions of the app the mark drawn at the cut (`…`) stands in
/// both texts, in front of the rest of the quote, while the caret's count passes over it. Every read of a reply to a
/// long message then ended one letter early: no read ever matched the keys, no fix or pick could be
/// checked, and the first letter of the reply was joined to the last word of the quote.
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
        guard offset >= 0 else { return nil }
        // Three dots someone typed in a quote look like the mark at a cut. They are counted, so that
        // passing over them as well leads past the end, and the count is taken as it was told.
        if counted.utf16.contains(cutMark), let caret = place(of: offset, in: counted, shownAs: shown, passingOverACut: true) {
            return caret == offset ? nil : caret
        }
        return place(of: offset, in: counted, shownAs: shown, passingOverACut: false).flatMap { $0 == offset ? nil : $0 }
    }

    /// The caret in `shown`; nil when the texts part, or when `passingOverACut` and there is none to pass over.
    private static func place(of offset: Int, in counted: String, shownAs shown: String, passingOverACut: Bool) -> Int? {
        let shownUnits = Array(shown.utf16)
        // How far each of the two has been read: `told` in the caret's count, `place` in the text shown.
        var told = 0, place = 0, rest = Array(counted.utf16)[...]
        // Where the quoted message began, until the end of its block is passed: nil outside one.
        var quoteStart: Int?
        var isCutToCome = passingOverACut
        /// Whether the next character is the mark at the quote's cut: inside the quote, with more of it
        /// right behind, and either in the place of a line's last space or a line's length into the quote.
        func isAtTheCut(_ unit: UInt16) -> Bool {
            guard isCutToCome, unit == cutMark, let start = quoteStart, told > start, let next = rest.dropFirst().first,
                  !isSpace(next), next != lineBreak, next != joiner, next != placeholder,
                  place + 1 < shownUnits.count, shownUnits[place + 1] != lineBreak else { return false }
            return isSpace(shownUnits[place - 1]) || told - start >= fewestBeforeACut
        }
        /// Steps over what only one of the two has. False where they part.
        func meet() -> Bool {
            while let unit = rest.first {
                if place < shownUnits.count, isSame(shownUnits[place], unit) {
                    guard isAtTheCut(unit) else { return true }
                    isCutToCome = false
                    rest.removeFirst()
                    place += 1
                    continue
                }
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
        guard !isCutToCome else { return nil }
        // Behind the last character, the breaks that are left close the blocks the caret is in the last of.
        if rest.allSatisfy({ $0 == placeholder }) {
            guard shownUnits[place...].allSatisfy({ $0 == lineBreak }) else { return nil }
            place = shownUnits.count
        }
        // A reply that was cleared is an empty line, and the caret is told in front of its break: behind the
        // quote's last word, where nobody can type. The strip offered endings for that word.
        if quoteStart != nil, Array(rest) == [lineBreak], Array(shownUnits[place...]) == [lineBreak] { place += 1 }
        return place
    }

    /// Stands for something drawn among the text (a picture, a button). The caret's count leaves it out
    /// where the text shown does.
    private static let placeholder: UInt16 = 0xFFFC
    private static let lineBreak: UInt16 = 0x0A
    private static let cutMark: UInt16 = 0x2026
    private static let joiner: UInt16 = 0x2060
    /// The two lines a quote is cut to hold twice this and more.
    private static let fewestBeforeACut = 60

    /// A space at a line's end is told as one that does not break in one version and not always in the other.
    private static func isSame(_ one: UInt16, _ other: UInt16) -> Bool {
        one == other || isSpace(one) && isSpace(other)
    }

    private static func isSpace(_ unit: UInt16) -> Bool { unit == 0x20 || unit == 0xA0 }
}

/// How many characters too early an app tells the caret, learned from the text itself.
///
/// Why it exists: the rules above know the characters a chat app was seen to leave out of the caret's count. Three
/// times now one more turned up in a recorded day, and each time every read of such a message was wrong from its
/// first letter to its last, with nothing on the screen to show for it. But a caret that is told too early
/// gives itself away. Text grows where the caret is. When it grows behind the caret told, key after key, and
/// always the same few characters behind, the caret is that many characters further on.
///
/// A caret that really stands in front of the last characters leaves them the last ones, whatever is typed. A
/// read taken between a letter and its caret is one short as well, for a moment: hence several in a row,
/// and one read with the caret at the end settles that the app can tell it.
///
/// One per `FocusSnapshotResolver`, and it starts over with every message. A class, because the resolver is a value.
nonisolated final class CaretShortfall {
    private var last: (text: String, missing: Int)?
    private var timesGrownBehind = 0
    private var learned: Int?

    /// More than any run of uncounted marks seen, fewer than a word a writer goes back over.
    private static let most = 8
    private static let provenAfter = 3
    /// The start of the text by which one message is told from the next.
    private static let startLength = 8

    /// `caret` where it is, in UTF-16 units of `shown`: as told until the app has proved to tell it short.
    func corrected(_ caret: Int, in shown: String) -> Int {
        let text = shown.replacingOccurrences(of: "\u{A0}", with: " ")
        let missing = text.utf16.count - caret
        defer { last = (text, missing) }
        guard missing > 0, let last, last.text.prefix(Self.startLength) == text.prefix(Self.startLength) else {
            startOver()
            return caret
        }
        if text != last.text {
            let hasGrownBehind = missing <= Self.most && missing == last.missing && text.hasPrefix(last.text)
            timesGrownBehind = hasGrownBehind ? timesGrownBehind + 1 : 0
            if timesGrownBehind >= Self.provenAfter { learned = missing }
        }
        guard let learned else { return caret }
        guard learned <= missing else {
            startOver()
            return caret
        }
        return caret + learned
    }

    func startOver() {
        timesGrownBehind = 0
        learned = nil
    }
}
