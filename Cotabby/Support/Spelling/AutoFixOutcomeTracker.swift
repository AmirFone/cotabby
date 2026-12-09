import Foundation

/// File overview:
/// Decides, from the text the writer goes on to type, whether an automatic fix was right. An auto-fix
/// is only a guess until the writer reacts: typing on past the fixed word confirms it, while the
/// original spelling coming back (Cmd+Z, or deleting the fix and retyping the word) rejects it.
///
/// Recording a fix as accepted the moment it is applied would let a wrong fix teach itself: the
/// personal history would boost the very correction the writer keeps undoing. So the coordinator
/// hands each auto-fix here and only records the outcome this tracker reports. Pure and value-typed,
/// so the rules are testable without a text field.

/// How the writer reacted to one automatic fix.
nonisolated struct AutoFixOutcome: Equatable {
    enum Kind: Equatable {
        /// The writer kept typing after the fix.
        case confirmed
        /// The typed spelling is back where the fix was.
        case reverted
        /// Another word stands where the fix was: neither what was typed nor what Cotabby made of
        /// it. The fix was wrong and the writer put in what they meant (`replacement`).
        case replaced
    }

    let kind: Kind
    let typo: String
    let fix: String
    /// The word the writer put in the fix's place; only for `.replaced`.
    var replacement: String?
}

