import Foundation
import Logging

/// File overview:
/// The writer's own training record: finished sentences and what became of the fixes offered in
/// them, kept in one local file so a spelling model can be trained on this writer's mistakes.
///
/// What makes this a training record and not a keystroke log, and must stay true of it:
/// - **Off until the writer switches it on** (`enabledDefaultsKey` defaults to false). With it off
///   every method here returns before touching the disk.
/// - **Sentences, words and what Cotabby did with them; not keys.** A finished sentence, what the
///   spelling engine decided about a word and with which candidates, what the word strip showed for
///   a word and whether it was picked, what the sentence model would change and how sure it was,
///   and what became of each fix. No key presses, no shortcuts,
///   no window titles, no text from a field once it is deleted before a word is finished.
/// - **Order and pace, not the clock.** Each line carries its place in the launch's sequence and
///   the milliseconds since that launch's first line, so a sentence's steps can be put in order
///   and the pauses between them seen. The time of day is not kept; a sentence has a calendar date.
/// - **Two things have a switch of their own,** on by default once the record is on, because they
///   say more about the writer than the sentence itself does: the text just before each sentence
///   (`contextDefaultsKey`) and the app it was typed in (`appDefaultsKey`).
/// - **Only where Cotabby is working.** The callers sit behind the same gates as the spelling
///   features: password fields never reach them, nor does anything typed while Cotabby is off,
///   paused, or disabled for the app in front.
/// - **Never sent anywhere.** The file lives in Application Support; the only way out is the
///   writer's own Export in Settings, which writes a second file where they choose.
/// - **The writer can see and delete it** (Show in Finder and Delete All in Settings).
///
/// It is separate from `CorrectionJournal` because the two make different promises: the journal is
/// on by default and holds single misspelled words, this holds whole sentences and is opt-in.
///
/// Recording appends one small line (`TrainingLogEvent`) and does no other work, because it runs on
/// the typing path. `TrainingExampleBuilder` joins the lines into examples when the writer exports.
/// Owned by `CotabbyAppEnvironment` for the life of the app.
@MainActor
final class TrainingLog {
    static let enabledDefaultsKey = "cotabbyTrainingLogEnabled"
    /// Save the text just before each sentence; only read while the record is on.
    static let contextDefaultsKey = "cotabbyTrainingLogContextEnabled"
    /// Save which app each sentence was typed in; only read while the record is on.
    static let appDefaultsKey = "cotabbyTrainingLogAppEnabled"
    /// Months of heavy typing (a word typed with the strip on is a line of about 200 bytes). Past
    /// this the older half is dropped, so the file cannot grow without bound on a Mac where it was
    /// switched on and forgotten.
    nonisolated static let maximumBytes = 100_000_000
    /// How much of the text before a sentence is kept with it.
    static let maximumContextCharacters = 300
    /// A "sentence" longer than this is pasted text or a run-on with no stops, not something to
    /// train a sentence model on.
    static let maximumSentenceCharacters = 400

    let fileURL: URL?
    private let isEnabled: () -> Bool
    private let today: () -> Date
    private let savesContext: () -> Bool
    private let savesApp: () -> Bool
    private let uptimeNanoseconds: () -> UInt64
    /// The build and models behind this launch's lines, asked for once, when the first line is
    /// written (by then the models have been chosen).
    var session: (() -> TrainingLogEvent)?
    /// The app in front (bundle identifier), stamped on every line while the writer lets the app
    /// be saved. A sentence line used to be the only one that said where it was typed, so a word
    /// fixed in a line that was never saved (cut off, sent with a click) belonged nowhere.
    var currentApp: (() -> String?)?
    /// True while what is typed is not the writer's text: the problem note's own box, where
    /// Cotabby helps (`ProblemNote.cardAccessibilityIdentifier`) but nothing goes into the
    /// record. The note itself is saved whole when the writer saves it (`noteProblem`).
    var standsDown: () -> Bool = { false }

    /// The inference profile, which has a file of its own and goes out in the same export. Told of
    /// trouble here too, since every note about a word passes through this class.
    var profile: InferenceProfiler?

