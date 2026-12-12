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
        if words.count > Self.capacity { words.removeFirst(words.count - Self.capacity) }
    }

    /// The most recent entry that starts with `prefix` and is longer than it. Nil before
    /// `lettersBeforeItLeads` letters.
    func newest(startingWith prefix: String) -> String? {
        let key = prefix.lowercased()
        guard key.count >= Self.lettersBeforeItLeads else { return nil }
        return words.last { $0.count > key.count && $0.hasPrefix(key) }
    }

    func forget(_ word: String) {
        let key = word.lowercased()
        words.removeAll { $0 == key }
    }

    func clear() {
        words = []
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
    /// `before` and `now` are two reads of the text before the caret. A slow app can skip
    /// states, so `now` may also hold the token's last characters: what counts is that the
    /// break is the only new whitespace and it ends the text.
    nonisolated static func tokenFinished(before: String, now: String) -> String? {
        guard before.last.map({ !$0.isWhitespace }) ?? false, now.hasPrefix(before), now.count > before.count,
              now.last?.isWhitespace == true else { return nil }
        let added = now.dropFirst(before.count)
        guard let firstBreak = added.firstIndex(where: \.isWhitespace),
              added[firstBreak...].allSatisfy(\.isWhitespace) else { return nil }
        let lastPiece = now[..<firstBreak]
            .split(whereSeparator: \.isWhitespace).last.map(String.init) ?? ""
        let trimmed = String(lastPiece.reversed().drop { ",;:!?)\"'”’.".contains($0) }.reversed())
        guard trimmed.contains(where: { !$0.isLetter && $0 != "'" && $0 != "’" }) else { return nil }
        return trimmed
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
