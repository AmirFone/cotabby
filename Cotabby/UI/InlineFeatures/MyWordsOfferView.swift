import Combine
import SwiftUI

/// File overview:
/// The content of the small prompt that offers to add a word the writer keeps correcting to My
/// Words (`MyWords`, `MyWordsOfferPanelController`). A pure renderer: the controller sets the word
/// and handles the two answers. It uses the same chrome as the other popups, so it reads as part
/// of Cotabby and not as a system alert.

@MainActor
final class MyWordsOfferViewModel: ObservableObject {
    /// Why the word is offered: it decides the line under the question.
    enum Reason: Equatable {
        case corrected
        /// Typed this many times over this many days (`MyWords.noteUse`).
        case typedOften(uses: Int, days: Int)
    }

    @Published var word = ""
    @Published var reason = Reason.corrected

    /// What saying yes does, in the writer's terms. The question names what happens, not a list:
    /// "My Words" said nothing about what adding a word changes.
    var explanation: String {
        switch reason {
        case .corrected:
            return "You corrected it a few times. Cotabby will keep offering it as you type."
        case let .typedOften(uses, days):
            return "You've typed it \(uses) times over \(days) days. "
                + "Cotabby will keep offering it as you type, even after weeks without it."
        }
    }
}

struct MyWordsOfferView: View {
    @ObservedObject var model: MyWordsOfferViewModel
    let onAdd: () -> Void
    let onDecline: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Always suggest \u{201C}\(model.word)\u{201D}?")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(PopupTheme.primaryText)
                .lineLimit(1)
            Text(model.explanation)
                .font(.system(size: 11, design: .rounded))
                .foregroundStyle(PopupTheme.secondaryText)
                // Three lines: the longer reason, typed often, is two and a bit at this width.
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                MyWordsOfferButton(title: "Not Now", isPrimary: false, action: onDecline)
                MyWordsOfferButton(title: "Always Suggest", isPrimary: true, action: onAdd)
            }
        }
        .padding(12)
        .frame(width: 280)
        .popupHUDChrome()
    }
}

/// A tap target styled like the popups' keycaps. Not a `Button`: the panel never becomes key, and
/// a tap gesture answers the first click on a window that is not key, the way the macro preview's does.
private struct MyWordsOfferButton: View {
    let title: String
    let isPrimary: Bool
    let action: () -> Void

    var body: some View {
        Text(title)
            .font(.system(size: 12, weight: isPrimary ? .semibold : .regular, design: .rounded))
            .foregroundStyle(isPrimary ? PopupTheme.primaryText : PopupTheme.secondaryText)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(isPrimary ? 0.14 : 0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(PopupTheme.hairline, lineWidth: 1)
            )
            .contentShape(Rectangle())
            .onTapGesture { action() }
    }
}
