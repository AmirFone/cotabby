import Combine
import Foundation

/// File overview:
/// The last few dozen uncommon words the writer finished: what they are writing about right now.
/// The word strip puts the newest one that fits the typed letters in front (`NextWordPredictor.withRecentWordFirst`), so `agreement`, typed twice in the last
/// paragraph, is the Tab word after `agr` even where the model and the long-term counts prefer
/// `agree`.
///
/// Why a plain least-recently-used list, and why 50: measured on two stretches of the writer's
/// own typing record. A list that forgets the oldest entry saves as many keys as one that weighs
/// every use by how long ago it was (+1.9% and +2.1% of keys against +2.0% and +2.0%), so the
/// simple rule won. Past 50 entries the savings hardly move while the wrong words in the Tab slot
/// keep growing (100 entries: 40% more of them for under 0.1 point of savings), and below 50 the
/// savings start to fall. A word typed fifty uncommon words ago is no longer the topic.
///
/// Those savings were counted too kindly: they credited the list at letters where the strip
/// was not up at all. Counted only where a strip was drawn, promoting every recent word saved
/// nothing (-0.06% to +0.05% on three days), and on the 0.4.30 record it put the wrong word in
/// the Tab slot twice as often as the right one. What the list still earns, it earns from
/// terms and names the model cannot rank, and from a dictionary word the model already ranked
/// lower in the strip (`NextWordPredictor.withRecentWordFirst`).
///
/// What goes in is decided by `WordListLearner`: never a spelling the engine flagged or the
/// writer corrected, which Tab otherwise typed back as the word.
///
/// Silent: nothing asks, nothing is shown, nothing is saved. It lives as long as the app runs
/// and starts empty at launch; the writer's lasting words are `PersonalPhraseModel` and `MyWords`.
/// It is never named to the language model either: it only reorders what the strip already
/// ranked, so its size costs the model nothing.
///
/// Owned by `CotabbyAppEnvironment`, fed by `WordPredictionController.onWordFinished`, and read
/// by the predictor it builds (`WordPredictionController.makePredictor`).
@MainActor
final class RecentWords: ObservableObject {
    static let capacity = 50
    /// Words this common are never remembered, and never pushed out of the Tab slot: `the` or
    /// `that` there is the model at its surest. The 300 most frequent words of the spelling
    /// dictionary, not the writer's own 300: excluding the writer's own favourites halved what
    /// the list saved, since those are exactly the words of the current topic.
    static let commonWordCount = 300
    /// A recent word comes to the front only after this many letters. After one or two the list
    /// matched the wrong word far too often and cost keys in every setting measured.
    static let lettersBeforeItLeads = 3

    /// Most recent last, lowercased. At most `capacity` entries, so a linear scan is cheaper
    /// than keeping an index in step.
    /// `@Published` so Settings shows the list as it changes.
    @Published private(set) var words: [String] = []
    /// The writer's latest spelling of an entry, by its lowercase key, for the entries with a
    /// capital after their first letter (`GetPerson`, `iOS`, `ETL`). The keys stay lowercase
    /// because the strip compares in lowercase (`NextWordPredictor.withRecentWordFirst`); this is
    /// only how the word is shown. A capital at the start alone is not kept: it says where the
    /// word stood (a sentence's start), not how it is written, and kept it would follow the word
    /// into the middle of the next sentence.
    private var spellings: [String: String] = [:]
    private let commonWords: Set<String>

    /// `commonWords`: the `commonWordCount` most frequent English words (`commonWords(in:)`).
    init(commonWords: Set<String>) {
        self.commonWords = commonWords
    }

    func isCommon(_ word: String) -> Bool {
        commonWords.contains(word.lowercased())
    }

    /// The writer finished `word`: it becomes the most recent entry, and the oldest goes when the
    /// list is full.
    func note(_ word: String) {
        let key = word.lowercased()
        guard Self.isWorthRemembering(key), !commonWords.contains(key) else { return }
        words.removeAll { $0 == key }
        words.append(key)
        spellings[key] = word.dropFirst().contains(where: \.isUppercase) ? word : nil
        guard words.count > Self.capacity else { return }
        for evicted in words.prefix(words.count - Self.capacity) { spellings[evicted] = nil }
        words.removeFirst(words.count - Self.capacity)
    }