nonisolated struct AutoFixOutcomeTracker {
    private struct Pending {
        let typo: String
        let fix: String
        /// Everything before the fixed word, as it was when the fix landed.
        let textBefore: String
        /// The field the fix was made in (its focus sequence), so text in another field that
        /// happens to begin the same way is never read as a verdict on this fix.
        var field: UInt64 = 0
        /// The field's Accessibility element, its other name. The number moves on when a message
        /// box grows a line, and a fix made on the line before was then dropped without a
        /// verdict: undoing it taught nothing.
        var element: String?

        func isIn(field: UInt64, element: String?) -> Bool {
            self.field == field || (self.element != nil && self.element == element)
        }
        /// True once the field has been seen holding the fix. Until then the typo still standing
        /// is the text from before the fix, not the writer putting it back.
        var wasSeen = false
    }

    /// Fixes waiting for a verdict; a writer rarely has more than one or two in flight.
    static let maximumPending = 4
    /// As many closing marks as the spelling check itself steps over after a word.
    static let mostMarksAfterAWord = 3

    private var pending: [Pending] = []

    var pendingCount: Int { pending.count }

    /// `precedingText` is the field before the caret right before the fix, ending in the typo and
    /// the space that triggered it.
    /// Capitalization fixes (`it` → `It`) are not tracked: the words match without case, so the fix
    /// would read as undone the moment it landed.
    ///
    /// A fix is also made before a comma or a period (`teh. `), and the marks stay where they
    /// are. They are stepped over here like the space: looking for the word right before the
    /// space found `eh.`, the fix was never tracked, and undoing it taught nothing.
    mutating func noteAutoFix(typo: String, fix: String, precedingText: String, field: UInt64 = 0, element: String? = nil) {
        guard typo.lowercased() != fix.lowercased() else { return }
        var trimmed = precedingText.reversed().drop { $0.isWhitespace }
        var marks = 0
        while marks < Self.mostMarksAfterAWord, let mark = trimmed.first, CurrentWordExtractor.trailingPunctuation.contains(mark) {
            trimmed = trimmed.dropFirst()
            marks += 1
        }
        let word = String(trimmed.prefix(typo.count).reversed())
        guard word.caseInsensitiveCompare(typo) == .orderedSame else { return }
        let textBefore = String(trimmed.dropFirst(typo.count).reversed())
        pending.append(Pending(typo: typo.lowercased(), fix: fix.lowercased(), textBefore: textBefore, field: field, element: element))
        if pending.count > Self.maximumPending { pending.removeFirst() }
    }

    /// True when `precedingText` ends in a word that has a fix on its way: the fix was typed and
    /// no read of the field has shown it yet, so this is the text from before the fix.
    ///
    /// A fix can be typed before the app has reported the word at all (an app that is slow to
    /// report is fixed from the keys). The app's late report of the unfixed word then looks like
    /// a fresh misspelling, and fixing it again would type backspaces over the word that is
    /// already right: `wich` made into `which`, then five more backspaces, leaves `wwhich`.
    func isAwaitingFix(in precedingText: String, field: UInt64 = 0, element: String? = nil) -> Bool {
        pending.contains { item in
            guard !item.wasSeen, item.isIn(field: field, element: element),
                  precedingText.hasPrefix(item.textBefore) else { return false }
            let rest = precedingText.dropFirst(item.textBefore.count)
            let word = rest.prefix { $0.isLetter || $0 == "'" || $0 == "’" }
            let after = rest.dropFirst(word.count)
            return word.lowercased() == item.typo && !after.isEmpty
                && after.allSatisfy { $0.isWhitespace || CurrentWordExtractor.trailingPunctuation.contains($0) }
        }
    }

    /// Reads the latest text before the caret and returns the fixes it settles. A fix whose earlier
    /// text was edited, or whose field changed, is dropped without a verdict.
    ///
    /// `trailingText` is the text after the caret, when the caller has it. It tells a fix the
    /// writer replaced from one they only typed in front of.
    mutating func observe(
        _ precedingText: String, field: UInt64 = 0, trailingText: String = "", element: String? = nil
    ) -> [AutoFixOutcome] {
        // The first word after the caret. When it is the fix, the fix still stands there and
        // the writer is typing in front of it.
        let wordAfterCaret = trailingText.drop(while: \.isWhitespace).prefix { $0.isLetter || $0 == "'" || $0 == "’" }.lowercased()
        var outcomes: [AutoFixOutcome] = []
        // An empty field is a message that was sent, or text that was cleared: what was fixed in
        // it is gone, and nothing typed afterwards says anything about that fix. A fix at the
        // very start of a message has no text before it, so every later text "begins with" it,
        // and the same slip in the next message was read as the first fix undone.
        guard !precedingText.allSatisfy(\.isWhitespace) else {
            pending = pending.filter { !$0.isIn(field: field, element: element) }
            return []
        }
        pending = pending.compactMap { item in
            var item = item
            guard item.isIn(field: field, element: element), precedingText.hasPrefix(item.textBefore) else { return nil }
            item.field = field
            // Both names are kept current: an app can give the box a new element first and a new
            // number later, and a fix that still carried the old element then matched neither.
            if let element { item.element = element }
            let rest = precedingText.dropFirst(item.textBefore.count)
            let word = rest.prefix { $0.isLetter || $0 == "'" || $0 == "’" }.lowercased()
            let wordIsFinished = rest.count > word.count
            // The fix, or a start of it that the typo does not share (`th` of `the`, typed as
            // `teh`): the writer is already backspacing through a fix that landed.
            if word == item.fix || (!word.isEmpty && item.fix.hasPrefix(word) && !item.typo.hasPrefix(word)) {
                item.wasSeen = true
            }
            if word == item.typo, wordIsFinished {
                // A read from before the fix landed shows the typo too; only a fix that was seen
                // and is gone again was undone.
                guard item.wasSeen else { return item }
                // The slip typed again in front of a fix that still stands is not the fix undone.
                if wordAfterCaret == item.fix { return nil }
                outcomes.append(AutoFixOutcome(kind: .reverted, typo: item.typo, fix: item.fix))
                return nil
            }
            if word == item.fix, Self.hasFinishedAnotherWord(after: rest.dropFirst(word.count)) {
                outcomes.append(AutoFixOutcome(kind: .confirmed, typo: item.typo, fix: item.fix))
                return nil
            }
            // A third word, finished, where the fix had been seen. Most wrong fixes end this way
            // (the writer deletes the fix and types what they meant, not the slip again), and
            // until this was reported they left no trace: nothing learned the right word, and
            // the count of undone fixes that tunes the threshold missed them.
            if item.wasSeen, wordIsFinished, !word.isEmpty, word != item.fix, word != item.typo {
                // The caret was moved to in front of the fix and a word typed there: the fix
                // still stands, behind the caret. Read as replaced, it took a habit down for a
                // word the writer never touched. The whole word is compared: `them` after the
                // caret is not `the` still standing.
                if wordAfterCaret == item.fix { return nil }
                outcomes.append(AutoFixOutcome(kind: .replaced, typo: item.typo, fix: item.fix, replacement: word))
                return nil
            }
            return item
        }
        return outcomes
    }

    /// At least one complete word follows (letters, then a space or punctuation).
    private static func hasFinishedAnotherWord(after tail: Substring) -> Bool {
        var sawLetters = false
        for character in tail {
            if character.isLetter {
                sawLetters = true
            } else if sawLetters {
                return true
            }
        }
        return false
    }
}
