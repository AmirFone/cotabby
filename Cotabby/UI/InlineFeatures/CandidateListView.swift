import Combine
import SwiftUI

/// File overview:
/// Renders the candidate list and the auto-fix confirmation pill. A pure view of
/// `CandidateListViewModel`: keyboard navigation arrives through the global event tap and the
/// controller, so the only input handled here is a row click.
///
/// Every font size, padding and gap below is written at the Regular panel size and passed through
/// the writer's `PanelSize` (`size.text(13)`, `size.space(8)`), so the numbers in this file are
/// still the ones the panels were designed with and the other sizes follow from them. Hairlines
/// and strokes are not scaled: a 1 pt divider is a 1 pt divider at every size. The AppKit panel
/// takes its size from this view's fitting size, so a smaller view is a smaller window.

@MainActor
final class CandidateListViewModel: ObservableObject {
    struct Row: Equatable {
        let text: String
        /// Spelling confidence in [0, 1]; nil for continuation alternates.
        let confidence: Double?
    }

    enum Content: Equatable {
        case choices(header: String?, rows: [Row])
        /// iPhone-style suggestion bar: the typed word in quotes, then the best fixes.
        case bar(rows: [Row], isContextRefined: Bool)
        /// Next-word predictions: Tab takes the highlighted first word, Option+number any word.
        /// `selectedIndex` is -1 in single-line fields, where Tab moves focus instead.
        case words([String])
        case review(SentenceReviewPresentation)
        case flash(typo: String, correction: String)
        case sentenceFix([SentenceFixSegment])
    }

    @Published var content: Content = .choices(header: nil, rows: [])
    @Published var selectedIndex = 0
    @Published var acceptKeyLabel = "Tab"

    /// Writes only what differs; nil leaves a value as it is. `@Published` announces an equal value
    /// too, and SwiftUI then lays the whole panel out again. Nearly every typed letter draws the
    /// strip twice, the second time with the same words, only to move the window to the caret.
    func update(content: Content? = nil, selectedIndex: Int? = nil, acceptKeyLabel: String? = nil) {
        if let content, content != self.content { self.content = content }
        if let selectedIndex, selectedIndex != self.selectedIndex { self.selectedIndex = selectedIndex }
        if let acceptKeyLabel, acceptKeyLabel != self.acceptKeyLabel { self.acceptKeyLabel = acceptKeyLabel }
    }

    /// The words the writer can see, for a problem note. Empty for the panels that only report.
    var wordsOnScreen: [String] {
        switch content {
        case let .words(words): return words
        case let .bar(rows, _), let .choices(_, rows): return rows.map(\.text)
        case .review, .flash, .sentenceFix: return []
        }
    }
}

/// What the writer chose from a word's right-click menu in the strip.
enum WordStripMenuChoice: Equatable {
    /// Never offer this word again, from any list (`MyWords.neverSuggest`).
    case neverSuggest
    /// Keep offering it for good (`MyWords.add`), the same as the prompt's yes.
    case alwaysSuggest
}

struct CandidateListView: View {
    @ObservedObject var model: CandidateListViewModel
    let onSelect: (Int) -> Void
    /// A right-click choice on a strip word, with the word as shown. Nil leaves the strip without
    /// a menu (the other lists this view draws have none).
    var onWordMenu: ((String, WordStripMenuChoice) -> Void)?
    /// "Give Feedback…" in the right-click menu of the strip or the spelling bar, with the words on
    /// screen: the panel can be gone by the time the menu closes.
    var onFeedback: (([String]) -> Void)?

    /// The writer's panel size, as stored. `@AppStorage` reads one UserDefaults key and redraws
    /// the view when the key changes, so the next panel shown is already laid out at the new size.
    /// Kept as the raw string so `PanelSize(storedValue:)` alone decides what a missing or unknown
    /// value means.
    @AppStorage(PanelSize.defaultsKey) private var storedSize: String?

    private var size: PanelSize { PanelSize(storedValue: storedSize) }

    var body: some View {
        Group {
            switch model.content {
            case let .choices(header, rows):
                choices(header: header, rows: rows)
            case let .bar(rows, isContextRefined):
                bar(rows: rows, isContextRefined: isContextRefined)
                    .contextMenu { feedbackMenuItem }
            case let .words(words):
                wordStrip(words)
            case let .review(review):
                reviewCard(review)
            case let .flash(typo, correction):
                flash(typo: typo, correction: correction)
            case let .sentenceFix(segments):
                sentenceFix(segments)
            }
        }
        .fixedSize(horizontal: true, vertical: true)
        // The corners shrink with the panel: the stock radius on a Compact strip, which is about
        // 21 pt tall, would round it into a pill.
        .popupHUDChrome(cornerRadius: size.space(PopupTheme.cornerRadius))
    }

