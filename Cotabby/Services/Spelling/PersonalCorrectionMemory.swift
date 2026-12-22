import Foundation

/// Remembers which replacement the writer chose for each misspelling.
///
/// Dictionaries rank corrections by how common a word is in books, but one person's recurring
/// misspellings are far more predictable than that: someone who always types `becuase` always means
/// `because`. Every accepted, auto-applied, or list-picked fix is recorded here and fed back into
/// `SpellingCandidateRanker`, so repeat fixes climb toward the auto-apply tier over days of use.
///
/// `CotabbyAppEnvironment` owns one instance for the app lifetime. Storage is a small UserDefaults
/// dictionary keyed by the lowercased typo; it holds only words the writer already typed into
/// fields where Cotabby was active and never leaves the Mac.
@MainActor
final class PersonalCorrectionMemory {
    static let defaultsKey = "cotabbyPersonalCorrections"
    static let keptDefaultsKey = "cotabbyKeptWords"
    static let standingDefaultsKey = "cotabbyWordsLeftStanding"
    static let recentDefaultsKey = "cotabbyRecentCorrections"
    /// How many of the last outcomes of a slip are remembered in order. A slip is settled when
    /// all of them made the same fix (`settledFix`).
    static let recentOutcomesKept = 3
    /// The longest slip that can be settled. Short words are where this matters and where it
    /// was measured: a slip has to come back several times to settle, and in two recorded weeks
    /// only slips of up to five letters did.
    static let longestSettledSlip = 5
    /// A flagged word left standing in this many finished lines is the writer's own word (see
    /// `recordLeftStanding`).
    static let linesBeforeAWordIsKept = 3
    /// The lines a word left standing needs on top of that for each fix the writer accepted for
    /// it (see `recordLeftStanding`).
    static let linesForEachFixOnRecord = 3
    /// Oldest-inserted typos are evicted past this size, bounding the plist.
    static let maximumTypos = 2_000

    private let userDefaults: UserDefaults
    /// Whether what changed is stored off the main thread (`PersonalDataDisk.set`), as the app
    /// does: each store copies a whole dictionary of up to `maximumTypos` entries, and it used to
    /// do so while the writer typed the word after a fix.
    private let writesInBackground: Bool
    private var entries: [String: [String: Int]] {
        // Any change to the fixes on record makes the index of their starts stale.
        didSet { slipsByFirstLetters = nil }
    }
    /// The slips on record by their first `lettersOfAStart` letters, built when first asked and
    /// dropped when a fix is recorded, so the strip's question on every key reads a handful of
    /// slips instead of all 2,000.
    private var slipsByFirstLetters: [String: [String]]?
    private var insertionOrder: [String]
    /// Words (or `previous word` pairs for real-word checks) the writer chose to keep as typed.
    private var kept: [String]
    /// How many finished lines each flagged word was left standing in, for words not yet kept.
    private var leftStanding: [String: Int]
    /// The last outcomes of each slip, oldest first: the word it was fixed to, or "" for an
    /// automatic fix the writer undid or changed (`settledFix`).
    private var recent: [String: [String]]

    init(userDefaults: UserDefaults = .standard, writesInBackground: Bool = false) {
        self.userDefaults = userDefaults
        self.writesInBackground = writesInBackground
        entries = userDefaults.dictionary(forKey: Self.defaultsKey) as? [String: [String: Int]] ?? [:]
        insertionOrder = Array(entries.keys)
        kept = userDefaults.stringArray(forKey: Self.keptDefaultsKey) ?? []
        leftStanding = userDefaults.dictionary(forKey: Self.standingDefaultsKey) as? [String: Int] ?? [:]
        recent = userDefaults.dictionary(forKey: Self.recentDefaultsKey) as? [String: [String]] ?? [:]
    }

    /// Main-actor stores deallocated inside app-hosted tests need a nonisolated deinit; see
    /// `SuggestionQualityMetricsStore`.
    nonisolated deinit {}