    /// This launch's name in the file: random, so two launches' sequences cannot be confused, and
    /// saying nothing about when it was. The app hands in the inference profile's, so that a word
    /// here and the model runs behind it there can be matched.
    private let run: String
    private var order = 0
    private var firstUptime: UInt64?
    private var recentDecisions: [SpellingDecisionRecord] = []
    private static let decisionsRemembered = 4
    /// The last half minute, in memory, for a note the writer may leave about it (`ProblemNote`).
    /// Kept with the record off as well; nothing of it is written unless they press Save.
    private var recentActivity = RecentActivity()
    /// Where the file is written. The app hands in `backgroundDisk`; with nil (the tests) a line
    /// is on disk before the call that recorded it returns.
    ///
    /// Why a queue: a line is recorded for every word typed, on the main thread, between the key
    /// and the strip. Writing it there meant opening, extending and closing a file per word, a
    /// fraction of a millisecond on a quiet Mac and many times that on one where security
    /// software inspects every file opened. The line is built on the main thread (it is a small
    /// dictionary) and the file work happens here, in the order the lines were recorded.
    private let disk: DispatchQueue?

    /// The queue the running app writes on. Serial, so lines keep their order.
    static let backgroundDisk = DispatchQueue(label: "com.cotabby.training-log", qos: .utility)

    init(
        fileURL: URL? = TrainingLog.defaultFileURL(),
        isEnabled: @escaping () -> Bool = TrainingLog.isEnabledInDefaults,
        today: @escaping () -> Date = Date.init,
        savesContext: @escaping () -> Bool = { TrainingLog.isOn(TrainingLog.contextDefaultsKey) },
        savesApp: @escaping () -> Bool = { TrainingLog.isOn(TrainingLog.appDefaultsKey) },
        uptimeNanoseconds: @escaping () -> UInt64 = { DispatchTime.now().uptimeNanoseconds },
        disk: DispatchQueue? = nil,
        run: String = String(UUID().uuidString.prefix(8)).lowercased()
    ) {
        self.run = run
        self.disk = disk
        self.fileURL = fileURL
        self.isEnabled = isEnabled
        self.today = today
        self.savesContext = savesContext
        self.savesApp = savesApp
        self.uptimeNanoseconds = uptimeNanoseconds
    }

    nonisolated deinit {}