    private func choices(header: String?, rows: [CandidateListViewModel.Row]) -> some View {
        VStack(alignment: .leading, spacing: size.space(2)) {
            if let header {
                Text(header)
                    .strikethrough(true, color: PopupTheme.secondaryText)
                    .font(.system(size: size.text(11), weight: .medium))
                    .foregroundStyle(PopupTheme.secondaryText)
                    .popupTextHalo()
                    .padding(.horizontal, size.space(10))
                    .padding(.top, size.space(6))
            }
            ForEach(rows.indices, id: \.self) { index in
                CandidateRowView(
                    row: rows[index],
                    isSelected: index == model.selectedIndex,
                    acceptKeyLabel: model.acceptKeyLabel,
                    size: size
                )
                .contentShape(Rectangle())
                .onTapGesture { onSelect(index) }
            }
        }
        .padding(size.space(4))
        .frame(minWidth: size.space(150), alignment: .leading)
    }

    private func bar(rows: [CandidateListViewModel.Row], isContextRefined: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(rows.indices, id: \.self) { index in
                if index > 0 {
                    Rectangle()
                        .fill(PopupTheme.hairline)
                        .frame(width: 1, height: size.space(16))
                }
                CandidateBarSlotView(
                    text: index == 0 ? "\u{201C}\(rows[index].text)\u{201D}" : rows[index].text,
                    isTyped: index == 0,
                    isSelected: index == model.selectedIndex,
                    acceptKeyLabel: model.acceptKeyLabel,
                    optionHint: "\u{2325}\(index + 1)",
                    size: size
                )
                .contentShape(Rectangle())
                .onTapGesture { onSelect(index) }
            }
            if isContextRefined {
                Image(systemName: "sparkles")
                    .font(.system(size: size.text(9), weight: .semibold))
                    .foregroundStyle(PopupTheme.secondaryText)
                    .popupTextHalo()
                    .padding(.trailing, size.space(6))
                    .help("Ordered by reading the sentence")
            }
        }
        .padding(size.space(3))
    }

    /// Lighter than the spelling bar on purpose: it is on screen most of the time, so it should read
    /// as a hint, not a question. Each slot names the key that picks it.
    ///
    /// The selected slot is exactly the word Tab types (the controller selects one only when Tab
    /// will take it), so it is marked as focused: it sits under the light gray frost every popup
    /// selects with (`popupSelectionChip`), with a `tab` keycap in place of the arrow glyph. Where Tab stays the app's (a search box, a
    /// code editor) no slot is selected and every slot shows its Option chord: the strip then says
    /// plainly that Tab is not for it. A light chip and a nine-point arrow, as before, left the
    /// writer unsure, and a Tab that went to the app moved focus or sent the message.
    private func wordStrip(_ words: [String]) -> some View {
        // The gap between the strip's edge and a slot. The selected slot's corners are the strip's
        // less this gap, so the two curves run parallel (concentric), as nested rounded shapes do
        // in macOS's own controls; one radius for both made the inner corner look pinched.
        let inset = size.space(2)
        let outerRadius = size.space(PopupTheme.cornerRadius)
        return HStack(spacing: size.space(2)) {
            ForEach(words.indices, id: \.self) { index in
                WordStripSlotView(
                    text: words[index],
                    keyHint: index == model.selectedIndex ? "" : "\u{2325}\(index + 1)",
                    isSelected: index == model.selectedIndex,
                    cornerRadius: max(outerRadius - inset, 2),
                    size: size
                )
                .contentShape(Rectangle())
                .onTapGesture { onSelect(index) }
                // A menu, not a key: the strip never takes focus, and a key for this would be
                // one more chord to learn and one a stray press could set off.
                .contextMenu { wordMenu(for: words[index]) }
            }
        }
        .padding(inset)
    }

    @ViewBuilder
    private func wordMenu(for word: String) -> some View {
        if let onWordMenu {
            Button("Don\u{2019}t Suggest \u{201C}\(word)\u{201D}") { onWordMenu(word, .neverSuggest) }
            Button("Always Suggest \u{201C}\(word)\u{201D}") { onWordMenu(word, .alwaysSuggest) }
            Divider()
        }
        feedbackMenuItem
    }

    @ViewBuilder
    private var feedbackMenuItem: some View {
        if let onFeedback {
            Button("Give Feedback\u{2026}") { onFeedback(model.wordsOnScreen) }
        }
    }

    /// One pass over a sentence's unsure words: the sentence on top with the word under review marked,
    /// and its options below as a bar. The counter tells the writer how many decisions are left.
    private func reviewCard(_ review: SentenceReviewPresentation) -> some View {
        VStack(alignment: .leading, spacing: size.space(6)) {
            review.pieces.reduce(Text("")) { text, piece in
                let word = Text(piece.text)
                switch piece.role {
                case .plain:
                    return text + word.foregroundColor(PopupTheme.secondaryText)
                case .pending:
                    return text + word.foregroundColor(PopupTheme.reviewText).underline(true, pattern: .dot, color: .red)
                case .current:
                    return text + word.foregroundColor(PopupTheme.reviewText).bold().underline(true, color: PopupTheme.reviewText)
                }
            }
            .font(.system(size: size.text(13)))
            .lineLimit(3)
            // The width a sentence may take scales with its font, not with the padding, so the
            // three lines hold about as many words at every size.
            .frame(maxWidth: size.text(420), alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .popupTextHalo()
            HStack(spacing: size.space(6)) {
                bar(
                    rows: review.options.map { CandidateListViewModel.Row(text: $0, confidence: nil) },
                    isContextRefined: false
                )
                if review.total > 1 {
                    Text("\(review.position)/\(review.total)")
                        .font(.system(size: size.text(10), weight: .semibold).monospacedDigit())
                        .foregroundStyle(PopupTheme.secondaryText)
                        .popupTextHalo()
                }
            }
        }
        .padding(.horizontal, size.space(8))
        .padding(.vertical, size.space(7))
    }

    /// The corrected sentence with changed words in green, so the writer sees exactly what Tab will
    /// change before pressing it. Clicking anywhere on the card applies it too.
    private func sentenceFix(_ segments: [SentenceFixSegment]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: size.space(8)) {
            segments.reduce(Text("")) { text, segment in
                let word = Text(segment.text)
                let styled: Text
                if segment.isSuggestion {
                    // Review, not a sure fix: amber with a dotted underline, the squiggle idiom.
                    styled = word.foregroundColor(PopupTheme.reviewText).bold().underline(true, pattern: .dot, color: .red)
                } else if segment.isChanged {
                    styled = word.foregroundColor(PopupTheme.changedText).bold()
                } else {
                    styled = word.foregroundColor(PopupTheme.secondaryText)
                }
                return text + styled + Text(" ")
            }
            .font(.system(size: size.text(13)))
            .lineLimit(3)
            .frame(maxWidth: size.text(420), alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            if !model.acceptKeyLabel.isEmpty {
                Text(model.acceptKeyLabel)
                    .font(.system(size: size.text(10), weight: .semibold))
                    .foregroundStyle(PopupTheme.primaryText)
                    .padding(.horizontal, size.space(5))
                    .padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: size.space(4)).stroke(PopupTheme.hairline))
            }
        }
        .popupTextHalo()
        .padding(.horizontal, size.space(10))
        .padding(.vertical, size.space(7))
        .contentShape(Rectangle())
        .onTapGesture { onSelect(0) }
    }

    private func flash(typo: String, correction: String) -> some View {
        HStack(spacing: size.space(6)) {
            Text(typo)
                .strikethrough(true, color: PopupTheme.secondaryText)
                .foregroundStyle(PopupTheme.secondaryText)
            Image(systemName: "arrow.right")
                .font(.system(size: size.text(10), weight: .semibold))
                .foregroundStyle(PopupTheme.secondaryText)
            Text(correction)
                .foregroundStyle(PopupTheme.changedText)
        }
        .font(.system(size: size.text(13), weight: .medium))
        .popupTextHalo()
        .padding(.horizontal, size.space(10))
        .padding(.vertical, size.space(6))
    }
}