    /// Accept counts per lowercased replacement for `typo`.
    func acceptedReplacements(for typo: String) -> [String: Int] {
        entries[typo.lowercased()] ?? [:]
    }

    /// Told the word that was just corrected to another one, so whoever learned it as the
    /// writer's own (`PersonalVocabulary`) can forget it.
    var onCorrected: ((_ typo: String) -> Void)?

    func recordAccepted(typo: String, replacement: String, notingOutcome: Bool = true) {
        let key = typo.lowercased()
        let value = replacement.lowercased()
        guard !key.isEmpty, !value.isEmpty, key != value else { return }
        onCorrected?(key)
        // Correcting a word says it was not meant as typed, whatever an earlier undo suggested.
        // Without this, undoing one wrong automatic fix (`wich` made into `with` when `which` was
        // meant) marked the slip as intended and it was never flagged again.
        if let index = kept.firstIndex(of: key) {
            kept.remove(at: index)
            store(kept, forKey: Self.keptDefaultsKey)
        }
        if leftStanding.removeValue(forKey: key) != nil {
            store(leftStanding, forKey: Self.standingDefaultsKey)
        }
        if entries[key] == nil {
            insertionOrder.append(key)
        }
        entries[key, default: [:]][value, default: 0] += 1
        if notingOutcome { noteOutcome(value, of: key) }
        while entries.count > Self.maximumTypos, let oldest = insertionOrder.first {
            insertionOrder.removeFirst()
            entries.removeValue(forKey: oldest)
            recent.removeValue(forKey: oldest)
        }
        store(entries, forKey: Self.defaultsKey)
        store(recent, forKey: Self.recentDefaultsKey)
    }

    /// The fix the writer's last three outcomes for a short slip all made, or nil when there
    /// are fewer, they differ, or one of them was a fix the writer did not keep.
    ///
    /// Why this exists next to the counts: the counts never forget, and that is the wrong
    /// memory for "what does this writer mean by this slip now". On a recorded day one slip was
    /// decided 155 times; the writer ended on the same word all 90 times the outcome is known,
    /// and still got the bar for 81 of them, in runs of up to 35 in a row. The count of their
    /// fix had been halved by one undo (`demoteHabit`), the count of the slip's other reading
    /// had been run up weeks earlier by wrong automatic fixes that were typed past, and the
    /// rule that a habit must outnumber its rival four to one then needed dozens of picks to
    /// be true again. Each of those picks said the same thing, and none was heard.
    ///
    /// So the last three outcomes are kept in order and asked first. Replayed over two recorded
    /// weeks, "the last three made the same fix" would have made 229 fixes that were only
    /// offered; of the 104 whose outcome is known, 98 were the word the writer ended on. It was
    /// compared with a longer memory that allows one exception (more fixes, as many wrong) and
    /// with two outcomes (more wrong). And it stops by itself: an undone fix is an outcome too,
    /// so one undo takes the slip back to asking until the writer has chosen the same word
    /// three times running again.
    func settledFix(for typo: String) -> String? {
        let key = typo.lowercased()
        guard key.count <= Self.longestSettledSlip, let outcomes = recent[key],
              outcomes.count == Self.recentOutcomesKept, let fix = outcomes.first, fix != Self.rejected,
              outcomes.allSatisfy({ $0 == fix }) else { return nil }
        return fix
    }

    private static let undosThatKeepAWord = 2
    private var capitalsTakenBack: Set<String> = []

    /// The mark for an automatic fix the writer did not keep. No fix is the empty word.
    private static let rejected = ""

    private func noteOutcome(_ outcome: String, of key: String) {
        recent[key] = Array(((recent[key] ?? []) + [outcome]).suffix(Self.recentOutcomesKept))
    }

