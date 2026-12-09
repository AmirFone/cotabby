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
        didSet { modelLine = Self.line(for: Array(words.suffix(Self.wordsNamedToModel))) }
    }
    /// The line for this writer's newest words. Kept, not built on demand: the language model's
    /// service asks for it on every key, and the list changes a few times a week.
    private(set) var modelLine = ""
    private var corrections: [String: Int]
    private var declined: Set<String>
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        words = defaults.stringArray(forKey: Self.wordsKey) ?? []
        corrections = defaults.dictionary(forKey: Self.correctionsKey) as? [String: Int] ?? [:]
        declined = Set(defaults.stringArray(forKey: Self.declinedKey) ?? [])
        // `didSet` does not run for the value set in `init`.
        modelLine = Self.line(for: Array(words.suffix(Self.wordsNamedToModel)))
    }

    /// Main-actor stores deallocated inside app-hosted tests need a nonisolated deinit; see
    /// `SuggestionQualityMetricsStore`.
    nonisolated deinit {}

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
        words.contains { $0.lowercased() == word.lowercased() }
    }

    /// Whether these letters, in lowercase, are the start of a listed word (or the whole of one).
    func hasWord(startingWith lowercasedLetters: String) -> Bool {
        words.contains { $0.lowercased().hasPrefix(lowercasedLetters) }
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
            save()
            return nil
        }
        corrections[key] = nil
        save()
        return word
    }

    func add(_ word: String) {
        let word = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isWordWorthListing(word), !contains(word) else { return }
        words.append(word)
        declined.remove(word.lowercased())
        corrections[word.lowercased()] = nil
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
        save()
    }

    /// A word of letters (an apostrophe or hyphen inside is fine), long enough to matter.
    nonisolated static func isWordWorthListing(_ word: String) -> Bool {
        guard word.count >= shortestWord, word.first?.isLetter == true, word.last?.isLetter == true else { return false }
        return word.allSatisfy { $0.isLetter || $0 == "'" || $0 == "’" || $0 == "-" }
    }

    private func save() {
        defaults.set(words, forKey: Self.wordsKey)
        defaults.set(corrections, forKey: Self.correctionsKey)
        defaults.set(declined.sorted(), forKey: Self.declinedKey)
    }
}
