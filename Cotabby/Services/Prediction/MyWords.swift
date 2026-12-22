import Combine
import Foundation

/// File overview:
/// The writer's own word list ("My Words"): words they chose to keep, most of them words they
/// kept having to correct. Every word on it is named to the word strip's language model, in one
/// line read before anything else, so the model expects those words and the strip offers them
/// with fewer letters typed, before there is a chance to misspell them.
///
/// Why a list the writer is asked about, and not something learned silently: a dictation app's
/// custom vocabulary works the same way (correct a word five times and it offers to add it), and
/// the writer asked for exactly that. Asking keeps them in charge of what the model is told: one
/// accidental retype does not put a word in front of every sentence they write. And it is worth
/// it: on the tuning passages, naming thirty long, often-misspelled words to the model put each
/// first in the strip 74.0% of the times it was being typed, against 67.2% unnamed, and listed
/// 86.7% against 82.1%, while the first suggestion for every other word was right as often as
/// before (`Tools/prediction/README.md`, `LM_WORDS`).
///
/// What counts as a correction: the writer going back and retyping a misspelled word, changing an
/// automatic fix into another word, undoing one, or picking a word from the spelling bar. A fix
/// Cotabby made that the writer kept is not counted: nothing had to be corrected. After
/// `correctionsBeforeOffer` corrections to the same word the app offers to add it
/// (`MyWordsOfferController`); a word turned down is not offered again. The writer can add and
/// remove words in Settings.
///
/// Owned by `CotabbyAppEnvironment` for the app's lifetime; stored in UserDefaults on this Mac.
@MainActor
final class MyWords: ObservableObject {
    static let wordsKey = "cotabbyMyWords"
    static let correctionsKey = "cotabbyMyWordsCorrections"
    static let declinedKey = "cotabbyMyWordsDeclined"
    static let usesKey = "cotabbyMyWordsUses"
    static let neverSuggestKey = "cotabbyNeverSuggest"
    /// The second way onto the list: a name, an address or a term typed the same way this many
    /// times, on at least `daysBeforeOffer` different days. On the writer's record that asks two
    /// to six times a week; three uses asked eleven to twenty-four times, too often to answer.
    static let usesBeforeOffer = 5
    /// Days, not uses alone: fifty uses in one afternoon is one task, and asking on the first day
    /// would ask about everything that task needed at once.
    static let daysBeforeOffer = 2
    /// Words whose uses are being counted. Past this the least used are dropped.
    static let mostWordsCounted = 400

    /// Corrections to one word before it is offered. Three, not the five of a dictation app: a
    /// word misspelled three times in a fortnight (the writer's exports had 47 of them) is a word
    /// they will misspell again, and each correction they make is several keys.
    static let correctionsBeforeOffer = 3
    /// The newest words named to the model. Every word is read before every answer; a few dozen
    /// cost the model nothing noticeable, hundreds would blur what each one is worth.
    static let wordsNamedToModel = 40
    /// Words of fewer letters are rarely misspelled in a way the model could help with.
    static let shortestWord = 3
    /// The shortest word the app offers to add by itself. A listed word helps through the word
    /// strip, and the strip is used for what it saves: in two recorded weeks a word with five
    /// or more letters still to type was picked more than half the time, one with three or
    /// fewer under 6%. So the offer for `the`, `this` or `from` asked the writer a question
    /// whose answer changed nothing, three corrections after they had slipped on one of the
    /// commonest words there is, and it kept coming. Short slips are put right another way:
    /// the fix is made for the writer once they have made it three times running
    /// (`PersonalCorrectionMemory.settledFix`). A short word can still be added in Settings.
    static let shortestWordOffered = 6

    /// Oldest first, as the writer spells them.
    @Published private(set) var words: [String] {
        didSet {
            modelLine = Self.line(for: Self.wordsForTheModel(words))
            lowercasedWords = Set(words.map { $0.lowercased() })
        }
    }
    /// The list in lowercase. Kept for the spelling gate, which asks about it several times a key.
    private var lowercasedWords: Set<String> = []
    /// The line for this writer's newest words. Kept, not built on demand: the language model's
    /// service asks for it on every key, and the list changes a few times a week.
    private(set) var modelLine = ""
    private var corrections: [String: Int]
    private var declined: Set<String>
    /// Uses of a word not on the list yet, by day (`noteUse`): lowercased word → day → uses.
    private var uses: [String: [String: Int]]
    /// Words the writer told the strip never to offer, lowercased (`neverSuggest`).
    @Published private(set) var neverSuggested: Set<String>
    /// The writer's recent words, shown beside this list in Settings. Held here so the section
    /// that shows this list can show that one too, without another object passed down the
    /// Settings views; the strip reads it through its own reference.
    var recentWords: RecentWords?
    private let defaults: UserDefaults
    /// Whether what changed is stored off the main thread (`PersonalDataDisk.set`), as the app does.
    private let writesInBackground: Bool

