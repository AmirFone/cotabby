import XCTest
@testable import Cotabby

/// The journal written on a queue, as the app writes it, against the one written at once.
@MainActor
final class CorrectionJournalQueueTests: XCTestCase {
    private func makeURL() -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("journal-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder.appendingPathComponent("journal.jsonl")
    }

    private func linesWithoutTime(at url: URL) throws -> [String] {
        try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map {
            $0.replacingOccurrences(of: "\"time\":\"[^\"]*\"", with: "\"time\":\"\"", options: .regularExpression)
        }
    }

    func test_linesWrittenOnAQueue_areTheSameLinesInTheSameOrder() throws {
        // #given one journal writing at once and one on a queue
        let now = makeURL(), later = makeURL()
        let journals = [
            CorrectionJournal(fileURL: now, isEnabled: { true }),
            CorrectionJournal(fileURL: later, isEnabled: { true }, disk: DispatchQueue(label: "journal-test"))
        ]

        // #when both record the same events
        for journal in journals {
            for index in 0..<20 { journal.record(.picked, typed: "typo\(index)", final: "word\(index)") }
            journal.record(.keptAsTyped, typed: "", final: "nothing")
            journal.waitForDisk()
        }

        // #then the files match line for line
        XCTAssertEqual(try linesWithoutTime(at: later).count, 20)
        XCTAssertEqual(try linesWithoutTime(at: later), try linesWithoutTime(at: now))
    }

    func test_clear_isNotUndoneByALineStillOnItsWay() {
        // #given a line just recorded on a queue
        let url = makeURL()
        let journal = CorrectionJournal(fileURL: url, isEnabled: { true }, disk: DispatchQueue(label: "journal-clear-test"))
        journal.record(.picked, typed: "becuase", final: "because")

        // #when the journal is cleared straight after
        journal.clear()
        journal.waitForDisk()

        // #then no file comes back
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
}