    /// The writer undid an automatic fix, or changed it into another word. Returns true when that
    /// fix was a habit of theirs (made often enough to be automatic), in which case it is only
    /// taken down a step: it still leads the bar, and is automatic again once they make it again.
    ///
    /// Why not simply "keep the word as typed", as for any other undone fix: a kept word is never
    /// flagged again, and one undo then switched off a fix the writer had made dozens of times.
    /// In a recorded day the commonest slip of all (a ninth of every slip made) was undone once,
    /// possibly by a stray key, and from then on stood in the text unflagged. One undo against a
    /// habit is a doubt, not a verdict.
    ///
    /// How far down depends on how long the habit has stood. A fix made a few times goes back
    /// to leading the bar. A fix made twenty times or more loses half its uses and stays
    /// automatic: on a later recorded day a fix made over fifty times was set back to two by
    /// one replacement, the slip's other reading then had as many uses, neither led, and the
    /// dictionary's choice was typed for the writer for hours. Three rejections in a row still
    /// take any habit down.
    static let longStandingHabitCount = 20

    @discardableResult
    func demoteHabit(typo: String, fix: String) -> Bool {
        demote(typo: typo, fix: fix).wasHabit
    }

    /// The writer put the word they meant where an automatic fix stood. The fix counts as rejected
    /// and the word as chosen, but the rejection is the slip's newest outcome and the word is not
    /// noted after it: the pair of marks kept three wrong fixes in a row from ever reading as
    /// three rejections, and a habit of a hundred was still made for the writer after the fourth.
    func recordReplacedFix(typo: String, fix: String, meant: String) {
        let demoted = demote(typo: typo, fix: fix)
        recordAccepted(typo: typo, replacement: meant, notingOutcome: !demoted.rejectionWasNoted)
    }

    private func demote(typo: String, fix: String) -> (wasHabit: Bool, rejectionWasNoted: Bool) {
        let key = typo.lowercased(), value = fix.lowercased()
        // Whatever the counts say, the fix was just not kept: that is the newest outcome of
        // the slip (`settledFix`). Only for a slip with fixes on record; a guess undone once
        // makes the word kept instead, and needs no history.
        let rejectionWasNoted = entries[key] != nil
        if rejectionWasNoted {
            noteOutcome(Self.rejected, of: key)
            store(recent, forKey: Self.recentDefaultsKey)
        }
        guard let count = entries[key]?[value], count >= SpellingCandidateRanker.habitAutoCount
        else { return (false, rejectionWasNoted) }
        // A fix from the certain-misspellings table is made whatever the counts say (the ranker
        // never reads them for it), so a step down would change nothing and the writer would get
        // the same fix in every sentence. The second undo within the last few keeps the word
        // instead. Not the first: one stray Command+Z would switch off a fix they rely on.
        if KnownMisspellings.fix(for: key) != nil {
            let undone = recent[key]?.filter { $0 == Self.rejected }.count ?? 0
            return (undone < Self.undosThatKeepAWord, rejectionWasNoted)
        }
        // Halving alone did not keep the promise above for a fix made eighty times or more:
        // 80, 40, 20, 10 is still made for the writer after the third undo.
        let rejectedEveryRecentTime = recent[key]?.count == Self.recentOutcomesKept
            && recent[key]?.allSatisfy { $0 == Self.rejected } == true
        let isHalved = count >= Self.longStandingHabitCount && !rejectedEveryRecentTime
        entries[key]?[value] = isHalved ? count / 2 : SpellingCandidateRanker.habitLeadCount
        // Halved together with the slip's other readings. A fix is made for the writer while
        // it has four times the uses of any other reading, and halving one side of that broke
        // it: a slip fixed 64 times with 6 uses of other words stood at 21 against 7 after
        // its third stray replacement in a week and went back to asking, fourteen times in a
        // day, each answered with the same word. Halved on both sides the ratio is what the
        // writer's history says it is, and the three-refusals rule above still ends a habit.
        if isHalved, let others = entries[key] {
            for (other, uses) in others where other != value {
                entries[key]?[other] = uses / 2 > 0 ? uses / 2 : nil
            }
        }
        store(entries, forKey: Self.defaultsKey)
        return (true, rejectionWasNoted)
    }

