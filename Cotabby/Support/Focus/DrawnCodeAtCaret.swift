import CoreGraphics

/// File overview:
/// Decides whether the word being typed is in text the app draws as code, from what is on screen.
///
/// The app is asked what it draws at the caret's place (`AXHelper.isDrawnAsCode`). That place comes from
/// the last read of the field, and a chat box moves its text: a message that fills the box scrolls when a
/// code block opens in it. The point was then on the block's title or on the line above, "not code", and
/// the first word of the block got a capital (`def` became `Def`). So the answer counts only when the
/// text found there holds the word. When it does not, the pieces of text that do are looked at.
///
/// The same goes for code found there. A word typed in the middle of a line under a block had the
/// caret's place on the block for one read, and its fix was offered and not made. But changing code
/// is worse than leaving a slip, so any code that holds the word keeps the answer "code".
///
/// Pure: `AXHelper` reads the pieces, this says which one the caret is in.
nonisolated enum DrawnCodeAtCaret {
    /// A piece of text the app draws in one style.
    struct Piece: Equatable, Sendable {
        let text: String
        let frame: CGRect
        let isCode: Bool
    }

    /// - Parameters:
    ///   - word: the last letters before the caret, as last read; empty when there are none.
    ///   - hit: the piece at the caret's place, if that place is on a piece of text at all.
    ///   - others: the field's pieces that hold `word`. Asked for only when `hit` does not hold it.
    ///   - caret: the caret's frame as last read, in the coordinates of the pieces.
    static func isCode(word: String, hit: Piece?, others: () -> [Piece], caret: CGRect) -> Bool {
        if let hit, word.isEmpty || hit.text.contains(word) { return hit.isCode }
        guard !word.isEmpty else { return false }
        let holding = others().filter { $0.text.contains(word) }
        if hit?.isCode == true { return holding.isEmpty || holding.contains(where: \.isCode) }
        // The same word can stand in the prose as well. The text moved by a line or two, so the nearest is meant.
        let nearest = holding.min { abs($0.frame.midY - caret.midY) < abs($1.frame.midY - caret.midY) }
        return nearest?.isCode ?? false
    }
}
