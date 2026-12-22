import Foundation

/// Times a call for the speed tests. They print and never assert on time.
@MainActor
enum SpeedMeasure {
    static func report(_ name: String, calls: Int, _ body: () -> Void) {
        for _ in 0..<min(calls, 100) { body() }
        let clock = ContinuousClock()
        let elapsed = clock.measure { for _ in 0..<calls { body() } }
        print("SPEED \(name): \(String(format: "%.5f", milliseconds(elapsed) / Double(calls))) ms")
    }

    /// The median of calls a key apart. LaunchServices keeps what it was just asked for, so a
    /// tight loop hides what the first question of a key costs.
    static func reportSpaced(_ name: String, calls: Int = 40, _ body: () -> Void) {
        let clock = ContinuousClock()
        var times: [Double] = []
        for _ in 0..<calls {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.12))
            times.append(milliseconds(clock.measure(body)))
        }
        print("SPEED \(name): \(String(format: "%.5f", times.sorted()[calls / 2])) ms")
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15
    }
}
