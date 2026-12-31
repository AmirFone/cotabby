import Foundation

/// File overview:
/// Turns the text before the caret into up to five likely words: the next word after a space, or
/// completions of the word being typed. Picking one types the rest of the word plus a space, and the
/// list immediately predicts the word after that, so a sentence can be built by picking one word at
/// a time instead of spelling each out.
///
/// Scoring is "stupid backoff" over the bundled n-gram table (`NextWordModel`): a word seen after the
/// last three words scores its relative frequency there; one only seen after the last two scores
/// 0.4 times its frequency there; and so on down to single-word frequencies. The writer's own
/// phrases (`PersonalPhraseModel`) are scored the same way with a boost. Pure: all data arrives
/// through `Sources`, so the CLI and tests run exactly this logic.
nonisolated struct NextWordPrediction: Equatable, Sendable {
    /// The part of the current word already typed ("" after a space).
    let prefix: String
    /// Best first, recased for where they will land.
    let words: [String]
    /// The letters typed are no word (`lonf`): finished with a space as they are, they are a slip.
    var isPrefixNoWord = false
}

/// The word that would be shown, dimmed, after the word Tab types: the two-word preview, in its
/// silent trial. Nothing shows it yet. It is written to the training record beside the word the
/// writer finished, so a week of real typing says how often it would have been right, and at
/// what share and own count, before anything goes on screen (`NextWordPredictor.preview`).
nonisolated struct NextWordPreview: Equatable, Sendable, Codable {
    /// Lowercased, as the tables count it.
    let word: String
    /// Its part of every score after the Tab word, 0 to 1: how sure the tables are.
    let share: Double
    /// How often this writer typed it right after the Tab word.
    let own: Int
    /// In how many of their texts they typed it at all (`PersonalPhraseModel.spread`).
    let spread: Int
}

