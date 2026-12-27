import XCTest
@testable import Cotabby

/// The inference profile itself: what a run, a word and a piece of trouble are written down as, that
/// nothing is lost or typed text let in, and that it reaches the export. That every model of the app
/// reports to it is `InferenceCoverageTests`.
@MainActor
final class InferenceProfilerTests: XCTestCase {
    private var folder = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        try super.setUpWithError()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("profile-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
        try super.tearDownWithError()
    }

    private func makeProfiler(maximumBytes: Int = 40_000_000, readings: Counter = Counter()) -> InferenceProfiler {
        InferenceProfiler(
            fileURL: folder.appendingPathComponent("profile.jsonl"), launch: .init(run: "testrun"), version: "1.2.3",
            maximumBytes: maximumBytes,
            readMachine: {
                readings.machine += 1
                return MachineState(cpu: 0.5, pressure: "warning")
            },
            readApps: {
                readings.apps += 1
                return AppUsageReading(over: 1_000, apps: [AppUsage(name: "Video Call", cores: 2.5, megabytes: 900, gpu: 0.7)])
            }
        )
    }

    /// Only touched on the profiler's queue and read after it has been waited for.
    private final class Counter: @unchecked Sendable {
        var machine = 0
        var apps = 0
    }

    private func lines(_ profiler: InferenceProfiler, _ event: String? = nil) throws -> [[String: Any]] {
        try profiler.contents().split(separator: UInt8(ascii: "\n")).map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0)) as? [String: Any])
        }.filter { event == nil || $0["event"] as? String == event }
    }

    private func use(_ word: String, picked: Int? = nil, timing: StripUse.Timing? = nil) -> StripUse {
        StripUse(
            before: "We went to the", word: word, shownFirst: ["same"], shownLast: ["harbor", "harvest"], lettersTyped: 3,
            pickedSlot: picked,
            draws: [.init(typed: "", shown: ["same", "next"]), .init(typed: "ha", shown: ["have", "harbor"])], timing: timing
        )
    }

    // MARK: - Runs

    func test_run_isWrittenWithItsTimesItsWorkAndWhatTheMacWasDoing() throws {
        // #given a run asked for 20 ms before it started
        let profiler = makeProfiler()
        let asked = ModelWork.now() - 20_000_000
        let run = profiler.begin(.strip, "answer", model: "tiny.gguf", requestedAt: asked)
        var work = ModelWork()
        (work.text, work.reused, work.read, work.decodes) = (40, 38, 2, 1)
        (work.submit, work.gpuWait, work.firstResultAt) = (2_000_000, 9_000_000, ModelWork.now())

        // #when it ends and its answer is used
        run.finish(work: work, dropped: ["lookAhead": 2])
        run.answerArrived()
        run.close(fate: "drawn")

        // #then all of it is on one line, tied to a reading of the Mac and of its applications
        let line = try XCTUnwrap(lines(profiler, "pass").first)
        XCTAssertEqual(line["scope"] as? String, "inference")
        XCTAssertEqual(line["feature"] as? String, "strip")
        XCTAssertEqual(line["outcome"] as? String, "ok")
        XCTAssertEqual(line["fate"] as? String, "drawn")
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(line["waited"] as? Double), 20)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(line["firstToken"] as? Double), 20)
        XCTAssertEqual(line["submit"] as? Double, 2)
        XCTAssertEqual(line["gpuWait"] as? Double, 9)
        XCTAssertEqual(line["reused"] as? Int, 38)
        XCTAssertEqual(line["dropped"] as? [String: Int], ["lookAhead": 2])
        XCTAssertNotNil(line["cpu"])
        XCTAssertNotNil(line["appCpu"])
        XCTAssertNotNil(line["handOver"])
        let machine = try XCTUnwrap(lines(profiler, "machine").first)
        XCTAssertEqual(line["machine"] as? Int, machine["number"] as? Int)
        XCTAssertEqual((machine["state"] as? [String: Any])?["pressure"] as? String, "warning")
        let apps = try XCTUnwrap(lines(profiler, "apps").first)
        XCTAssertEqual(line["apps"] as? Int, apps["number"] as? Int)
        let heaviest = ((apps["reading"] as? [String: Any])?["apps"] as? [[String: Any]])?.first
        XCTAssertEqual(heaviest?["name"] as? String, "Video Call")
        XCTAssertEqual(heaviest?["gpu"] as? Double, 0.7)
    }

    func test_runNobodyFinished_isWrittenAsFailedAndNotLost() throws {
        // #given a run whose owner bailed out before it was done
        let profiler = makeProfiler()
        profiler.begin(.ghostText, "generate", model: "a").close()

        // #then it is there, as a failure
        XCTAssertEqual(try lines(profiler, "pass").map { $0["outcome"] as? String }, ["failed"])
    }

    func test_twoModelsAtOnce_eachSayTheOtherWasRunning() throws {
        // #given a sentence run during which the strip's model runs, and one of the strip's after both
        let profiler = makeProfiler()
        let sentence = profiler.begin(.sentence, "correct", model: "s")
        let strip = profiler.begin(.strip, "answer", model: "w")
        strip.finish()
        strip.close()
        sentence.finish()
        sentence.close()
        let alone = profiler.begin(.strip, "answer", model: "w")
        alone.finish()
        alone.close()

        // #then the first two name each other, and the last ran alone and knows how long its model rested
        let runs = try lines(profiler, "pass")
        XCTAssertEqual(runs.map { $0["alongside"] as? [String] }, [["sentence"], ["strip"], nil])
        XCTAssertNil(runs[0]["idle"])
        XCTAssertNotNil(runs[2]["idle"])
    }

    func test_runsFromManyThreads_areAllWrittenOnceAsWholeLines() throws {
        // #given eight threads running models as fast as they can
        let profiler = makeProfiler()
        DispatchQueue.concurrentPerform(iterations: 8) { thread in
            for _ in 0..<500 {
                let run = profiler.begin(thread % 2 == 0 ? .strip : .ghostText, "answer", model: "m\(thread)")
                run.finish()
                run.close()
            }
        }

        // #then every run is there, on a line that can be read, with a number of its own
        let runs = try lines(profiler, "pass")
        XCTAssertEqual(runs.count, 4_000)
        XCTAssertEqual(Set(runs.compactMap { $0["number"] as? Int }), Set(1...4_000))
        XCTAssertEqual(profiler.runCount(), 4_000)
    }

    func test_theMacIsReadOnceForABurst_andAgainWhenARunWasSlow() throws {
        // #given a burst of quick runs
        let readings = Counter()
        let profiler = makeProfiler(readings: readings)
        for _ in 0..<50 { profiler.begin(.strip, "answer", model: "m").close() }
        profiler.waitUntilWritten()
        XCTAssertEqual(readings.machine, 1)
        XCTAssertEqual(readings.apps, 1)

        // #when one takes longer than a tenth of a second
        let slow = profiler.begin(.strip, "answer", model: "m")
        Thread.sleep(forTimeInterval: 0.12)
        slow.finish()
        slow.close()

        // #then the Mac was read again as it ended, and the run points at both readings
        let line = try XCTUnwrap(lines(profiler, "pass").last)
        XCTAssertEqual(readings.machine, 2)
        XCTAssertEqual(line["machine"] as? Int, 1)
        XCTAssertEqual(line["machineAfter"] as? Int, 2)
    }

    // MARK: - Words and trouble

    func test_word_saysHowQuickItWasAndWhetherTheStripHelped_withoutTheWord() throws {
        // #given a word whose strip came late, with the finished word second in the strip at two letters
        let profiler = makeProfiler()
        _ = profiler.timed(.spelling) { Thread.sleep(forTimeInterval: 0.02) }
        _ = profiler.timed(.choosing) { 1 }
        profiler.noteWord(use("harbor", timing: .init(key: 4, strip: 180, read: 12, model: 95, missed: 1)))

        // #then the line can be found by what was slow and says where the word stood
        let line = try XCTUnwrap(lines(profiler, "word").first)
        XCTAssertEqual(line["slow"] as? [String], ["strip"])
        XCTAssertEqual(line["strip"] as? Int, 180)
        XCTAssertEqual(line["model"] as? Int, 95)
        XCTAssertEqual(line["missed"] as? Int, 1)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(line["spelling"] as? Double), 20)
        XCTAssertNotNil(line["choosing"])
        XCTAssertEqual(line["length"] as? Int, 6)
        XCTAssertEqual(line["listedAt"] as? Int, 2)
        XCTAssertEqual(line["listedSlot"] as? Int, 1)
        XCTAssertNil(line["picked"])
        XCTAssertNotNil(line["machine"])
        XCTAssertNotNil(line["apps"])

        // #and the next word does not inherit this one's slow moments
        profiler.noteWord(use("harvest", picked: 1))
        let next = try XCTUnwrap(lines(profiler, "word").last)
        XCTAssertNil(next["spelling"])
        XCTAssertNil(next["slow"])
        XCTAssertNil(next["listedAt"])
        XCTAssertEqual(next["picked"] as? Int, 1)
    }

    func test_trouble_isWrittenForWhatWentWrongOnly_andNeverWithTheText() throws {
        // #given the notes the training record gets around words, some of them trouble
        let profiler = makeProfiler()
        func note(_ kind: String, _ how: String, what: String? = nil) -> TrainingNote {
            var note = TrainingNote(kind: kind, how: how)
            (note.word, note.before, note.what) = ("harbor", "We went to the", what)
            return note
        }
        for each in [
            note("pickMiss", "fieldChanged"), note("edit", "landed", what: "pick"), note("edit", "leftover", what: "pick"),
            note("tabPassed", "noRing"), note("token", "a.a@a.a"), note("fixRoute", "atKey"), note("noStrip", "the field changed")
        ] { profiler.noteTrouble(each) }

        // #then only the trouble is there, each tied to a reading, and no text with it
        let trouble = try lines(profiler, "trouble")
        XCTAssertEqual(trouble.map { $0["kind"] as? String }, ["pickMiss", "edit", "tabPassed", "noStrip"])
        XCTAssertEqual(trouble.first?["how"] as? String, "fieldChanged")
        XCTAssertTrue(trouble.allSatisfy { $0["machine"] != nil && $0["apps"] != nil })
        let text = String(bytes: profiler.contents(), encoding: .utf8) ?? ""
        for typed in ["harbor", "We went", "a.a@a.a"] { XCTAssertFalse(text.contains(typed), typed) }
    }

    // MARK: - With the training record

    private func makeLog(recording: Bool, _ profiler: InferenceProfiler) -> TrainingLog {
        let log = TrainingLog(fileURL: folder.appendingPathComponent("log.jsonl"), isEnabled: { recording }, run: profiler.launch.run)
        log.profile = profiler
        return log
    }

    func test_export_holdsTheProfileAfterTheExamples() throws {
        // #given a recorded sentence and a run of a model
        let profiler = makeProfiler()
        let log = makeLog(recording: true, profiler)
        log.session = { .session(version: "1", stripModel: nil, hasSentenceModel: false, startedAt: profiler.launch.milliseconds()) }
        log.noteSentence("We went to the harbor.")
        profiler.begin(.strip, "answer", model: "m").close()

        // #when they are exported
        let file = folder.appendingPathComponent("export.jsonl")
        XCTAssertEqual(try log.export(to: file), 1)

        // #then one file has both, told apart by their scope and joined by the launch they share
        let exported = try Data(contentsOf: file).split(separator: UInt8(ascii: "\n")).map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0)) as? [String: Any])
        }
        XCTAssertEqual(exported.first?["scope"] as? String, "sentence")
        XCTAssertNotNil((exported.first?["session"] as? [String: Any])?["startedAt"])
        let profile = exported.filter { $0["scope"] as? String == "inference" }
        XCTAssertEqual(Set(profile.compactMap { $0["event"] as? String }), ["launch", "machine", "apps", "pass"])
        XCTAssertEqual(Set(profile.compactMap { $0["run"] as? String }), ["testrun"])
    }

    func test_withTheRecordOff_theProfileIsStillKeptAndExported() throws {
        // #given the training record switched off
        let profiler = makeProfiler()
        let log = makeLog(recording: false, profiler)
        XCTAssertFalse(log.hasAnythingToExport())

        // #when a model runs and a pick goes wrong
        profiler.begin(.strip, "answer", model: "m").close()
        log.note(TrainingNote(kind: "pickMiss", how: "wordGone"))

        // #then no text was saved, and there is a profile to export
        XCTAssertFalse(log.hasSavedData())
        XCTAssertTrue(log.hasAnythingToExport())
        let file = folder.appendingPathComponent("export.jsonl")
        XCTAssertEqual(try log.export(to: file), 0)
        let exported = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(exported.contains(#""event":"pass""#))
        XCTAssertTrue(exported.contains(#""event":"trouble""#))
    }

    func test_deleteAll_removesTheProfileToo_andTheNextRunStartsAFileThatExplainsItself() throws {
        // #given a profile with a model's facts in it
        let profiler = makeProfiler()
        let log = makeLog(recording: true, profiler)
        profiler.noteModel("m", for: .strip, facts: ModelFacts(kind: "tiny", layers: 1))
        profiler.begin(.strip, "answer", model: "m").close()
        XCTAssertEqual(try lines(profiler, "model").count, 1)

        // #when everything is deleted and a model runs again
        log.clear()
        XCTAssertFalse(log.hasAnythingToExport())
        profiler.begin(.strip, "answer", model: "m").close()

        // #then the new file says which build, Mac and model the run belongs to
        XCTAssertEqual(try lines(profiler, "launch").count, 1)
        XCTAssertEqual(try lines(profiler, "launch").first?["version"] as? String, "1.2.3")
        XCTAssertEqual(try lines(profiler, "model").first?["layers"] as? Int, 1)
        XCTAssertEqual(try lines(profiler, "pass").count, 1)
    }

    func test_fullFile_losesItsOlderHalf_andKeepsWhatExplainsTheRest() throws {
        // #given room for about sixty runs
        let profiler = makeProfiler(maximumBytes: 20_000)
        for _ in 0..<8 {
            for _ in 0..<20 { profiler.begin(.strip, "answer", model: "m").close() }
            profiler.waitUntilWritten()
        }

        // #then the file stayed near its limit, holds the newest run, and its launch line
        let runs = try lines(profiler, "pass")
        XCTAssertLessThan(profiler.contents().count, 30_000)
        XCTAssertEqual(runs.last?["number"] as? Int, 160)
        XCTAssertFalse(try lines(profiler, "launch").isEmpty)
        let mode = try FileManager.default.attributesOfItem(atPath: XCTUnwrap(profiler.fileURL).path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }

    func test_withoutAFile_nothingIsWritten() {
        // #given the unit tests' host app, whose runs are not the writer's
        let profiler = InferenceProfiler(fileURL: nil, readMachine: { MachineState() }, readApps: { nil })
        profiler.begin(.strip, "answer", model: "m").close()

        // #then there is nothing to export
        XCTAssertFalse(profiler.hasSavedData())
        XCTAssertEqual(profiler.runCount(), 0)
    }

    func test_whatARunPaysForBeingProfiled() {
        // #given the real readings of this Mac
        let profiler = InferenceProfiler(fileURL: folder.appendingPathComponent("profile.jsonl"))
        var times: [UInt64] = []
        for _ in 0..<2_000 {
            let started = ModelWork.now()
            let run = profiler.begin(.strip, "answer", model: "m")
            run.finish()
            run.close()
            times.append(ModelWork.now() - started)
        }
        times.sort()
        print("SPEED profiling one run: median \(times[1_000]) ns, 99 in 100 within \(times[1_980]) ns")
        // #then it is lost in a run of ten milliseconds: a wide limit, against a mistake and not a busy Mac
        XCTAssertLessThan(times[1_000], 200_000)
    }
}
