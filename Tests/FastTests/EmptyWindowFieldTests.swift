import AppKit
import SwiftUI
import Testing
@testable import Fast

/// With no tab in front the address field stands beside the column of
/// tabs, never over it: over it, the box covered the right end of every
/// row, where its close button is, and the tab could be picked but not
/// closed while the field was up. The box narrows to the room left
/// instead, and moves aside for the put-away column while it is out over
/// the page. A page in front keeps the field in the window's middle.
@MainActor
@Suite(.serialized)
struct EmptyWindowFieldTests {

    // MARK: the room, worked out

    /// The page's margins with the column docked on the left: none on its
    /// side, the backdrop's on the other.
    private let docked = EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 8)

    /// Where the box stands in a window this wide, given its insets.
    private func box(in width: CGFloat, _ room: (CGFloat, CGFloat)) -> ClosedRange<CGFloat> {
        let (lead, trail) = room
        let wide = Omnibox.width(in: width - lead - trail)
        let minX = lead + (width - lead - trail - wide) / 2
        return minX...(minX + wide)
    }

    @Test func aHalfScreenWindowKeepsTheBoxOffTheColumn() {
        // Speck's window: 898 points, the column at its default width.
        let room = ContentView.emptyWindowFieldRoom(in: 898, side: Metrics.side, far: 0, margins: docked,
                                                    chatRoom: 0, chatLeads: false)
        let at = box(in: 898, room)
        #expect(at.lowerBound >= Metrics.side + Omnibox.margin, "the box starts past the column's rows")
        #expect(at.upperBound <= 898 - docked.trailing - Omnibox.margin)
    }

    @Test func aNarrowWindowNarrowsTheBoxRatherThanCoveringTheColumn() {
        // The narrowest window: the page beside the column is narrower
        // than the compact box. It used to slide back over the column.
        let width = Browser.narrowestWindow
        let room = ContentView.emptyWindowFieldRoom(in: width, side: Metrics.side, far: 0, margins: docked,
                                                    chatRoom: 0, chatLeads: false)
        let at = box(in: width, room)
        #expect(room.0 >= Metrics.side, "the column is never under the box")
        #expect(at.lowerBound >= Metrics.side + Omnibox.margin)
        #expect(at.upperBound - at.lowerBound < Omnibox.compactWidth, "the box narrows to the page's room")
        #expect(at.upperBound - at.lowerBound >= Omnibox.least)
    }

    @Test(arguments: [false, true])
    func theChatAndTheColumnBothStayClear(chatLeads: Bool) {
        // The column on the side the chat isn't, as Yab lays them out.
        let chat: CGFloat = 336
        let margins = EdgeInsets(top: 8, leading: chatLeads ? 8 : 0, bottom: 8, trailing: chatLeads ? 0 : 8)
        let room = ContentView.emptyWindowFieldRoom(in: 898, side: chatLeads ? 0 : Metrics.side,
                                                    far: chatLeads ? Metrics.side : 0, margins: margins,
                                                    chatRoom: chat, chatLeads: chatLeads)
        let at = box(in: 898, room)
        if chatLeads {
            #expect(at.lowerBound >= margins.leading + chat + Omnibox.margin, "the box clears the chat")
            #expect(at.upperBound <= 898 - Metrics.side - Omnibox.margin, "the box clears the column")
        } else {
            #expect(at.lowerBound >= Metrics.side + Omnibox.margin, "the box clears the column")
            #expect(at.upperBound <= 898 - margins.trailing - chat - Omnibox.margin, "the box clears the chat")
        }
        #expect(at.upperBound - at.lowerBound >= Omnibox.least)
    }

    @Test func onlyAWindowTooNarrowForTheLeastBoxGivesRoomBackChatFirst() {
        // The widest column and the chat in the narrowest window: no room
        // left at all. The chat gives way first, then the column, and only
        // as much as the least box needs.
        let width = Browser.narrowestWindow
        let room = ContentView.emptyWindowFieldRoom(in: width, side: Metrics.sideMax, far: 0, margins: docked,
                                                    chatRoom: 336, chatLeads: false)
        let at = box(in: width, room)
        #expect(room.1 == docked.trailing, "the chat gave all its room")
        #expect(abs((at.upperBound - at.lowerBound) - Omnibox.least) < 0.5, "the least box, no more")
        #expect(room.0 > 0 && room.0 < Metrics.sideMax, "the column gave only the rest")
        #expect(room.0 >= 0 && room.1 >= 0)
    }

    @Test func thePutAwayColumnCountsOnlyWhileItIsOut() {
        #expect(ContentView.columnRoom(sidebar: false, shown: 0, peeking: true, width: Metrics.side) == 0,
                "tabs across the top: no column")
        #expect(ContentView.columnRoom(sidebar: true, shown: Metrics.side, peeking: false, width: Metrics.side) == Metrics.side)
        #expect(ContentView.columnRoom(sidebar: true, shown: 0, peeking: false, width: Metrics.side) == 0,
                "put away: the whole window is the field's")
        #expect(ContentView.columnRoom(sidebar: true, shown: 0, peeking: true, width: Metrics.side)
                == Metrics.floatInset + Metrics.side, "out over the page: the card's width")
        // Put away, the field stands in the window's middle as before.
        let margins = EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8)
        let room = ContentView.emptyWindowFieldRoom(in: 898, side: 0, far: 0, margins: margins,
                                                    chatRoom: 0, chatLeads: false)
        let at = box(in: 898, room)
        #expect(abs((at.lowerBound + at.upperBound) / 2 - 449) < 0.5)
    }

    // MARK: the box's foot

    /// The box's foot in a card this wide, as the plain field has it with
    /// an address typed: About and Invite a Friend at its left (or a
    /// place's name and what is chosen in it), what Return does and
    /// Actions at its right. Its width as laid out, which runs past the
    /// card's when its parts can't shrink to it, and its right pill's, as
    /// the pill says it while answering (Query.footPill).
    private func foot(in card: CGFloat, place: FieldPlace? = nil,
                      detail: String? = nil) async throws -> (width: CGFloat, pill: CGFloat) {
        try #require(Store.testing && Store.unitTests && Store.settings !== UserDefaults.standard)
        _ = NSApplication.shared
        let browser = Browser(windowID: UUID())
        let query = browser.query
        query.answering = true
        let foot = FieldFoot(browser: browser, query: query, place: place, menu: place == nil,
                             detail: detail, primary: "Open in New Tab", featured: [], more: true)
        let host = NSHostingView(rootView: foot.frame(width: card))
        let window = NSWindow(contentRect: NSRect(x: -8000, y: -8000, width: card, height: FieldFoot.room),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer {
            window.contentView = nil
            window.close()
            browser.letGo()
            browser.dozing?.invalidate(); browser.stuck.timer?.invalidate(); browser.pressure?.cancel()
            if let id = browser.windowID {
                try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString).json"))
            }
        }
        let width = NSHostingController(rootView: foot)
            .sizeThatFits(in: CGSize(width: card, height: FieldFoot.room)).width
        for _ in 0..<100 where query.footPill == 0 {
            window.layoutIfNeeded()
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        return (width, try #require(query.footPill > 0 ? query.footPill : nil, "the pill was never laid out"))
    }

    /// Beside the column and the chat the box narrows to the least, and
    /// its foot with it: About, Invite a Friend, Open in New Tab and
    /// Actions in words, none of which shrinks, ran past the card's edge.
    @Test func theFootFitsTheLeastBox() async throws {
        let least = try await foot(in: Omnibox.least)
        #expect(least.width <= Omnibox.least + 0.5, "the foot stays inside the card: \(least.width) in \(Omnibox.least)")
    }

    /// The foot says less only where the card is too narrow for its
    /// words: in the box at its own width they are all there.
    @Test func theFootsWordsComeBackWithRoom() async throws {
        let least = try await foot(in: Omnibox.least)
        let full = try await foot(in: Metrics.fieldWidth)
        #expect(full.width <= Metrics.fieldWidth + 0.5)
        #expect(full.pill > least.pill, "the pill says Open in New Tab and Actions in words with room: \(full.pill) and \(least.pill)")
    }

    /// What is chosen in a place is cut short to fit, as before (#173): a
    /// long one never costs the pill its words in the box at its width.
    @Test func aLongChoiceInAPlaceKeepsThePillsWords() async throws {
        let short = try await foot(in: Metrics.fieldWidth, place: .clipboard, detail: "A line")
        let long = try await foot(in: Metrics.fieldWidth, place: .clipboard,
                                  detail: String(repeating: "A sentence-long choice, cut short to fit. ", count: 6))
        #expect(long.width <= Metrics.fieldWidth + 0.5)
        #expect(abs(long.pill - short.pill) < 0.5, "the pill keeps its words: \(long.pill) and \(short.pill)")
    }

    // MARK: the real window

    /// The real window body off screen, as ChatEmptyWindowTests lays it
    /// out, with the column down the side at its default width.
    @MainActor
    private final class Fixture {
        let id = UUID()
        let browser: Browser
        let window: NSWindow
        let host: NSHostingView<ContentView>
        private let held: (Bool, Bool, CGFloat, Flank)

        init(width: CGFloat = 898, flank: Flank = .left, shut: Bool = false) throws {
            try #require(Store.testing && Store.unitTests && Store.settings !== UserDefaults.standard)
            _ = NSApplication.shared
            browser = Browser(windowID: id)
            let prefs = browser.prefs
            held = (prefs.sidebar, prefs.sideShut, prefs.sideWidth, prefs.sideFlank)
            prefs.sidebar = true
            prefs.sideShut = shut
            prefs.sideWidth = Metrics.side
            prefs.sideFlank = flank
            host = NSHostingView(rootView: ContentView(browser: browser))
            window = NSWindow(contentRect: NSRect(x: -8000, y: -8000, width: width, height: 700),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            BrowserWindows.shared.register(window, for: browser)
            window.contentView = host
            // The chat has a room of its own beside the field (#1008);
            // these tests are about the column's.
            browser.chatOpen = false
        }

        /// The box as drawn: the zone behind it that keeps a click on it
        /// from putting it away (Omnibox, ClickZone).
        func box() -> CGRect? {
            window.layoutIfNeeded()
            host.layoutSubtreeIfNeeded()
            // Other parts of the window keep a click from putting the field
            // away too (ClickZone): the page under it, bigger than any box,
            // and smaller ones. The box is the biggest no bigger than its card.
            let most = CGSize(width: Metrics.fieldWidth, height: Omnibox.fieldHeight + Omnibox.bodyHeight)
            return browser.fieldAway.zones.allObjects
                .filter { $0.window === window }
                .map { $0.convert($0.bounds, to: host) }
                .filter { $0.width <= most.width + 0.5 && $0.height <= most.height + 0.5 }
                .max { $0.width * $0.height < $1.width * $1.height }
        }

        /// The box once it stands where `done` says, or the last place it
        /// stood after three seconds.
        func box(until done: (CGRect) -> Bool) async throws -> CGRect {
            var last: CGRect?
            for _ in 0..<300 {
                if let rect = box() {
                    last = rect
                    if done(rect) { return rect }
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            return try #require(last, "the field's box was never laid out")
        }

        var width: CGFloat { host.bounds.width }

        func close() {
            let prefs = browser.prefs
            prefs.sidebar = held.0
            prefs.sideShut = held.1
            prefs.sideWidth = held.2
            prefs.sideFlank = held.3
            window.contentView = nil
            window.close()
            BrowserWindows.shared.forgetForTests(browser)
            browser.letGo()
            browser.dozing?.invalidate(); browser.stuck.timer?.invalidate(); browser.pressure?.cancel()
            browser.dropSpare()
            for suffix in Set([""] + browser.spaces.map({ "-" + $0.id.uuidString })) {
                try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString)\(suffix).json"))
            }
            try? FileManager.default.removeItem(at: Store.file("spaces-window-\(id.uuidString).json"))
        }
    }

    @Test(arguments: [Flank.left, .right])
    func theBoxStandsBesideTheDockedColumnWithNoTabInFront(flank: Flank) async throws {
        let fixture = try Fixture(flank: flank)
        defer { fixture.close() }
        let browser = fixture.browser
        try #require(browser.active == nil && browser.fieldShowing && browser.sideShown == Metrics.side)
        let column = browser.sideShown
        let clear: (CGRect) -> Bool = { rect in
            flank == .left ? rect.minX >= column + Omnibox.margin - 0.5
                           : rect.maxX <= fixture.width - column - Omnibox.margin + 0.5
        }
        let rect = try await fixture.box(until: clear)
        #expect(clear(rect), "the column's rows, close buttons and all, stay out from under the box: \(rect) in \(fixture.width)")
        #expect(rect.minX >= 0 && rect.maxX <= fixture.width + 0.5)
    }

    @Test func theBoxMovesAsideForThePutAwayColumnWhileItIsOut() async throws {
        let fixture = try Fixture(shut: true)
        defer { fixture.close() }
        let browser = fixture.browser
        try #require(browser.active == nil && browser.fieldShowing && browser.sideShown == 0)
        let middle: (CGRect) -> Bool = { abs($0.midX - fixture.width / 2) < 1 }

        // Put away: the whole window is the field's.
        let away = try await fixture.box(until: middle)
        #expect(middle(away), "put away, the box stands in the window's middle: \(away)")

        // Brought out over the page: the box moves aside for the card.
        let card = Metrics.floatInset + browser.prefs.sideWidth
        let clear: (CGRect) -> Bool = { $0.minX >= card + Omnibox.margin - 0.5 }
        browser.sidePeek = true
        let out = try await fixture.box(until: clear)
        #expect(clear(out), "the card out over the page stays out from under the box: \(out)")

        // Gone again: back to the middle.
        browser.sidePeek = false
        let back = try await fixture.box(until: middle)
        #expect(middle(back), "the card gone, the box is back in the window's middle: \(back)")
    }

    /// The field hears of the card from the column's view once it has slid,
    /// a turn after the change and never inside it: read inside it, it got
    /// the card's state from before, and stood beside a card already gone
    /// and over one come out. Docked from out over the page, the card no
    /// longer counts.
    @Test func theFieldHearsOfTheCardFromTheColumnOnceItHasSlid() async throws {
        let fixture = try Fixture(shut: true)
        defer { fixture.close() }
        let browser = fixture.browser
        let middle: (CGRect) -> Bool = { abs($0.midX - fixture.width / 2) < 1 }
        _ = try await fixture.box(until: middle)
        let column = try #require(browser.column, "the column's view is in the window")
        func turn() async {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { done.resume() }
            }
        }
        for round in 1...4 {
            for out in [true, false] {
                Brim.bring(browser, out: out)
                #expect(column.cardOut == out, "round \(round): the column slid in the change")
                #expect(browser.fieldPeek.out == !out, "round \(round): the field is told after the change, not in it")
                await turn()
                #expect(browser.fieldPeek.out == out, "round \(round): the field is told on the next turn")
            }
        }
        Brim.bring(browser, out: true)
        await turn()
        try #require(browser.fieldPeek.out)
        browser.prefs.sideShut = false
        browser.sidePeek = false
        fixture.host.layoutSubtreeIfNeeded()
        let side = browser.sideShown
        let docked = try await fixture.box(until: { $0.minX >= side + Omnibox.margin - 0.5 && !browser.fieldPeek.out })
        #expect(!browser.fieldPeek.out, "docked, the column is no card")
        #expect(docked.minX >= side + Omnibox.margin - 0.5, "the box stands beside the docked column: \(docked)")
    }

    @Test func aPageInFrontKeepsTheBoxInTheWindowsMiddle() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let browser = fixture.browser
        let tab = browser.open(URL(string: "about:blank#empty-window-field")!, foreground: true)
        defer { browser.close(tab) }
        browser.openFresh()
        try #require(browser.active != nil && browser.fieldShowing)
        let middle: (CGRect) -> Bool = { abs($0.midX - fixture.width / 2) < 1 }
        let rect = try await fixture.box(until: middle)
        #expect(middle(rect), "⌘T over a page: the box stands in the window's middle, as a launcher does: \(rect)")
        #expect(rect.width <= Omnibox.width(in: fixture.width) + 1, "the whole window's width to fit in")
    }
}
