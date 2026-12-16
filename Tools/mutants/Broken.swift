import Foundation

/// Compiled only into the copy that `Tools/mutants/run.py` makes. `broken(n)` is true for the one
/// break chosen at launch (`COTABBY_BROKEN`). With `COTABBY_REACHED` set, no break is on and every
/// break a test comes past is noted with that test's name, so that each is later run against those
/// tests and no others.
enum Broken {
    static let chosen = ProcessInfo.processInfo.environment["COTABBY_BROKEN"].flatMap { Int($0) }
    static let reachedFile = ProcessInfo.processInfo.environment["COTABBY_REACHED"]
    private static let lock = NSLock()
    nonisolated(unsafe) private static var test = ""
    nonisolated(unsafe) private static var reached: [String: Set<Int>] = [:]
    nonisolated(unsafe) private static var seconds: [String: Double] = [:]

    static func begin(_ name: String) {
        lock.lock(); defer { lock.unlock() }
        test = name
    }

    static func end(after duration: Double) {
        lock.lock(); defer { lock.unlock() }
        seconds[test] = duration
        test = ""
    }

    static func reach(_ number: Int) {
        lock.lock(); defer { lock.unlock() }
        guard !test.isEmpty else { return }
        reached[test, default: []].insert(number)
    }

    static func write() {
        lock.lock(); defer { lock.unlock() }
        guard let reachedFile else { return }
        let lines = seconds.map { name, time in
            "\(name)\t\(time)\t\((reached[name] ?? []).map(String.init).joined(separator: ","))"
        }
        try? lines.joined(separator: "\n").write(toFile: reachedFile, atomically: true, encoding: .utf8)
    }
}

@inline(never)
func broken(_ number: Int) -> Bool {
    if let chosen = Broken.chosen { return chosen == number }
    if Broken.reachedFile != nil { Broken.reach(number) }
    return false
}
