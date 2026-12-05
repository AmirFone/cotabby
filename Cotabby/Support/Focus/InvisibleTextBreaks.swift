import Foundation

/// File overview:
/// Turns the invisible characters some editors put between lines into the breaks they stand for,
/// in the text Cotabby reads from a field, before anything else looks at it.
///
/// Why this exists: Microsoft Teams hands Accessibility a message with no line breaks in it. Where
/// the writer started a new line, a new paragraph or a quoted reply, its text holds a word joiner
/// (U+2060), an invisible character that is not a space. Everything that reads words in Cotabby
/// splits them at spaces and line breaks, so the last word of one line and the first of the next
/// read as one word (`thanks⁠Also`): the word strip saw a "word" after a symbol and showed nothing
/// for the first word of every new line, the words before the caret ran on from the line above,
/// and the end of a sentence there was missed. In the writer's exports this was every Teams
/// message with more than one section.
///
/// How: each such character becomes one plain character of the same length, so every position
/// Cotabby computes in the text (the caret, the range a fix replaces) still points at the same
/// place in the field. A word joiner and a byte-order mark (U+FEFF, used the same way as an
/// invisible anchor) become a line break; a zero-width space (U+200B), which by definition marks
/// where a word may break, becomes a space. Nothing is written back to the field.
///
/// Pure and tiny: called once per field read by `FocusSnapshotResolver`.
nonisolated enum InvisibleTextBreaks {
    private static let lineBreaks: Set<Unicode.Scalar> = ["\u{2060}", "\u{FEFF}"]
    private static let spaces: Set<Unicode.Scalar> = ["\u{200B}"]

    /// `text` with every invisible break replaced; the same string when it has none (the common
    /// case, checked first so a field without them costs one scan and no copy).
    static func readable(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { lineBreaks.contains($0) || spaces.contains($0) }) else { return text }
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.unicodeScalars {
            if lineBreaks.contains(scalar) {
                scalars.append("\n")
            } else if spaces.contains(scalar) {
                scalars.append(" ")
            } else {
                scalars.append(scalar)
            }
        }
        return String(scalars)
    }
}
