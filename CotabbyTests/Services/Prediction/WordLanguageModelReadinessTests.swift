import XCTest
@testable import Cotabby

/// Whether the model's answer is there when the writer gets to the text it is for: after a word typed
/// out, a word picked, a word fixed, a pause, and a move to another message.
@MainActor
final class WordLanguageModelReadinessTests: XCTestCase {
    private func makeService(profiler: InferenceProfiler? = nil) throws -> WordLanguageModelService {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let model = folder.appendingPathComponent("tiny.gguf"), list = folder.appendingPathComponent("words.txt")
        try TinyModelFile.write(to: model)
        try "she 90\nsaid 80\nthat 100\nhe 95\nshine 30\nshiny 13\nwalk 40\nwalked 30\nthe 200\nthis 90\n"
            .write(to: list, atomically: true, encoding: .utf8)
        return WordLanguageModelService(modelURL: model, wordListURLs: [list], profiler: profiler)
    }

    private func wait(until isDone: () -> Bool, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(20)
        while !isDone(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
        XCTAssertTrue(isDone(), "it never came", line: line)
    }

    /// The strip draws for `text` with `words` on it, once the model has its answer.
    private func draw(_ text: String, showing words: [String], on service: WordLanguageModelService) {
        wait(until: { service.scores(forTextBefore: text) != nil })
        _ = service.scores(forTextBefore: text)
        service.prepare(forTextBefore: text, shown: words)
    }

    func test_theWordOnTheStripPickedWithTab_hasTheNextStripReady() throws {
        // #given a strip that leads with a word the model would not have guessed
        let service = try makeService()
        draw("She said that wal", showing: ["wallaby", "walked"], on: service)

        // #then the answer for the text Tab makes is ready before Tab is pressed
        wait(until: { service.isReady(forTextBefore: "She said that wallaby ") })
        XCTAssertFalse(service.isAnswerPending(forTextBefore: "She said that wal"))
        XCTAssertNotNil(service.scores(forTextBefore: "She said that wallaby "))
    }

    func test_aWordTypedOut_hasTheNextStripReady_whateverTheStripLeadsWith() throws {
        // #given letters that spell a word, and a strip that leads with a longer one
        let service = try makeService()
        draw("She said that walk", showing: ["walked"], on: service)

        // #then both endings are ready
        wait(until: { service.isReady(forTextBefore: "She said that walk ") && service.isReady(forTextBefore: "She said that walked ") })
    }

    func test_aSlipWhoseFixIsCertain_hasTheStripAfterTheFixReady() throws {
        // #given a writer whose `thsi` always becomes `this`
        let service = try makeService()
        service.wordAfterItsSpace = { typed, _ in typed == "thsi" ? "this" : nil }
        draw("She said thsi", showing: ["the"], on: service)

        // #then the answer is ready for the text as the fix leaves it, and not worked out for the slip
        wait(until: { service.isReady(forTextBefore: "She said this ") })
        XCTAssertFalse(service.isReady(forTextBefore: "She said thsi "))
    }

    func test_theFirstWordOfAMessage_isReadyHoweverMuchWasWrittenSince() throws {
        // #given an empty box answered once, and more texts since than answers are kept for
        let service = try makeService()
        wait(until: { service.scores(forTextBefore: "") != nil })
        for count in 1...12 { draw(String(repeating: "she said ", count: count), showing: [], on: service) }

        // #then the next empty box has its answer at once: it is the same one every time
        XCTAssertTrue(service.isReady(forTextBefore: ""))
        XCTAssertNotNil(service.scores(forTextBefore: "s"))
    }

    func test_aMarkBehindAWord_hasTheStripAfterItsSpaceReady() throws {
        for mark in [".", ",", "?", "!", ":", ";"] {
            // #given a sentence that has just got its mark
            let service = try makeService()
            draw("She said that", showing: ["that"], on: service)
            service.prepare(forTextBefore: "She said that" + mark, shown: [])

            // #then the answer for the word after it is worked out before the Space
            wait(until: { service.isReady(forTextBefore: "She said that" + mark + " ") })
        }
    }

    func test_aNameNoListHas_hasTheNextStripReady() throws {
        // #given letters no word in the list begins with, and nothing on the strip
        let service = try makeService()
        draw("She said Zorvak", showing: [], on: service)

        // #then the text with the name as typed is ready before its Space
        wait(until: { service.isReady(forTextBefore: "She said Zorvak ") })
    }

    func test_lettersThatMayStillBecomeAWord_areNotReadAsOne() throws {
        // #given the first letters of a word in the list
        let service = try makeService()
        draw("She said wal", showing: ["walk"], on: service)
        wait(until: { service.isReady(forTextBefore: "She said walk ") })

        // #then no work goes into the letters as they stand
        XCTAssertFalse(service.isReady(forTextBefore: "She said wal "))
    }

    func test_aMoveToAnotherMessage_hasItsTextReadBeforeTheFirstLetter() throws {
        // #given a model at work in one field
        let service = try makeService()
        draw("She said ", showing: [], on: service)
        var redraws = 0
        service.onReady = { redraws += 1 }

        // #when the caret comes to rest in another
        service.getReady(forTextBefore: "He walked that ")

        // #then its answer is there, and no strip was told to draw itself for it
        wait(until: { service.isReady(forTextBefore: "He walked that ") })
        XCTAssertEqual(redraws, 0)
        XCTAssertNotNil(service.scores(forTextBefore: "He walked that w"))
    }

    func test_aFirstLetterTypedWhileTheFieldIsStillBeingRead_isToldWhenItIs() throws {
        // #given a field being read as the writer starts to type in it
        let service = try makeService()
        draw("She said ", showing: [], on: service)
        var redraws = 0
        service.onReady = { redraws += 1 }
        service.getReady(forTextBefore: "He walked that ")
        XCTAssertNil(service.scores(forTextBefore: "He walked that w"))

        // #then the strip that waits for the answer hears of it
        wait(until: { redraws == 1 })
    }

    func test_theMacWakesOrIsUnlocked_theModelIsWoken_howeverShortItsClockSaysTheRestWas() throws {
        for event in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            // #given a model that ran just before the Mac slept: its clock stands still in the meantime
            let profiler = InferenceProfiler(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
            let service = try makeService(profiler: profiler), mac = NotificationCenter()
            service.wakeWithTheMac(mac)
            draw("She said ", showing: [], on: service)
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            let runs = profiler.runCount()

            // #when the writer comes back to the Mac, without a click in any field
            mac.post(name: event, object: nil)

            // #then the model runs once before they type
            wait(until: { profiler.runCount() == runs + 1 })
        }
    }

    func test_aModelThatHasJustRun_isNotWoken() throws {
        // #given a model that answered a moment ago
        let profiler = InferenceProfiler(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let service = try makeService(profiler: profiler)
        draw("She said ", showing: [], on: service)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let runs = profiler.runCount()

        // #when the writer clicks
        service.wake()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))

        // #then nothing ran
        XCTAssertEqual(profiler.runCount(), runs)
    }
}
