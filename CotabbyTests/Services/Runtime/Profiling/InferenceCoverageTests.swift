import XCTest
@testable import Cotabby

/// That every run of every on-device model is in the profile: the real services, run on a real, tiny
/// model (`TinyModelFile`) and counted. That no code runs a model behind the profiler's back is
/// checked on the source, by `Tools/training/check_profile_coverage.py` in `Tools/check.sh`.
@MainActor
final class InferenceCoverageTests: XCTestCase {
    private var folder = URL(fileURLWithPath: "/")
    private var model = URL(fileURLWithPath: "/")
    private var words = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        try super.setUpWithError()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("coverage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        model = folder.appendingPathComponent("tiny.gguf")
        try TinyModelFile.write(to: model)
        words = folder.appendingPathComponent("words.txt")
        try "she 90\nsaid 80\nthat 100\nhe 95\nshin 5\nshins 2\nshiny 13\nshine 30\nwalk 40\nwalked 30\nthe 200\n"
            .write(to: words, atomically: true, encoding: .utf8)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
        try super.tearDownWithError()
    }

    private func makeProfiler() -> InferenceProfiler {
        InferenceProfiler(
            fileURL: folder.appendingPathComponent("profile.jsonl"), readMachine: { MachineState() },
            readApps: { AppUsageReading(over: 1, apps: []) }
        )
    }