    init(defaults: UserDefaults = .standard, writesInBackground: Bool = false) {
        self.defaults = defaults
        self.writesInBackground = writesInBackground
        words = defaults.stringArray(forKey: Self.wordsKey) ?? []
        corrections = defaults.dictionary(forKey: Self.correctionsKey) as? [String: Int] ?? [:]
        declined = Set(defaults.stringArray(forKey: Self.declinedKey) ?? [])
        uses = defaults.dictionary(forKey: Self.usesKey) as? [String: [String: Int]] ?? [:]
        neverSuggested = Set(defaults.stringArray(forKey: Self.neverSuggestKey) ?? [])
        // `didSet` does not run for the value set in `init`.
        modelLine = Self.line(for: Self.wordsForTheModel(words))
        lowercasedWords = Set(words.map { $0.lowercased() })
    }

    /// Main-actor stores deallocated inside app-hosted tests need a nonisolated deinit; see
    /// `SuggestionQualityMetricsStore`.
    nonisolated deinit {}

    /// The newest plain words of the list. A username or an address is never named to the model:
    /// it is not language, and the strip offers it from the list directly (`token(startingWith:)`).
    nonisolated static func wordsForTheModel(_ words: [String]) -> [String] {
        Array(words.filter(isPlainWord).suffix(wordsNamedToModel))
    }

    /// The line the language model reads first: `My words: necessary, rhythm.` and a line break.
    /// Empty without words, so a writer with none has the model read exactly what it read before.
    nonisolated static func line(for words: [String]) -> String {
        words.isEmpty ? "" : "My words: " + words.joined(separator: ", ") + ".\n"
    }

    /// The words named in a text the model reads, when it starts with the line (`line(for:)`),
    /// lowercased; empty otherwise. The language model's own code reads them back from there
    /// (`TextVocabulary`), since the text is all that reaches it.
    nonisolated static func listedWords(inTextRead text: String) -> Set<String> {
        let opening = "My words: "
        guard text.hasPrefix(opening), let end = text.range(of: ".\n") else { return [] }
        let names = text[text.index(text.startIndex, offsetBy: opening.count)..<end.lowerBound]
        return Set(names.components(separatedBy: ", ").map { $0.lowercased() })
    }

    func contains(_ word: String) -> Bool {
        lowercasedWords.contains(word.lowercased())
    }

    /// Whether these letters, in lowercase, are the start of a listed word (or the whole of one).
    func hasWord(startingWith lowercasedLetters: String) -> Bool {
        lowercasedWords.contains { $0.hasPrefix(lowercasedLetters) }
    }

    /// The newest listed username or address (anything not a plain word) that starts with these
    /// letters and is longer, once `RecentWords.lettersBeforeItLeads` letters are typed. Plain
    /// words need no such lookup: the model is told them.
    func token(startingWith prefix: String) -> String? {
        let key = prefix.lowercased()
        guard key.count >= RecentWords.lettersBeforeItLeads else { return nil }
        return words.last { !Self.isPlainWord($0) && $0.count > key.count && $0.lowercased().hasPrefix(key) }
    }

    /// The writer typed `word` on `day` (any string naming the calendar day). Returns the word
    /// when this use is the one that makes it worth asking about (`usesBeforeOffer` uses on
    /// `daysBeforeOffer` days), nil otherwise. Whether the word is a name, an address or a term
    /// at all is the caller's to say: this only counts.
    func noteUse(of word: String, onDay day: String) -> String? {
        let key = word.lowercased()
        guard word.count >= Self.shortestWordOffered, Self.isWordWorthListing(word), !contains(word),
              !declined.contains(key) else { return nil }
        var days = uses[key] ?? [:]
        days[day, default: 0] += 1
        let total = days.values.reduce(0, +)
        guard total >= Self.usesBeforeOffer, days.count >= Self.daysBeforeOffer else {
            uses[key] = days
            if uses.count > Self.mostWordsCounted { dropLeastUsed() }
            store(uses, forKey: Self.usesKey)
            return nil
        }
        uses[key] = nil
        store(uses, forKey: Self.usesKey)
        return word
    }

