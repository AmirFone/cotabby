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
        /// Everything before the fixed word: as it was when the fix landed, and as it reads
        /// since if one earlier word was edited (`textBefore(_:withOneWordEditedIn:)`).
        var textBefore: String
        /// The field the fix was made in (its focus sequence), so text in another field that
        /// happens to begin the same way is never read as a verdict on this fix.
        var field: UInt64 = 0
        /// The field's Accessibility element, its other name. The number moves on when a message
        /// box grows a line, and a fix made on the line before was then dropped without a
        /// verdict: undoing it taught nothing.
        var element: String?
        /// The typed word and the fix as they were written, for a fix that only added a capital:
        /// the two read the same without case, so the case is all that tells them apart.
        var typedAs = ""
        var fixedAs = ""

        var isCapitalOnly: Bool { typo == fix }

        func isIn(field: UInt64, element: String?) -> Bool {
            self.field == field || (self.element != nil && self.element == element)
        }
        /// True once the field has been seen holding the fix. Until then the typo still standing
        /// is the text from before the fix, not the writer putting it back.
        var wasSeen = false
        /// True when the last read that reached as far as the fix showed it standing.
        var stoodAtTheLastRead = false
    }

    /// Fixes waiting for a verdict; a writer rarely has more than one or two in flight.
    static let maximumPending = 4
    /// As many closing marks as the spelling check itself steps over after a word.
    static let mostMarksAfterAWord = 3

    private var pending: [Pending] = []
    /// Capitals added to words spelled right. Kept apart: they are only ever judged undone, never
    /// confirmed, so they take no part in what the rest of the tracker answers.
    private var capitals: [Pending] = []

    var pendingCount: Int { pending.count }

    /// `precedingText` is the field before the caret right before the fix, ending in the typo and
    /// the space that triggered it.
    /// A capital added to a word that is spelled right (`yeah` → `Yeah`) is watched for being taken
    /// back, by its case, since the words match without it. A Shift slip fixed by shape (`THe`) and
    /// the pronoun are not: undoing those says nothing about a word the writer wants left lowercase.
    ///
    /// A fix is also made before a comma or a period (`teh. `), and the marks stay where they
    /// are. They are stepped over here like the space: looking for the word right before the
    /// space found `eh.`, the fix was never tracked, and undoing it taught nothing.
    mutating func noteAutoFix(typo: String, fix: String, precedingText: String, field: UInt64 = 0, element: String? = nil) {
        let isCapitalOnly = typo.lowercased() == fix.lowercased()
        guard !isCapitalOnly || Self.isSentenceCapital(typo: typo, fix: fix) else { return }
        var trimmed = precedingText.reversed().drop { $0.isWhitespace }
        var marks = 0
        while marks < Self.mostMarksAfterAWord, let mark = trimmed.first, CurrentWordExtractor.trailingPunctuation.contains(mark) {
            trimmed = trimmed.dropFirst()
            marks += 1
        }
        let word = String(trimmed.prefix(typo.count).reversed())
        guard word.caseInsensitiveCompare(typo) == .orderedSame else { return }
        let textBefore = String(trimmed.dropFirst(typo.count).reversed())
        let item = Pending(
            typo: typo.lowercased(), fix: fix.lowercased(), textBefore: textBefore, field: field, element: element,
            typedAs: typo, fixedAs: fix
        )
        if isCapitalOnly {
            capitals.append(item)
            if capitals.count > Self.maximumPending { capitals.removeFirst() }
        } else {
            pending.append(item)
            if pending.count > Self.maximumPending { pending.removeFirst() }
        }
    }

    private static func isSentenceCapital(typo: String, fix: String) -> Bool {
        guard typo == typo.lowercased(), let first = typo.first, first.isLetter, typo.lowercased() != "i",
              !typo.lowercased().hasPrefix("i'"), !typo.lowercased().hasPrefix("i’") else { return false }
        return fix == first.uppercased() + typo.dropFirst()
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
                  let textBefore = CaretWindowStart.realigned(item.textBefore, to: precedingText),
                  precedingText.hasPrefix(textBefore) else { return false }
            let rest = precedingText.dropFirst(textBefore.count)
            let word = rest.prefix { $0.isLetter || $0 == "'" || $0 == "’" }
            let after = rest.dropFirst(word.count)
            return word.lowercased() == item.typo && !after.isEmpty
                && after.allSatisfy { $0.isWhitespace || CurrentWordExtractor.trailingPunctuation.contains($0) }
        }
    }

    /// Reads the latest text before the caret and returns the fixes it settles. A fix whose
    /// field changed, or whose earlier text was rewritten, is dropped without a verdict.
    ///
    /// `trailingText` is the text after the caret, when the caller has it. It tells a fix the
    /// writer replaced from one they only typed in front of, and a line that was sent from a
    /// caret moved to the start of a line that is still there.
    ///
    /// `sentLine` is the line Return was pressed on, when the field now reads as empty and
    /// the keys say that is why (`settleFixesInTextThatIsGone`).
    ///
    /// One fix in five used to be dropped here without a verdict, and those were wrong four
    /// times as often as the rest: the wrong ones were the ones that taught nothing. Each way
    /// of losing one has its own rule now (`step`, `settleFixesInTextThatIsGone`).
    mutating func observe(
        _ precedingText: String, field: UInt64 = 0, trailingText: String = "", element: String? = nil, sentLine: String? = nil
    ) -> [AutoFixOutcome] {
        guard !precedingText.allSatisfy(\.isWhitespace) else {
            // The caret at the start of a line that still has text is not that line sent.
            guard trailingText.allSatisfy(\.isWhitespace) else { return [] }
            return settleFixesInTextThatIsGone(sentLine: sentLine, field: field, element: element)
        }
        var outcomes: [AutoFixOutcome] = []
        func judged(_ item: Pending) -> Pending? {
            guard item.isIn(field: field, element: element) else { return nil }
            var item = item
            item.field = field
            // Both names are kept current: an app can give the box a new element first and a new
            // number later, and a fix that still carried the old element then matched neither.
            if let element { item.element = element }
            item.textBefore = CaretWindowStart.realigned(item.textBefore, to: precedingText) ?? item.textBefore
            switch Self.step(for: &item, precedingText: precedingText, trailingText: trailingText) {
            case .wait:
                return item
            case .drop:
                return nil
            case .settle(let outcome):
                outcomes.append(outcome)
                return nil
            }
        }
        pending = pending.compactMap(judged)
        let before = outcomes.count
        capitals = capitals.compactMap(judged)
        outcomes = Array(outcomes[..<before]) + outcomes[before...].filter { $0.kind == .reverted }
        return outcomes
    }

    /// An empty field is a message that was sent, or text that was cleared: what was fixed in
    /// it is gone, and nothing typed afterwards says anything about that fix. A fix at the
    /// very start of a message has no text before it, so every later text "begins with" it,
    /// and the same slip in the next message was read as the first fix undone.
    ///
    /// A fix that was standing in a line the writer sent is confirmed by that. It used to
    /// need another finished word after it, so a fix to the last word of a message could
    /// never be confirmed, and the words that end messages (`here`, `right`, `it`) never
    /// became habits however often they were fixed.
    ///
    /// Only a sent line says so. A field also reads as empty after Select All and Delete,
    /// which is what a writer does to a message a wrong fix has spoiled, and for a moment
    /// while some apps redraw. Confirmed by those, a wrong fix to a name counted towards a
    /// habit and the name was unlearned. So the line Return was pressed on is asked for, and
    /// the fix has to stand in it as well as in the last read: Backspace held into the fix
    /// and Return pressed before a read showed it is not a fix that was kept.
    private mutating func settleFixesInTextThatIsGone(sentLine: String?, field: UInt64, element: String?) -> [AutoFixOutcome] {
        var outcomes: [AutoFixOutcome] = []
        capitals = capitals.filter { !$0.isIn(field: field, element: element) }
        pending = pending.filter { item in
            guard item.isIn(field: field, element: element) else { return true }
            if item.wasSeen, item.stoodAtTheLastRead, let sentLine, Self.stands(item, in: sentLine) {
                outcomes.append(AutoFixOutcome(kind: .confirmed, typo: item.typo, fix: item.fix))
            }
            return false
        }
        return outcomes
    }

    /// Without case: an app may have capitalized the first word since the fix was made.
    private static func stands(_ item: Pending, in line: String) -> Bool {
        let line = line.lowercased()
        let before = item.textBefore.lowercased()
        return line.hasPrefix(before) && rest(line.dropFirst(before.count), afterFix: item.fix) != nil
    }

    private enum Step {
        case wait
        case drop
        case settle(AutoFixOutcome)
    }

    /// Finds the fix's place in a read that does not begin with the text before it. Nil when
    /// the place is found and the read reaches it; otherwise what to do with the fix.
    private static func stepWithoutThePlace(of item: inout Pending, precedingText: String, trailingText: String) -> Step? {
        if item.textBefore.hasPrefix(precedingText) {
            return stepForAShortRead(of: &item, missing: item.textBefore.dropFirst(precedingText.count))
        }
        let text = precedingText + trailingText
        guard let moved = textBefore(item.textBefore, withOneWordEditedIn: text, typo: item.typo, fix: item.fix),
              isStillThere(item, after: text.dropFirst(moved.count)) else { return .drop }
        item.textBefore = moved
        // The caret is still back at the word that was edited.
        return precedingText.hasPrefix(moved) ? nil : .wait
    }

    /// A read that is only short of the text before the fix: an app that is behind, or
    /// Backspace held past the fix. The fix is not judged by it, and not forgotten: the slip
    /// typed again right after is still the fix undone.
    ///
    /// Only as far back as the word before the fix. A writer who deletes further is
    /// rewording, and the same slip in the new wording (their slips recur) is a new slip, not
    /// the old fix undone: counted as that, it took a habit down and marked the word as one
    /// to leave alone. A fix no read has shown yet waits however short the read: that is an
    /// app that is behind.
    private static func stepForAShortRead(of item: inout Pending, missing: Substring) -> Step {
        item.stoodAtTheLastRead = false
        guard item.wasSeen else { return .wait }
        return missing.dropLast().contains(where: \.isWhitespace) ? .drop : .wait
    }

    /// Whether the fix can be followed to the place one edited word has moved it to: it
    /// stands there, or no read has shown it yet and the slip (or nothing) is there still.
    ///
    /// Without this the move was taken on trust, and "one earlier word edited" is also what a
    /// reworded neighbour looks like: `most of` made into `more for` read as `most` edited and
    /// the fix `of` replaced by `for`, which took the habit down and taught the opposite fix.
    private static func isStillThere(_ item: Pending, after there: Substring) -> Bool {
        if rest(there, afterFix: item.fix) != nil { return true }
        return !item.wasSeen && (there.allSatisfy(\.isWhitespace) || there.lowercased().hasPrefix(item.typo))
    }

    private static func step(for item: inout Pending, precedingText: String, trailingText: String) -> Step {
        if !precedingText.hasPrefix(item.textBefore),
           let step = stepWithoutThePlace(of: &item, precedingText: precedingText, trailingText: trailingText) {
            return step
        }
        let rest = precedingText.dropFirst(item.textBefore.count)
        let shown = rest.prefix { $0.isLetter || $0 == "'" || $0 == "’" }
        let word = shown.lowercased()
        if item.isCapitalOnly, word == item.typo, shown != item.fixedAs {
            item.stoodAtTheLastRead = false
            return stepForTheWordWithoutItsCapital(shown: shown, rest: rest, of: item)
        }
        let afterFix = Self.rest(rest, afterFix: item.fix)
        // The fix, or a start of it that the typo does not share (`th` of `the`, typed as
        // `teh`): the writer is already backspacing through a fix that landed.
        if afterFix != nil || (!word.isEmpty && item.fix.hasPrefix(word) && !item.typo.hasPrefix(word)) {
            item.wasSeen = true
        }
        item.stoodAtTheLastRead = afterFix != nil
        if let afterFix {
            guard hasFinishedAnotherWord(after: afterFix) else { return .wait }
            return .settle(AutoFixOutcome(kind: .confirmed, typo: item.typo, fix: item.fix))
        }
        // A read from before the fix landed shows the typo too; only a fix that was seen and
        // is gone again was undone or replaced.
        guard item.wasSeen, rest.count > word.count, !word.isEmpty else { return .wait }
        return stepForAnotherWord(word, inPlaceOf: &item, precedingText: precedingText, trailingText: trailingText)
    }

    /// A capital the fix added is missing from the word where the fix was. A read that shows it
    /// unfinished or from before the fix proves nothing; the writer's own word finished again after the
    /// fix was seen is the capital taken back. Any other casing is the app's or the writer's own doing.
    private static func stepForTheWordWithoutItsCapital(shown: Substring, rest: Substring, of item: Pending) -> Step {
        guard shown == item.typedAs else { return .drop }
        guard item.wasSeen, rest.count > shown.count else { return .wait }
        return .settle(AutoFixOutcome(kind: .reverted, typo: item.typo, fix: item.fix))
    }

    /// `word` stands finished where a fix that had been seen was typed, and is not the fix.
    private static func stepForAnotherWord(
        _ word: String, inPlaceOf item: inout Pending, precedingText: String, trailingText: String
    ) -> Step {
        // The first word of a fix that made two words of one (`alot` to `a lot`), with the
        // second being retyped, is not another word in the fix's place.
        guard !item.fix.hasPrefix(word + " ") else { return .wait }
        // The caret was moved to in front of the fix and a word typed there (the slip again,
        // or any word): the fix still stands, behind the caret. Read as undone or replaced,
        // it took a habit down for a word the writer never touched. The whole word is
        // compared: `them` after the caret is not `the` still standing.
        if Self.rest(trailingText.drop(while: \.isWhitespace), afterFix: item.fix) != nil {
            guard precedingText.last?.isWhitespace == true else { return .drop }
            item.textBefore = precedingText
            return .wait
        }
        if word == item.typo { return .settle(AutoFixOutcome(kind: .reverted, typo: item.typo, fix: item.fix)) }
        guard !item.isCapitalOnly else { return .drop }
        // A third word, finished, where the fix had been seen. Most wrong fixes end this way
        // (the writer deletes the fix and types what they meant, not the slip again), and
        // until this was reported they left no trace: nothing learned the right word, and
        // the count of undone fixes that tunes the threshold missed them.
        return .settle(AutoFixOutcome(kind: .replaced, typo: item.typo, fix: item.fix, replacement: word))
    }

    /// What follows `fix` when `text` begins with it as whole words; nil when it does not.
    ///
    /// The fix is compared whole, not word by word: a fix that makes two words of one
    /// (`alot` to `a lot`) was never seen standing by a check that read one word, and none
    /// of those fixes ever got a verdict.
    private static func rest(_ text: Substring, afterFix fix: String) -> Substring? {
        guard text.prefix(fix.count).lowercased() == fix else { return nil }
        let tail = text.dropFirst(fix.count)
        if let next = tail.first, next.isLetter || next == "'" || next == "’" { return nil }
        return tail
    }

    /// The text before a fix after one earlier word was changed where it stood; nil when
    /// `text` differs from `old` in any other way.
    ///
    /// Any change before a fix used to drop it. Most such changes say nothing against the
    /// fix: the app capitalized the first word of the sentence or made `im` into `I'm`, or
    /// the writer went back and mended one letter. The fix is then still where it was, one
    /// word edited earlier, and is judged as before from the text as it now reads.
    ///
    /// Only that much. A word inserted, two words joined, a pasted line or a reworded
    /// stretch moves the fix to a place that cannot be told from here, and the fix is
    /// dropped as it always was.
    static func textBefore(_ old: String, withOneWordEditedIn text: String, typo: String, fix: String) -> String? {
        var oldIndex = old.startIndex
        var newIndex = text.startIndex
        while oldIndex < old.endIndex, newIndex < text.endIndex, old[oldIndex] == text[newIndex] {
            old.formIndex(after: &oldIndex)
            text.formIndex(after: &newIndex)
        }
        guard oldIndex < old.endIndex else { return nil }
        var start = oldIndex
        while start > old.startIndex, !old[old.index(before: start)].isWhitespace { old.formIndex(before: &start) }
        var end = oldIndex
        while end < old.endIndex, !old[end].isWhitespace { old.formIndex(after: &end) }
        let oldWord = old[start..<end].lowercased()
        let rest = old[end...]
        guard !oldWord.isEmpty, !rest.isEmpty else { return nil }
        let newStart = text.index(newIndex, offsetBy: -old.distance(from: start, to: oldIndex))
        let newWord = text[newStart...].prefix { !$0.isWhitespace }
        let typed = newWord.lowercased()
        // `sawthe`: the fix or the slip joined onto the word before it is not that word edited.
        guard !typed.isEmpty, !typed.hasSuffix(typo), !typed.hasSuffix(fix),
              SelfCorrectionDetector.editDistance(Array(oldWord), Array(typed)) <= max(2, oldWord.count / 3),
              text[newWord.endIndex...].hasPrefix(rest) else { return nil }
        return String(text[..<newWord.endIndex]) + rest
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
