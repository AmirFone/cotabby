import Foundation
import Logging

/// File overview:
/// Owns Cotabby's language-specific `SymSpell` indexes and exposes synchronous correction lookups
/// for the prediction gate. Index construction is expensive, so dictionaries load on a background
/// queue only when needed. Until a requested language is ready, lookup returns nil and the caller
/// falls back to `NSSpellChecker`.
///
/// `nonisolated` + `@unchecked Sendable` (mirroring `LlamaRuntimeCore`/`FileLogWriter`) because the
/// builds run off the main actor while `bestCorrection` is called from it. The lock protects cache
/// publication, loading state, and LRU metadata. Each `SymSpell` becomes immutable before entering
/// the cache, so readers can safely query a retained instance after releasing the lock.
nonisolated final class SymSpellCorrector: @unchecked Sendable {
    private struct CacheEntry {
        let symSpell: SymSpell
        var lastAccessSequence: UInt64
    }

    private struct PrefixScan {
        /// Weak, so a language dropped from the cache is not kept in memory by its last scan.
        weak var index: SymSpell?
        let prefix: String
        let matches: [SymSpellPrefixMatch]
    }

    typealias ResourceLoader = @Sendable (SpellingDictionaryLanguage) -> String?

    private let lock = NSLock()
    private let maxEditDistance: Int
    private let prefixLength: Int
    private let cacheLimit: Int
    private let resourceLoader: ResourceLoader
    /// All mutable fields below are guarded by `lock`.
    private var cache: [SpellingDictionaryLanguage: CacheEntry] = [:]
    private var loadingLanguages = Set<SpellingDictionaryLanguage>()
    private var accessSequence: UInt64 = 0
    private var lastPrefixScan: PrefixScan?

    /// `preloadLanguage` preserves the existing fast English startup by default. Production may
    /// pass another sole-enabled language, or nil when the user disabled every bundled dictionary.
    init(
        maxEditDistance: Int = 2,
        prefixLength: Int = 7,
        cacheLimit: Int = 2,
        preloadLanguage: SpellingDictionaryLanguage? = .english,
        resourceLoader: ResourceLoader? = nil
    ) {
        self.maxEditDistance = maxEditDistance
        self.prefixLength = prefixLength
        self.cacheLimit = max(1, cacheLimit)
        self.resourceLoader = resourceLoader ?? Self.bundledContents(for:)

        if let preloadLanguage {
            requestLoad(for: preloadLanguage)
        }
    }

    /// The best single-word correction for `word`, recased to match it, or nil when the index is not
    /// ready yet, the word is in the dictionary, or nothing is within edit distance. The lookup is
    /// case-insensitive: the dictionary is lowercase, and `TypoCaseTransfer` reapplies the typo's case.
    func bestCorrection(
        for word: String,
        language: SpellingDictionaryLanguage = .english
    ) -> String? {
        guard let symSpell = cachedIndexOrRequestLoad(for: language) else {
            return nil
        }

        let lowered = word.lowercased()
        guard let suggestion = symSpell.bestSuggestion(for: lowered),
              suggestion.distance > 0,
              suggestion.term.lowercased() != lowered else {
            return nil
        }
        return TypoCaseTransfer.applying(caseOf: word, to: suggestion.term)
    }

    /// Whether a common word of `language` starts with these letters; false while the index is
    /// still loading. The one question a word still being typed needs answered, without the
    /// lookups `candidates` makes.
    func isCommonWordPrefix(_ lowercasedLetters: String, language: SpellingDictionaryLanguage = .english) -> Bool {
        cachedIndexOrRequestLoad(for: language)?.isCommonWordPrefix(lowercasedLetters) ?? false
    }

    /// Everything the correction ranker needs for one word, or nil while the index is still loading.
    /// `isWordInProgress` is only meaningful when the caret sits directly after the word.
    func candidates(
        for word: String,
        language: SpellingDictionaryLanguage = .english,
        includePrefixMatches: Bool
    ) -> SpellingCandidateSources? {
        guard let symSpell = cachedIndexOrRequestLoad(for: language) else {
            return nil
        }
        let lowered = word.lowercased()
        let fullWord = symSpell.lookup(lowered).filter { $0.distance > 0 }
        let phonetic = symSpell.phoneticMatches(for: lowered)
        guard includePrefixMatches else {
            // A finished word that sounds one slip away from a common word: only worth the extra
            // lookup once the word is complete, and only when it is not already an exact sound match.
            let known = Set(phonetic.map(\.term))
            let approximate = symSpell.approximatePhoneticMatches(for: lowered).filter { !known.contains($0.term) }
            return SpellingCandidateSources(
                fullWord: fullWord,
                prefix: [],
                isCommonWordPrefix: false,
                phonetic: phonetic + approximate,
                splits: symSpell.splits(of: lowered)
            )
        }
        return SpellingCandidateSources(
            fullWord: fullWord,
            prefix: Array(prefixMatches(for: lowered, in: symSpell).prefix(24)),
            isCommonWordPrefix: symSpell.isCommonWordPrefix(lowered),
            phonetic: phonetic
        )
    }

    /// Dictionary words starting with `prefix`, most frequent first; empty while the index loads.
    func completions(of prefix: String, language: SpellingDictionaryLanguage = .english, limit: Int) -> [String] {
        cachedIndexOrRequestLoad(for: language)?.completions(of: prefix.lowercased(), limit: limit) ?? []
    }

    /// Words whose beginning is within one slip of `prefix` (two from five letters), most frequent
    /// first: completions that forgive a misspelling in what has been typed so far. Words that
    /// start with the letters exactly come first, so for a start with many of those this returns
    /// no near miss at all; `nearMissCompletions` is the list without them.
    func fuzzyCompletions(of prefix: String, language: SpellingDictionaryLanguage = .english, limit: Int) -> [String] {
        let lowered = prefix.lowercased()
        guard let symSpell = cachedIndexOrRequestLoad(for: language) else { return [] }
        return prefixMatches(for: lowered, in: symSpell).prefix(limit).map(\.term)
    }

    /// Words whose beginning is a slip away from `prefix` and that do not start with it, most
    /// frequent first.
    ///
    /// Why a second list: in `fuzzyCompletions` the exact matches come first and use up the
    /// limit, so any start with ten dictionary words behind it (`hab`: habitat, habits, habit...)
    /// came back with no near miss, and the strip offered `habitat` to someone typing `have`
    /// with a finger on the wrong key. In a day of one writer's typing that was the strip's
    /// largest class of misses, 168 words. Only the language-model ordering asks for this list:
    /// it charges a slip heavily enough that a near miss leads only when nothing likely starts
    /// with the letters typed. Without the model the table has no such balance, and there the
    /// same list cost four points of first-suggestion accuracy on text typed right.
    func nearMissCompletions(of prefix: String, language: SpellingDictionaryLanguage = .english, limit: Int) -> [String] {
        let lowered = prefix.lowercased()
        guard let symSpell = cachedIndexOrRequestLoad(for: language) else { return [] }
        // Enough are looked at that the exact ones cannot push the near ones out.
        return prefixMatches(for: lowered, in: symSpell)
            .prefix(Self.nearMissScanLimit)
            .filter { $0.halfEditDistance > 0 }
            .sorted { $0.count > $1.count }
            .prefix(limit)
            .map(\.term)
    }

    /// More than any start has exact completions.
    private static let nearMissScanLimit = 4_000

    /// Every word starting within one slip of `lowered` (two from five letters), best first.
    ///
    /// The last answer is kept because one key asks for it more than once (the forgiving
    /// completions, the near misses, the typo gate), and each scan reads and sorts thousands of
    /// words. An index never changes once published, so the same index and letters give the same list.
    private func prefixMatches(for lowered: String, in symSpell: SymSpell) -> [SymSpellPrefixMatch] {
        lock.lock()
        let last = lastPrefixScan
        lock.unlock()
        if let last, last.index === symSpell, last.prefix == lowered {
            return last.matches
        }
        let matches = symSpell.prefixMatches(for: lowered, maxEditDistance: lowered.count >= 5 ? 2 : 1, limit: .max)
        lock.lock()
        lastPrefixScan = PrefixScan(index: symSpell, prefix: lowered, matches: matches)
        lock.unlock()
        return matches
    }

    /// The dictionary lookups the wrong-word check needs, or nil while the index is still loading.
    func wrongWordSources(language: SpellingDictionaryLanguage = .english) -> WrongWordDetector.Sources? {
        guard let symSpell = cachedIndexOrRequestLoad(for: language) else { return nil }
        return WrongWordDetector.Sources(
            count: { symSpell.count(of: $0) },
            neighbors: { symSpell.neighbors(of: $0, maxEditDistance: 1) },
            soundAlikes: { symSpell.soundsIdentical(to: $0) },
            commonCountFloor: symSpell.commonWordCountFloor
        )
    }

    /// How often the dictionary counts `word` in general text; 0 for a word it lacks or while the
    /// index loads.
    func count(of word: String, language: SpellingDictionaryLanguage = .english) -> Int {
        Int(cachedIndexOrRequestLoad(for: language)?.count(of: word.lowercased()) ?? 0)
    }

    func isDictionaryWord(_ word: String, language: SpellingDictionaryLanguage = .english) -> Bool {
        cachedIndexOrRequestLoad(for: language)?.contains(word.lowercased()) ?? false
    }

    /// False until the dictionary has been read, about half a second after launch. Until then
    /// `isDictionaryWord` says no to every word, so a caller that means "the dictionary lacks this
    /// word" must ask this first.
    func isLoaded(_ language: SpellingDictionaryLanguage = .english) -> Bool {
        cachedIndexOrRequestLoad(for: language) != nil
    }

    /// Test seam: synchronously publishes a small in-memory dictionary without touching the bundle.
    func loadForTesting(
        contents: String,
        language: SpellingDictionaryLanguage = .english
    ) {
        let symSpell = makeEmptyIndex()
        symSpell.loadDictionary(contents: contents)

        lock.lock()
        publish(symSpell, for: language)
        loadingLanguages.remove(language)
        lock.unlock()
    }

    /// Test-only visibility into the bounded cache. The sorted result avoids exposing LRU order.
    var cachedLanguagesForTesting: [SpellingDictionaryLanguage] {
        lock.lock()
        let languages = cache.keys.sorted { $0.rawValue < $1.rawValue }
        lock.unlock()
        return languages
    }

    private func cachedIndexOrRequestLoad(for language: SpellingDictionaryLanguage) -> SymSpell? {
        lock.lock()
        if var entry = cache[language] {
            accessSequence &+= 1
            entry.lastAccessSequence = accessSequence
            cache[language] = entry
            lock.unlock()
            return entry.symSpell
        }
        let shouldLoad = loadingLanguages.insert(language).inserted
        lock.unlock()

        if shouldLoad {
            loadInBackground(language)
        }
        return nil
    }

    private func requestLoad(for language: SpellingDictionaryLanguage) {
        lock.lock()
        let shouldLoad = cache[language] == nil
            && loadingLanguages.insert(language).inserted
        lock.unlock()
        if shouldLoad {
            loadInBackground(language)
        }
    }

    private func loadInBackground(_ language: SpellingDictionaryLanguage) {
        // Until the index is built there is no spelling help at all, so this is work the writer is
        // waiting on, not housekeeping: at utility priority it could sit behind everything else a
        // login starts.
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            guard let contents = resourceLoader(language) else {
                lock.lock()
                loadingLanguages.remove(language)
                lock.unlock()
                CotabbyLogger.app.error(
                    "SymSpell dictionary resource \(language.resourceName).txt not found in bundle"
                )
                return
            }

            let symSpell = makeEmptyIndex()
            symSpell.loadDictionary(contents: contents)

            lock.lock()
            publish(symSpell, for: language)
            loadingLanguages.remove(language)
            lock.unlock()
            CotabbyLogger.app.info(
                "SymSpell loaded \(symSpell.wordCount) \(language.displayName) words for correction"
            )
        }
    }

    /// Must be called with `lock` held. The newly loaded index is newest, so eviction removes the
    /// least recently used older language and keeps memory bounded even for multilingual users.
    private func publish(_ symSpell: SymSpell, for language: SpellingDictionaryLanguage) {
        accessSequence &+= 1
        cache[language] = CacheEntry(
            symSpell: symSpell,
            lastAccessSequence: accessSequence
        )

        while cache.count > cacheLimit,
              let leastRecentlyUsed = cache.min(by: {
                  $0.value.lastAccessSequence < $1.value.lastAccessSequence
              })?.key {
            cache.removeValue(forKey: leastRecentlyUsed)
        }
    }

    private func makeEmptyIndex() -> SymSpell {
        SymSpell(
            maxDictionaryEditDistance: maxEditDistance,
            prefixLength: prefixLength
        )
    }

    private static func bundledContents(for language: SpellingDictionaryLanguage) -> String? {
        guard let url = resourceURL(for: language), let contents = try? String(contentsOf: url, encoding: .utf8) else {
            return nil
        }
        guard language == .english else { return contents }
        return [contents, englishOverrides(), englishSupplement(), TechnicalVocabulary.spellingLines()].joined(separator: "\n")
    }

    /// The common, longer words of `prediction_words_en.txt`, as dictionary lines.
    ///
    /// The frequency list leans British and predates a lot of current vocabulary: it has
    /// `neighbour` and no `neighbor`, `analyse` and no `analyze`, and no `dataset`. For a writer who
    /// spells the American way that turned `neigborhood` into `neighbourhood` unasked and offered
    /// `favourite` for `favorit`. The words come from the same file the word strip reads.
    static func englishSupplement(in bundle: Bundle = .main) -> String {
        guard let url = bundle.url(forResource: "prediction_words_en", withExtension: "txt"),
              let contents = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return spellingLines(ofSupplement: contents)
    }

    /// Which lines of the supplement the spelling dictionary takes: words of five letters or more,
    /// without an apostrophe, counted at least `supplementMinimumCount`.
    ///
    /// Stricter than the word strip's use of the same file, because the two risks differ. A rare
    /// word in the strip's list is merely never offered. A rare or short word in the spelling
    /// dictionary (`mins`, `nori`) makes every slip that happens to spell it look correct, and gives
    /// every nearby slip one more wrong word to be fixed to.
    nonisolated static func spellingLines(ofSupplement contents: String) -> String {
        contents.split(separator: "\n").filter { line in
            let fields = line.split(separator: " ")
            guard fields.count == 2, let count = Int(fields[1]) else { return false }
            return fields[0].count >= supplementMinimumLength && count >= supplementMinimumCount && !fields[0].contains("'")
        }.joined(separator: "\n")
    }

    nonisolated static let supplementMinimumLength = 5
    /// About 100 uses in the 92 million words the supplement was counted in, on the dictionary's scale.
    nonisolated static let supplementMinimumCount = 492_700

    /// Counts for everyday words the Google-derived frequency list undercounts or lacks: it splits
    /// `cannot` into `can not` (88k uses against 200M+ for `think`) and predates `instagram`.
    /// Without this, `connot` became `cont`.
    static func englishOverrides(in bundle: Bundle = .main) -> String {
        guard let url = bundle.url(forResource: "frequency_overrides_en", withExtension: "txt") else { return "" }
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    /// Xcode may flatten resources or preserve their source folder, so probe both bundle layouts.
    private static func resourceURL(
        for language: SpellingDictionaryLanguage,
        in bundle: Bundle = .main
    ) -> URL? {
        bundle.url(forResource: language.resourceName, withExtension: "txt")
            ?? bundle.url(
                forResource: language.resourceName,
                withExtension: "txt",
                subdirectory: "SpellingDictionaries"
            )
            ?? bundle.url(
                forResource: language.resourceName,
                withExtension: "txt",
                subdirectory: "Resources/SpellingDictionaries"
            )
    }
}