    private func dropLeastUsed() {
        let ranked = uses.sorted { $0.value.values.reduce(0, +) < $1.value.values.reduce(0, +) }
        for (word, _) in ranked.prefix(uses.count - Self.mostWordsCounted) { uses[word] = nil }
    }

    /// The writer corrected something into `word`. Returns the word when this correction is the
    /// one that makes it worth offering, nil otherwise. Counting starts again after an offer, so
    /// an offer that was dismissed without an answer comes back only after as many corrections.
    func noteCorrection(to word: String) -> String? {
        let key = word.lowercased()
        guard word.count >= Self.shortestWordOffered, Self.isWordWorthListing(word), !contains(word),
              !declined.contains(key) else { return nil }
        let count = (corrections[key] ?? 0) + 1
        guard count >= Self.correctionsBeforeOffer else {
            corrections[key] = count
            store(corrections, forKey: Self.correctionsKey)
            return nil
        }
        corrections[key] = nil
        store(corrections, forKey: Self.correctionsKey)
        return word
    }

    /// The writer chose "Don't Suggest" on a strip word: it leaves this list and the recent words,
    /// is never offered by the strip again (`isNeverSuggested`), and is never asked about.
    func neverSuggest(_ word: String) {
        let key = word.lowercased()
        neverSuggested.insert(key)
        words.removeAll { $0.lowercased() == key }
        declined.insert(key)
        uses[key] = nil
        recentWords?.forget(key)
        save()
    }

    func isNeverSuggested(_ word: String) -> Bool {
        neverSuggested.contains(word.lowercased())
    }

    /// Puts the word on the list when it is worth listing (`isWordWorthListing`); otherwise nothing
    /// is listed, and a caller with a text field checks that first to keep what was typed.
    ///
    /// A word the strip was told never to offer is allowed again whatever its length: a short word
    /// (`to`, `of`) is never listed, and Don't Suggest on one would otherwise have no way back.
    func add(_ word: String) {
        let word = word.trimmingCharacters(in: .whitespacesAndNewlines)
        allowAgain(word)
        guard Self.isWordWorthListing(word), !contains(word) else { return }
        words.append(word)
        declined.remove(word.lowercased())
        corrections[word.lowercased()] = nil
        save()
    }

    /// Takes a word off the never-suggest list, so the strip may offer it again.
    func allowAgain(_ word: String) {
        guard neverSuggested.remove(word.lowercased()) != nil else { return }
        save()
    }

    func remove(_ word: String) {
        words.removeAll { $0.lowercased() == word.lowercased() }
        save()
    }

    /// The writer said no to adding `word`: it is not offered again. Adding it in Settings still works.
    func decline(_ word: String) {
        declined.insert(word.lowercased())
        corrections[word.lowercased()] = nil
        save()
    }

    /// Forgets the correction counts and the words turned down, for "clear what was learned".
    /// The list itself stays: the writer made it, word by word, and removes words from it in Settings.
    func forgetCounts() {
        corrections = [:]
        declined = []
        uses = [:]
        save()
    }

    /// A word of letters (an apostrophe or hyphen inside is fine) long enough to matter, or a
    /// username or address (`sam_rivera`, an email address): one unbroken token that does
    /// not look like a secret or a number (`RecentWords.isWorthRemembering`).
    nonisolated static func isWordWorthListing(_ word: String) -> Bool {
        if isPlainWord(word) { return true }
        return word.count >= shortestWord && word.first?.isWhitespace == false && RecentWords.isWorthRemembering(word)
    }

    nonisolated static func isPlainWord(_ word: String) -> Bool {
        guard word.count >= shortestWord, word.first?.isLetter == true, word.last?.isLetter == true else { return false }
        return word.allSatisfy { $0.isLetter || $0 == "'" || $0 == "’" || $0 == "-" }
    }

    private func save() {
        store(words, forKey: Self.wordsKey)
        store(corrections, forKey: Self.correctionsKey)
        store(declined.sorted(), forKey: Self.declinedKey)
        store(uses, forKey: Self.usesKey)
        store(neverSuggested.sorted(), forKey: Self.neverSuggestKey)
    }

    private func store(_ value: any Sendable, forKey key: String) {
        PersonalDataDisk.set(value, forKey: key, in: defaults, inBackground: writesInBackground)
    }
}