    /// How the writer last wrote an entry with capitals inside it (`getperson` → `GetPerson`);
    /// nil for every other word, which the strip then recases as it does any word.
    func display(of key: String) -> String? {
        spellings[key]
    }

    /// The most recent entry that starts with `prefix` and is longer than it. Nil before
    /// `lettersBeforeItLeads` letters.
    func newest(startingWith prefix: String) -> String? {
        matches(startingWith: prefix).first
    }

    /// Every recent word longer than `prefix` that starts with it, newest first.
    func matches(startingWith prefix: String) -> [String] {
        let key = prefix.lowercased()
        guard key.count >= Self.lettersBeforeItLeads else { return [] }
        return words.reversed().filter { $0.count > key.count && $0.hasPrefix(key) }
    }

    func forget(_ word: String) {
        let key = word.lowercased()
        words.removeAll { $0 == key }
        spellings[key] = nil
    }

    func clear() {
        words = []
        spellings = [:]
    }

    /// Long enough to save a key, and not a string that looks like a secret or a number.
    ///
    /// The strip's words are letters today, but this list is meant to hold a username or an
    /// address too, and what reaches it must never be something a writer would not want offered
    /// back: a password typed into an ordinary field, a key, a card number. Those look random
    /// (`aK9$pL2xQ7`) or are mostly digits, where a username (`sam_rivera`) is words joined by
    /// a symbol.
    nonisolated static func isWorthRemembering(_ word: String) -> Bool {
        guard word.count >= lettersBeforeItLeads, word.contains(where: \.isLetter) else { return false }
        let digits = word.filter(\.isNumber).count
        guard digits * 2 < word.count, !word.contains(where: \.isWhitespace) else { return false }
        return !looksRandom(word)
    }

    /// Letters, digits and symbols mixed with no run of four letters in a row: nothing a person
    /// would read as a word. Usernames and addresses have such runs (`rivera`, `example`).
    nonisolated static func looksRandom(_ word: String) -> Bool {
        let hasDigit = word.contains(where: \.isNumber)
        let hasSymbol = word.contains { !$0.isLetter && !$0.isNumber }
        guard hasDigit || hasSymbol else { return false }
        var run = 0, longestRun = 0
        for character in word {
            run = character.isLetter ? run + 1 : 0
            longestRun = max(longestRun, run)
        }
        return longestRun < 4
    }

    /// The whole token the writer just ended with a space or a line break, when it is one the
    /// word strip's letter-only words never see: a username, an address, a branch name
    /// (`sam_rivera`, an email address). Nil for a plain word, which reaches the list as a
    /// finished word already, and when `now` is not `before` with the break added.
    ///
    /// Also nil for what is no name of anything: a number (`2026`), a dash, a word in brackets
    /// or quotes (`(hello)`). Marks around a token are trimmed on both sides, and what is left
    /// must be worth remembering (`isWorthRemembering`). These used to come through as tokens:
    /// most of the record's token notes were numbers, dashes and bracketed words.
    ///
    /// `before` and `now` are two reads of the text before the caret. A slow app can skip
    /// states, so `now` may also hold the token's last characters: what counts is that the
    /// break is the only new whitespace and it ends the text.
    ///
    /// Called on every read the strip believes, so it must not walk the field: a read is up to
    /// 8,192 UTF-16 units of a bridged `NSString`, where every whole-text count or comparison
    /// costs a millisecond or more. The two last-character tests come first, which ends nearly
    /// every read (one typed mid-word) at once. At a break only bounded tails are read: the
    /// UTF-16 lengths (free on a bridged string), the last `comparedTail` units of `before`
    /// against the same units of `now`, and a backward scan from the break to the token's start.
    nonisolated static func tokenFinished(before: String, now: String) -> String? {
        guard before.last.map({ !$0.isWhitespace }) ?? false, now.last?.isWhitespace == true,
              let added = textAdded(to: before, toMake: now),
              let firstBreak = added.firstIndex(where: \.isWhitespace),
              added[firstBreak...].allSatisfy(\.isWhitespace) else { return nil }
        let start = now[..<firstBreak].lastIndex(where: \.isWhitespace).map { now.index(after: $0) } ?? now.startIndex
        let finished = now[start..<firstBreak]
            .drop { openingMarks.contains($0) }
            .reversed().drop { closingMarks.contains($0) }.reversed()
        let trimmed = String(finished)
        guard trimmed.contains(where: { !$0.isLetter && $0 != "'" && $0 != "’" }),
              !trimmed.contains(where: proseDashes.contains), isWorthRemembering(trimmed) else { return nil }
        return trimmed
    }

