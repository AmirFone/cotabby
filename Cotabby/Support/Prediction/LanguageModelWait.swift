import Foundation

/// File overview:
/// How long the word strip holds its first draw for a new word while the language model is still
/// working on that word's answer.
///
/// Why the strip waits at all: with no answer yet, all it has is the word table's order, and the
/// model's order is a different list (the table puts the right word first about four times in
/// ten, the model six to eight). Drawn from the table and drawn again when the answer lands, most
/// of the strip changes under the writer's eyes. One draw a little later reads as steadier than
/// two draws, the first of them wrong.
///
/// Why the limit is not one number: it used to be 50 ms, chosen on a Mac where a pass of the
/// model takes 11 ms. On a Mac where a pass takes 34 to 43 ms (a recorded week on one), an answer
/// that has to queue behind one other pass arrives at about 70 to 85 ms, so the wait ran out
/// first, the table's order went up, and the answer replaced it a moment later: the swap the
/// wait exists to prevent, in one word in twenty. The limit therefore follows how fast this
/// Mac's model has been lately: room for the pass in progress and the answer's own, and never
/// more than a writer would notice as the strip being late.
///
/// Pure. `WordLanguageModelService` supplies its recent pass time and hands the result to
/// `WordPredictionController`.
nonisolated enum LanguageModelWait {
    /// The limit on a Mac whose model answers quickly, and before any pass has been timed.
    static let shortest: TimeInterval = 0.05
    /// Beyond this the strip is late, and the table's order now beats the model's order later.
    static let longest: TimeInterval = 0.12
    /// What drawing and delivering an answer add on top of the passes themselves.
    private static let overhead: TimeInterval = 0.015

    /// - Parameter typicalPassMilliseconds: how long one pass of the model has taken lately; nil
    ///   when too few have been timed to say.
    static func limit(typicalPassMilliseconds: Int?) -> TimeInterval {
        guard let pass = typicalPassMilliseconds else { return shortest }
        return min(max(2 * Double(pass) / 1_000 + overhead, shortest), longest)
    }
}