    /// The writer took back a capital Cotabby gave a word at the start of a sentence. The first time
    /// may be about that one line (a command, a quote); the second time the word is left in
    /// lowercase from then on. Held for the session only: it is one step towards a decision.
    func recordCapitalTakenBack(_ word: String) {
        if !capitalsTakenBack.insert(word.lowercased()).inserted { recordKept(word) }
    }

    /// Picking the quoted "as typed" slot means "stop flagging this", so the bar does not come back
    /// for the same word a moment later.
    func recordKept(_ key: String) {
        let key = key.lowercased()
        guard !key.isEmpty, !kept.contains(key) else { return }
        kept.append(key)
        if kept.count > Self.maximumTypos { kept.removeFirst(kept.count - Self.maximumTypos) }
        store(kept, forKey: Self.keptDefaultsKey)
    }

    /// A word Cotabby flags was still there, as typed, in a line the writer finished: they saw
    /// the offer, or would have, and wrote on. The third such line makes the word kept, as if
    /// they had picked the quoted slot on the bar. Returns true when this call did that.
    ///
    /// Why: nothing used to learn from typing past the bar, only from the quoted slot, which this
    /// fork's writer never used in a day of work. A product name they wrote 25 times was flagged
    /// 24 times, with the same wrong fix offered each time, and the sentence model "corrected" it
    /// besides.
    ///
    /// Why three lines and not one: a slip the writer did not notice is also left standing. On
    /// that same day every such slip (53 forms) stood in exactly one line; the words that came
    /// back were real ones. Accepting a fix later takes a kept word back out (`recordAccepted`),
    /// so a wrong lesson can be unlearned by correcting the word once.
    ///
    /// A word with a fix on record needs three more lines for each time it was corrected, counted
    /// since the last correction (`recordAccepted` starts the tally over). It used to be never
    /// counted at all: the writer once took `enter` from the bar for the name of a product they
    /// then wrote all day, and every line after that was offered the same wrong fixes, with the
    /// word kept off the recent list as a slip. One fix is not outweighed by a few lines (a real
    /// slip is also missed now and then), but it is by twice as many as an ordinary word needs.
    @discardableResult
    func recordLeftStanding(_ word: String) -> Bool {
        let key = word.lowercased()
        guard key.count >= 3, !kept.contains(key) else { return false }
        let fixesOnRecord = entries[key]?.values.reduce(0, +) ?? 0
        let lines = (leftStanding[key] ?? 0) + 1
        defer { store(leftStanding, forKey: Self.standingDefaultsKey) }
        guard lines >= Self.linesBeforeAWordIsKept + Self.linesForEachFixOnRecord * fixesOnRecord else {
            // Mostly one-off slips, which never come back: when the tally is full, the singles go.
            if leftStanding.count >= Self.maximumTypos { leftStanding = leftStanding.filter { $0.value > 1 } }
            leftStanding[key] = lines
            return false
        }
        leftStanding.removeValue(forKey: key)
        recordKept(key)
        return true
    }

    /// Settled automatic fixes: kept ones count as accepted, undone ones mark the typed word as
    /// intended.
    func record(changes: [(typed: String, fixed: String)], kept: Bool) {
        for change in changes {
            if kept {
                recordAccepted(typo: change.typed, replacement: change.fixed)
            } else {
                recordKept(change.typed)
            }
        }
    }

    enum ReviewOutcome {
        case accepted
        case kept
    }

