import XCTest
@testable import Cotabby

/// Benchmarks for what is saved between two keys: the writer's word list, the learned fixes, the
/// correction journal and the training record. They print and never fail on time.
@MainActor
final class LearningStoreSpeedTests: XCTestCase {
    private func report(_ name: String, runs: Int, _ work: (Int) -> Void) {
        let elapsed = ContinuousClock().measure {
            for run in 0..<runs { work(run) }
        }
        let parts = elapsed.components
        let milliseconds = (Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15) / Double(runs)
        print("SPEED \(name): \(String(format: "%.4f", milliseconds)) ms")
    }

    private func makeDefaults() throws -> UserDefaults {
        let suiteName = "cotabby.test.speed.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        return defaults
    }

    private func word(_ index: Int) -> String {
        let letters = Array("abcdefghijklmnopqrstuvwxyz")
        return "term" + String([letters[index / 676 % 26], letters[index / 26 % 26], letters[index % 26]])
    }

    private func temporaryFile(_ name: String) -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("speed-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder.appendingPathComponent(name)
    }

    func test_speed_myWordsCountingOneUse() throws {
        let defaults = try makeDefaults()
        let uses = Dictionary(uniqueKeysWithValues: (0..<390).map { (word($0), ["2026-12-20": 2, "2026-12-21": 1]) })
        defaults.set(uses, forKey: MyWords.usesKey)
        defaults.set((1_000..<1_040).map(word), forKey: MyWords.wordsKey)
        defaults.set((2_000..<2_100).map(word), forKey: MyWords.declinedKey)
        defaults.set((3_000..<3_100).map(word), forKey: MyWords.neverSuggestKey)
        for (mode, inBackground) in [("now", false), ("app", true)] {
            defaults.set(uses, forKey: MyWords.usesKey)
            let words = MyWords(defaults: defaults, writesInBackground: inBackground)

            report("myWords.noteUse.\(mode)", runs: 500) { run in _ = words.noteUse(of: word(run % 390), onDay: "2026-12-22") }
            report("myWords.noteCorrection.\(mode)", runs: 500) { run in _ = words.noteCorrection(to: word(4_000 + run)) }
            PersonalDataDisk.waitUntilWritten()
        }
    }

    func test_speed_correctionMemory() throws {
        for size in [100, 2_000] {
            let defaults = try makeDefaults()
            let typos = (0..<size).map(word)
            defaults.set(Dictionary(uniqueKeysWithValues: typos.map { ($0, [$0 + "s": 2]) }),
                         forKey: PersonalCorrectionMemory.defaultsKey)
            defaults.set(Dictionary(uniqueKeysWithValues: typos.map { ($0, [$0 + "s", $0 + "s"]) }),
                         forKey: PersonalCorrectionMemory.recentDefaultsKey)
            defaults.set(Dictionary(uniqueKeysWithValues: typos.map { ($0, 1) }),
                         forKey: PersonalCorrectionMemory.standingDefaultsKey)
            let memory = PersonalCorrectionMemory(userDefaults: defaults, writesInBackground: true)

            report("memory.recordAccepted[\(size)]", runs: 100) { run in
                memory.recordAccepted(typo: word(run % size), replacement: word(run % size) + "s")
            }
            report("memory.recordLeftStanding[\(size)]", runs: 100) { run in
                _ = memory.recordLeftStanding(word(5_000 + run % 50))
            }
            PersonalDataDisk.waitUntilWritten()
        }
    }

    func test_speed_tabCounterWrite() throws {
        let defaults = try makeDefaults()
        report("acceptance.counterWrite", runs: 2_000) { run in
            defaults.set(run, forKey: SuggestionCoordinator.totalTabAcceptedWordCountDefaultsKey)
        }
    }

    func test_speed_correctionJournal() throws {
        let journal = CorrectionJournal(
            fileURL: temporaryFile("journal.jsonl"), isEnabled: { true }, disk: DispatchQueue(label: "speed-journal", qos: .utility)
        )

        report("journal.record", runs: 1_000) { run in
            journal.record(.autoFixKept, typed: "becuase", final: word(run))
        }
        journal.waitForDisk()
    }

    func test_speed_trainingStrip() throws {
        let log = TrainingLog(
            fileURL: temporaryFile("log.jsonl"), isEnabled: { true }, savesContext: { true }, savesApp: { false },
            disk: DispatchQueue(label: "speed-training-log")
        )
        let sources = NextWordPredictor.Sources(
            model: try XCTUnwrap(NextWordModel.bundled()), completions: { _, _ in [] }, personal: { _ in nil }
        )
        let before = "We shipped the report on time and moved on to the next part of the plan, which is to make the"
        let shown = ["whole", "application", "team's", "changes", "canonical"]
        let draws = (0..<6).map { StripUse.Draw(typed: String("canoni".prefix($0)), shown: shown) }
        func use(_ run: Int) -> StripUse {
            StripUse(before: before, word: word(run), shownFirst: shown, shownLast: shown, lettersTyped: 4,
                     pickedSlot: nil, draws: draws)
        }
        let preview: (StripUse) -> NextWordPreview? = {
            NextWordPredictor.preview(after: $0.word, sentence: $0.before, sources: sources)
        }

        report("trainingLog.noteStrip.noPreview", runs: 1_000) { run in log.noteStrip(use(run)) }
        report("trainingLog.noteStrip.preview", runs: 1_000) { run in log.noteStrip(use(run), preview: preview) }
        report("trainingLog.previewAlone", runs: 1_000) { run in _ = preview(use(run)) }
        report("trainingLog.isAddressTest.word", runs: 20_000) { run in
            _ = FinishedSentenceExtractor.looksMachineReadable(shown[run % 5])
        }
        log.waitForDisk()
    }
}
