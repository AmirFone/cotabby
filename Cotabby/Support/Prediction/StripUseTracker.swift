import Foundation

/// File overview:
/// What the word strip showed for one word, and what the writer did: the piece of the training
/// record that says whether the strip was right.
///
/// A pick alone says little. "The writer picked `throughout`" does not tell which slot it was in,
/// and every word the writer typed out themselves, with the right word sitting first in the strip
/// or missing from it, left no trace at all. `StripUseTracker` follows one word at a time and, when
/// the word is finished, hands back a `StripUse`: the words shown before any letter, the words
/// shown last, how many letters had been typed by then, the slot picked, if one was, and every
/// strip drawn on the way with the letters it was drawn for.
///
/// Why every strip and not only the first and last: the last strip is usually drawn when the word
/// is complete, and a complete word is never offered back, so "was the word in the last strip"
/// said no for most words whether the strip had been right three letters earlier or not. And the
/// letters matter as much as the words: a strip drawn for `hab` when `have` was meant is a
/// different failure from one drawn for `hav`.
///
/// Pure and small: `WordPredictionController` tells it what was shown, what the field holds, and
/// what was picked. It keeps the text before the current word and the strips drawn for that word.

/// One word's worth of strip history.
nonisolated struct StripUse: Equatable, Sendable {
    /// The sentence so far, before the word (empty at a sentence start).
    let before: String
    /// The word as the writer finished it, or the word picked.
    let word: String
    /// The strip before any letter of the word was typed; empty when none was shown then.
    let shownFirst: [String]
    /// The strip as it last stood for this word.
    let shownLast: [String]
    /// Letters of the word typed when `shownLast` was on screen.
    let lettersTyped: Int
    /// The slot the writer picked (0 is the first), or nil when they typed the word out.
    let pickedSlot: Int?
    /// Each strip drawn for this word, in order: the letters typed at that moment and the words
    /// shown. Empty in records from before this was kept.
    var draws: [Draw] = []
    /// How quick Cotabby was while this word was typed. Nil in records from before this was kept.
    var timing: Timing?
    /// The word the two-word preview would have shown after the word Tab typed last for this
    /// one (`NextWordPredictor.preview`). Only in the training record, set as it is written.
    var preview: NextWordPreview?

    /// The slowest moments of one word, in milliseconds. Durations only, no time of day.
    ///
    /// Why it is kept: the strip can be right and still be of no use when it comes late, and
    /// what makes it late (an app in front that answers Accessibility slowly, a busy Mac) is on
    /// the writer's machine and in none of the tests. A recorded day used to say what the strip
    /// showed and nothing about when.
    struct Timing: Equatable, Sendable, Codable {
        /// The longest a key of the word waited before Cotabby was handed it.
        var key = 0
        /// The longest a strip took to appear after the key it was drawn for.
        var strip = 0
        /// The longest read of the field while the word was typed.
        var read = 0
        /// The longest pass of the strip's language model while the word was typed.
        var model = 0
        /// Not a duration: how many times, while the word was typed, the app in front failed to
        /// answer a read in time and the field was kept all the same (`UnansweredReadGrace`).
        /// Each one used to take the strip down.
        var missed = 0
        /// The longest the app had shown nothing new while the writer typed on (`FrozenCaret`). Nil when
        /// it kept up, and in records from before this was kept.
        var frozen: Int?
    }

    struct Draw: Equatable, Sendable, Codable {
        /// The letters of the word typed when the strip was drawn ("" before the first).
        let typed: String
        let shown: [String]
    }
}