nonisolated enum NextWordPredictor {
    struct Sources {
        let model: NextWordModel
        /// Dictionary words starting with a prefix, most frequent first (fills a short list).
        let completions: (_ prefix: String, _ limit: Int) -> [String]
        /// The writer's own counts after a context of one or more words, if any.
        let personal: (_ context: [String]) -> (total: Int, counts: [String: Int])?
        /// The writer's own words starting with a non-empty prefix, with their total word count.
        var personalWords: (_ prefix: String) -> (total: Int, counts: [String: Int])? = { _ in nil }
        /// Words whose beginning is a slip or two from the typed letters (`necc` → necessary), most
        /// frequent first, so the word stays in the strip after a misspelling creeps into the prefix.
        var fuzzyCompletions: (_ prefix: String, _ limit: Int) -> [String] = { _, _ in [] }
        /// The same without the words that start with the typed letters exactly: only the near
        /// misses, which `fuzzyCompletions` leaves out whenever there are many exact ones. Read
        /// by the language-model ordering alone (`SymSpellCorrector.nearMissCompletions`).
        var nearMisses: (_ prefix: String, _ limit: Int) -> [String] = { _, _ in [] }
        /// Words people commonly misspell; picking one also saves the fix that typing it would need.
        var isHardToSpell: (String) -> Bool = { _ in false }
        /// The language model's answer for exactly this text before the caret, when it has one
        /// (`WordLanguageModelService`). Nil while it is still working or not installed, and the
        /// list then comes from the table alone.
        var languageModel: (_ textBefore: String) -> LanguageModelScores? = { _ in nil }
        /// English words the n-gram table has no entry for (`prediction_words_en.txt`: `neighbor`,
        /// `dataset`). Without this, two of them in a row read as another language and the strip
        /// went quiet.
        var isKnownWord: (String) -> Bool = { _ in false }
        /// How a word is usually written when not in lowercase (`github` → `GitHub`, `json` →
        /// `JSON`), for words the lists hold in lowercase. The writer's own spelling of a word in
        /// the text still comes first.
        var usualCapitals: (String) -> String? = { _ in nil }
        /// Set where the writer spells the American way: `travelling` is offered as `traveling`,
        /// once. Nil offers whatever the lists hold.
        var americanSpellings: AmericanSpellings?
        /// How many words the writer has typed in everything learned from them so far.
        var personalTotal: () -> Int = { 0 }
        /// On how many separate occasions the writer has used a word (`PersonalPhraseModel.sitting`).
        /// A word typed fifty times in one of them has a spread of one: a burst, not yet a habit.
        var personalSpread: (String) -> Int = { _ in 0 }
        /// A word's count in the frequency dictionary (0: not in it), for comparing how often this
        /// writer uses a word with how often English does.
        var generalCount: (String) -> Int = { _ in 0 }
        /// Whether the writer put a word on their own list (`MyWords`), in any case: such a word,
        /// typed in full, is offered back like a dictionary word.
        var isListedWord: (String) -> Bool = { _ in false }
        /// The writer's recent words that start with the typed letters, newest first
        /// (`RecentWords.matches(startingWith:)`), empty when none does or too few letters are
        /// typed. All of them, not just the newest: a dictionary word typed just now that the
        /// model did not rank is passed over, and the term typed before it is still offered.
        var recentWords: (_ prefix: String) -> [String] = { _ in [] }
        /// How the writer wrote a recent word with capitals inside it (`RecentWords.display(of:)`:
        /// `getperson` → `GetPerson`), so the strip offers it that way and not as `Getperson`.
        var recentDisplay: (String) -> String? = { _ in nil }
        /// Whether a word is in the spelling dictionary (`SymSpellCorrector.isDictionaryWord`).
        /// Not `isKnownWord`, which also holds the bundled software terms: a term is what a recent
        /// word is for, and `withRecentWordFirst` must treat it as one.
        var isDictionaryWord: (String) -> Bool = { _ in false }
        /// Whether a word is one of the most common English words (`RecentWords.commonWordCount`):
        /// such a word keeps the Tab slot against a recent word.
        var isCommonWord: (String) -> Bool = { _ in false }
        /// Words the writer told the strip never to offer (`MyWords.neverSuggest`), lowercased.
        var isNeverSuggested: (String) -> Bool = { _ in false }
        /// The word this writer meant, the times before, by slips that began with the letters
        /// typed, when it does not begin with them itself (`PersonalCorrectionMemory.wordMeant`).
        var wordMeantByStart: (_ prefix: String) -> String? = { _ in nil }
        /// How the language model's answer and the table are combined. The app uses the defaults;
        /// the harness varies them to measure (`Tools/prediction/README.md`).
        var mix = LanguageModelMix()
    }

    /// The numbers that combine the language model with the table.
    struct LanguageModelMix: Equatable, Sendable {
        /// A word's score is the model's log-probability plus this much of the table's log score.
        /// The model reads the whole text and decides; the table adds what it has counted for the
        /// exact last words and the writer's own phrases. Small: on the tuning passages 0.05 was as
        /// good as or better than 0.15 and 0.3 with all three models the app can use.
        var tableWeight = 0.05
        /// Stands in for the table score of a word the table never saw here, so its log is finite.
        var tableFloor = 1e-6
        /// How many of the model's own best words join the table's candidates.
        var modelCandidates = 12
        /// What a word that does not start with the typed letters is multiplied by. The letters
        /// typed are strong evidence: `smalle` is `smaller`, not the far more common `small`. Only
        /// when nothing likely starts with them (`necc`, `wich`) should a near miss come first, and
        /// then it is likelier by far more than this. 0.5 (the table's own penalty) cost four
        /// points of first-suggestion accuracy from four letters on; 0.00001 cost five points of
        /// "still offers the word after a misspelled start".
        var slipPenalty = 0.005
        /// What the writer's habits add to a word's score (`withWritersHabits`). Every number was
        /// chosen on five invented writers and checked on fifteen others, on general documents and
        /// on a day of one real writer's sentences (`Tools/prediction/README.md`).
        var habits = Habits()
        /// What the score of the letters typed, offered back as a whole word, is multiplied by: it
        /// leads the strip when it is twice as likely as the best longer word, not merely likelier.
        /// It saves no key in the first slot (a pick of it types the space), while the longer word
        /// it pushes down would have saved several. On the tuning passages, against no handicap:
        /// typed in full, the word stayed first 95.6% of the times instead of 97.6%, and ahead of
        /// its other forms (`need` before `needed`) 97.7% instead of 99.0%; while a longer word was
        /// being typed, the first suggestion was right 66.9% of the time instead of 66.7% (67.4%
        /// when the typed word was never offered). A share of 0.1 got 67.3% but led with the typed
        /// word only 87% of the times it was the word: the wrong form first again too often.
        var typedWordShare = 0.5
    }

    /// How much the writer's own history may move a word (see `withWritersHabits`).
    struct Habits: Equatable, Sendable {
        /// Weight of the writer's rate of a word against its rate in general English. 0 turns the
        /// whole of it off, and the order is the model's.
        var rateWeight = 0.8
        /// Pseudo-count on both sides of that ratio: one use of a rare word is a hint, not a habit.
        var ratePrior = 2.0
        /// The least and the most the log-ratio may be. A common word the writer has not needed yet
        /// loses a little; no word gains without limit however often it was typed.
        var rateFloor = -0.5
        var rateCeiling = 4.0
        /// Uses of a word counted per occasion it was used on (a text in the test sets, half an
        /// hour of writing in the app), beyond what general English expects: a pasted page or one
        /// long afternoon on one subject does not become a lasting habit.
        var usesCountedPerText = 3.0
        /// Weight of ln(1 + times the writer typed this word after the last word), and after the
        /// last two or three, which is surer evidence and weighs more.
        var phraseWeight = 0.75
        var longPhraseWeight = 2.0
        /// How often the writer must have written the words before for one sighting after them to
        /// count half: after `the`, which they write all day, one `the report` says little.
        var commonContext = 50.0
        /// What the phrase evidence is multiplied by before any letter is typed, when every word of
        /// the language is still possible and a few sightings prove least.
        var phraseTrustBeforeLetters = 0.5

        static let off = Habits(rateWeight: 0, phraseWeight: 0, longPhraseWeight: 0)
    }

    /// The sum of the counts in the bundled frequency dictionary, which turns a word's count into
    /// how often it comes up in general English.
    static let generalWordTotal = 541_808_760_578.0

    static let maximumWords = 5
    static let maximumContext = 3
    static let backoff = 0.4
    /// The writer's phrases score like corpus evidence at the same context length; the prior below
    /// is what keeps a handful of uses from dominating. Tuned with `cotabby-spell --ksr --adaptive`:
    /// boost 1.0 / prior 6 gave the best keystroke savings (58.6% vs 56.4% without learning) with no
    /// loss of top-1 accuracy; a stronger boost cost top-1.
    static let personalBoost = 1.0
    /// Pseudo-count added to the writer's context totals: one "to the" in their history must not
    /// read as "the always follows to" and outrank what the corpus knows after "would like to".
    /// Their phrasing takes over as it repeats.
    static let personalPrior = 6.0
    /// Keys a pick costs, for ordering by keys saved (Tab for the first slot).
    static let pickCost = 1.0
    /// Slips in the prefix are only forgiven from this many letters, when the intent is clear enough.
    static let fuzzyMinimumPrefix = 3
    static let fuzzyLimit = 10
    static let fuzzyPenalty = 0.5
    /// Extra value, in keys, of picking a commonly misspelled word: the correction avoided.
    static let hardWordBonusKeys = 3.0
    static func predict(textBefore: String, sources: Sources) -> NextWordPrediction? {
        guard let inputs = inputs(textBefore: textBefore, sources: sources),
              var prediction = predict(from: inputs, textBefore: textBefore, sources: sources) else { return nil }
        // Letters that are withheld for what they say (`UnofferedWords`) are what the writer meant to type.
        prediction.isPrefixNoWord = inputs.withheld.map { !$0.isEmpty && !UnofferedWords.contains($0) } ?? false
        return prediction
    }

    private static func predict(from inputs: Inputs, textBefore: String, sources: Sources) -> NextWordPrediction? {
        let parsed = inputs.parsed, prefix = inputs.prefix, fuzzyWords = inputs.fuzzyWords, scores = inputs.tableScores
        let withheld = inputs.withheld
        if let languageModel = sources.languageModel(textBefore) {
            let candidates = candidateScores(
                by: languageModel, tableScores: scores, typed: (prefix, withheld),
                fuzzyWords: withNearMisses(fuzzyWords, prefix: prefix, sources: sources), mix: sources.mix
            )
            // The word just written goes before the list is cut to five, not after (`prediction`
            // drops it too): the model likes to repeat it, and cut first, the strip showed four
            // words with a fifth one ranked and ready.
            let written = wordJustWritten(parsed: parsed, textBefore: textBefore)
            let ranked = wordsRanked(withWritersHabits(candidates, prefix: prefix, context: inputs.context, sources: sources))
                .filter { $0.lowercased() != written }
            let words = withWordMeantByTheseLetters(
                withRecentWordFirst(
                    inPreferredSpelling(ranked, withheld: withheld, written: written, sources: sources),
                    prefix: prefix, written: written, sources: sources
                ),
                prefix: prefix, written: written, sources: sources
            )
            return prediction(words, parsed: parsed, textBefore: textBefore, usualCapitals: sources.usualCapitals) {
                languageModel.display(of: $0) ?? sources.recentDisplay($0) ?? sources.usualCapitals($0)
            }
        }
        // Without the language model: order by expected keys saved, not raw likelihood. A pick
        // costs about one key, so a likely "a" (saves nothing) should not take the Tab slot from
        // "restaurant". Long, hard words the writer would otherwise have to spell move forward.
        let typedLength = prefix.count
        func value(_ word: String, _ score: Double) -> Double {
            let spellingRisk = sources.isHardToSpell(word) ? hardWordBonusKeys : 0
            return score * max(0.05, Double(word.count - typedLength + 1) - pickCost + spellingRisk)
        }
        // Which five come from likelihood (so the strip keeps covering what comes next); their order
        // comes from value, so the Tab slot goes to the pick worth the most keys.
        // The word just written goes before the cut here too (see above).
        let written = wordJustWritten(parsed: parsed, textBefore: textBefore)
        let ranked = scores
            .filter { $0.key.lowercased() != written }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        let likeliest = ranked.prefix(maximumWords)
        var words = likeliest
            .map { (word: $0.key, value: value($0.key, $0.value)) }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.word < $1.word }
            .map(\.word)
        if words.count < maximumWords, !prefix.isEmpty {
            for word in sources.completions(prefix, maximumWords * 2)
            where words.count < maximumWords && matches(word, prefix: prefix) && word != withheld
                && !words.contains(word) && !UnofferedWords.contains(word) {
                words.append(word)
            }
            for word in fuzzyWords
            where words.count < maximumWords && word != withheld && !words.contains(word) && !UnofferedWords.contains(word) {
                words.append(word)
            }
        }
        // Spares, behind the five: two spellings of one word among them (`favorite`,
        // `favourite`) become one in `inPreferredSpelling`, and the strip then showed four
        // although the table had a fifth word.
        words += ranked.dropFirst(maximumWords).prefix(3).map(\.key).filter { !words.contains($0) }
        let preferred = inPreferredSpelling(words, withheld: withheld, written: written, sources: sources)
        let ordered = withWordMeantByTheseLetters(
            withRecentWordFirst(preferred, prefix: prefix, written: written, sources: sources),
            prefix: prefix, written: written, sources: sources
        )
        return prediction(
            ordered, parsed: parsed, textBefore: textBefore,
            usualCapitals: sources.usualCapitals, display: { sources.recentDisplay($0) ?? sources.usualCapitals($0) }
        )
    }

    /// The word to preview after `lead`, the word Tab would type, at the end of `sentence` (the
    /// sentence before it). From the table and the writer's own counts only: the language model
    /// answers for one text at a time, and asked about this one it would drop the answer the
    /// strip is waiting for.
    ///
    /// Nil at a sentence start, where the tables know the least and a capital is a guess, for a
    /// lead that is not a plain word, and when no candidate is a plain word: a preview never
    /// crosses a mark, a line or a quote. Which shares and counts are worth showing is left to
    /// the trial's record (`Tools/training/summarize.py`); every candidate is written down.
    static func preview(after lead: String, sentence: String, sources: Sources) -> NextWordPreview? {
        let before = sentence.trimmingCharacters(in: .whitespaces)
        guard !before.isEmpty, isPlainWord(lead),
              let inputs = inputs(textBefore: before + " " + lead + " ", sources: sources),
              inputs.prefix.isEmpty, inputs.context.count >= 2 else { return nil }
        let leadKey = lead.lowercased()
        let scores = inputs.tableScores.filter {
            $0.key != leadKey && isPlainWord($0.key) && !sources.isNeverSuggested($0.key)
        }
        let total = scores.values.reduce(0, +)
        guard total > 0, let best = scores.max(by: { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key })
        else { return nil }
        let own = sources.personal([leadKey])?.counts[best.key] ?? 0
        return NextWordPreview(
            word: best.key, share: (best.value / total * 100).rounded() / 100, own: own, spread: sources.personalSpread(best.key)
        )
    }

    private static func isPlainWord(_ word: String) -> Bool {
        !word.isEmpty && word.allSatisfy { $0.isLetter || $0 == "'" || $0 == "’" }
    }

    /// The strip with the writer's newest recent word for these letters moved to the Tab slot.
    ///
    /// After both orderings, not inside them: the model and the long-term counts say what is
    /// likely in English and for this writer over months; the recent words say what this text is
    /// about.
    ///
    /// A dictionary word comes forward only from inside the strip: the model or the table must
    /// already have ranked it among the words passed in. Recency alone, at three letters, is a
    /// weak sign among the many English words that share them: on the writer's 0.4.30 record the
    /// rule put the wrong word in the slot about twice as often as the right one (`financial`
    /// over `fine`), nearly all of them dictionary words the model had not ranked. Replayed over
    /// three days of strips, this gate saved more keys than promoting every recent word (+0.05%
    /// to +0.10% against -0.06% to +0.05%) and hurt a third as many words. A word the
    /// dictionary lacks (a term, a name, a username) still comes forward from outside the list:
    /// the model often cannot rank it at all, and that rescue is what the list exists for.
    ///
    /// Two words keep the slot. One of the most common English words: `the` after `th` is the
    /// model at its surest, and pushing it out cost more than every other case gained. And
    /// another form of the recent word (`record` against `records`, `correct` against
    /// `correction`, `walking` against `walked`): the model has read the sentence and knows which
    /// form it needs, which a list of words does not. That guard halved the wrong words put in
    /// the slot and saved slightly more keys than going without it (`isAnotherForm`).
    ///
    /// Also where the words the writer said never to suggest leave the strip, whichever list
    /// offered them.
    static func withRecentWordFirst(_ ranked: [String], prefix: String, written: String?, sources: Sources) -> [String] {
        let words = ranked.filter { !sources.isNeverSuggested($0.lowercased()) }
        let offerable = sources.recentWords(prefix).first { recent in
            recent != written && !UnofferedWords.contains(recent) && !sources.isNeverSuggested(recent)
                && (!sources.isDictionaryWord(recent) || words.contains { $0.lowercased() == recent })
        }
        guard let recent = offerable else { return words }
        if let lead = words.first?.lowercased() {
            guard lead != recent, !sources.isCommonWord(lead), !isAnotherForm(lead, recent) else { return words }
        }
        // The strip is cut to five before the recent word comes in, and the digit keys stop at five.
        return Array(([recent] + words.filter { $0.lowercased() != recent }).prefix(maximumWords))
    }

    /// The strip with the word this writer meant by these letters before (`Sources.wordMeantByStart`)
    /// put in, when it is not there already: first when nothing in the strip begins with the
    /// letters, which then match no word the writer could be typing right; second, behind the
    /// Tab word, when something does.
    ///
    /// Why not always first: the same letters also begin words the writer spells right (`fis`
    /// begins `fiscal` as well as being their start of `physical`), and the Tab word is the one
    /// they press without looking. Replayed in order over two weeks of the writer's strips, this
    /// rule showed the word they finished at 452 strips where it was missing, 333 of them in
    /// the Tab slot, for 15 strips where it took the Tab slot from the word they finished and 10
    /// where it pushed that word out of the five. Always second cost no Tab slot but left all
    /// 452 one key further away; every word put first cost five times as many Tab slots.
    ///
    /// Last of the orderings, after the recent word: a word meant by a slipped start is the
    /// writer's own correction of what they typed, and the strip had nothing for it at all.
    static func withWordMeantByTheseLetters(_ words: [String], prefix: String, written: String?, sources: Sources) -> [String] {
        guard prefix.count >= fuzzyMinimumPrefix, prefix.allSatisfy(\.isLetter),
              let meant = sources.wordMeantByStart(prefix), meant != written, !UnofferedWords.contains(meant),
              !sources.isNeverSuggested(meant), !words.contains(where: { $0.lowercased() == meant }) else { return words }
        let leads = !words.contains { $0.lowercased().hasPrefix(prefix) }
        let placed = leads ? [meant] + words : Array(words.prefix(1)) + [meant] + words.dropFirst()
        return Array(placed.prefix(maximumWords))
    }

    /// Endings a word takes for its other forms. Two words that differ only in these, after at
    /// least three shared letters, are taken as forms of one word. `ying` sits with `y`, `ied`
    /// and `ies` for the verbs that end in `y`: without it `studied` and `studying` (stem `stud`)
    /// were two words, and a recent `studied` took the slot from the model's `studying`.
    private static let formEndings: Set<Substring> = [
        "", "s", "es", "ed", "d", "ing", "e", "er", "ers", "est", "ly", "ion", "ions", "y", "ied", "ies", "ying",
        "ment", "ments", "ness"
    ]

    /// Whether `first` and `second` are forms of one word: one is the other with an ending
    /// (`record`, `records`), or both are one stem with different endings (`walked`, `walking`).
    ///
    /// The second half was missing: the check asked only whether one word started with the
    /// other, so `walked`, typed a sentence earlier, took the Tab slot from `walking` after
    /// `She is still walk`, where the model had the tense right. On the writer's record the
    /// wider check saves as many keys and puts the wrong word first less often (24 to 23 and
    /// 63 to 57 words on two weeks). `invite` and `inventory` share only `inv` and their
    /// endings are no endings, so the recent word still takes the slot there.
    ///
    /// A word that merely starts with the other is not a form of it either: what is left must be
    /// an ending, after a doubled last letter (`plan`, `planned`) or a final `e` the ending
    /// shares (`make`, `maker`). Any start used to count, so `invent` kept the slot from a
    /// recent `inventory` the model had ranked second: two words, and the topic's one belongs
    /// in front. Replayed on 10 days of the writer's record, the narrower rule put the recent
    /// word first 887 more times, and it was the word they went on to finish 673 times against
    /// 97 for the model's. (The tuned figures above were measured with any start counting.)
    static func isAnotherForm(_ first: String, _ second: String) -> Bool {
        let (shorter, longer) = first.count <= second.count ? (first, second) : (second, first)
        if longer.hasPrefix(shorter) {
            let rest = longer.dropFirst(shorter.count)
            return formEndings.contains(rest)
                || shorter.last == "e" && formEndings.contains(Substring("e" + rest))
                || rest.first == shorter.last && formEndings.contains(rest.dropFirst())
        }
        let shared = zip(first, second).prefix { $0 == $1 }.count
        return shared >= 3 && formEndings.contains(first.dropFirst(shared)) && formEndings.contains(second.dropFirst(shared))
    }

    /// What both orderings start from: the letters typed, the words before them, and the table's
    /// score for every word that fits.
    private struct Inputs {
        let parsed: Parsed
        let prefix: String
        let context: [String]
        let fuzzyWords: [String]
        let tableScores: [String: Double]
        /// The letters typed, when they are not a whole word and so are never offered back as one
        /// (`becau`). Nil when they are (`need`): see `isOfferedBack`.
        let withheld: String?
    }

    private static func inputs(textBefore: String, sources: Sources) -> Inputs? {
        guard let parsed = parse(textBefore),
              !isOtherLanguage(textBefore, model: sources.model, isKnownWord: sources.isKnownWord) else { return nil }
        let prefix = parsed.prefix.lowercased().replacingOccurrences(of: "’", with: "'")
        // Read `dont` and `becos` as the words they certainly are, so the context still matches.
        let contextWords = parsed.context.map { KnownMisspellings.fix(for: $0)?.lowercased() ?? $0 }
        // Slips are forgiven in letters only. `parents'` is a finished plural with its apostrophe,
        // and one deletion away from `parents`: offered first, a Tab took the apostrophe back out.
        let fuzzyWords = prefix.count >= fuzzyMinimumPrefix && prefix.last?.isLetter == true
            ? sources.fuzzyCompletions(prefix, fuzzyLimit) : []
        let fuzzy = Set(fuzzyWords.filter { !$0.hasPrefix(prefix) })
        var scores = backoffScores(context: contextWords, prefix: prefix, fuzzy: fuzzy, sources: sources)
            .filter { !UnofferedWords.contains($0.key) }
        let withheld = isOfferedBack(prefix, sources: sources) ? nil : prefix
        if let withheld { scores.removeValue(forKey: withheld) }
        return Inputs(
            parsed: parsed, prefix: prefix, context: contextWords, fuzzyWords: fuzzyWords, tableScores: scores, withheld: withheld
        )
    }

    /// Whether the letters typed are offered back in the strip, ranked like every other word.
    ///
    /// Why: they used to be left out always, as nothing is left to complete. But a writer who is
    /// unsure of their spelling looks to the strip to see the word they are typing, and when the
    /// letters already make a word (`need`) the strip showed only its other forms (`needed`,
    /// `needs`): the right spelling never appeared, and the tense they meant read as the wrong one.
    /// In the writer's own exports a typed whole word was in the strip 0% of the time. Offered back,
    /// the model decides where it stands among its other forms, and picking it types the space.
    ///
    /// Contractions typed without their apostrophe that the spelling dictionary also lists as words,
    /// because it was counted from web text: `wont` (3.9 million uses) against `won't`. Offered back,
    /// `wont` led the strip with the Tab key on it and Tab kept the slip, where before the near
    /// miss `won't` was offered. These are the five of the dictionary's 21 such pairs that nobody
    /// means as typed: the others are words in their own right (`its`, `were`, `well`, `shed`,
    /// `lets`) or certain misspellings already (`cant`, `hes`, `shes` in `KnownMisspellings`).
    static let contractionsWithoutApostrophe: Set<String> = ["wont", "whats", "heres", "wheres", "whys"]

    /// Only words the spelling dictionary, the word list beside it or the writer's own learned
    /// words accept. Not the n-gram table: it was counted from text on the web, which is full of
    /// misspellings (`teh`), and showing one back would tell this writer it is spelled right.
    /// Letters no list has (`becau`) and the certain misspellings stay out.
    static func isOfferedBack(_ typed: String, sources: Sources) -> Bool {
        guard !typed.isEmpty, !UnofferedWords.contains(typed), KnownMisspellings.fix(for: typed) == nil,
              !contractionsWithoutApostrophe.contains(typed) else { return false }
        return sources.generalCount(typed) > 0 || sources.isKnownWord(typed) || sources.isListedWord(typed)
            || sources.personalWords(typed)?.counts[typed] != nil
    }

    /// Every word the language model's ordering considers for this text, with its score before the
    /// writer's own word counts are mixed in. For `cotabby-spell` (`TYPING_MOMENTS`), which writes
    /// these down once so other ways of ordering them can be measured without running the model
    /// again. Nil when there is nothing to predict or the model has no answer.
    struct Candidates {
        let prefix: String
        /// The words before the caret as the tables key them, oldest first.
        let context: [String]
        let scores: [String: Double]
    }

    static func candidates(textBefore: String, sources: Sources) -> Candidates? {
        guard let inputs = inputs(textBefore: textBefore, sources: sources),
              let languageModel = sources.languageModel(textBefore) else { return nil }
        let scores = candidateScores(
            by: languageModel, tableScores: inputs.tableScores, typed: (inputs.prefix, inputs.withheld),
            fuzzyWords: withNearMisses(inputs.fuzzyWords, prefix: inputs.prefix, sources: sources), mix: sources.mix
        )
        return Candidates(prefix: inputs.prefix, context: inputs.context, scores: scores)
    }

    /// The forgiven starts for the language model's ordering: `fuzzyWords` plus the commonest
    /// words that are a slip away from the letters typed and do not start with them.
    private static func withNearMisses(_ fuzzyWords: [String], prefix: String, sources: Sources) -> [String] {
        guard prefix.count >= fuzzyMinimumPrefix, prefix.last?.isLetter == true else { return fuzzyWords }
        return fuzzyWords + sources.nearMisses(prefix, fuzzyLimit).filter { !fuzzyWords.contains($0) }
    }

    /// The first five of `words` in the spelling the writer uses (see `AmericanSpellings`): a
    /// British spelling becomes the American one, a word then listed twice is listed once, and
    /// letters that are not a word (`withheld`) are never offered back as the whole suggestion.
    ///
    /// `written` is the word just finished, which is not offered again: the callers leave it out
    /// of `words`, but `colour` after `color ` becomes it here, and taken out after the cut it
    /// left a strip of four.
    ///
    /// A word the writer marked never to suggest is taken out here, before the cut, for the same
    /// reason: taken out after it (`withRecentWordFirst`), it left a strip of four although a
    /// sixth word was ranked.
    private static func inPreferredSpelling(_ words: [String], withheld: String?, written: String?, sources: Sources) -> [String] {
        let words = words.filter { !sources.isNeverSuggested($0.lowercased()) }
        guard let spellings = sources.americanSpellings else { return Array(words.prefix(maximumWords)) }
        return Array(spellings.preferring(words).filter { $0 != withheld && $0.lowercased() != written }.prefix(maximumWords))
    }

    /// The word that ends `textBefore`, in lowercase, when no letter of a new word has been typed;
    /// nil inside a word.
    private static func wordJustWritten(parsed: Parsed, textBefore: String) -> String? {
        guard parsed.prefix.isEmpty, let justWritten = lastWords(of: Substring(textBefore), count: 1).last else { return nil }
        return justWritten.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.symbols))
    }

    /// The list as it is shown: recased for where the word will land. Nil for an empty list.
    ///
    /// - Parameters:
    ///   - usualCapitals: `Sources.usualCapitals`, by which `capitalsInUse` tells words always written
    ///     in capitals from caps lock. Not `display`: that also knows what this text wrote in
    ///     capitals, which in a shouted text is every word.
    ///   - display: the writer's own spelling of a word found in the text (`Priyanka`, `ETL`),
    ///     which wins over the lowercase the lists hold.
    private static func prediction(
        _ words: [String], parsed: Parsed, textBefore: String, usualCapitals: (String) -> String?,
        display: (String) -> String? = { _ in nil }
    ) -> NextWordPrediction? {
        // Before any letter of a new word, the word just written is not offered again. A language
        // model likes to repeat it, most of all after a slash (`read/` got `read` back as its
        // second suggestion), and a writer who does mean `had had` types three letters.
        var words = words
        if let written = wordJustWritten(parsed: parsed, textBefore: textBefore) {
            words.removeAll { $0.lowercased() == written }
        }
        // A word that is fixed the moment it is written (`whats`, `thats`) is no word to offer. The
        // lists have them from text written without apostrophes, and a pick of one was changed
        // under the writer's eyes to what the next slot had said.
        words.removeAll { KnownMisspellings.fix(for: $0) != nil }
        guard !words.isEmpty else { return nil }
        let atSentenceStart = parsed.context.last == NextWordModel.sentenceStart
        let capitals = capitalsInUse(textBefore, typedPrefix: parsed.prefix, usualCapitals: usualCapitals)
        // The word typed in full, offered back, is shown exactly as typed: its capitals, its
        // apostrophe. Respelled from the text (`Will`, a name the text uses) or the lists, a pick
        // of it would turn `I will` into `I Will`; as typed, the pick only adds the space.
        let typed = parsed.prefix.lowercased().replacingOccurrences(of: "’", with: "'")
        return NextWordPrediction(
            prefix: parsed.prefix,
            words: words.map {
                // The pronoun is the one word whose capital does not depend on where it stands:
                // `i` and `i'm` typed in full are offered as `I` and `I'm`, and the pick types
                // the capital. Shown as typed, the pick only added a space to `i`.
                guard $0 != typed else { return typed == "i" || typed.hasPrefix("i'") ? "I" + parsed.prefix.dropFirst() : parsed.prefix }
                let shown = recase(display($0) ?? $0, typedPrefix: parsed.prefix, atSentenceStart: atSentenceStart, capitals: capitals)
                // A pick replaces the letters typed, apostrophe included: the writer's curled one
                // stays curled (`don’` picks `don’t`, not a straight one in a curled document).
                return parsed.prefix.contains("’") ? shown.replacingOccurrences(of: "'", with: "’") : shown
            }
        )
    }

    /// The five likeliest words when the language model has an answer, likeliest first.
    ///
    /// Likeliest first, not "most keys saved" first: the model is right often enough that the first
    /// slot should simply be the word, and it is what makes the right verb form come before the
    /// wrong ones (`walked` before `walking` after `Yesterday I`).
    private static func wordsRanked(_ scores: [String: Double]) -> [String] {
        scores.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            // A few more than are shown: two spellings of one word may fold into one slot.
            .prefix(maximumWords + 3)
            .map(\.key)
    }

    /// The score of every candidate: the model's log-probability plus a little of the table's.
    ///
    /// Candidates are everything the table scored for these letters, the model's own best words for
    /// them, and the forgiven misspelled starts. A word the model's dictionary does not have (a name
    /// the writer taught Cotabby) is scored by the table alone.
    private static func candidateScores(
        by languageModel: LanguageModelScores,
        tableScores: [String: Double],
        typed: (prefix: String, withheld: String?),
        fuzzyWords: [String],
        mix: LanguageModelMix
    ) -> [String: Double] {
        let (prefix, withheld) = typed
        var scores: [String: Double] = [:]
        scores.reserveCapacity(tableScores.count + mix.modelCandidates)
        let slip = log(mix.slipPenalty)
        // A word more than a letter shorter than what is typed would mean the writer typed letters
        // that belong to no word (`with` for `withou`); that is not a slip worth offering.
        func isOffered(_ word: String) -> Bool {
            word.hasPrefix(prefix) || word.count >= prefix.count - 1
        }
        func likelihood(of word: String, orElse fallback: Double) -> Double {
            let known = languageModel.logProbability(of: word).map(Double.init) ?? -.infinity
            return (known > -.infinity ? known : fallback) + (word.hasPrefix(prefix) ? 0 : slip)
        }
        for (word, table) in tableScores where isOffered(word) {
            // The table already scaled a near miss down; that was tuned for the table alone and is
            // undone here so the slip is charged once.
            let counted = word.hasPrefix(prefix) ? table : table / fuzzyPenalty
            scores[word] = likelihood(of: word, orElse: log(counted)) + mix.tableWeight * log(counted + mix.tableFloor)
        }
        let unseen = mix.tableWeight * log(mix.tableFloor)
        for candidate in languageModel.best(prefix: prefix, limit: mix.modelCandidates)
        where scores[candidate.word] == nil && candidate.word != withheld && !UnofferedWords.contains(candidate.word) {
            scores[candidate.word] = Double(candidate.logProbability) + unseen
        }
        // A typed whole word the table never saw here and the model ranks below its twelve best
        // (`fromm` typed on purpose) is still the writer's word: scored, so it can be listed.
        if withheld == nil, scores[prefix] == nil, let typed = languageModel.logProbability(of: prefix) {
            scores[prefix] = Double(typed) + unseen
        }
        for word in fuzzyWords
        where scores[word] == nil && word != withheld && isOffered(word) && !UnofferedWords.contains(word) {
            scores[word] = likelihood(of: word, orElse: -.infinity) + unseen
        }
        // The writer's own words from this text (a name, a term): no table has counted them, and
        // the model that just read them knows how likely each is to come again.
        for candidate in languageModel.textWords(prefix: prefix)
        where candidate.word != withheld && !UnofferedWords.contains(candidate.word) {
            scores[candidate.word] = max(scores[candidate.word] ?? -.infinity, Double(candidate.logProbability) + unseen)
        }
        if withheld == nil, let typed = scores[prefix] { scores[prefix] = typed + log(mix.typedWordShare) }
        return scores.filter { $0.value > -.infinity }
    }

    /// The candidates' scores with what this writer's own history says about each word added.
    ///
    /// Why: the model knows the language and the text in front of it, not the writer. Someone who
    /// writes `replay`, `partition` and `backfill` all day got `really`, `people` and `because` after
    /// the first letter, because those are likelier in general. The writer's counts used to reach
    /// the order only through the table's twentieth of a weight, which can move a word by a factor
    /// of two at most, where the model's candidates differ by factors of twenty.
    ///
    /// Two kinds of evidence are added to the model's log-probability, both in the same unit, so a
    /// habit can settle a close call and never overturn a model that is sure:
    ///
    /// - **Their rate of the word against English's**, once a letter is typed:
    ///   `ln((uses + prior) / (expected + prior))`, where `expected` is how often general English
    ///   would have used the word in as many words as the writer has typed. A word they use far
    ///   more than English does (the terms of their trade) gains; `the`, which everyone uses,
    ///   gains nothing, however often they typed it. Counting raw uses instead (the first attempt)
    ///   mostly boosted the common words the model already had right.
    /// - **What they wrote after the same words**: `ln(1 + sightings)` for the last word, and with
    ///   more weight for the last two and three. A sighting counts for less after words they write
    ///   constantly, and a word counts at most once per text it appeared in.
    ///
    /// Why added to the score and not mixed as shares of probability: the counts see one to three
    /// words, the model the whole text. As a share, four sightings could outvote a model that was
    /// nearly certain, which cost general text a full point of first-suggestion accuracy; as a few
    /// tenths of a nat to about two, they decide only where the model was undecided.
    ///
    /// With nothing learned the scores come back unchanged.
    static func withWritersHabits(
        _ scores: [String: Double], prefix: String, context: [String], sources: Sources
    ) -> [String: Double] {
        let habits = sources.mix.habits
        let typedWords = Double(sources.personalTotal())
        guard typedWords > 0, habits.rateWeight > 0 || habits.phraseWeight > 0 || habits.longPhraseWeight > 0 else { return scores }
        let own = prefix.isEmpty || habits.rateWeight <= 0 ? nil : sources.personalWords(prefix)?.counts
        let after = (1...maximumContext).map { length in
            context.count >= length ? sources.personal(Array(context.suffix(length))) : nil
        }
        let phraseTrust = prefix.isEmpty ? habits.phraseTrustBeforeLetters : 1
        var result = scores
        for word in scores.keys {
            var gain = 0.0
            // Asked for only where a count needs it: most candidates were never typed by the writer.
            var knownSpread: Double?
            func spread() -> Double {
                if let knownSpread { return knownSpread }
                let value = Double(sources.personalSpread(word))
                knownSpread = value
                return value
            }
            if !prefix.isEmpty, habits.rateWeight > 0 {
                let expected = typedWords * Double(max(sources.generalCount(word), 1)) / generalWordTotal
                var uses = Double(own?[word] ?? 0)
                if uses > 0 { uses = min(uses, expected + habits.usesCountedPerText * spread()) }
                let ratio = log((uses + habits.ratePrior) / (expected + habits.ratePrior))
                gain += habits.rateWeight * min(habits.rateCeiling, max(habits.rateFloor, ratio))
            }
            for (index, found) in after.enumerated() {
                guard let found, let count = found.counts[word], count > 0 else { continue }
                let sightings = min(Double(count), spread())
                let weight = index == 0 ? habits.phraseWeight : habits.longPhraseWeight
                gain += phraseTrust * weight * log1p(sightings * habits.commonContext / (habits.commonContext + Double(found.total)))
            }
            if gain != 0 { result[word] = (result[word] ?? 0) + gain }
        }
        return result
    }

    /// Stupid-backoff scores for every word that fits the typed prefix (or is a forgiven slip of it)
    /// after each context length, from the table and the writer's own phrases.
    private static func backoffScores(
        context contextWords: [String],
        prefix: String,
        fuzzy: Set<String>,
        sources: Sources
    ) -> [String: Double] {
        var scores: [String: Double] = [:]
        for length in stride(from: min(maximumContext, contextWords.count), through: 0, by: -1) {
            let context = Array(contextWords.suffix(length))
            let weight = pow(backoff, Double(maximumContext - length))
            if let found = sources.model.nextWords(after: context) {
                for entry in found.entries {
                    let exact = matches(entry.word, prefix: prefix)
                    guard exact || fuzzy.contains(entry.word) else { continue }
                    // A word reached only by forgiving a slip in the prefix counts for less.
                    let score = weight * Double(entry.count) / Double(found.total) * (exact ? 1 : fuzzyPenalty)
                    scores[entry.word] = max(scores[entry.word] ?? 0, score)
                }
            }
            let mine = length > 0 ? sources.personal(context) : prefix.isEmpty ? nil : sources.personalWords(prefix)
            if let mine {
                for (word, count) in mine.counts where matches(word, prefix: prefix) {
                    let score = personalBoost * weight * Double(count) / (Double(mine.total) + personalPrior)
                    scores[word] = max(scores[word] ?? 0, score)
                }
            }
        }
        return scores
    }

    /// True when the writer is typing in another language, where English predictions are noise: two
    /// of the last four words are written in another script, or three of the last five are in no
    /// English list and are not capitalized names. One foreign name (`Cancún`) in an English
    /// sentence does not count.
    ///
    /// Three of five, not two of four, because a misspelled English word is in no list either, and
    /// no cheap test tells `wierd` from a word of another language: in the 82,000-word dictionary
    /// nearly every common Spanish, French or German word has an English word one letter away, just
    /// as a slip does. Under two of four, two slips left standing (`it was wierd and shuld `)
    /// switched the strip off for the next words, for the writer who needs it most: on a week of
    /// this fork's own typing that rule silenced between 1% and 5% of all words, in 5% to 21% of
    /// sentences. Three of five cuts that about fivefold and still catches other languages, where
    /// four words in five are unknown, one word later.
    ///
    /// Two kinds of token are English although no list has them whole, and two of either used to
    /// silence the strip for the next four words (`on the 1st and 2nd `, `a well-known, long-term `):
    /// a number with letters on it (`1st`, `5pm`, `v2`), and words joined by a hyphen, a slash or a
    /// dot (`follow-up`, `and/or`, `e.g`), which are judged by their parts.
    static func isOtherLanguage(
        _ text: String, model: NextWordModel, isKnownWord: (String) -> Bool = { _ in false }
    ) -> Bool {
        // Only finished words count: the word being typed is usually just unfinished, not foreign.
        let finished = text.last?.isWhitespace == true ? Substring(text) : text.dropLast(text.reversed().prefix { !$0.isWhitespace }.count)
        let recent = lastWords(of: finished, count: 5)
        // Another script is another language whatever its case, and nobody misspells English into
        // it, so two such words are enough.
        let inAnotherScript = recent.suffix(4).filter { raw in
            raw.unicodeScalars.contains { $0.properties.isAlphabetic && $0.value > 0x24F }
        }
        if inAnotherScript.count >= 2 { return true }
        func isForeign(_ raw: Substring) -> Bool {
            let word = raw.trimmingCharacters(in: wordEdgeMarks)
            guard let first = word.first, word.contains(where: \.isLetter) else { return false }
            if word.unicodeScalars.contains(where: { $0.properties.isAlphabetic && $0.value > 0x24F }) { return true }
            // Latin letters with accents are often names in English text, so only lowercase ones count.
            if word.unicodeScalars.contains(where: { $0.properties.isAlphabetic && !$0.isASCII }) {
                return !first.isUppercase
            }
            // After the script checks, so `5-го` is still Russian.
            // A capital after the first letter is a name somebody made up (`getUserName`, `iPhone`,
            // `macOS`), in any language's text: three function names in a chat message are not
            // another language.
            guard !first.isUppercase, !word.contains(where: \.isNumber),
                  !word.dropFirst().contains(where: \.isUppercase) else { return false }
            let lowered = word.lowercased().replacingOccurrences(of: "’", with: "'")
            // Foreign only when no part is English: `e-mail` and `co-founder` have a part no list
            // has, and a writer in another language rarely joins an English word to their own twice
            // in four words. A word with no joining mark is its own single part, as before.
            return !lowered.split(whereSeparator: CurrentWordExtractor.stripJoiningMarks.contains).contains { part in
                let part = String(part)
                return model.contains(part) || isKnownWord(part) || KnownMisspellings.fix(for: part) != nil
            }
        }
        let foreign = recent.filter(isForeign).count
        guard foreign == 3 else { return foreign > 3 }
        // Three is also what a sentence about tools holds (`move the kubectl and terraform configs to
        // ansible`), and the strip went quiet in just the sentences with the most in them. The words
        // before settle it: a writer who has been writing English still is. The fourth unknown word
        // in five decides it all the same, so a real change of language costs one word more.
        let earlier = lastWords(of: finished, count: 5 + wordsThatShowTheLanguage).dropLast(5)
        return earlier.count < wordsThatShowTheLanguage || earlier.filter(isForeign).count * 4 > earlier.count
    }

    /// Kept, because building the union anew for every word cost more than trimming the word.
    private static let wordEdgeMarks = CharacterSet.punctuationCharacters.union(.symbols)

    /// How many words before the last five `isOtherLanguage` looks at when those are not clear.
    private static let wordsThatShowTheLanguage = 8

    /// How likely `word` is to come next after `textBefore` (which should end at a word boundary),
    /// by the same backoff as `predict`, from the bundled table only. 0 when the table never saw it
    /// there. The spelling ranker uses this to prefer the fix that fits the sentence.
    static func contextScore(of word: String, after textBefore: String, model: NextWordModel) -> Double {
        contextScorer(after: textBefore, model: model)(word)
    }

    /// `contextScore` for many words after the same text: the text is read once, here, and the
    /// returned closure only looks words up in the table. The spelling ranker scores about twenty
    /// candidates for one slip, and reading a long sentence again for each of them cost 20 ms.
    static func contextScorer(after textBefore: String, model: NextWordModel) -> (String) -> Double {
        let text = textBefore.last.map { $0.isWhitespace } == false ? textBefore + " " : textBefore
        guard let parsed = parse(text) else { return { _ in 0 } }
        let contextWords = parsed.context.map { KnownMisspellings.fix(for: $0)?.lowercased() ?? $0 }
        return { word in
            let target = word.lowercased()
            var best = 0.0
            for length in stride(from: min(maximumContext, contextWords.count), through: 1, by: -1) {
                guard let found = model.nextWords(after: Array(contextWords.suffix(length))),
                      let entry = found.entries.first(where: { $0.word == target }) else { continue }
                best = max(best, pow(backoff, Double(maximumContext - length)) * Double(entry.count) / Double(found.total))
            }
            return best
        }
    }

    private static func matches(_ word: String, prefix: String) -> Bool {
        !word.hasPrefix("<") && word.hasPrefix(prefix)
    }

    // MARK: - Reading the text

    private struct Parsed {
        let context: [String]
        let prefix: String
    }

    /// The last words of the current sentence (names and numbers as classes) and the partial word.
    private static func parse(_ text: String) -> Parsed? {
        var body = Substring(text)
        var prefix = ""
        var joinsAfterDot = false
        if let last = body.last, last.isLetter || last == "'" || last == "’" {
            var start = body.endIndex
            while start > body.startIndex {
                let previous = body.index(before: start)
                let character = body[previous]
                guard character.isLetter || character == "'" || character == "’" else { break }
                start = previous
            }
            // An apostrophe belongs to a word only after one of its letters (`don't`). Before the
            // first letter it is an opening quote (`He said 'th`): kept in the prefix, no word
            // started with it, so the strip stayed empty for the whole quoted word, and a pick
            // would have replaced the quote along with the letters.
            while start < body.endIndex, body[start] == "'" || body[start] == "’" { start = body.index(after: start) }
            prefix = String(body[start...])
            body = body[..<start]
            // Nothing but the quote yet: as after `"`, there is no word to complete.
            guard !prefix.isEmpty else { return nil }
            // Directly after a symbol or digit (`@jo`, `3rd`) the "word" is not prose. After a dot
            // or a slash it is, when the token is plain words joined by it (`users.na`, `read/wr`).
            // After an opening quote or bracket it is too; `'` can only be one here, since one
            // that followed a letter was taken into the word above. A long dash opens the next
            // clause (`done—th`), and the word after it used to get no strip at all.
            // A mention chip or an inline picture (U+FFFC) is where a word starts, too.
            if let before = body.last, !before.isWhitespace, !"\"'(“‘-\u{FFFC}".contains(before),
               !CurrentWordExtractor.longDashes.contains(before) {
                guard CurrentWordExtractor.endsInJoinedWords(text) else { return nil }
                joinsAfterDot = before == "."
            }
        } else if let last = body.last, !last.isWhitespace {
            // Right after a mark that joins words or opens a quote or bracket, the next word is
            // suggested as after a space. A dot there is read as a join, like the dot in
            // `users.na`: the word before it is the context (`name.` offers what follows `name`).
            guard opensTheNextWord(last, in: text) else { return nil }
            joinsAfterDot = last == "."
        }
        if joinsAfterDot, let dot = body.indices.last {
            // The dot inside `users.na` is not the end of a sentence: the words before it are still
            // the context, and the next word does not start with a capital.
            body = body[..<dot] + " "
        }
        return Parsed(context: lastContextTokens(ofSentenceEndingIn: body), prefix: prefix)
    }

    /// `CurrentWordExtractor.opensTheNextWord`, less the dot of an abbreviation or an initial
    /// (`e.g.`, `Mr.`, `J.`): that dot joins nothing, and the word after it comes a space later.
    private static func opensTheNextWord(_ mark: Character, in text: String) -> Bool {
        guard CurrentWordExtractor.opensTheNextWord(mark, in: text) else { return false }
        return mark != "." || !endsInAnAbbreviation(text)
    }

    /// True when the last token of `text` is a known abbreviation, or its last dotted part is
    /// a single letter (an initial, `U.S.`).
    private static func endsInAnAbbreviation(_ text: String) -> Bool {
        let lastRun = text.split(whereSeparator: \.isWhitespace).last.map { $0.lowercased() } ?? ""
        let word = lastRun.drop { !$0.isLetter }
        if SentenceCapitalization.abbreviations.contains(String(word)) { return true }
        return word.dropLast().split(separator: ".").last.map { $0.count == 1 } ?? false
    }

    /// How much of the end of a sentence is read for its last words before the whole of it is.
    private static let contextTailCharacters = 240

    /// The last `maximumContext` tokens of `contextTokens(of:)`, without making the rest.
    ///
    /// This runs on every key. A sentence is whatever follows the last full stop, and in a list, a
    /// long message with no punctuation or a pasted block that is thousands of characters, each
    /// one turned into a token, lowercased and classified so that three could be kept. The end of
    /// the sentence gives the same three whenever it holds four tokens or more: a token's class
    /// depends on the token and on not being the sentence's first, and none of the last three of
    /// four is the first.
    static func lastContextTokens(of sentence: Substring) -> [String] {
        if let cut = sentence.index(sentence.endIndex, offsetBy: -contextTailCharacters, limitedBy: sentence.startIndex),
           let tail = lastTokensMidSentence(in: sentence[cut...]) {
            return tail
        }
        return Array(contextTokens(of: sentence).suffix(maximumContext))
    }

    /// `lastContextTokens(of:)` for the sentence `body` ends in, found without walking back to
    /// where that sentence starts when its end already gives the answer.
    ///
    /// Looking for the sentence start walked back over the whole sentence on every key: in a long
    /// chat message with no full stop that is the whole field, 1.2 ms a key, all of it to find a
    /// start that `lastContextTokens(of:)` then threw away for the last 240 characters. When no
    /// sentence ends inside those characters, the sentence starts before them, and what is read
    /// from them is exactly what the whole sentence would give; only when they hold too few
    /// tokens is the start looked for after all.
    private static func lastContextTokens(ofSentenceEndingIn body: Substring) -> [String] {
        if let cut = body.index(body.endIndex, offsetBy: -contextTailCharacters, limitedBy: body.startIndex) {
            if let start = lastSentenceEnd(in: body, notBefore: cut) { return lastContextTokens(of: body[start...]) }
            if let tail = lastTokensMidSentence(in: body[cut...]) { return tail }
        }
        return lastContextTokens(of: body[sentenceStart(of: body)...])
    }

    /// The last `maximumContext` tokens after the first white space of `tail`, read as words in the
    /// middle of a sentence, or nil when there are not more than that many (the first of them may
    /// then be the sentence's first word, which is classed differently).
    private static func lastTokensMidSentence(in tail: Substring) -> [String]? {
        guard let boundary = tail.firstIndex(where: \.isWhitespace) else { return nil }
        let found = tokens(in: tail[boundary...])
        guard found.count > maximumContext else { return nil }
        return found.suffix(maximumContext).map { classify($0, position: 1) }
    }

    /// Where the sentence the caret is in begins: after the last `.`, `!`, `?` or line break that
    /// ends one, or at the start of `body`.
    ///
    /// The one rule for where a sentence starts, shared by the strip, the training record's
    /// sentence so far (`StripUseTracker.sentenceSoFar`) and whoever learns finished sentences:
    /// when they disagreed, the strip predicted from one sentence and the record or the learner
    /// kept another (`fruit or nuts` learned as a sentence of its own after `e.g.`).
    /// - Parameter dotNeedsASpace: a dot ends a sentence only with white space after it. Text
    ///   that is saved needs this, since the dot in `report.txt` or a web address ends nothing and
    ///   cut there the saved text began in the middle of the address. The strip never sees such a
    ///   dot at the caret: `parse` reads it as a join first.
    static func sentenceStart(of body: Substring, dotNeedsASpace: Bool = false) -> Substring.Index {
        lastSentenceEnd(in: body, notBefore: body.startIndex, dotNeedsASpace: dotNeedsASpace) ?? body.startIndex
    }

    /// Just past the last mark at or after `floor` that ends a sentence, or nil when none there
    /// does. The rules that decide it read the text around a mark, before `floor` too, so a mark
    /// is judged the same however far back the search goes; only marks before `floor` are not
    /// looked for. That is what lets a caller search the end of a long text and stop.
    ///
    /// The dot of an abbreviation ends nothing. After `See e.g. ` the sentence goes on, but read as
    /// an end it made the strip offer sentence openers with a capital (`The`, `What`), and a pick
    /// typed a capital into the middle of the sentence. Such a dot is passed over together with
    /// its whole token, so the dot inside `e.g.` is not then taken for an end either.
    static func lastSentenceEnd(
        in body: Substring, notBefore floor: Substring.Index, dotNeedsASpace: Bool = false
    ) -> Substring.Index? {
        var end = body.endIndex
        // Every line break ends a sentence, not only "\n": "\r\n" is one Swift Character that is
        // not "\n", and some text views write U+2028 for a soft break. Missed, the strip offered the
        // last line's words in lowercase where the capitalizer gave the new line its capital.
        while end > floor, let mark = body[floor..<end].lastIndex(where: { ".!?".contains($0) || $0.isNewline }) {
            guard let earlier = searchGoesOn(pastMarkAt: mark, in: body, dotNeedsASpace: dotNeedsASpace) else {
                return body.index(after: mark)
            }
            end = earlier
        }
        return nil
    }

    /// Where to look on from, back towards the start, when the mark at `mark` ends no sentence;
    /// nil when it does end one.
    private static func searchGoesOn(pastMarkAt mark: Substring.Index, in body: Substring, dotNeedsASpace: Bool) -> Substring.Index? {
        guard !body[mark].isNewline else { return nil }
        let after = body[body.index(after: mark)...]
        // A quote with a space after it closes what was quoted, and the sentence around it goes
        // on: `She asked "Why?" he`. The capitalizer reads it so (`SentenceCapitalization
        // .isSentenceStart`), and the strip offering `The` there put a capital mid-sentence.
        let quotes = after.prefix { "\"'”’".contains($0) }
        if !quotes.isEmpty, after.dropFirst(quotes.count).first?.isWhitespace == true { return mark }
        guard body[mark] == "." else { return nil }
        if dotNeedsASpace, after.first?.isWhitespace != true { return mark }
        // The point in `2.1` or `3.14` is inside a number: `version 2.1 ` is still the
        // sentence that began before `version`.
        if body[..<mark].last?.isNumber == true, after.first?.isNumber == true { return mark }
        // The last dot of `Wait...` trails off; it ends no sentence. The capitalizer reads
        // it so (`SentenceCapitalization.isSentenceStart`), and the strip offering `The`
        // after it disagreed with the fix typed a word later.
        if body[..<mark].last == "." {
            return body[..<mark].lastIndex(where: { $0 != "." }).map { body.index(after: $0) } ?? body.startIndex
        }
        return abbreviationStart(in: body, endingAtDot: mark)
    }

    /// Where the abbreviation that the dot at `dot` ends begins, or nil when that dot ends an
    /// ordinary word.
    ///
    /// Which tokens are abbreviations is `SentenceCapitalization`'s knowledge (the capitalizer asks
    /// the same question as each word is finished), so the strip and the capitalizer agree and
    /// there is one list to extend. Only the token the dot ends is read, never the text before it:
    /// this runs on every key.
    private static func abbreviationStart(in body: Substring, endingAtDot dot: Substring.Index) -> Substring.Index? {
        let tokenStart = body[..<dot].lastIndex(where: \.isWhitespace).map { body.index(after: $0) } ?? body.startIndex
        // `(e.g.` and `"i.e.` are the abbreviation behind an opening mark. A digit is not one:
        // `1st.` is not the `st.` of a street.
        let token = body[tokenStart...dot].drop { !$0.isLetter && !$0.isNumber }
        let abbreviation = token.lowercased()
        // `no.` is in that list for `no. 5`, where a number follows. Before a word, which is all the
        // strip suggests, `No.` is an answer and the next word does start a sentence.
        guard abbreviation != "no." else { return nil }
        if SentenceCapitalization.abbreviations.contains(abbreviation) { return token.startIndex }
        // An initial or a dotted acronym (`J.`, `U.S.`): its last dotted part is one letter, as
        // `endsInAnAbbreviation` and the capitalizer read it. Without this, `the U.S. ` made the
        // strip offer `The` where the capitalizer leaves `economy` in lowercase. A digit is no
        // initial: `step 5. ` ends a sentence.
        let lastPart = abbreviation.dropLast().split(separator: ".").last
        guard let lastPart, lastPart.count == 1, lastPart.allSatisfy(\.isLetter) else { return nil }
        return token.startIndex
    }

    /// One sentence as the model sees it: `<s>`, then lowercased words with names and numbers as
    /// classes. The personal phrase model learns in exactly this form.
    static func contextTokens(of sentence: some StringProtocol) -> [String] {
        [NextWordModel.sentenceStart] + tokens(in: Substring(sentence)).enumerated().map { position, raw in
            classify(raw, position: position)
        }
    }

    /// Words (letters with inner apostrophes) and digit runs, like the builder's
    /// `[A-Za-z]+(?:['’][A-Za-z]+)*|\d+`.
    static func tokens(in text: Substring) -> [String] {
        var result: [String] = []
        var current = ""
        var pendingApostrophe = false
        func flush() {
            if !current.isEmpty { result.append(current) }
            current = ""
            pendingApostrophe = false
        }
        for character in text {
            if character.isASCII, character.isLetter {
                if let last = current.last, last.isNumber { flush() }
                if pendingApostrophe { current.append("'") }
                pendingApostrophe = false
                current.append(character)
            } else if character.isASCII, character.isNumber {
                if let last = current.last, !last.isNumber { flush() }
                current.append(character)
            } else if character == "'" || character == "’", current.last?.isLetter == true, !pendingApostrophe {
                pendingApostrophe = true
            } else {
                flush()
            }
        }
        flush()
        return result
    }

    /// Same rule the model was built with: a capitalized word mid-sentence (other than I) is a name.
    private static func classify(_ raw: String, position: Int) -> String {
        if raw.allSatisfy(\.isNumber) { return NextWordModel.number }
        if position > 0, raw.first?.isUppercase == true, !isAllCaps(raw), raw != "I", !raw.hasPrefix("I'"), !raw.hasPrefix("I’") {
            return NextWordModel.name
        }
        return raw.lowercased().replacingOccurrences(of: "’", with: "'")
    }

    /// Two or more letters, all capitals: shouting or caps lock, not a name.
    private static func isAllCaps(_ raw: String) -> Bool {
        raw.filter(\.isLetter).count >= 2 && raw == raw.uppercased()
    }

    /// Capitals typed in the current word that are caps lock on their own. Two are not: that is
    /// Shift held one letter too long (`THe`, see `CaseSlip`).
    private static let capitalsTypedThatShout = 3
    /// How many finished words in capitals `wordsBeforeAreInCapitals` asks for, and the most it reads to find
    /// them (one-letter capitals are read and passed over).
    private static let wordsInCapitalsThatShout = 2...3
    private static let wordsReadForShouting = 6

    /// True when the writer is typing in capitals (caps lock, a heading), so that a suggestion
    /// should be in capitals too.
    ///
    /// A pick types the suggestion into the text, so a wrong answer either way becomes wrong text:
    /// `AND` after `We work with NASA `, or `Because` in place of the `BECAU` the writer typed.
    /// The rule this replaces asked only for one all-caps word before the caret, which every
    /// acronym is. The evidence now, nearest the caret first:
    ///
    /// - A lowercase letter typed in this word: not shouting.
    /// - Three capitals typed in this word (`BEC`): shouting, whatever came before.
    /// - Otherwise the finished words before the caret decide. The last three (two, when the text
    ///   has no more) must all be in capitals: one acronym is not shouting, and neither are two
    ///   after a lowercase word (`the REST API `). A capital standing alone (`I`, `A`, the letters
    ///   of `U.S.`) is a capital in any sentence, so it is passed over. And words that are always
    ///   written in capitals (`JSON API `) say nothing about caps lock when they are all there is.
    ///
    /// The two kinds of evidence are told apart in the answer. Words in capitals before the caret
    /// are caps lock, and everything is completed in capitals. Three capitals typed with nothing
    /// in capitals before them may as well be an acronym the writer is about to make plural
    /// (`SDK`, then `s`): the acronym with an `s` is offered that way, as `SDKs`, and no longer as
    /// `SDKS`. Every other word is still completed in capitals (`BEC` → `BECAUSE`).
    private static func capitalsInUse(_ textBefore: String, typedPrefix: String, usualCapitals: (String) -> String?) -> CapitalsInUse {
        let typed = typedPrefix.filter(\.isLetter)
        guard typed == typed.uppercased() else { return .none }
        if wordsBeforeAreInCapitals(textBefore, typedPrefix: typedPrefix, usualCapitals: usualCapitals) { return .capsLock }
        return typed.count >= capitalsTypedThatShout ? .typedOnly : .none
    }

    private enum CapitalsInUse {
        case none
        /// Three or more capitals in the word being typed, and no caps lock before it.
        case typedOnly
        case capsLock
    }

    private static func wordsBeforeAreInCapitals(_ textBefore: String, typedPrefix: String, usualCapitals: (String) -> String?) -> Bool {
        let body = textBefore.dropLast(typedPrefix.count)
        let isWordCharacter: (Character) -> Bool = { $0.isLetter || $0 == "'" }
        // Read from the end, a word at a time: this runs on every key, and splitting the whole
        // text for its last pieces cost more the longer the document got.
        var inCapitals: [String] = []
        var end = body.endIndex
        var wordsRead = 0
        while inCapitals.count < wordsInCapitalsThatShout.upperBound, wordsRead < wordsReadForShouting {
            // Only this line is read. A heading in capitals (`REST API`) says nothing about the
            // line under it, and put every suggestion there in capitals.
            var isLineStart = false
            while end > body.startIndex, !isWordCharacter(body[body.index(before: end)]) {
                end = body.index(before: end)
                if body[end].isNewline { isLineStart = true; break }
            }
            if isLineStart { break }
            var start = end
            while start > body.startIndex, isWordCharacter(body[body.index(before: start)]) { start = body.index(before: start) }
            guard start < end else { break }
            let word = String(body[start..<end])
            end = start
            wordsRead += 1
            if word.count == 1, word == word.uppercased() { continue }
            guard isAllCaps(word) else { return false }
            inCapitals.append(word)
        }
        return inCapitals.count >= wordsInCapitalsThatShout.lowerBound
            && !inCapitals.allSatisfy { usualCapitals($0.lowercased()) == $0 }
    }

    /// The last `count` whitespace-separated words of `text`, in order, read from the end so the
    /// cost does not depend on how long the text is.
    static func lastWords(of text: Substring, count: Int) -> [Substring] {
        var words: [Substring] = []
        var end = text.endIndex
        while words.count < count {
            while end > text.startIndex, text[text.index(before: end)].isWhitespace { end = text.index(before: end) }
            guard end > text.startIndex else { break }
            var start = end
            while start > text.startIndex, !text[text.index(before: start)].isWhitespace { start = text.index(before: start) }
            words.append(text[start..<end])
            end = start
        }
        return words.reversed()
    }

    private static func recase(_ word: String, typedPrefix: String, atSentenceStart: Bool, capitals: CapitalsInUse) -> String {
        if capitals == .typedOnly, word.lowercased() == typedPrefix.lowercased() + "s" { return typedPrefix + "s" }
        if capitals != .none { return word.uppercased() }
        if word == "i" || word.hasPrefix("i'") { return "I" + word.dropFirst() }
        let capitalize = atSentenceStart && typedPrefix.isEmpty || typedPrefix.first?.isUppercase == true
        // A word with a capital inside is written one way wherever it stands: `macOS`, `iOS`,
        // `gRPC` at the start of a sentence, not `MacOS`, `IOS`, `GRPC`.
        guard capitalize, !word.dropFirst().contains(where: \.isUppercase) else { return word }
        return word.prefix(1).uppercased() + word.dropFirst()
    }
}
