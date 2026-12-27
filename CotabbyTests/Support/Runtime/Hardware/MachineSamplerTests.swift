import XCTest
@testable import Cotabby

/// What the inference profile says about the Mac and its applications, read for real on this one.
final class MachineSamplerTests: XCTestCase {
    func test_reading_tellsTheStateOfThisMac() throws {
        // #given a first reading, which has nothing to count from but takes its own pair
        let state = MachineSampler().read()

        // #then every measure is there and is one a Mac can have
        let cpu = try XCTUnwrap(state.cpu)
        XCTAssertTrue((0...1).contains(cpu))
        XCTAssertTrue((0...1).contains(try XCTUnwrap(state.memoryFree)))
        XCTAssertTrue(["normal", "warning", "critical"].contains(state.pressure))
        XCTAssertGreaterThan(try XCTUnwrap(state.wiredMB), 0)
        XCTAssertGreaterThan(try XCTUnwrap(state.appMB), 0)
        XCTAssertNotNil(state.swapMB)
        XCTAssertNotNil(state.swapInMB)
        XCTAssertNotNil(state.load)
        XCTAssertNotNil(state.thermal)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(state.over), 100)
    }

    func test_reading_seesCotabbyWorking() throws {
        // #given a sampler, and one core kept busy for a while
        let sampler = MachineSampler()
        _ = sampler.read()
        let before = try XCTUnwrap(ProcessUsage.now())
        let started = ModelWork.now()
        var value = 1.0
        while ModelWork.now() - started < 200_000_000 { value = (value * 1.000_001).truncatingRemainder(dividingBy: 7) + 1 }
        XCTAssertGreaterThan(value, 0)

        // #then the process's own counters and the reading both say so, in the right unit
        let used = try XCTUnwrap(ProcessUsage.now()).cpu - before.cpu
        XCTAssertGreaterThan(used, 100_000_000)
        XCTAssertLessThan(used, 20_000_000_000)
        XCTAssertGreaterThan(try XCTUnwrap(sampler.read().appCores), 0.4)
    }

    func test_hardware_namesTheChip() {
        let hardware = MachineSampler.hardware()
        XCTAssertFalse((hardware.chip ?? "").isEmpty)
        XCTAssertGreaterThan(hardware.fastCores ?? 0, 0)
        XCTAssertGreaterThan(hardware.memoryGB ?? 0, 0)
    }

    // MARK: - Applications

    func test_applications_theOneKeepingACoreBusyIsAmongTheHeaviest() throws {
        // #given another program doing nothing but work
        let busy = Process()
        busy.executableURL = URL(fileURLWithPath: "/usr/bin/yes")
        busy.standardOutput = FileHandle.nullDevice
        try busy.run()
        defer { busy.terminate() }
        let sampler = AppUsageSampler()
        _ = sampler.read()
        Thread.sleep(forTimeInterval: 0.4)

        // #when the applications are read
        let reading = try XCTUnwrap(sampler.read())

        // #then it is named, with about the core it uses
        let found = try XCTUnwrap(reading.apps.first { $0.name == "yes" }, "\(reading.apps.map(\.name))")
        XCTAssertGreaterThan(found.cores, 0.3)
        XCTAssertLessThan(found.cores, 1.5)
        XCTAssertNotNil(reading.hiddenCores)
        XCTAssertLessThanOrEqual(reading.apps.count, 14)
    }

    func test_applicationName_isTheAppForAllOfItsHelpers() {
        XCTAssertEqual(
            AppUsageSampler.applicationName(
                ofPath: "/Applications/Browser.app/Contents/Frameworks/Browser Helper (GPU).app/Contents/MacOS/Browser Helper (GPU)"
            ), "Browser"
        )
        XCTAssertEqual(AppUsageSampler.applicationName(ofPath: "/usr/libexec/secd"), "secd")
        XCTAssertEqual(AppUsageSampler.processIdentifier(inCreator: "pid 512, WindowServer"), 512)
        XCTAssertNil(AppUsageSampler.processIdentifier(inCreator: "WindowServer"))
    }

    func test_heaviest_takesTheTopOfEachMeasureOnce() {
        // #given an app that leads by processor, one by memory, one by GPU, and many that do nothing
        var apps = (0..<30).map { AppUsage(name: "idle \($0)", cores: 0, megabytes: $0) }
        apps += [
            AppUsage(name: "compiler", cores: 6, megabytes: 1), AppUsage(name: "database", cores: 0.01, megabytes: 9_000),
            AppUsage(name: "video", cores: 0.02, megabytes: 1, gpu: 0.8)
        ]

        // #then each is listed, the busiest first
        let heaviest = AppUsageSampler.heaviest(of: apps)
        XCTAssertEqual(heaviest.first?.name, "compiler")
        XCTAssertTrue(heaviest.contains { $0.name == "database" })
        XCTAssertTrue(heaviest.contains { $0.name == "video" })
        XCTAssertEqual(Set(heaviest.map(\.name)).count, heaviest.count)
    }

    func test_hiddenProcesses_areTheBusyOnesTheAppCannotReadItself() {
        // #given the system's listing, with one process the app can read and one that is idle
        let listing = "  101  85.5 204800 scanner daemon\n  102  40.0  1024 mine\n  103   0.2  2048 idled\n   99  12.0 51200 indexer\n"

        // #then the others are named, the busiest first
        let hidden = AppUsageSampler.hiddenProcesses(inListing: listing, besides: [102])
        XCTAssertEqual(hidden, [
            AppUsage(name: "scanner daemon", cores: 0.86, megabytes: 200), AppUsage(name: "indexer", cores: 0.12, megabytes: 50)
        ])
    }
}