nonisolated struct StripUseTracker {
    /// The text before the word being typed; nil until the first text is seen and after a reset.
    private var base: String?
    private var first: [String] = []
    private var last: [String] = []
    private var lastLetters = 0
    private var draws: [StripUse.Draw] = []
    /// Nil until something was timed for the current word.
    private var timing: StripUse.Timing?
    /// A word was finished since the last `takeWordFinishedWithoutStrip` with no strip drawn for
    /// any of its letters. Such a word used to leave nothing in the record, so a day of "the strip
    /// did not show up" could not be told from a day of typing where none was needed.
    private var wordFinishedWithoutStrip = false

    /// Whether a word was finished with no strip since the last call; asking clears it.
    mutating func takeWordFinishedWithoutStrip() -> Bool {
        defer { wordFinishedWithoutStrip = false }
        return wordFinishedWithoutStrip
    }

    /// A key of the current word reached Cotabby `milliseconds` after it was pressed.
    mutating func note(keyHeardAfter milliseconds: Int) {
        var slowest = timing ?? .init()
        slowest.key = max(slowest.key, milliseconds)
        timing = slowest
    }

    /// A strip for the current word appeared `milliseconds` after its key.
    mutating func note(stripShownAfter milliseconds: Int) {
        var slowest = timing ?? .init()
        slowest.strip = max(slowest.strip, milliseconds)
        timing = slowest
    }

    /// A read of the field took `milliseconds` while the current word was typed.
    mutating func note(readTook milliseconds: Int) {
        var slowest = timing ?? .init()
        slowest.read = max(slowest.read, milliseconds)
        timing = slowest
    }

    /// The app in front left `count` more reads unanswered while the current word was typed.
    mutating func note(readsLeftUnanswered count: Int) {
        guard count > 0 else { return }
        var slowest = timing ?? .init()
        slowest.missed += count
        timing = slowest
    }

    /// A pass of the strip's language model took `milliseconds` while the current word was typed.
    mutating func note(modelPassTook milliseconds: Int) {
        var slowest = timing ?? .init()
        slowest.model = max(slowest.model, milliseconds)
        timing = slowest
    }

    /// The app had shown nothing new for `milliseconds` while the current word was typed.
    mutating func note(fieldFrozenFor milliseconds: Int) {
        var slowest = timing ?? .init()
        slowest.frozen = max(slowest.frozen ?? 0, milliseconds)
        timing = slowest
    }

    /// How much of the sentence so far is kept with a use.
    static let maximumBefore = 300
    /// More strips than any word gets letters; a word that is typed, deleted and retyped stops
    /// adding to its record here.
    static let maximumDraws = 24

    /// The strip drew `words` for the field text `text`. Returns the use of the word before, when
    /// this strip is the first for a new word.
    ///
    /// The strip is drawn from the key, before the field is read (`WordPredictionController
    /// .predictAhead`), so the strip for the next word arrives here before `typed` hears that the
    /// word before it is finished. This used to start the new word's record and throw the old
    /// one away unreported, which lost the strip record of nine words in ten.
    mutating func shown(_ words: [String], for text: String) -> StripUse? {
        let finished = typed(text)
        let (textBase, prefix) = Self.split(text)
        base = textBase
        if prefix.isEmpty { first = words }
        last = words
        lastLetters = prefix.count
        if draws.last != StripUse.Draw(typed: prefix, shown: words), draws.count < Self.maximumDraws {
            draws.append(.init(typed: prefix, shown: words))
        }
        return finished
    }

    /// The field now holds `text`. Returns the finished word's use when exactly one word was
    /// completed since the last call and a strip had been shown for it; nil while a word is still
    /// being typed, and after any other change (a deletion, a paste, another field), which simply
    /// starts over from the new text.
    mutating func typed(_ text: String) -> StripUse? {
        let (textBase, _) = Self.split(text)
        guard let previous = base else {
            base = textBase
            return nil
        }
        guard !Self.haveTheSameEnd(textBase, previous) else { return nil }
        defer {
            base = textBase
            first = []
            last = []
            lastLetters = 0
            draws = []
            timing = nil
        }
        guard let word = Self.wordFinished(after: previous, toMake: textBase) else { return nil }
        guard !first.isEmpty || !last.isEmpty else {
            wordFinishedWithoutStrip = true
            return nil
        }
        return StripUse(
            before: Self.sentenceSoFar(previous), word: String(word),
            shownFirst: first, shownLast: last, lettersTyped: lastLetters, pickedSlot: nil, draws: draws,
            timing: timing
        )
    }

    /// The writer picked `word` from slot `slot` of `shown`, with `textBefore` in the field (ending
    /// in the letters typed so far).
    mutating func picked(slot: Int?, word: String, shown: [String], textBefore: String) -> StripUse {
        let (textBase, prefix) = Self.split(textBefore)
        let sameWord = base.map { Self.haveTheSameEnd(textBase, $0) } ?? false
        let use = StripUse(
            before: Self.sentenceSoFar(textBase), word: word,
            shownFirst: sameWord ? first : [], shownLast: shown,
            lettersTyped: prefix.count, pickedSlot: slot, draws: sameWord ? draws : [],
            timing: timing
        )
        reset()
        return use
    }

    mutating func reset() {
        base = nil
        first = []
        last = []
        lastLetters = 0
        draws = []
        timing = nil
    }

    /// The text before the word in progress, and the letters of that word.
    private static func split(_ text: String) -> (base: String, prefix: String) {
        var start = text.endIndex
        while start > text.startIndex {
            let previous = text.index(before: start)
            guard isWordCharacter(text[previous]) else { break }
            start = previous
        }
        return (String(text[..<start]), String(text[start...]))
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character == "'" || character == "’"
    }

    /// Whether two texts before the caret are the same, judged by their last characters.
    ///
    /// The focus reader keeps only the last 8,192 UTF-16 units before the caret, so in a long
    /// note every key pushes a character out at the front and no two reads are equal as wholes.
    /// Compared whole, every read looked like a new text: the word's strips were wiped on each
    /// key, and no word typed past that point was ever recorded. The same tail length as
    /// `TextFromKeys` uses, for the same reason.
    private static func haveTheSameEnd(_ one: some StringProtocol, _ other: some StringProtocol) -> Bool {
        one.suffix(TextFromKeys.comparedTailLength) == other.suffix(TextFromKeys.comparedTailLength)
    }

    /// The word that turned `previous` into `textBase`, when one word and the marks after it are
    /// all that was added; nil after any other change.
    ///
    /// Read from the end, so only the added part and a bounded tail are looked at: `textBase` ends
    /// in the marks after the word (a base never ends in a letter), in front of them is the word,
    /// and what is left must end as `previous` does. Taking `previous` off the front instead
    /// needed the two to start at the same character, which a long note's reads never do, and
    /// counted every character of the field at each finished word.
    private static func wordFinished(after previous: String, toMake textBase: String) -> Substring? {
        let wordEnd = textBase.reversed().drop { !isWordCharacter($0) }.startIndex.base
        let beforeWord = textBase[..<wordEnd].reversed().drop(while: isWordCharacter).startIndex.base
        let word = textBase[beforeWord..<wordEnd]
        guard !word.isEmpty, haveTheSameEnd(textBase[..<beforeWord], previous) else { return nil }
        return word
    }

    /// The part of `text` after its last sentence end, without the space that follows it.
    ///
    /// Where a sentence ends is `NextWordPredictor`'s rule, so the record says the strip predicted
    /// from the sentence it did: cut at the dot of `e.g.`, the record began a new sentence where
    /// the strip saw none. A dot ends a sentence only with a space after it here. Cut at any dot,
    /// the text before a word typed after a web address began at the address's last dot
    /// (`com/team/page and`), which no longer looked like an address to the rule that keeps
    /// addresses out of the training record (`TrainingLog.isProse`), so the path was saved with
    /// the word.
    ///
    /// Only the end of the text is searched. Nothing more than `maximumBefore` characters back can
    /// be in the result, and walking back to the sentence start in a long message with no full
    /// stop counted the whole field at every finished word. The search reaches back over white
    /// space past that, so a sentence end hidden in it is still found.
    static func sentenceSoFar(_ text: String) -> String {
        let body = Substring(text)
        var floor = body.index(body.endIndex, offsetBy: -(maximumBefore + 1), limitedBy: body.startIndex) ?? body.startIndex
        while floor > body.startIndex, body[floor].isWhitespace { floor = body.index(before: floor) }
        // With no end found, the sentence began at or before `floor`, whose character is not
        // white space: the sentence is longer than what is kept and is cut below.
        let start = NextWordPredictor.lastSentenceEnd(in: body, notBefore: floor, dotNeedsASpace: true) ?? floor
        let sentence = body[start...].drop { $0.isWhitespace }
        var tail = sentence.suffix(maximumBefore)
        // Cut back to a whole word: cut by count alone, a long line with no full stop could
        // begin in the middle of a web address, and the half that was left no longer looked
        // like one to the rule that keeps addresses out of the record.
        if tail.count < sentence.count { tail = tail.drop { !$0.isWhitespace } }
        return String(tail).trimmingCharacters(in: .whitespaces)
    }
}
