import Foundation

/// Where the text kept before the caret begins when a field holds more than Cotabby reads.
///
/// A field read keeps a bounded piece of the text before the caret. Counting that piece back from
/// the caret ("the last 8,192 units") moves its first character with every key, so two reads one
/// key apart share no beginning. Anything that compares texts from their start, or cuts them at a
/// multiple of some step, then sees a new text each time: the word language model threw away all
/// it had read and read up to 1,600 characters again on every letter typed below a long paste.
///
/// So the beginning is counted from the start of the field instead, in whole steps: it stays put
/// while the writer types the next `step` units, then moves once. The piece kept is the limit or
/// up to one step longer, never shorter, so "at least the limit" still means text may be missing.
///
/// Shared by the two ways a field is read (`FocusSnapshotResolver` for native and plain web
/// fields, `MarkerSelectionSynthesizer` for rich web editors).
nonisolated enum CaretWindowStart {
    static let step = 1_024

    /// The offset of the first unit kept, for a caret at `caret`, both in UTF-16 units from the
    /// start of the field.
    static func offset(caret: Int, limit: Int, step: Int = step) -> Int {
        max(0, caret - limit) / step * step
    }

    /// `earlier`, remembered from one read of a field, as it stands in a later `read` of it: the
    /// same when both begin alike, or with one step taken off or put back in front when the
    /// beginning moved between the two. Nil when neither makes them one text.
    ///
    /// For whoever remembers all the text in front of a word and looks for it in the next read.
    static func realigned(_ earlier: String, to read: String) -> String? {
        func beginAlike(_ one: String, _ other: String) -> Bool { one.hasPrefix(other) || other.hasPrefix(one) }
        if beginAlike(earlier, read) { return earlier }
        // Shorter texts were never cut, so a difference in them is an edit.
        guard min(earlier.utf16.count, read.utf16.count) >= shortestCutText else { return nil }
        if let moved = String(earlier.utf16.dropFirst(step)), beginAlike(moved, read) { return moved }
        if let front = String(read.utf16.prefix(step)), beginAlike(front + earlier, read) { return front + earlier }
        return nil
    }

    /// The smaller of the two limits, less the words a writer may have deleted since.
    private static let shortestCutText = MarkerSelectionSynthesizer.defaultWindow - 256
}
