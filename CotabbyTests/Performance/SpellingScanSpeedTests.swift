import XCTest
@testable import Cotabby

/// The word strip asks for the forgiving completions and the near misses of the same letters on
/// every key, and both come from one dictionary scan. These check that the lists stay what a scan
/// of their own would give, and print what a key costs.
final class SpellingScanSpeedTests: XCTestCase {
    private static let prefixes = [
        "th", "the", "com", "pro", "bec", "hab", "tho", "wor", "hte", "befor", "defin", "recie", "neigb", "canon"
    ]

    private func dictionaryLines(_ count: Int) throws -> String {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "frequency_dictionary_en_82_765", withExtension: "txt"))
        return try String(contentsOf: url, encoding: .utf8)
            .split(whereSeparator: \.isNewline).prefix(count).joined(separator: "\n")
    }

    private func assertSameAsOwnScans(
        _ corrector: SymSpellCorrector, _ reference: SymSpell, _ prefix: String, line: UInt = #line
    ) {
        let distance = prefix.count >= 5 ? 2 : 1
        func scan(_ limit: Int) -> [SymSpellPrefixMatch] {
            reference.prefixMatches(for: prefix.lowercased(), maxEditDistance: distance, limit: limit)
        }
        for limit in [0, 1, 10] {
            XCTAssertEqual(corrector.fuzzyCompletions(of: prefix, limit: limit), scan(limit).map(\.term), prefix, line: line)
            let near = scan(4_000).filter { $0.halfEditDistance > 0 }.sorted { $0.count > $1.count }
            XCTAssertEqual(corrector.nearMissCompletions(of: prefix, limit: limit), near.prefix(limit).map(\.term), prefix, line: line)
        }
        XCTAssertEqual(corrector.candidates(for: prefix, includePrefixMatches: true)?.prefix, scan(24), prefix, line: line)
    }

    func test_listsMatchAScanOfTheirOwn_alsoAfterTheDictionaryIsReplaced() throws {
        let corrector = SymSpellCorrector(preloadLanguage: nil)
        for contents in [try dictionaryLines(12_000), "theory 900\nthee 500\nthen 100\ntha 50\ncanonical 7"] {
            corrector.loadForTesting(contents: contents)
            let reference = SymSpell()
            reference.loadDictionary(contents: contents)

            // Twice each, and in turn with other letters, so a remembered scan is read and replaced.
            for prefix in Self.prefixes + ["The", "The", "the", "thé", "THE"] + Self.prefixes {
                assertSameAsOwnScans(corrector, reference, prefix)
            }
        }
    }

    func test_speed_forgivingListsOfOneKey() throws {
        let corrector = SymSpellCorrector(preloadLanguage: nil)
        corrector.loadForTesting(contents: try dictionaryLines(100_000))
        let rounds = 10
        var total = 0

        let elapsed = ContinuousClock().measure {
            for _ in 0..<rounds {
                for prefix in Self.prefixes {
                    total += corrector.fuzzyCompletions(of: prefix, limit: 10).count
                    total += corrector.nearMissCompletions(of: prefix, limit: 10).count
                }
            }
        }

        XCTAssertGreaterThan(total, 0)
        let perKey = elapsed / (rounds * Self.prefixes.count)
        print("SPEED strip-forgiving-lists: \(perKey / .milliseconds(1)) ms")
    }
}
