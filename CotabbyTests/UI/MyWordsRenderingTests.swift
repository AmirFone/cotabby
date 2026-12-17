import SwiftUI
import XCTest
@testable import Cotabby

/// Renders the My Words offer and its Settings section to PNG files, to look at them: both are
/// kept out of screen captures by design (`ScreenSharePrivacy`), so a screenshot cannot show them.
/// Runs only when `TEST_RUNNER_COTABBY_RENDER_DIR` names a folder to write into.
@MainActor
final class MyWordsRenderingTests: XCTestCase {
    func test_renderOfferAndSettingsSection() throws {
        guard let path = ProcessInfo.processInfo.environment["COTABBY_RENDER_DIR"] else {
            throw XCTSkip("set TEST_RUNNER_COTABBY_RENDER_DIR to render")
        }
        let folder = URL(fileURLWithPath: path)
        // #given an offer for a word a list of three words and two that are never suggested
        let offerModel = MyWordsOfferViewModel()
        offerModel.word = "necessary"
        let suiteName = "cotabby.test.render.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        let words = MyWords(defaults: defaults)
        ["necessary", "rhythm", "Kubernetes"].forEach(words.add)
        ["teh", "walkman"].forEach(words.neverSuggest)

        // #when each is drawn, in both appearances
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            try render(MyWordsOfferView(model: offerModel, onAdd: {}, onDecline: {}).padding(20),
                       appearance: appearance, to: folder.appendingPathComponent("offer-\(name).png"))
            try render(Form { MyWordsSection(myWords: words) }.formStyle(.grouped).frame(width: 520, height: 520),
                       appearance: appearance, to: folder.appendingPathComponent("section-\(name).png"))
        }

        // The word strip, with Tab on the first word and with Tab left to the app.
        for (name, selected) in [("strip-tab", 0), ("strip-notab", -1)] {
            let strip = CandidateListViewModel()
            strip.content = .words(["need", "needed", "needs", "never", "next"])
            strip.selectedIndex = selected
            // The strip is always drawn dark (`CandidateListPanelController.wordStripAppearance`);
            // what changes is the page under it.
            for (page, color) in [("on-white-page", NSColor.white), ("on-dark-page", NSColor(white: 0.12, alpha: 1))] {
                // A page of text under the strip, so the picture shows how much of it comes through.
                let ink = page == "on-white-page" ? Color.black : Color.white
                let pageText = Text(String(repeating: "The quarterly report is ready for review and the notes are attached. ", count: 3))
                    .font(.system(size: 13)).foregroundStyle(ink).frame(width: 640, alignment: .leading)
                try render(ZStack {
                    pageText
                    CandidateListView(model: strip, onSelect: { _ in })
                }.padding(20), appearance: .darkAqua, page: color, to: folder.appendingPathComponent("\(name)-\(page).png"))
            }
        }

        // The spelling bar and a list of choices, which must match the strip.
        let bar = CandidateListViewModel()
        bar.content = .bar(rows: [
            .init(text: "recieve", confidence: nil), .init(text: "receive", confidence: 0.92), .init(text: "relieve", confidence: 0.2)
        ], isContextRefined: true)
        bar.selectedIndex = 1
        let choices = CandidateListViewModel()
        choices.content = .choices(
            header: "Did you mean", rows: [.init(text: "their", confidence: 0.7), .init(text: "there", confidence: 0.3)]
        )
        choices.selectedIndex = 0
        for (name, model) in [("bar", bar), ("choices", choices)] {
            let pageText = Text(String(repeating: "The quarterly report is ready for review and the notes are attached. ", count: 3))
                .font(.system(size: 13)).frame(width: 640, alignment: .leading)
            try render(ZStack { pageText; CandidateListView(model: model, onSelect: { _ in }) }.padding(20),
                       appearance: .aqua, page: .white, to: folder.appendingPathComponent("\(name)-on-white-page.png"))
        }

        // Each popup alone on a transparent page, to lay over pictures of real pages.
        let alone = CandidateListViewModel()
        alone.content = .words(["need", "needed", "needs", "never", "next"])
        alone.selectedIndex = 0
        // The blur is the window server's and cannot be drawn here, so it is left out; drawn over a
        // white and a black page, the two pictures give each pixel's color and opacity.
        for (page, color) in [("white", NSColor.white), ("black", NSColor.black)] {
            try render(CandidateListView(model: alone, onSelect: { _ in }), appearance: .darkAqua, page: color,
                       withoutBlur: true, to: folder.appendingPathComponent("strip-alone-\(page).png"))
            try render(CandidateListView(model: bar, onSelect: { _ in }), appearance: .darkAqua, page: color,
                       withoutBlur: true, to: folder.appendingPathComponent("bar-alone-\(page).png"))
        }

        // #then the files exist to be looked at
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("offer-light.png").path))
    }

    private func render(
        _ view: some View, appearance: NSAppearance.Name, page: NSColor? = nil, withoutBlur: Bool = false, to url: URL
    ) throws {
        let host = NSHostingView(rootView: view)
        host.appearance = NSAppearance(named: appearance)
        host.frame = CGRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.backgroundColor = page ?? (appearance == .darkAqua ? .black : .white)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        if withoutBlur { hideBlur(in: host) }
        host.display()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
    }

    private func hideBlur(in view: NSView) {
        if view is NSVisualEffectView { view.isHidden = true }
        view.subviews.forEach(hideBlur)
    }
}
