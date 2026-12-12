import SwiftUI

/// File overview:
/// The Writing pane's "My Words" section, in two groups. "Always Suggested" is the writer's own
/// list (`MyWords`): a field to add a word, and a remove button on each. Words also arrive there
/// from the prompt that asks once (`MyWordsOfferPanelController`) and from a strip word's
/// right-click menu. "Suggested Lately" is the silent list of recent words (`RecentWords`): each
/// can be kept for good or removed, and the whole list cleared.
///
/// Its own view so the pane does not grow a list editor inline; built from the pane's rows and
/// standard controls, it owns no styling of its own.
struct MyWordsSection: View {
    /// `@ObservedObject` redraws the section when the list changes, from here or from an offer.
    @ObservedObject var myWords: MyWords
    @State private var draft = ""

    var body: some View {
        Section("Always Suggested") {
            SettingsRowLabel(
                title: "Words the Word Strip Always Offers",
                description: "Names, addresses and words you want offered as you type, even after weeks without " +
                    "them. Cotabby asks before adding one, after you correct a word three times or type it " +
                    "five times over two days. Stored only on this Mac.",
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
        if let recentWords = myWords.recentWords {
            RecentWordsGroup(recentWords: recentWords, myWords: myWords)
        }
    }

    private func add() {
        myWords.add(draft)
        draft = ""
    }
}

/// The recent words, newest first. A separate view because it observes a second object: a
/// SwiftUI view redraws for the `@ObservedObject`s it holds, not for objects reached through them.
private struct RecentWordsGroup: View {
    @ObservedObject var recentWords: RecentWords
    let myWords: MyWords

    var body: some View {
        Section("Suggested Lately") {
            SettingsRowLabel(
                title: "Words You Used Lately",
                description: "Learned from your typing, without asking. Holds \(RecentWords.capacity); the least " +
                    "recently used drops out. Kept in memory only, and empty again after Cotabby restarts.",
                systemImage: "clock.arrow.circlepath"
            )
            ForEach(recentWords.words.reversed(), id: \.self) { word in
                HStack {
                    Text(word)
                    Spacer()
                    Button("Always") { myWords.add(word) }
                        .disabled(myWords.contains(word) || !MyWords.isWordWorthListing(word))
                    Button("Remove") { recentWords.forget(word) }
                }
            }
            Button("Clear Recent Words") { recentWords.clear() }
                .disabled(recentWords.words.isEmpty)
        }
    }
}