private struct CandidateBarSlotView: View {
    let text: String
    let isTyped: Bool
    let isSelected: Bool
    let acceptKeyLabel: String
    /// The Option+number that picks this slot, shown on slots Tab does not take (as on the word strip).
    let optionHint: String
    let size: PanelSize
    @Environment(\.popupGlass) private var glass

    var body: some View {
        HStack(spacing: size.space(5)) {
            Text(text)
                .font(.system(size: size.text(14), weight: isSelected || glass.boldsPrimaryText ? .semibold : .regular))
                .foregroundStyle(isSelected ? PopupTheme.keyText : isTyped ? PopupTheme.secondaryText : PopupTheme.primaryText)
                .lineLimit(1)
            if isSelected {
                Text(acceptKeyLabel)
                    .font(.system(size: size.text(9), weight: .semibold))
                    .foregroundStyle(PopupTheme.keySecondaryText)
                    .padding(.horizontal, size.space(4))
                    .padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: size.space(3)).stroke(PopupTheme.keyHairline))
            } else {
                Text(optionHint)
                    .font(.system(size: size.text(9), weight: .medium))
                    .foregroundStyle(PopupTheme.secondaryText)
            }
        }
        .popupTextHalo(onKey: isSelected)
        .padding(.horizontal, size.space(12))
        .padding(.vertical, size.space(5))
        .frame(minWidth: size.space(64))
        .popupSelectionChip(isSelected, cornerRadius: size.space(7))
    }
}

