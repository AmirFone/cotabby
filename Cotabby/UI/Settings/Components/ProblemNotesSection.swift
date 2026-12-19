import SwiftUI

/// File overview:
/// The notes the writer left about things that went wrong (`ProblemNote`), newest first, each with
/// a Delete. Under the training record because they travel in the same file and the same export.
struct ProblemNotesSection: View {
    let problems: [ProblemNote]
    let onDelete: (ProblemNote) -> Void

    var body: some View {
        Section("Problem Notes") {
            SettingsRowLabel(
                title: "Tell Cotabby What Went Wrong",
                description: "Press \u{2303}\u{2325}F anywhere, double-click a word you just typed, or right-click the " +
                    "word strip. A note is saved only when you press Save, also with the training record off, and " +
                    "holds the text around your caret at that moment, code and links included. Never from a " +
                    "password field. Stored only on this Mac; it leaves in your next export.",
                systemImage: "exclamationmark.bubble"
            )
            ForEach(problems) { note in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(note.text.isEmpty ? note.allKinds.map(\.title).joined(separator: ", ") : note.text)
                            .lineLimit(2)
                        Text(Self.detail(of: note))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Delete") { onDelete(note) }
                }
            }
        }
    }

    nonisolated static func detail(of note: ProblemNote) -> String {
        let length = note.moment.textLength.map { "\($0.formatted()) characters above" } ?? "text could not be read"
        let kinds = note.allKinds.map(\.title).joined(separator: ", ")
        return [kinds, note.moment.app, length].compactMap(\.self).joined(separator: " \u{00B7} ")
    }
}
