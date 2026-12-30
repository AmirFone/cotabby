import Foundation

/// File overview:
/// Turns the invisible characters some editors put into a field's text into the breaks they stand
/// for, in the text Cotabby reads from a field, before anything else looks at it.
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
/// Only in Teams is a joiner a line break. Web editors put the same characters inside a sentence
/// as invisible anchors (a run of joiners where bold text ends, a byte-order mark beside a
/// mention), and read as a line break there the next word would start a sentence: capitalized by
/// the sentence check, with sentence openers in the strip. Everywhere else a joiner is read as a
/// space, which keeps the words on either side apart and ends nothing. A zero-width space (U+200B),
/// which by definition marks where a word may break, is a space everywhere.
///
/// The spaces that are not the plain one (the non-breaking space U+00A0, its narrow form U+202F
/// and the figure space U+2007) are read as the plain space too. An editable web page, and Teams'
/// message box is one, reports the space at the end of a line as U+00A0 until the next letter is
/// typed: `want` then Space reads back as `want\u{00A0}`. The word strip knows what the keys
/// left (`want` and a plain space) and holds every read against that, character for character.
/// A read that differed only in the kind of space looked like text the writer had not typed:
/// Tab on the ringed word was taken from the app and typed nothing, and the check for a pick
/// that left a letter behind never matched. It is also the likely reason the strip for the word
/// after a pick was up before the first letter for 12% of such words in Teams in a recorded
/// week, against 91% in a chat app that reports plain spaces.
///
/// How: each character becomes one plain character of the same length, so every position Cotabby
/// computes in the text (the caret, the range a fix replaces) still points at the same place in
/// the field. Nothing is written back to the field.
///
/// Pure and tiny: called once per field read by `FocusSnapshotResolver`.
nonisolated enum InvisibleTextBreaks {
    private static let filler = String(repeating: "\u{2060}", count: 7)
    private static let smiley = "\u{2060}\n\n"
    private static let joiners: Set<Unicode.Scalar> = ["\u{2060}", "\u{FEFF}"]
    ///
    /// U+FFFC, which stands in for a mention chip or an inline picture, is not among them: see
    /// `CurrentWordExtractor.attachment`.
    private static let spaces: Set<Unicode.Scalar> = ["\u{200B}", "\u{00A0}", "\u{202F}", "\u{2007}"]

    /// One typed character as a field read would give it back: a space of any kind is the plain
    /// space. For the record of what the keys left (`TextFromKeys`), so that a non-breaking
    /// space typed with Option+Space compares equal to the same space read from the field.
    static func readable(_ character: Character) -> Character {
        guard character.unicodeScalars.count == 1, let scalar = character.unicodeScalars.first,
              spaces.contains(scalar) else { return character }
        return " "
    }

    /// Whether a joiner ends a line in the app with this bundle identifier: Microsoft Teams only.
    static func joinersEndLines(bundleIdentifier: String?) -> Bool {
        bundleIdentifier?.hasPrefix("com.microsoft.teams") == true
    }

    /// `text` with the smileys Teams drew in the middle of a line made plain spaces, as many as they take.
    ///
    /// A smiley is a picture there, told as a joiner and two line breaks. Read so, the word behind it began a
    /// line: `we tell them :) because` got a capital B, and the strip had lost the sentence. But a new line
    /// typed behind a smiley is told with the very same two breaks (`One :)`, Return, `two`), and has to stay
    /// one. What follows tells them apart: in the same line that is the space behind the smiley, the
    /// next smiley, or the editor's filler that holds the caret there. A smiley that begins its line is left,
    /// since the word behind it begins the sentence all the same.
    private static func withSmileysInTheirLine(_ text: String) -> String {
        guard text.contains(smiley) else { return text }
        let told = Array(text.unicodeScalars), drawn = Array(smiley.unicodeScalars)
        var line = String.UnicodeScalarView()
        var place = 0
        while place < told.count {
            let behind = place + drawn.count
            if behind < told.count, told[place..<behind].elementsEqual(drawn),
               let before = line.last, before != "\n",
               told[behind] == " " || spaces.contains(told[behind]) || joiners.contains(told[behind]) {
                line.append(contentsOf: drawn.map { _ in " " })
                place = behind
            } else {
                line.append(told[place])
                place += 1
            }
        }
        return String(line)
    }

    /// `text` with every invisible break replaced; the same string when it has none (the common
    /// case, checked first so a field without them costs one scan and no copy).
    static func readable(_ text: String, joinersEndLines: Bool) -> String {
        guard text.unicodeScalars.contains(where: { joiners.contains($0) || spaces.contains($0) }) else { return text }
        // Seven in a row are the editor's own (CKEditor's inline filler): they hold the place of the caret
        // where there is no text yet, as behind inline code, and are gone a moment later. Read as breaks,
        // the word typed there began a sentence and got a capital.
        let text = text.contains(filler) ? text.replacingOccurrences(of: filler, with: String(repeating: " ", count: filler.count)) : text
        let joiner: Unicode.Scalar = joinersEndLines ? "\n" : " "
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(text.unicodeScalars.count)
        for scalar in (joinersEndLines ? withSmileysInTheirLine(text) : text).unicodeScalars {
            if joiners.contains(scalar) {
                scalars.append(joiner)
            } else if spaces.contains(scalar) {
                scalars.append(" ")
            } else {
                scalars.append(scalar)
            }
        }
        return String(scalars)
    }
}
