import Foundation

/// The shortcuts the writer set up in System Settings > Keyboard > Text Replacements (`omw` for
/// "On my way!").
///
/// Why Cotabby reads them: such a shortcut is in no dictionary, so it looked like a misspelled
/// word. When Cotabby was sure of a fix, it took the Space that finishes the word and typed its
/// fix in its place, and macOS, which expands a shortcut at that Space, never saw one: `omw `
/// became `own ` instead of `On my way! `. A shortcut is spelled the way the writer wants it,
/// like a word on their own list.
///
/// Read once, when the spelling engine is first asked: the list changes a few times a year, and a
/// shortcut added today is known after the next launch. Only the shortcuts are kept, not what
/// they expand to.
nonisolated enum SystemTextReplacements {
    /// Where macOS keeps the list, in the settings every app can read.
    static let defaultsKey = "NSUserDictionaryReplacementItems"

    /// The shortcuts that are switched on, lowercased.
    static func shortcuts(in defaults: UserDefaults = .standard) -> Set<String> {
        let items = defaults.array(forKey: defaultsKey) as? [[String: Any]] ?? []
        return Set(items.compactMap { item in
            guard (item["on"] as? NSNumber)?.boolValue != false, let shortcut = item["replace"] as? String else { return nil }
            return shortcut.lowercased()
        })
    }
}
