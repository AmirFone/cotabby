import CoreGraphics
import Foundation

/// File overview:
/// Where the caret is by now in an app that has stopped telling Accessibility about its text.
///
/// Why this exists: the word strip stands at the caret, and the caret's place comes with a read of
/// the field. A work chat app was recorded answering every read with the same old text for up to
/// twenty seconds while the writer typed on. The strip had the right words all that time, drawn from
/// the keys, and stood where the freeze had begun, a line of text away from where the writer was
/// looking.
///
/// So the last place read is moved on by the characters typed since, at the width a character had in
/// the reads before. It is an estimate and only used in a freeze: an app that is a key or two late
/// corrects the place with every read, and an estimate in between would make the strip tremble.
///
/// Pure. Owned by `WordPredictionController`, one per field; the time is handed in.
nonisolated struct FrozenCaret: Equatable, Sendable {
    /// An app that has shown nothing this long after a key is not merely late: the slowest one measured
    /// shows a key within 0.4 s.
    static let freezeBegins: UInt64 = 600_000_000
    /// Fewer characters than this are within what a late read is off by anyway.
    static let fewestCharacters = 4
    /// A character's width as a share of the caret's height, when no two reads have told it.
    private static let usualWidthForHeight: CGFloat = 0.42
    /// How much the newest measurement counts against the ones before it.
    private static let newestWeight: CGFloat = 0.3

    /// The last read that differed from the one before it.
    private struct Place: Equatable, Sendable {
        let end: String
        let length: Int
        let caretRect: CGRect
        let frame: CGRect?
        let readAt: UInt64
    }

    private var place: Place?
    /// When the app last showed something new.
    var changedAt: UInt64? { place?.readAt }
    /// The first key typed since then. Counted from the read itself, a writer who had thought for ten
    /// seconds found every app frozen at their fourth letter.
    private var firstKeyAt: UInt64?

    /// The writer typed something.
    mutating func noteKey(at time: UInt64) {
        if firstKeyAt == nil { firstKeyAt = time }
    }

    private func hasFrozen(at time: UInt64) -> Bool {
        firstKeyAt.map { time >= $0 && time - $0 >= Self.freezeBegins } ?? false
    }
    private var width: CGFloat?

    /// The field was read: `text` before a caret at `caretRect`, in a box at `frame`.
    mutating func noteRead(_ text: String, caretRect: CGRect, frame: CGRect?, at time: UInt64) {
        let end = String(text.suffix(TextFromKeys.comparedTailLength)), length = text.utf16.count
        guard let last = place else {
            place = Place(end: end, length: length, caretRect: caretRect, frame: frame, readAt: time)
            return
        }
        // The same answer again is the freeze going on, and says nothing new.
        guard last.end != end || last.caretRect != caretRect else { return }
        firstKeyAt = nil
        let added = length - last.length, moved = caretRect.minX - last.caretRect.minX
        if (1...12).contains(added), moved > 0, caretRect.minY == last.caretRect.minY {
            let measured = moved / CGFloat(added)
            width = width.map { $0 + Self.newestWeight * (measured - $0) } ?? measured
        }
        place = Place(end: end, length: length, caretRect: caretRect, frame: frame, readAt: time)
    }

    /// How long the app has been frozen, with `text` before the caret by the keys; nil when it is not.
    func milliseconds(at time: UInt64, with text: String) -> Int? {
        guard let place, let firstKeyAt, hasFrozen(at: time),
              text.utf16.count - place.length >= Self.fewestCharacters else { return nil }
        return Int((time - firstKeyAt) / 1_000_000)
    }

    /// Where the caret is with `text` before it, or nil when the last read is as good as any estimate.
    func caretRect(for text: String, at time: UInt64) -> CGRect? {
        guard let place, hasFrozen(at: time) else { return nil }
        let typedSince = text.utf16.count - place.length
        guard typedSince >= Self.fewestCharacters else { return nil }
        let step = width ?? place.caretRect.height * Self.usualWidthForHeight
        var rect = place.caretRect
        rect.origin.x += step * CGFloat(typedSince)
        guard let frame = place.frame, frame.width > step, rect.minX > frame.maxX else { return rect }
        // Past the right edge the text goes on at the left one. The height is left alone: a chat box
        // grows upwards as it fills, so its last line stays where it is on the screen.
        rect.origin.x = frame.minX + (rect.minX - frame.minX).truncatingRemainder(dividingBy: frame.width)
        return rect
    }
}