private struct WordStripSlotView: View {
    let text: String
    let keyHint: String
    let isSelected: Bool
    /// Concentric with the strip's corners (see `wordStrip`).
    let cornerRadius: CGFloat
    let size: PanelSize
    /// The glass of the chrome this slot sits in, set by `PopupHUDChrome`. `@Environment` reads a
    /// value handed down the view tree, so the slot does not read the setting a second time. On
    /// Clear glass every word is semibold, not only the selected one (`PanelGlass.boldsPrimaryText`).
    @Environment(\.popupGlass) private var glass

    var body: some View {
        HStack(spacing: size.space(4)) {
            Text(text)
                .font(.system(size: size.text(13), weight: isSelected || glass.boldsPrimaryText ? .semibold : .regular))
                // Label-colored, so it follows the surface (white on the strip's smoked glass). The
                // words Tab does not type are a step quieter, so the frosted one leads the eye.
                .foregroundStyle(Color.primary.opacity(isSelected ? 1 : 0.8))
                .lineLimit(1)
            if isSelected {
                FrostKeycap(size: size)
            } else if !keyHint.isEmpty {
                Text(keyHint)
                    .font(.system(size: size.text(9), weight: .medium))
                    .foregroundStyle(PopupTheme.secondaryText)
            }
        }
        // A slot keeps its natural width: the word is never shortened and a chord never wraps to
        // make room for the keycap. The panel takes its size from this view, so it grows instead.
        .fixedSize()
        .popupTextHalo()
        .padding(.horizontal, size.space(8))
        .padding(.vertical, size.space(3))
        // In the tree whether or not it shows, so selecting a slot does not change the tree's shape.
        .popupSelectionChip(isSelected, cornerRadius: cornerRadius)
    }
}

/// The `tab` key on the word Tab types: a word, not the arrow glyph, which was small enough to
/// miss. Gray frost with a faint rim, like the patch it sits on, so the two read as one mark.
private struct FrostKeycap: View {
    let size: PanelSize

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size.space(4), style: .continuous)
        Text("tab")
            .font(.system(size: size.text(10), weight: .semibold, design: .rounded))
            .foregroundStyle(Color.primary.opacity(0.9))
            .padding(.horizontal, size.space(4))
            .padding(.vertical, size.space(1))
            .background(shape.fill(Color.white.opacity(0.16)))
            .overlay(shape.strokeBorder(Color.white.opacity(0.24), lineWidth: 0.5))
            .fixedSize()
    }
}

private struct CandidateRowView: View {
    let row: CandidateListViewModel.Row
    let isSelected: Bool
    let acceptKeyLabel: String
    let size: PanelSize
    @Environment(\.popupGlass) private var glass

    var body: some View {
        HStack(spacing: size.space(8)) {
            Text(row.text)
                .font(.system(size: size.text(14), weight: isSelected || glass.boldsPrimaryText ? .semibold : .regular))
                .foregroundStyle(isSelected ? PopupTheme.keyText : PopupTheme.primaryText)
                .lineLimit(1)
            Spacer(minLength: size.space(12))
            if let confidence = row.confidence {
                ConfidenceDots(confidence: confidence, isOnKey: isSelected, size: size)
            }
            Text(acceptKeyLabel)
                .font(.system(size: size.text(10), weight: .semibold))
                .foregroundStyle(PopupTheme.keySecondaryText)
                .padding(.horizontal, size.space(5))
                .padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: size.space(4)).stroke(PopupTheme.keyHairline))
                .opacity(isSelected ? 1 : 0)
        }
        .popupTextHalo(onKey: isSelected)
        .padding(.horizontal, size.space(8))
        .padding(.vertical, size.space(5))
        .popupSelectionChip(isSelected, cornerRadius: size.space(6))
    }
}

/// Three dots filled by confidence, so the writer can tell a near-certain fix from a guess at a glance.
private struct ConfidenceDots: View {
    let confidence: Double
    /// On the bright selection key the dots take the key's dark tones instead of the label color.
    let isOnKey: Bool
    let size: PanelSize

    var body: some View {
        let filled = confidence >= 0.85 ? 3 : confidence >= 0.55 ? 2 : 1
        HStack(spacing: size.space(2)) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(index < filled
                        ? (isOnKey ? PopupTheme.keyText : PopupTheme.primaryText)
                        : (isOnKey ? PopupTheme.keyHairline : PopupTheme.hairline))
                    .frame(width: size.space(4), height: size.space(4))
            }
        }
        .accessibilityLabel("Confidence \(filled) of 3")
    }
}
