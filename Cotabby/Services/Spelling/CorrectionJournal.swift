import Foundation
import Logging

/// A local, append-only record of spelling events, so the engine can be tuned against this
/// writer's real mistakes (`cotabby-spell --journal`) and the writer can see what it learned.
///
/// It is deliberately not a keystroke log: it stores only the word that was wrong, what it became,
/// how, and one word of context. Nothing else typed is written, secure fields never reach the
/// pipeline, and the file lives in Application Support and never leaves the Mac. One JSON object per
/// line; trimmed to its newer half past `maximumBytes`.
@MainActor
final class CorrectionJournal {
    enum Kind: String, Sendable {
        /// Cotabby fixed it automatically and the writer typed on.
        case autoFixKept
        /// Cotabby fixed it automatically and the writer undid it.
        case autoFixUndone
        /// Cotabby fixed it automatically and the writer changed the fix into a third word:
        /// `final` is what they meant, `offered` the fix that was wrong.
        case autoFixReplaced
        /// The writer picked a fix from the spelling bar or card.
        case picked
        /// The writer kept the word as typed from the bar.
        case keptAsTyped
        /// The writer went back and retyped the word themselves.
        case selfCorrected
        /// A sentence fix the writer kept or undid.
        case sentenceFixKept
        case sentenceFixUndone
    }

    static let enabledDefaultsKey = "cotabbyCorrectionJournalEnabled"
    nonisolated static let maximumBytes = 2_000_000

    let fileURL: URL?
    private let isEnabled: () -> Bool
    /// Where the file is written. The app hands in `TrainingLog.backgroundDisk`, which it waits
    /// for before it quits; with nil (the tests) a line is on disk before `record` returns.
    ///
    /// Why a queue: a fix is recorded as the writer types the next word, on the main thread, and
    /// opening, extending and closing the file there held up that word's keys.
    private let disk: DispatchQueue?
    /// Thread-safe by Apple's documentation; made once because making one costs more than a line.
    private nonisolated(unsafe) static let timeFormatter = ISO8601DateFormatter()
    /// Told of every event, whether or not the journal is switched on: the training record
    /// (`TrainingLog`) listens here and has a switch of its own. `offered` is the fix the writer
    /// turned down; it is passed on and not written to the journal, whose format stays as it was.
    /// `before` is the text in front of the word where the caller has it, for the record's rule
    /// about addresses and code; it is not written to the journal either.
    var onRecord: ((_ kind: Kind, _ typed: String, _ final: String, _ offered: String?, _ before: String?) -> Void)?

    init(
        fileURL: URL? = CorrectionJournal.defaultFileURL(),
        isEnabled: @escaping () -> Bool = CorrectionJournal.isEnabledInDefaults,
        disk: DispatchQueue? = nil
    ) {
        self.fileURL = fileURL
        self.isEnabled = isEnabled
        self.disk = disk
    }

    nonisolated deinit {}

    nonisolated static func defaultFileURL() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Cotabby", isDirectory: true)
            .appendingPathComponent("correction-journal.jsonl")
    }

    static func isEnabledInDefaults() -> Bool {
        UserDefaults.standard.object(forKey: enabledDefaultsKey) as? Bool ?? true
    }

    func record(_ kind: Kind, typed: String, final: String, offered: String? = nil, before: String? = nil) {
        onRecord?(kind, typed, final, offered, before)
        guard isEnabled(), let fileURL, !typed.isEmpty else { return }
        let time = Date()
        guard let disk else {
            Self.append(kind, typed: typed, final: final, time: time, to: fileURL)
            return
        }
        disk.async { Self.append(kind, typed: typed, final: final, time: time, to: fileURL) }
    }

    private nonisolated static func append(_ kind: Kind, typed: String, final: String, time: Date, to fileURL: URL) {
        let entry: [String: String] = [
            "time": timeFormatter.string(from: time),
            "kind": kind.rawValue,
            "typed": typed,
            "final": final
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]) else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: fileURL.path) {
                FileManager.default.createFile(atPath: fileURL.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: fileURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data + Data("\n".utf8))
            if try handle.offset() > UInt64(maximumBytes) { trimToNewerHalf(fileURL) }
        } catch {
            CotabbyLogger.app.error("Could not write the correction journal: \(error.localizedDescription)")
        }
    }

    /// Returns once every line recorded so far is in the file.
    func waitForDisk() {
        disk?.sync {}
    }

    func clear() {
        guard let fileURL else { return }
        // A line still on its way would bring the removed file back.
        waitForDisk()
        try? FileManager.default.removeItem(at: fileURL)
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

extension CorrectionJournal.Kind {
    /// The word the writer corrected something into, which counts toward offering it for My Words
    /// (`MyWords.noteCorrection`); nil when the writer corrected nothing. A fix Cotabby made and the
    /// writer kept is nil (it needed no correction from them), and so are sentence fixes, which
    /// change several words at once. Undoing a fix or keeping a word from the bar corrects Cotabby:
    /// the word as typed is the one they wanted.
    func wordCorrectedTo(typed: String, final: String) -> String? {
        switch self {
        case .selfCorrected, .autoFixReplaced, .picked: return final
        case .autoFixUndone, .keptAsTyped: return typed
        case .autoFixKept, .sentenceFixKept, .sentenceFixUndone: return nil
        }
    }
}
