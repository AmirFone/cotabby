import Foundation
import Logging

/// File overview:
/// Writes what Cotabby has learned from the writer (their words, their phrases, their fixes) to
/// disk, away from the main thread.
///
/// Why this exists: both stores used to encode themselves and write the file on the main thread,
/// one of them on every finished sentence and every Return. The main thread is also where each
/// key is heard and where the word strip is drawn, so a save was a pause in the middle of the
/// writer's next word, and the pause grew with the file. A store now hands over a copy of its
/// values (cheap: Swift copies a dictionary only when one side changes it) and goes back to the
/// keys; the encoding and the write happen here.
///
/// One serial queue for every file, so a write and the removal that follows a reset can never
/// run out of order and bring a cleared file back.
///
/// The stores kept in UserDefaults have a second queue (`set`). It must stay apart from the file
/// queue: a UserDefaults write posts `didChangeNotification`, and an observer registered on the
/// main queue holds the writing thread until the main one is free, so the main thread may never
/// wait for that queue without a limit.
///
/// Owns no state. `PersonalVocabulary`, `PersonalPhraseModel`, `PersonalCorrectionMemory` and
/// `MyWords` call it.
nonisolated enum PersonalDataDisk {
    private static let queue = DispatchQueue(label: "com.cotabby.personal-data", qos: .utility)

    /// Replaces the file at `url` with `values` as JSON. `what` names the store in the log.
    static func write<Values: Encodable & Sendable>(_ values: Values, to url: URL, what: String) {
        queue.async {
            do {
                let data = try JSONEncoder().encode(values)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
            } catch {
                CotabbyLogger.app.error("Could not save \(what): \(error.localizedDescription)")
            }
        }
    }

    /// Removes the file at `url`, after any write already on its way.
    static func remove(_ url: URL) {
        queue.async {
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                CotabbyLogger.app.error("Could not remove \(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
    }

    private static let defaultsQueue = DispatchQueue(label: "com.cotabby.personal-defaults", qos: .utility)
    private static let defaultsWrites = DispatchGroup()

    /// Stores `value` under `key` (nil removes it), in the order of the calls. Without
    /// `inBackground` (the tests) it is stored before this returns.
    static func set(_ value: (any Sendable)?, forKey key: String, in defaults: UserDefaults, inBackground: Bool) {
        guard inBackground else {
            defaults.set(value, forKey: key)
            return
        }
        defaultsQueue.async(group: defaultsWrites) { defaults.set(value, forKey: key) }
    }

    /// Returns once everything handed over so far is stored. Asked before the app quits, and by tests.
    static func waitUntilWritten() {
        queue.sync {}
        // Limited, see the file overview: quitting must not hang on an observer waiting for this thread.
        _ = defaultsWrites.wait(timeout: .now() + 1)
    }
}
