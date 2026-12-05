import SwiftUI

/// File overview:
/// The Writing pane's "My Words" section: the writer's own word list (`MyWords`), a field to add a
/// word, and a remove button on each. Words also arrive here from the offer that comes up after a
/// word was corrected a few times (`MyWordsOfferPanelController`).
///
/// Its own view so the pane does not grow a list editor inline; built from the pane's rows and
/// standard controls, it owns no styling of its own.
struct MyWordsSection: View {
    /// `@ObservedObject` redraws the section when the list changes, from here or from an offer.
    @ObservedObject var myWords: MyWords
    @State private var draft = ""

    var body: some View {
        Section("My Words") {
            SettingsRowLabel(
                title: "Words the Word Strip Should Expect",
                description: "The word model reads this list before every suggestion, so these words come up " +
                    "sooner, before there is a chance to misspell them. After you correct the same word three " +
                    "times, Cotabby offers to add it. Stored only on this Mac.",
                systemImage: "character.book.closed"
            )
            HStack {
                TextField("Add a word", text: $draft)
                    .onSubmit(add)
                Button("Add", action: add)
                    .disabled(!MyWords.isWordWorthListing(draft.trimmingCharacters(in: .whitespaces)))
            }
            ForEach(myWords.words.reversed(), id: \.self) { word in
                HStack {
                    Text(word)
                    Spacer()
                    Button("Remove") { myWords.remove(word) }
                }
            }
        }
    }

    private func add() {
        myWords.add(draft)
        draft = ""
    }
}