    nonisolated static func defaultFileURL() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Cotabby", isDirectory: true)
            .appendingPathComponent("training-log.jsonl")
    }

    static func isEnabledInDefaults() -> Bool {
        UserDefaults.standard.bool(forKey: enabledDefaultsKey)
    }

    /// A sub-switch of the record: on unless the writer turned it off.
    nonisolated static func isOn(_ key: String, defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }

    // MARK: - Recording

    /// A finished sentence the writer left standing. Fragments, pasted blocks, and anything with a
    /// web address, an email address, or code in it are not saved.
    ///
    /// - Parameters:
    ///   - textBefore: the field's text up to the caret when the sentence settled; the part just
    ///     before the sentence is saved as its context if that switch is on.
    ///   - app: the bundle identifier of the app in front, saved if that switch is on.
    func noteSentence(_ sentence: String, textBefore: String? = nil, app: String? = nil) {
        guard sentence.count <= Self.maximumSentenceCharacters,
              sentence.split(whereSeparator: \.isWhitespace).count >= 3,
              !FinishedSentenceExtractor.looksMachineReadable(sentence) else { return }
        append(.sentence(
            text: sentence, day: Self.dayFormatter.string(from: today()),
            context: savesContext() ? textBefore.flatMap { Self.context(before: sentence, in: $0) } : nil,
            app: savesApp() ? app : nil
        ))
    }

    /// The end of what stands before `sentence` in `text`, cut at a word; nil when the sentence is
    /// not there or nothing precedes it. Text that looks like code, an address or a link is left
    /// out, like a sentence of that kind would be.
    nonisolated static func context(before sentence: String, in text: String) -> String? {
        guard let range = text.range(of: sentence, options: .backwards) else { return nil }
        let before = text[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !before.isEmpty else { return nil }
        var tail = Substring(before.suffix(maximumContextCharacters))
        if tail.count < before.count {
            tail = tail.drop { !$0.isWhitespace }.drop { $0.isWhitespace }
        }
        guard !tail.isEmpty, !FinishedSentenceExtractor.looksMachineReadable(String(tail)) else { return nil }
        return String(tail)
    }

    /// What the spelling engine decided about a word, as it decided. The same decision for the same
    /// word is reached again on every key while the bar is up; it is written once.
    ///
    /// Compared with the last few decisions, not only the last one. A fix is decided at the key
    /// and looked at again when the field shows it, with the next word's first decision often
    /// in between, and compared with one record the second look was written as a new decision:
    /// in six days of the writer's record three fixes in ten were there twice.
    func noteDecision(_ record: SpellingDecisionRecord) {
        remember(.decision(record))
        guard isRecording, !recentDecisions.contains(record), Self.isProse(record.before, record.typed) else { return }
        recentDecisions.append(record)
        if recentDecisions.count > Self.decisionsRemembered { recentDecisions.removeFirst() }
        append(.decision(record))
    }

    /// What the word strip showed for a word the writer has finished or picked.
    /// `preview`: the two-word preview's word for after this one (`NextWordPreview`), asked for
    /// only when the record is on, so a writer who keeps it off pays nothing for the trial.
    ///
    /// The words shown are not the writer's text: the strip offers listed usernames and addresses
    /// from the third letter (`MyWords.token(startingWith:)`), so an address the writer never
    /// typed could stand in every list of a line about `sample`. An address or a link among them
    /// is kept by its outline (`RecentWords.shape(of:)`), which holds its slot, so where the
    /// word meant stood is still counted, and nothing to read it back from.
    func noteStrip(_ use: StripUse, preview: (StripUse) -> NextWordPreview? = { _ in nil }) {
        remember(.strip(use))
        guard isRecording, Self.isProse(use.before, use.word) else { return }
        var use = Self.withAddressesOutlined(use)
        use.preview = preview(use)
        append(.strip(use))
    }

    /// `use` with every shown word that is an address, a link or code replaced by its outline.
    private static func withAddressesOutlined(_ use: StripUse) -> StripUse {
        func outlined(_ words: [String]) -> [String] {
            words.map { isAddressOrCode($0) ? RecentWords.shape(of: $0) : $0 }
        }
        return StripUse(
            before: use.before, word: use.word, shownFirst: outlined(use.shownFirst), shownLast: outlined(use.shownLast),
            lettersTyped: use.lettersTyped, pickedSlot: use.pickedSlot,
            draws: use.draws.map { StripUse.Draw(typed: $0.typed, shown: outlined($0.shown)) },
            timing: use.timing, preview: use.preview
        )
    }

    /// `looksMachineReadable` for one shown word, answered from its bytes for a word of plain
    /// letters. A strip line holds dozens of those and none of the rules can match one without
    /// `http` in it, while asking them cost more than the rest of the line, before the next
    /// word's strip was drawn.
    private static func isAddressOrCode(_ word: String) -> Bool {
        var lastFour: UInt32 = 0
        for byte in word.utf8 {
            let lowercased = byte | 0x20
            guard (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(lowercased) || byte == UInt8(ascii: "'") else {
                return FinishedSentenceExtractor.looksMachineReadable(word)
            }
            lastFour = lastFour << 8 | UInt32(lowercased)
            if lastFour == 0x6874_7470 { return true } // "http"
        }
        return false
    }

    /// How Cotabby's own machinery behaved around a word (`TrainingNote`). Saved under the same
    /// rule as the word's other events: nothing from the middle of an address or code.
    ///
    /// A word that is already an outline (`a.a@a.a`, which the My Words notes give for an
    /// address) is not tested as prose: it holds no text, and read as an address it threw away
    /// the very note it was made to keep. The text before it still is.
    func note(_ note: TrainingNote) {
        profile?.noteTrouble(note)
        remember(.note(note))
        guard isRecording else { return }
        let word = note.word == RecentWords.shape(of: note.word) ? "" : note.word
        guard Self.isProse(note.before, word) else { return }
        append(.note(note))
    }

    /// What the sentence model would change in a finished sentence and how sure it was of each
    /// word. A pass that would change nothing is not written: the sentence's own line says the
    /// same. Saved under the same rules as the sentence itself.
    func noteSentencePass(_ sentence: String, words: [SentencePassWord]) {
        guard isRecording, !words.isEmpty, sentence.count <= Self.maximumSentenceCharacters,
              !FinishedSentenceExtractor.looksMachineReadable(sentence) else { return }
        append(.sentencePass(sentence: sentence, words: words))
    }

    /// Asked first by everything above. The record is off unless the writer switched it on,
    /// and each of those calls used to scan up to a sentence of text (is this prose or an
    /// address?) for every word typed before finding that out.
    private var isRecording: Bool { isEnabled() && fileURL != nil && !standsDown() }

    /// False for a word in the middle of a web address, an email address or code: the sentence it
    /// belongs to would not be saved, so neither is the word.
    private static func isProse(_ before: String, _ word: String) -> Bool {
        !FinishedSentenceExtractor.looksMachineReadable(before + " " + word)
    }

    /// What happened to one word (the same events the correction journal keeps). Sentence fixes
    /// come through `noteSentenceFix` with both whole sentences, so their word-by-word journal
    /// entries are left out here.
    ///
    /// - Parameter before: the text in front of the word, from the callers that offer a fix inside
    ///   a token joined by a slash or a dot (the spelling bar). There the word can be a piece of a
    ///   web address, which is saved no more than the sentence around it. Automatic fixes are
    ///   never made inside such a token and pass nil.
    func noteWord(_ kind: CorrectionJournal.Kind, typed: String, final: String, offered: String?, before: String? = nil) {
        guard kind != .sentenceFixKept, kind != .sentenceFixUndone, !typed.isEmpty else { return }
        if let before, !Self.isProse(before, typed) { return }
        append(.word(how: kind.rawValue, typed: typed, final: final, offered: offered))
    }

    /// A fix made to a finished sentence, once the writer has typed on (kept) or undone it.
    func noteSentenceFix(original: String, corrected: String, kept: Bool) {
        append(.sentenceFix(original: original, corrected: corrected, kept: kept))
    }

    // MARK: - Problem notes

    /// What Cotabby did in the last half minute, for the note being written.
    var recentSummary: RecentActivity.Summary { recentActivity.summary(at: uptimeNanoseconds()) }

    private func remember(_ event: TrainingLogEvent) {
        recentActivity.add(event, at: uptimeNanoseconds())
    }

    /// Saves a note the writer wrote and pressed Save on. Written whether or not the record is on:
    /// the switch is about what Cotabby saves by itself.
    ///
    /// Written before it returns, unlike the lines Cotabby writes by itself: the card tells the
    /// writer the note is saved, and a full disk or a folder that cannot be written is told now,
    /// while what they typed is still on the card.
    /// - Returns: Whether the note is in the file.
    /// - Parameter picture: a picture of the screen (PNG) the writer kept on the card. It goes in a
    ///   file of its own beside the record, named in the note; a note whose picture cannot be
    ///   written is saved without it rather than not at all.
    @discardableResult
    func noteProblem(_ note: ProblemNote, picture: Data? = nil) -> Bool {
        guard fileURL != nil else { return false }
        waitForDisk()
        var note = note
        if let picture { note.picture = savePicture(picture, for: note.id) }
        var lines = [TrainingLogLine]()
        if order == 0, let session = session?() { lines.append(TrainingLogLine(session, stamp: nextStamp())) }
        lines.append(TrainingLogLine(.problem(note), stamp: nextStamp()))
        profile?.noteTrouble(kind: "feedback", how: (note.kinds ?? [note.kind]).map(\.rawValue).joined(separator: "+"))
        return lines.allSatisfy(writeNow)
    }

    /// The notes in the file, newest first, for the list in Settings.
    func problems() -> [ProblemNote] {
        waitForDisk()
        guard let fileURL, let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe) else { return [] }
        return Self.problemLines(in: data).compactMap { Self.problem(in: data[$0]) }.reversed()
    }

    /// The folder beside the record that holds the notes' pictures. A folder of its own, not lines
    /// of the record: a picture is a hundred times the size of a day's lines, and the record is read
    /// whole for every count and every export.
    static let pictureFolderName = "note-pictures"

    private var pictureFolder: URL? {
        fileURL?.deletingLastPathComponent().appendingPathComponent(Self.pictureFolderName, isDirectory: true)
    }

    /// Writes `picture` for the note `id`, readable by the writer alone like the record, and
    /// returns its file name; nil when it could not be written.
    private func savePicture(_ picture: Data, for id: String) -> String? {
        guard let folder = pictureFolder else { return nil }
        let name = id + ".png"
        let url = folder.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try picture.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return name
        } catch {
            CotabbyLogger.app.error("Could not save a note's picture: \(error.localizedDescription)")
            return nil
        }
    }

    /// Takes one note out of the file, with its picture, and leaves every other line as it is.
    func deleteProblem(id: String) {
        waitForDisk()
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return }
        guard let line = Self.problemLines(in: data).first(where: { Self.problem(in: data[$0])?.id == id }) else { return }
        if let name = Self.problem(in: data[line])?.picture, let folder = pictureFolder {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
        var kept = data
        kept.removeSubrange(line.lowerBound..<min(line.upperBound + 1, data.endIndex))
        do {
            try kept.write(to: fileURL, options: .atomic)
            // Replacing the file gives it the folder's usual permissions; it stays the writer's own.
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            CotabbyLogger.app.error("Could not delete a problem note: \(error.localizedDescription)")
        }
    }

    /// Where the lines holding a note are. Found by their marker, as `sentenceCount` does, so a
    /// file of many megabytes is not parsed to show three notes.
    private nonisolated static func problemLines(in data: Data) -> [Range<Data.Index>] {
        let marker = Data(#""event":"problem""#.utf8), lineBreak = UInt8(ascii: "\n")
        var lines: [Range<Data.Index>] = []
        var from = data.startIndex
        while let found = data.range(of: marker, in: from..<data.endIndex) {
            let start = data[..<found.lowerBound].lastIndex(of: lineBreak).map { $0 + 1 } ?? data.startIndex
            let end = data[found.upperBound...].firstIndex(of: lineBreak) ?? data.endIndex
            lines.append(start..<end)
            from = end
        }
        return lines
    }

    private nonisolated static func problem(in line: Data) -> ProblemNote? {
        guard let json = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
              case let .problem(note)? = TrainingLogEvent(json: json) else { return nil }
        return note
    }

    // MARK: - For the writer

    /// How many sentences are saved, for the count shown in Settings.
    ///
    /// Counted on the bytes, without parsing: Settings asks on the main thread every time the
    /// pane appears, and turning each line of a file that may be 100 MB into a dictionary to
    /// count some of them froze the window for seconds. Every line is written with sorted keys
    /// and no spaces, so a sentence line holds `"event":"sentence"` exactly once. Quotes inside
    /// a typed text are escaped, so text cannot fake the marker.
    func sentenceCount() -> Int {
        waitForDisk()
        guard let fileURL, let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe) else { return 0 }
        let marker = Data(#""event":"sentence""#.utf8)
        var count = 0
        var from = data.startIndex
        while let found = data.range(of: marker, in: from..<data.endIndex) {
            count += 1
            from = found.upperBound
        }
        return count
    }

    /// Whether the file holds anything at all. Settings goes by this, and not by the sentence
    /// count, to say whether there is something to look at, export or delete. The two differ:
    /// `noteSentence` drops fragments, links and code, but the word, decision, strip and fix lines
    /// for that same text are still written, and they hold typed words and the text before them.
    /// A pane that went by the count said "Nothing saved" and greyed out Delete All over a file
    /// that had the writer's words in it.
    func hasSavedData() -> Bool {
        waitForDisk()
        guard let fileURL,
              let size = try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber
        else { return false }
        return size.intValue > 0
    }

    /// Whether there is anything to export, show or delete: the record above, or the inference
    /// profile, which is kept whether the record is on or not.
    func hasAnythingToExport() -> Bool { hasSavedData() || profile?.hasSavedData() == true }

    /// Writes the training examples to `destination`, one JSON object per line, and returns how
    /// many there are. The inference profile's lines follow them, as they stand in its own file
    /// (`scope` is `inference`).
    ///
    /// A note's picture is written into the note itself, as base64 (`ProblemNote.picturePNG`),
    /// so the export is one file to hand over: a folder of pictures beside it was easy to leave
    /// behind, and then the notes named pictures nobody had.
    @discardableResult
    func export(to destination: URL) throws -> Int {
        let examples = TrainingExampleBuilder.examples(fromLines: lines()).map(withItsPicture)
        try (TrainingExampleBuilder.jsonLines(examples) + (profile?.contents() ?? Data())).write(to: destination, options: .atomic)
        return examples.count
    }

    /// A note's example with its picture written into it (`ProblemNote.picturePNG`). A picture
    /// the writer took out of the folder by hand is left out, not the note.
    private func withItsPicture(_ example: TrainingExample) -> TrainingExample {
        guard let name = example.problem?.picture, let folder = pictureFolder,
              let data = try? Data(contentsOf: folder.appendingPathComponent(name)) else { return example }
        var example = example
        example.problem?.picturePNG = data
        return example
    }

    /// Deletes the record, and with it what this launch remembers about the file it was writing.
    /// The next line then starts a file the way a launch's first line does: the build line goes in
    /// front of it (`append` writes that only at order zero), it is numbered and timed from itself,
    /// and a decision reached again is written again. Left as they were, the new file had no build
    /// line until the next launch, and a decision equal to the last one before the delete was
    /// skipped as a repeat of a line that no longer existed.
    func clear() {
        profile?.clear()
        guard let fileURL else { return }
        waitForDisk()
        try? FileManager.default.removeItem(at: fileURL)
        if let pictureFolder { try? FileManager.default.removeItem(at: pictureFolder) }
        order = 0
        firstUptime = nil
        recentDecisions = []
    }

    // MARK: - File

    /// Returns once every line recorded so far is in the file. Whatever reads or removes the
    /// file asks first; that is the writer in Settings, never the typing path.
    func waitForDisk() {
        disk?.sync {}
    }

    private func lines() -> [TrainingLogLine] {
        waitForDisk()
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return [] }
        return data.split(separator: UInt8(ascii: "\n")).compactMap { line in
            (try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any]).flatMap(TrainingLogLine.init(json:))
        }
    }

    /// The next line's place in this launch's sequence, with the time since its first line.
    private func nextStamp() -> TrainingLogLine.Stamp {
        let now = uptimeNanoseconds()
        let first = firstUptime ?? now
        firstUptime = first
        order += 1
        return .init(
            run: run, order: order, milliseconds: Int((now - first) / 1_000_000),
            day: Self.dayFormatter.string(from: today()), app: savesApp() ? currentApp?() : nil
        )
    }

    /// A calendar day (`2026-11-15`); the time of day is deliberately not kept.
    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private func append(_ event: TrainingLogEvent) {
        guard isRecording else { return }
        appendAlways(event)
    }

    private func appendAlways(_ event: TrainingLogEvent) {
        guard fileURL != nil else { return }
        // The first line of a launch is preceded by the line that says which build wrote it.
        if order == 0, let session = session?() {
            write(TrainingLogLine(session, stamp: nextStamp()))
        }
        write(TrainingLogLine(event, stamp: nextStamp()))
    }

    private func write(_ line: TrainingLogLine) {
        guard let fileURL,
              let data = try? JSONSerialization.data(withJSONObject: line.json, options: [.sortedKeys]) else { return }
        guard let disk else {
            Self.append(data, to: fileURL)
            return
        }
        disk.async { Self.append(data, to: fileURL) }
    }

    private func writeNow(_ line: TrainingLogLine) -> Bool {
        guard let fileURL, let data = try? JSONSerialization.data(withJSONObject: line.json, options: [.sortedKeys]) else {
            return false
        }
        return Self.append(data, to: fileURL)
    }

    @discardableResult
    private nonisolated static func append(_ data: Data, to fileURL: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: fileURL.path) {
                // Readable by this user only, whatever the folder above it allows.
                FileManager.default.createFile(atPath: fileURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            let handle = try FileHandle(forWritingTo: fileURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data + Data("\n".utf8))
            if try handle.offset() > UInt64(maximumBytes) { trimToNewerHalf(fileURL) }
            return true
        } catch {
            CotabbyLogger.app.error("Could not write the training log: \(error.localizedDescription)")
            return false
        }
    }

    private nonisolated static func trimToNewerHalf(_ fileURL: URL) {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        // The newer half starts at the first line break past the middle: one search and one copy,
        // where joining the kept lines one at a time copied everything again for each line.
        let middle = data.startIndex + data.count / 2
        guard let lineBreak = data[middle...].firstIndex(of: UInt8(ascii: "\n")) else { return }
        try? data[data.index(after: lineBreak)...].write(to: fileURL, options: .atomic)
    }
}