    private func lines(_ profiler: InferenceProfiler, _ event: String = "pass") throws -> [[String: Any]] {
        try profiler.contents().split(separator: UInt8(ascii: "\n")).map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0)) as? [String: Any])
        }.filter { $0["event"] as? String == event }
    }

    private func wait(_ what: String, until isDone: () -> Bool) {
        let deadline = Date().addingTimeInterval(20)
        while !isDone(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
        XCTAssertTrue(isDone(), what)
    }

    // MARK: - The word strip

    func test_strip_everyRunOfItsModelIsInTheProfile_whileASentenceIsTyped() throws {
        // #given the strip's service on a real model
        let profiler = makeProfiler()
        let service = WordLanguageModelService(modelURL: model, wordListURLs: [words], profiler: profiler)
        var timed = 0
        service.onPassTimed = { _ in timed += 1 }
        service.warmUp()
        wait("warm-up") { timed == 1 }

        // #when a sentence is typed letter by letter, the strip asking at each key
        var typed = ""
        for letter in "she said that he walked the shine " {
            typed.append(letter)
            _ = service.scores(forTextBefore: typed)
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            _ = service.scores(forTextBefore: typed)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))

        // #then there is a line for each time the model was run, no more and no fewer
        let runs = try lines(profiler)
        let passes = runs.filter { $0["kind"] as? String != "load" }
        XCTAssertGreaterThan(timed, 12)
        XCTAssertEqual(passes.filter { $0["outcome"] as? String == "ok" }.count, timed)
        // ... and one for each answer that needed no run, which says so
        let known = passes.filter { $0["outcome"] as? String == "known" }
        XCTAssertFalse(known.isEmpty)
        XCTAssertTrue(known.allSatisfy { $0["kind"] as? String == "answer" && $0["decodes"] == nil })
        let kinds = Set(passes.compactMap { $0["kind"] as? String })
        XCTAssertTrue(kinds.isSuperset(of: ["answer", "lookAhead"]))
        XCTAssertTrue(kinds.isSubset(of: ["answer", "lookAhead", "refinement", "refineAndLookAhead"]))
        // ... each saying what the model did and what became of the answer
        XCTAssertTrue(passes.allSatisfy { $0["fate"] != nil && $0["handOver"] != nil && $0["cpu"] != nil })
        XCTAssertEqual(passes.first?["fate"] as? String, "warmUp")
        let answered = passes.filter { $0["outcome"] as? String == "ok" }
        XCTAssertTrue(answered.allSatisfy { run in
            ["decodes", "read", "submit", "gpuWait", "firstToken", "slowest"].allSatisfy { run[$0] != nil }
        })
        XCTAssertTrue(answered.contains { ($0["reused"] as? Int ?? 0) > 0 })
        // Which of these an answer gets depends on whether the look-ahead or the writer was first.
        XCTAssertTrue(passes.contains { ["drawn", "known"].contains($0["fate"] as? String) })
        XCTAssertTrue(passes.contains { ($0["kind"] as? String ?? "").lowercased().hasSuffix("lookahead") && $0["fate"] as? String == "kept" })

        // #and the load has a line, with what the model is
        XCTAssertEqual(runs.filter { $0["kind"] as? String == "load" }.map { $0["outcome"] as? String }, ["ok"])
        let facts = try XCTUnwrap(lines(profiler, "model").first)
        XCTAssertEqual(facts["model"] as? String, "tiny.gguf")
        XCTAssertEqual(facts["layers"] as? Int, 1)

        // #and nothing that was typed is in the file
        let file = String(bytes: profiler.contents(), encoding: .utf8) ?? ""
        for word in ["she", "said", "walked", "shine"] { XCTAssertFalse(file.contains("\"\(word)"), word) }
    }

    func test_strip_typingFasterThanTheModel_saysWhatWasDroppedAndWhatCameTooLate() throws {
        // #given a loaded model
        let profiler = makeProfiler()
        let service = WordLanguageModelService(modelURL: model, wordListURLs: [words], profiler: profiler)
        var timed = 0
        service.onPassTimed = { _ in timed += 1 }
        service.warmUp()
        wait("warm-up") { timed == 1 }

        // #when whole words arrive with no time in between
        for text in ["she ", "she said ", "she said that ", "she said that he ", "she said that he walked "] {
            _ = service.scores(forTextBefore: text)
        }
        wait("the last answer") { service.scores(forTextBefore: "she said that he walked ") != nil }

        // #then the words nobody waited for show up, as requests that never ran or answers nobody read
        let passes = try lines(profiler)
        let dropped = passes.compactMap { ($0["dropped"] as? [String: Int])?["answer"] }.reduce(0, +)
        let late = passes.filter { $0["fate"] as? String == "late" }.count
        XCTAssertEqual(dropped + late, 4)
    }

    func test_strip_answersAreDelivered_whetherOrNotTheyAreProfiled() throws {
        // #given the same model, with nobody recording its runs
        let service = WordLanguageModelService(modelURL: model, wordListURLs: [words])
        var calls = 0
        service.onReady = { calls += 1 }

        // #when the strip asks for an answer
        XCTAssertNil(service.scores(forTextBefore: "she said "))

        // #then it comes: measuring a run must never be what makes it work
        wait("the answer") { calls == 1 }
        XCTAssertNotNil(service.scores(forTextBefore: "she said "))
    }

    func test_strip_modelThatDoesNotLoad_isAFailedLoad() throws {
        // #given a model file that is not there
        let profiler = makeProfiler()
        let missing = folder.appendingPathComponent("missing.gguf")
        let service = WordLanguageModelService(modelURL: missing, wordListURLs: [words], profiler: profiler)
        service.warmUp()
        wait("the try") { profiler.runCount() == 1 }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        // #then the profile says so, instead of saying nothing
        XCTAssertEqual(try lines(profiler).map { $0["kind"] as? String }, ["load"])
        XCTAssertEqual(try lines(profiler).map { $0["outcome"] as? String }, ["failed"])
    }

    // MARK: - The sentence model

    func test_sentenceModel_loadWarmUpAndEachSentenceAreInTheProfile() async throws {
        // #given the sentence model's service on a real model
        let profiler = makeProfiler()
        let service = SentenceModelService(modelURL: model, profiler: profiler)
        service.warmUp()

        // #when two sentences are checked
        _ = await service.correct("She said that he walked.")
        _ = await service.correct("He walked.")

        // #then each has its line, with the time to its first token and what it read
        let runs = try lines(profiler)
        XCTAssertEqual(runs.map { $0["kind"] as? String }, ["load", "warmUp", "correct", "correct"])
        XCTAssertTrue(runs.dropFirst().allSatisfy { $0["firstToken"] != nil && $0["read"] != nil && $0["scoring"] != nil })
        XCTAssertEqual(Set(runs.compactMap { $0["feature"] as? String }), ["sentence"])
    }

    // MARK: - Ghost text

    func test_ghostText_loadPrefillAndGenerationAreInTheProfile() throws {
        // #given the ghost-text engine on a real model
        let profiler = makeProfiler()
        let core = LlamaRuntimeCore(profiler: profiler)
        defer { core.shutdown() }
        _ = try core.prepare(
            resolvedRuntime: ResolvedLlamaRuntime(runtimeDirectoryURL: folder, modelFileURL: model, modelDisplayName: "tiny"),
            configuration: LlamaRuntimeConfiguration(
                runtimeDirectoryPath: nil, preferredModelNames: [], contextWindowTokens: 512, batchSize: 128, gpuLayerCount: -1
            )
        )
        var options = LlamaGenerationOptions(maxPredictionTokens: 4, temperature: 0.2, topK: 10, topP: 0.9, minP: 0, repetitionPenalty: 1)
        options.stopAtArgmaxEOG = false

        // #when a prompt is read ahead, continued, and continued again after another word
        try core.prefill(prompt: "She said that", options: options)
        _ = try core.generate(prompt: "She said that", options: options)
        _ = try core.generate(prompt: "She said that he", cachedPrefixBytes: 13, options: options)

        // #then each is there with what it read and wrote, and the last kept what it had read before
        let runs = try lines(profiler)
        XCTAssertEqual(runs.map { $0["kind"] as? String }, ["load", "prefill", "generate", "generate"])
        let last = try XCTUnwrap(runs.last)
        XCTAssertNotNil(last["firstToken"])
        XCTAssertNotNil(last["reading"])
        XCTAssertGreaterThan(last["written"] as? Int ?? 0, 0)
        XCTAssertGreaterThan(last["reused"] as? Int ?? 0, 0)
        XCTAssertEqual(try lines(profiler, "model").first?["contextSize"] as? Int, 512)
    }

    // MARK: - Reading the screen

    func test_screenText_isInTheProfile() async throws {
        // #given a blank picture of the screen
        let profiler = makeProfiler()
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 200, height: 80, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let image = try XCTUnwrap(context.makeImage())

        // #when it is read, which finds nothing
        _ = try? await ScreenTextExtractor(profiler: profiler).extractText(from: image)

        // #then the run is there all the same
        let runs = try lines(profiler)
        XCTAssertEqual(runs.map { $0["kind"] as? String }, ["ocr"])
        XCTAssertEqual(runs.first?["outcome"] as? String, "nothing")
    }
}