    /// One decision on the sentence review card. A chosen replacement counts like a picked fix. A
    /// kept word stops being flagged: a real word under "previous word + word" (the key the
    /// wrong-word checks read, so `their house` is remembered without silencing every `their`), a
    /// misspelling under the word itself.
    @discardableResult
    func recordReviewChoice(typed: String, previous: String?, chosen: String, isRealWord: Bool) -> ReviewOutcome {
        guard chosen.lowercased() == typed.lowercased() else {
            recordAccepted(typo: typed, replacement: chosen)
            return .accepted
        }
        if let previous, isRealWord {
            recordKept("\(previous) \(typed)")
        } else {
            recordKept(typed)
        }
        return .kept
    }

    func isKept(_ key: String) -> Bool {
        kept.contains(key.lowercased())
    }

    /// The fewest letters that say what was meant: at two, too many words share them.
    static let lettersOfAStart = 3
    /// Fixes of slips that began with the same letters before those letters name a word. Once
    /// is a slip; twice is how this writer begins the word.
    static let fixesThatMakeAStart = 2

    /// The word the writer meant, the times before, by slips that began with `start`, when that
    /// word does not itself begin with it: two fixes of `fisical` and `fisicle` into `physical`
    /// name `physical` for `fis`, `fisi` and `fisic`.
    ///
    /// Why: the word strip offers words that begin with the letters typed, and forgives a slip
    /// or two only among the commonest words. A writer who begins one of their own words wrongly
    /// lost it from the strip as soon as the wrong letter was typed, and it came back only when
    /// enough of the rest was typed to be near it again. On a record of two weeks, a word the
    /// writer finished eight times or more was in the strip at 98% of the strips drawn while
    /// their letters began it right, and at 49% once a slip was in its start. These fixes are
    /// the surest sign of what such letters meant: replayed over the same two weeks in order,
    /// the word named this way was the word finished 86% of the times it was named.
    ///
    /// Nil before `lettersOfAStart` letters, below `fixesThatMakeAStart` fixes, and for a fix
    /// of two words (`a lot`), which the strip cannot offer as one.
    func wordMeant(byStart start: String) -> String? {
        let start = start.lowercased()
        guard start.count >= Self.lettersOfAStart else { return nil }
        let index = slipsByFirstLetters ?? indexOfSlips()
        slipsByFirstLetters = index
        var fixes: [String: Int] = [:]
        for slip in index[String(start.prefix(Self.lettersOfAStart))] ?? [] where slip.hasPrefix(start) {
            for (word, count) in entries[slip] ?? [:] where !word.hasPrefix(start) && !word.contains(where: \.isWhitespace) {
                fixes[word, default: 0] += count
            }
        }
        // Most fixes first; the word itself breaks a tie, so the same letters name the same word.
        return fixes.filter { $0.value >= Self.fixesThatMakeAStart }
            .max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }?.key
    }

    private func indexOfSlips() -> [String: [String]] {
        Dictionary(grouping: entries.keys.filter { $0.count >= Self.lettersOfAStart }) { String($0.prefix(Self.lettersOfAStart)) }
    }

    /// True when a kept word begins with `letters` (lowercase): the writer may be in the middle
    /// of typing it.
    func isStartOfKeptWord(_ letters: String) -> Bool {
        !letters.isEmpty && kept.contains { $0.hasPrefix(letters) }
    }

    /// Forgets every learned fix and kept word, here and in UserDefaults. Called when the writer
    /// clears what Cotabby learned in Settings (`CotabbyAppEnvironment.forgetEverythingLearned`);
    /// until it was, nothing in the app could undo a wrongly learned fix.
    func reset() {
        entries = [:]
        insertionOrder = []
        kept = []
        leftStanding = [:]
        recent = [:]
        store(nil, forKey: Self.recentDefaultsKey)
        store(nil, forKey: Self.defaultsKey)
        store(nil, forKey: Self.keptDefaultsKey)
        store(nil, forKey: Self.standingDefaultsKey)
    }

    /// Every write and removal goes this one way, so they reach the defaults in the order made.
    private func store(_ value: (any Sendable)?, forKey key: String) {
        PersonalDataDisk.set(value, forKey: key, in: userDefaults, inBackground: writesInBackground)
    }
}