    /// How much of `before`'s end is compared with `now` to take `now` as `before` plus more.
    /// A read that changed the text further back than this is taken as a continuation all the
    /// same; for a token ended at the caret that is harmless, and comparing the whole text was
    /// the cost.
    private nonisolated static let comparedTail = 256
    /// Joins two words of a sentence (`idea—which`), never the parts of a username or a branch name.
    private nonisolated static let proseDashes: Set<Character> = ["\u{2014}", "\u{2013}"]
    private nonisolated static let openingMarks: Set<Character> = ["(", "[", "{", "\"", "'", "“", "‘", "<"]
    private nonisolated static let closingMarks: Set<Character> = [",", ";", ":", "!", "?", ")", "]", "}", "\"", "'", "”", "’", ".", ">"]

    /// The most UTF-16 units one read can add to the last: the keys typed while a read is
    /// answered (`TextFromKeys.mostKeysDuringOneRead`), at up to two units each (an emoji).
    private nonisolated static let mostUnitsAddedPerRead = TextFromKeys.mostKeysDuringOneRead * 2

    /// What `now` has after `before`, when `now` is `before` with something added; nil otherwise.
    /// Counted in UTF-16 units from the end, so only the added part and a bounded tail are read.
    ///
    /// The growth in length is tried first, and then each small count of units in turn. Both
    /// reads are windows of the text before the caret (`FocusSnapshotResolver.caretTextWindow`):
    /// in a note longer than a window, its beginning moves on in steps (`CaretWindowStart`), and
    /// at such a move the later read is the shorter one although a space was added. Taken from
    /// the length alone, the token finished there was not noticed.
    private nonisolated static func textAdded(to before: String, toMake now: String) -> Substring? {
        let growth = now.utf16.count - before.utf16.count
        let tail = before.utf16.suffix(comparedTail)
        // A read that grew is `before` plus its growth or nothing. One that did not is searched
        // only if the window can have moved on between the two: same length, or about one step
        // less. Any other shorter read had something taken off.
        let canHaveMovedOn = growth == 0 || (1...mostUnitsAddedPerRead).contains(growth + CaretWindowStart.step)
        let counts = growth > 0 ? [growth] : canHaveMovedOn && now != before ? Array(1...mostUnitsAddedPerRead) : []
        for addedUnits in counts where addedUnits < now.utf16.count {
            let joint = now.utf16.index(now.utf16.endIndex, offsetBy: -addedUnits)
            // A joint inside a character (a combining mark typed after `before`'s last letter) is
            // not `before` plus more: that letter itself changed.
            if joint.samePosition(in: now) != nil, now.utf16[..<joint].suffix(comparedTail).elementsEqual(tail) {
                return now[joint...]
            }
        }
        return nil
    }

    /// A token's outline for the training record, never its text: letters become `a`, digits `9`,
    /// the symbols that join a username or an address stay, anything else is `?`, and repeats
    /// fold (an address at a .com site → `a.a@a.a`). With its length beside it, enough to count
    /// how often the writer types addresses and handles, and nothing to read them back from.
    nonisolated static func shape(of token: String) -> String {
        var shape = ""
        for character in token {
            let mark: Character = character.isLetter ? "a" : character.isNumber ? "9" : "@._-/+#".contains(character) ? character : "?"
            if shape.last != mark || !(mark == "a" || mark == "9") { shape.append(mark) }
        }
        return shape
    }

    /// The `commonWordCount` most frequent words of a frequency list (`word count` per line,
    /// most frequent first, as the bundled spelling dictionary is).
    nonisolated static func commonWords(inFrequencyList contents: String) -> Set<String> {
        var words: Set<String> = []
        // Only the head of the list is split: the whole of it is 80,000 lines.
        for line in contents.split(separator: "\n", maxSplits: commonWordCount * 2) where words.count < commonWordCount {
            if let word = line.split(separator: " ").first { words.insert(word.lowercased()) }
        }
        return words
    }

    nonisolated static func commonWords(in bundle: Bundle = .main) -> Set<String> {
        guard let url = bundle.url(forResource: SpellingDictionaryLanguage.english.resourceName, withExtension: "txt"),
              let contents = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return commonWords(inFrequencyList: contents)
    }
}
