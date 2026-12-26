import AppKit
import Foundation
import MailCore
import Network
import Testing
import WebKit
import YabStore
@testable import Fast

// What reaches a site hidden from AI (HiddenSites) without naming it: a
// redirect, a tab that went on, and what Yab wrote down of it before. The
// server is a local one with two names, 127.0.0.1 and localhost; localhost
// is the hidden site.
@MainActor @Suite(.serialized)
struct HiddenSitesReachTests {
    typealias World = HiddenSitesTests.World
    static let site = HiddenSitesTests.site
    static let page = HiddenSitesTests.page
    static let open = HiddenSitesTests.open
    /// On the hidden pages alone: an answer holding it leaked.
    static let secret = "SECRETFIXTURE"

    static func text(_ got: [String: Any]) -> String { "\(got)" }
    static func leaks(_ got: [String: Any]) -> Bool { text(got).contains(secret) || text(got).contains("hidden-fixture") }

    // MARK: - reading with no tab

    @Test func aReadIsStoppedAtARedirectOntoTheSite() async throws {
        let server = try Origin(); defer { server.stop() }
        let w = World(); defer { w.dispose() }
        await HiddenSitesTests.hiding(["localhost"]) {
            let got = await w.ask(["do": "agent-read", "url": server.url("/go")])
            #expect(got["error"] as? String == HiddenFromAI.siteRefusal, "\(got)")
            let plain = await w.ask(["do": "agent-read", "url": server.url("/open")])
            #expect(Self.text(plain).contains("open page"), "\(plain)")
            #expect(!server.asked.contains("localhost/secret"), "\(server.asked)")
        }
    }

    // MARK: - watch_page

    static let miss = "return null;"
    static let never = "return { value: 'seen', holds: false };"

    @Test func aWatchIsStoppedAtARedirectOntoTheSite() async throws {
        let server = try Origin(); defer { server.stop() }
        let w = World(); defer { w.dispose() }
        await HiddenSitesTests.hiding(["localhost"]) {
            for check in [Self.miss, "return { value: text, holds: true };"] {
                let got = await w.ask(["do": "agent-watch-page", "url": server.url("/go"), "until": "never", "check": check])
                #expect(got["error"] as? String == HiddenFromAI.siteRefusal, "\(got)")
                #expect(!Self.leaks(got), "\(got)")
            }
            #expect(!server.asked.contains("localhost/secret"), "\(server.asked)")
        }
    }

    /// Set while the site could be read, hidden since: by its id alone it
    /// reads nothing, and no list or stop names it.
    @Test func aWatchFromBeforeTheSiteWasHiddenSaysNothing() async throws {
        let server = try Origin(); defer { server.stop() }
        let w = World(); defer { w.dispose() }
        let made = await w.ask(["do": "agent-watch-page", "url": server.hidden("/secret"), "name": Self.secret, "until": "never", "check": Self.never])
        let id = try #require(made["watch"] as? String, "\(made)")
        defer { PageWatches.shared.stop(id) }
        await HiddenSitesTests.hiding(["localhost"]) {
            await self.watchIsSilent(id, w, refusal: HiddenFromAI.siteRefusal)
        }
        #expect(PageWatches.shared.all.contains { $0.id == id && $0.active }, "an agent stopped a watch it isn't told of")
    }

    /// The same for one that reads with the sign-ins of a space hidden since.
    @Test func aWatchFromBeforeItsSpaceWasHiddenSaysNothing() async throws {
        let server = try Origin(); defer { server.stop() }
        let w = World(); defer { w.dispose() }
        let made = await w.ask(["do": "agent-watch-page", "url": server.hidden("/secret"), "name": Self.secret, "until": "never", "check": Self.never])
        let id = try #require(made["watch"] as? String, "\(made)")
        defer { PageWatches.shared.stop(id) }
        await Self.hidingSpace(w.browser.spaceID) {
            await self.watchIsSilent(id, w, refusal: HiddenFromAI.spaceRefusal)
        }
        #expect(PageWatches.shared.all.contains { $0.id == id && $0.active })
    }

    /// The tab it was set on may be anywhere by now.
    @Test func aWatchReadsNoTabThatIsHidden() async {
        let w = World(); defer { w.dispose() }
        let away = w.agentTab(at: Self.page), there = w.agentTab(at: Self.open)
        let watch = PageWatch(id: "fixture", url: Self.open.absoluteString, name: "Fixture", until: "never", check: Self.never, tab: away.id,
                              every: 15, started: Date(), expires: Date().addingTimeInterval(60))
        await HiddenSitesTests.hiding {
            #expect(PageWatches.open(watch, among: [away]) == nil)
            #expect(PageWatches.open(watch, among: [away, there]) === there)
        }
        await HiddenSitesTests.hiding([]) { #expect(PageWatches.open(watch, among: [away, there]) === away) }
    }

    /// The row and Stop Watching in the tab's menu are the person's: a watch
    /// that waits keeps both, and says it waits. No agent hears its words.
    @Test func aWatchThatWaitsIsStillYoursToSeeAndStop() async throws {
        let server = try Origin(); defer { server.stop() }
        let w = World(); defer { w.dispose() }
        let made = await w.ask(["do": "agent-watch-page", "url": server.url("/open"), "until": "under $9", "check": Self.never])
        let id = try #require(made["watch"] as? String, "\(made)")
        defer { PageWatches.shared.stop(id) }
        let row = Tab(); row.restore(url: try #require(URL(string: server.url("/open"))), title: "Watched")
        w.browser.lay(w.browser.tabs + [row])
        func said(_ short: Bool = false) -> String? { PageWatches.shared.watch(for: row).flatMap { PageWatchCheck.words($0, now: Date(), short: short, paused: $0.hiddenFromAI != nil)?.text } }
        let asked = ["do": "agent-watch-pages", "id": Bench.short(row)]
        #expect(said() == "Watching: under $9" && said(true) == "Watching")
        #expect(await w.ask(asked)["words"] as? String == "Watching: under $9")
        // The page itself is in a space AI may read; the watch signs in as another.
        let away = UUID(), space = w.browser.spaceID
        w.browser.spaces = [Space(id: away, name: "Open", icon: "🏠", ownSignIns: false), w.browser.spaces[0]]
        row.homeSpace = away
        await Self.hidingSpace(space) {
            #expect(said() == "Paused: under $9" && said(true) == "Paused")
            let got = await w.ask(asked)
            #expect(got["words"] as? String == "", "\(got)")
        }
        await HiddenSitesTests.hiding(["127.0.0.1"]) {
            #expect(said() == "Paused: under $9")
            #expect(PageWatches.shared.watch(for: row).flatMap { PageWatches.shared.stop($0.id) }?.id == id)
            #expect(said() == nil)
        }
    }

    /// One kept without its space reads as the space on screen does.
    @Test func aWatchWithNoSpaceIsHiddenWithTheOneOnScreen() async {
        let watch = PageWatch(id: "fixture", url: Self.open.absoluteString, name: "Fixture", until: "never", check: Self.never,
                              every: 15, started: Date(), expires: Date().addingTimeInterval(60))
        #expect(watch.hiddenFromAI == nil)
        await Self.hidingSpace(Spaces.current) { #expect(watch.hiddenFromAI == .space) }
    }

    /// What a hit said is told in the shape it always was, and not once its
    /// space is hidden.
    @Test func whatAWatchSaidIsToldWithoutItsSpace() async throws {
        let server = try Origin(); defer { server.stop() }
        let w = World(); defer { w.dispose() }
        let soon = Date().addingTimeInterval(1).timeIntervalSince1970 * 1000
        let made = await w.ask(["do": "agent-watch-page", "url": server.url("/open"), "until": "later",
                                "check": "return { value: 'seen', holds: Date.now() > \(soon) };"])
        let id = try #require(made["watch"] as? String, "\(made)")
        defer { PageWatches.shared.stop(id) }
        try await Task.sleep(for: .milliseconds(1100))
        func told(_ got: [String: Any]) -> [String: String]? { (got["told"] as? [[String: String]])?.last { $0["watch"] == id } }
        let got = told(await w.ask(["do": "agent-watch-page-tick"]))
        #expect(got.map { Set($0.keys) } == ["watch", "title", "body", "url"], "\(String(describing: got))")
        await Self.hidingSpace(w.browser.spaceID) { #expect(told(await w.ask(["do": "agent-watch-pages"])) == nil) }
    }

    private func watchIsSilent(_ id: String, _ w: World, refusal: String) async {
        for check in [Self.miss, "return { value: text, holds: false };"] {
            let got = await w.ask(["do": "agent-watch-page", "watch": id, "check": check])
            #expect(got["error"] as? String == refusal, "\(got)")
            #expect(!Self.leaks(got), "\(got)")
        }
        for request in [["do": "agent-watch-page"], ["do": "agent-watch-pages"], ["do": "agent-watch-page", "stop": id],
                        ["do": "agent-watch-page", "stop": "all"]] {
            let got = await w.ask(request)
            #expect(!Self.leaks(got), "\(request): \(got)")
            #expect(!Self.text(got).contains("\"watch\": \"\(id)\""))
        }
    }

    static func hidingSpace<T>(_ id: UUID, _ work: () async throws -> T) async rethrows -> T {
        let before = AIUse.hiddenSpaces
        AIUse.hiddenSpaces = before.union([id.uuidString])
        defer { AIUse.hiddenSpaces = before }
        return try await work()
    }

    // MARK: - Files

    @Test func filesThatCameFromTheSiteAreNotFoundNorRead() async throws {
        let w = World(); defer { w.dispose() }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hidden-files-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func keep(_ name: String, from: String, page: URL?, source: URL?) throws -> Keep {
            let file = folder.appendingPathComponent(name)
            try Data("\(Self.secret) words of \(name)".utf8).write(to: file)
            return Keep(name: name, from: from, path: file.path, date: Date(), page: page, pageTitle: "Reach fixture", source: source)
        }
        let hidden = [
            try keep("reachfixture-page.txt", from: "cdn.example", page: Self.page, source: URL(string: "https://cdn.example/a")),
            try keep("reachfixture-source.txt", from: "cdn.example", page: Self.open, source: Self.page),
            try keep("reachfixture-from.txt", from: "files.hidden-fixture.example", page: nil, source: nil),
        ]
        let shown = try keep("reachfixture-open.txt", from: "open-fixture.example", page: Self.open, source: Self.open)
        let held = w.browser.loot.kept
        for one in hidden + [shown] { w.browser.loot.add(one) }
        let given = folder.appendingPathComponent("reachfixture-given.txt")
        try Data("given".utf8).write(to: given)
        FileShelf.shared.gave([given], to: "mail.hidden-fixture.example")
        defer {
            _ = w.browser.loot.forget(w.browser.loot.kept.filter { one in !held.contains { $0.id == one.id } })
            for one in FileShelf.shared.sentFiles where one.path == given.path { FileShelf.shared.forget(one) }
        }
        await HiddenSitesTests.hiding {
            let found = await w.ask(["do": "agent-files-search", "query": "reachfixture"])
            #expect(Self.text(found).contains("reachfixture-open.txt"), "\(found)")
            for one in hidden.map(\.name) + [given.lastPathComponent] { #expect(!Self.text(found).contains(one), "\(one): \(found)") }
            for path in hidden.map(\.path) + [given.path] {
                let read = await w.ask(["do": "agent-files-read", "path": path])
                #expect(read["error"] != nil, "\(read)")
                #expect(!Self.leaks(read), "\(read)")
            }
            let read = await w.ask(["do": "agent-files-read", "path": shown.path])
            #expect(read["error"] == nil, "\(read)")

            // What the field's model is offered: by name, and the newest
            // four when no name matches.
            for words in ["reachfixture", "zzzz"] {
                let files = await Candidates.gather(words, browser: w.browser, people: [], hosts: []).files.map(\.name)
                #expect(files.contains(shown.name), "\(words): \(files)")
                #expect(!files.contains { hidden.map(\.name).contains($0) }, "\(words): \(files)")
            }
        }
        // Off the list, all are found again.
        await HiddenSitesTests.hiding([]) {
            let found = await w.ask(["do": "agent-files-search", "query": "reachfixture"])
            for one in hidden.map(\.name) + [given.lastPathComponent] { #expect(Self.text(found).contains(one), "\(one): \(found)") }
        }
    }

    // MARK: - an agent's download

    /// A file an agent's click or address started, that comes from the site
    /// after all: let go, with nothing written and the reason in its place.
    @Test(arguments: ["redirect", "asked", "page"])
    func aDownloadThatEndsOnTheSiteIsLetGo(way: String) async throws {
        let w = World(); defer { w.dispose() }
        let own = w.agentTab(at: way == "page" ? Self.page : Self.open)
        let held = Agents.shared.browser
        Agents.shared.browser = w.browser
        defer { Agents.shared.browser = held }
        AgentFiles.shared.expecting[own.id] = (w.session.id, Date().addingTimeInterval(30))
        let file = Self.page.appendingPathComponent("statement.pdf")
        let download = Download(page: own.page, asked: way == "asked" ? file : Self.open, from: way == "page" ? Self.page : Self.open)
        await HiddenSitesTests.hiding {
            w.browser.keep(download)
            let answer = HTTPURLResponse(url: way == "redirect" ? file : Self.open, statusCode: 200, httpVersion: nil,
                                         headerFields: ["Content-Type": "application/pdf"])!
            var said = false, destination: URL?
            w.browser.download(download, decideDestinationUsing: answer, suggestedFilename: "statement.pdf") { said = true; destination = $0 }
            for _ in 0..<300 where !said { try? await Task.sleep(for: .milliseconds(10)) }
            #expect(said)
            #expect(destination == nil, "\(String(describing: destination))")
            let got = await w.ask(["do": "agent-downloads"])
            let files = got["files"] as? [[String: Any]] ?? []
            #expect(files.count == 1 && files.first?["failed"] as? String == HiddenFromAI.siteRefusal && files.first?["done"] as? Bool == true, "\(got)")
            #expect(!Self.text(got).contains("statement"), "\(got)")
            #expect(!w.browser.loot.kept.contains { $0.name.hasPrefix("statement") })
        }
        w.browser.discardUnfinishedDownloads()
        for fetch in w.browser.hoard.fetches { w.browser.hoard.dismiss(fetch) }
    }

    /// The same tab in the person's hands, the page handed to them: the file
    /// is theirs, and no agent hears of it.
    @Test func aDownloadYouStartInAnAgentsTabThereIsSaved() async throws {
        let w = World(); defer { w.dispose() }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hidden-own-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let own = w.agentTab(at: Self.page)
        own.handoff = "Sign in"
        let held = Agents.shared.browser, place = w.browser.prefs.downloads, asks = w.browser.prefs.asksWhereToSave
        Agents.shared.browser = w.browser
        w.browser.prefs.downloads = folder
        w.browser.prefs.asksWhereToSave = false
        defer { Agents.shared.browser = held; w.browser.prefs.downloads = place; w.browser.prefs.asksWhereToSave = asks }
        let download = Download(page: own.page, asked: Self.page.appendingPathComponent("statement.pdf"), from: Self.page)
        await HiddenSitesTests.hiding {
            w.browser.keep(download)
            let answer = HTTPURLResponse(url: Self.page, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/pdf"])!
            var said = false, destination: URL?
            w.browser.download(download, decideDestinationUsing: answer, suggestedFilename: "statement.pdf") { said = true; destination = $0 }
            for _ in 0..<300 where !said { try? await Task.sleep(for: .milliseconds(10)) }
            #expect(destination != nil && w.browser.hoard.fetches.map(\.name) == ["statement.pdf"])
            let got = await w.ask(["do": "agent-downloads"])
            #expect((got["files"] as? [Any])?.isEmpty == true, "\(got)")
        }
        w.browser.discardUnfinishedDownloads()
        for fetch in w.browser.hoard.fetches { w.browser.hoard.dismiss(fetch) }
    }

    /// A page saved whole keeps nothing of a frame of the site in it.
    @Test func aWebArchiveHoldsNothingOfTheSite() async throws {
        func resource(_ url: String, _ words: String) -> [String: Any] { ["WebResourceURL": url, "WebResourceData": Data(words.utf8), "WebResourceMIMEType": "text/html"] }
        let inner: [String: Any] = ["WebMainResource": resource("https://other.example/", "inner page"),
                                    "WebSubframeArchives": [["WebMainResource": resource(Self.page.absoluteString, Self.secret)]]]
        let page: [String: Any] = ["WebMainResource": resource(Self.open.absoluteString, "outer page"),
                                   "WebSubresources": [resource("https://cdn.hidden-fixture.example/a.png", Self.secret), resource("https://cdn.example/b.png", "picture")],
                                   "WebSubframeArchives": [["WebMainResource": resource(Self.page.absoluteString, Self.secret)], inner]]
        let archive = try PropertyListSerialization.data(fromPropertyList: page, format: .binary, options: 0)
        try await HiddenSitesTests.hiding {
            let told = try #require(PageSave.withoutHiddenSites(archive))
            let words = "\(try PropertyListSerialization.propertyList(from: told, format: nil))"
            #expect(told.range(of: Data(Self.secret.utf8)) == nil && !words.contains("hidden-fixture"), "\(words)")
            for kept in ["outer page", "inner page", "picture"] { #expect(told.range(of: Data(kept.utf8)) != nil, "\(kept)") }
            #expect(PageSave.withoutHiddenSites(Data("not one".utf8)) == nil)
        }
        await HiddenSitesTests.hiding([]) { #expect(PageSave.withoutHiddenSites(archive) == archive) }
    }

    // MARK: - its frame in another site's page

    /// Asked of the frame's own document, not by the address the page gave.
    @Test func nothingRunsInItsFrame() async throws {
        let server = try Origin(); defer { server.stop() }
        let tab = Tab(bench: true); defer { tab.close() }
        tab.go(to: try #require(URL(string: server.url("/framed"))))
        var frames: [PageFrame] = []
        for _ in 0..<200 where !(frames.count == 2 && frames.allSatisfy { $0.url?.path.count ?? 0 > 1 }) {
            try await Task.sleep(for: .milliseconds(50))
            frames = await withCheckedContinuation { done in tab.page.childFrames { done.resume(returning: $0) } }
        }
        let there = try #require(frames.first { $0.url?.host() == "localhost" }, "\(frames.map(\.url))"), other = try #require(frames.first { $0.url?.host() == "127.0.0.1" })
        func words(_ frame: PageFrame) async -> [String: Any] {
            await withCheckedContinuation { done in
                AgentPage.run(tab, "return { words: document.documentElement.innerText };", frame: frame) { done.resume(returning: (try? $0.get()) as? [String: Any] ?? [:]) }
            }
        }
        try await HiddenSitesTests.hiding(["localhost"]) {
            let got = await words(there)
            #expect(got["error"] as? String == HiddenFromAI.siteRefusal && !Self.leaks(got), "\(got)")
            #expect(Self.text(await words(other)).contains("open page"))
            #expect(await AgentPage.hides(there, in: tab))
            #expect(await !AgentPage.hides(other, in: tab))
            // No frame, no question; one that doesn't answer isn't given a file.
            #expect(await !AgentPage.hides(nil, in: tab))
            #expect(await AgentPage.hides(PageFrame(isMain: false, url: nil, token: NSObject()), in: tab))
        }
        await HiddenSitesTests.hiding([]) {
            #expect(Self.leaks(await words(there)))
            #expect(await !AgentPage.hides(PageFrame(isMain: false, url: nil, token: NSObject()), in: tab))
        }
    }

    /// A tab on a page of another site showing the site's frame at `path`,
    /// and that frame.
    private func framed(_ server: Origin, _ path: String) async throws -> (tab: Fast.Tab, frame: PageFrame) {
        let tab = Tab(bench: true)
        tab.go(to: try #require(URL(string: server.url(path))))
        for _ in 0..<200 {
            try await Task.sleep(for: .milliseconds(50))
            let frames = await withCheckedContinuation { done in tab.page.childFrames { done.resume(returning: $0) } }
            guard let frame = frames.first(where: { $0.url?.host() == "localhost" }),
                  let ready = try? await tab.page.call("return document.readyState === 'complete';", in: .agent, frame: frame) as? Bool, ready else { continue }
            return (tab, frame)
        }
        tab.close()
        throw URLError(.timedOut)
    }

    /// sign_in clicks the login field it finds, in another site's frame too.
    @Test func aHiddenSitesFrameHasNoSignInField() async throws {
        let server = try Origin(); defer { server.stop() }
        let (tab, _) = try await framed(server, "/framedlogin"); defer { tab.close() }
        await HiddenSitesTests.hiding(["localhost"]) {
            let field = await Bench.signInField(in: tab)
            #expect(field == nil, "\(String(describing: field))")
        }
        await HiddenSitesTests.hiding(["open-fixture.example"]) {
            #expect(await Bench.signInField(in: tab)?.frame?.url?.host() == "localhost")
        }
        await HiddenSitesTests.hiding([]) { #expect(await Bench.signInField(in: tab)?.frame != nil) }
    }

    /// autofill puts the person's address or card into the frames that ask
    /// for one: not this site's, for an agent. The person's own fill does.
    @Test func anAgentsAutofillPutsNothingInItsFrame() async throws {
        let server = try Origin(); defer { server.stop() }
        let (tab, frame) = try await framed(server, "/framedlogin"); defer { tab.close() }
        // A frame that said it has the boxes, as WalletRelay's script says it, and takes what it is given.
        _ = try await tab.page.call("window.__yabWallet = { fill: (data) => { window.took = data.street; return 1; } }; return true;", in: .yab, frame: frame)
        tab.wallet.remember(frame, as: "fixture", card: true, address: true)
        tab.wallet.caretIn = "fixture"
        let origin = Tab.originOf(tab.address)
        func fill(_ street: String, agent: Bool) async -> Int {
            await withCheckedContinuation { done in tab.walletFill(["street": street], what: .address, origin: origin, agent: agent) { done.resume(returning: $0) } }
        }
        func took() async -> String? { try? await tab.page.call("return window.took || null;", in: .yab, frame: frame) as? String }
        await HiddenSitesTests.hiding(["localhost"]) {
            #expect(await fill("1 Agent St", agent: true) == 0)
            #expect(await took() == nil)
            // Nor is the agent told which site's it is, only that it got nothing.
            #expect(tab.wallet.hidden(for: .card) && tab.wallet.passed(for: .card, main: origin, agent: true).isEmpty)
            #expect(await fill("2 Person St", agent: false) == 1)
            #expect(await took() == "2 Person St")
            tab.wallet.caretIn = ""
            #expect(tab.wallet.passed(for: .card, main: origin, agent: true).isEmpty)
            // The person is told.
            #expect(!tab.wallet.passed(for: .card, main: origin).isEmpty)
        }
        await HiddenSitesTests.hiding(["open-fixture.example"]) {
            #expect(!tab.wallet.hidden(for: .card) && !tab.wallet.passed(for: .card, main: origin, agent: true).isEmpty)
            tab.wallet.caretIn = "fixture"
            #expect(await fill("3 Agent St", agent: true) == 1)
        }
    }

    // MARK: - what Yab knows of the site

    /// Its folder isn't an agent's to delete with it inside, nor said why
    /// beyond that; emptied of it, or off the list, it is again.
    @Test func aFolderHoldingItsBookmarkIsNotDeleted() async {
        let bookmarks = Bookmarks(), before = bookmarks.roots
        defer { bookmarks.replaceAll(with: before) }
        let inner = Bookmark.folder("Inner", [.site(Self.secret, Self.page)]), outer = Bookmark.folder("Outer", [.site("Open", Self.open), inner])
        let plain = Bookmark.folder("Plain", [.site("Open too", Self.open)])
        bookmarks.replaceAll(with: [outer, plain])
        await HiddenSitesTests.hiding {
            for folder in [outer, inner] {
                for recursive in [true, false] {
                    let got = AgentBookmarks.delete(["id": folder.id.uuidString, "recursive": recursive], from: bookmarks)
                    #expect(got["error"] != nil && !Self.leaks(got) && !Self.text(got).contains("recursive"), "\(got)")
                }
            }
            #expect(bookmarks.roots.map(\.title) == ["Outer", "Plain"] && bookmarks.roots[0].children?.count == 2)
            // Moved, it keeps what it holds.
            #expect(AgentBookmarks.move(["id": inner.id.uuidString, "folder": plain.id.uuidString], in: bookmarks)["error"] == nil)
            #expect(Bookmarks.folders(bookmarks.roots).first { $0.node.id == inner.id }?.node.children?.count == 1)
            #expect(AgentBookmarks.delete(["id": outer.id.uuidString, "recursive": true], from: bookmarks)["error"] == nil)
        }
        await HiddenSitesTests.hiding([]) { #expect(AgentBookmarks.delete(["id": plain.id.uuidString, "recursive": true], from: bookmarks)["error"] == nil) }
    }

    @Test func aBookmarkOfTheSiteAnswersToNoAgentByItsId() async {
        let bookmarks = Bookmarks(), before = bookmarks.roots
        defer { bookmarks.replaceAll(with: before) }
        let there = Bookmark.site("Hidden", Self.page)
        bookmarks.replaceAll(with: [there])
        await HiddenSitesTests.hiding {
            for got in [AgentBookmarks.update(["id": there.id.uuidString, "title": "Mine"], in: bookmarks), AgentBookmarks.move(["id": there.id.uuidString, "folder": ""], in: bookmarks),
                        AgentBookmarks.delete(["id": there.id.uuidString], from: bookmarks)] {
                #expect(got["error"] as? String == HiddenFromAI.siteRefusal, "\(got)")
            }
            #expect(bookmarks.roots.map(\.title) == ["Hidden"])
        }
    }

    @Test func aBoostForTheSiteIsNotAnAgentsToWrite() async {
        let w = World(); defer { w.dispose() }
        let own = w.agentTab(at: Self.open)
        await HiddenSitesTests.hiding {
            let got = await w.ask(["do": "agent-boost", "id": Bench.short(own), "name": "fixture", "files": ["style.css": "p{}"], "sites": ["*." + Self.site]])
            #expect(got["error"] as? String == HiddenFromAI.siteRefusal, "\(got)")
        }
    }

    /// One made for it and another site too: its files name both.
    @Test func aBoostThatIsForTheSiteTooIsNotGiven() async throws {
        let w = World(); defer { w.dispose() }
        let own = w.agentTab(at: Self.open)
        for (id, sites) in [("reach-both", ["open-fixture.example", Self.site]), ("reach-open", ["open-fixture.example"])] {
            let matches = sites.map { "\"https://\($0)/*\"" }.joined(separator: ",")
            let files = ["manifest.json": "{\"manifest_version\":3,\"name\":\"\(id)\",\"version\":\"1.0\",\"content_scripts\":[{\"matches\":[\(matches)],\"css\":[\"style.css\"]}]}",
                         "style.css": "p { color: teal; }",
                         "BOOST.md": "---\nname: \(id)\nsites: \(sites.joined(separator: ", "))\nchecks:\n  - on /: some of p\n---\n\nTeal."]
            _ = try Boosts.shared.keepSynced(BoostPackage.read(id: id, files: files, sites: sites), author: "You")
        }
        defer { for id in ["reach-both", "reach-open"] { Boosts.shared.removeSynced(id) } }
        await HiddenSitesTests.hiding {
            let listed = await w.ask(["do": "agent-boosts"])
            #expect(Self.text(listed).contains("reach-open") && !Self.text(listed).contains("reach-both") && !Self.leaks(listed), "\(listed)")
            #expect(await w.ask(["do": "agent-boost-read", "name": "reach-both"])["error"] as? String == HiddenFromAI.siteRefusal)
            #expect(await w.ask(["do": "agent-boost-read", "name": "reach-open"])["files"] != nil)
            // Nor written over by its name, for the other site alone.
            let got = await w.ask(["do": "agent-boost", "id": Bench.short(own), "name": "reach-both", "files": ["style.css": "p{}"], "sites": ["open-fixture.example"]])
            #expect(got["error"] as? String == HiddenFromAI.siteRefusal, "\(got)")
        }
    }

    @Test func formAnswersGivenToTheSiteAreNotListedCountedOrDropped() async {
        let w = World(); defer { w.dispose() }
        let before = FormAnswers.load()
        defer { FormAnswers.save(before) }
        let there = FormAnswers.Said(question: "account nickname", answer: Self.secret, site: Self.site, at: Date(), fresh: true)
        let open = FormAnswers.Said(question: "favorite color", answer: "Teal", site: "open-fixture.example", at: Date(), fresh: true)
        FormAnswers.save(.init(said: [there, open]))
        await HiddenSitesTests.hiding {
            let got = await w.ask(["do": "agent-form-answers"])
            #expect(Self.text(got).contains("Teal"), "\(got)")
            #expect(!Self.leaks(got), "\(got)")
            w.session.quiet = true
            let left = await w.ask(["do": "agent-form-answers", "drop": [there.id], "keep": [open.id]])
            #expect(left["dropped"] as? Int == 0 && left["kept"] as? Int == 1 && left["left"] as? Int == 0, "\(left)")
            #expect(FormAnswers.load().said.contains { $0.id == there.id })
        }
    }

    @Test func nativeContextNamesTheSiteInNoList() async throws {
        let w = World(); defer { w.dispose() }
        let host = "mail." + Self.site
        let routes = (LinkRoutes.shared.routes, LinkRoutes.shared.defaultSpace), awake = AwakeSites.shared.sites
        let engine = EngineRules.ownPrefix + host
        LinkRoutes.shared.restore([LinkRoute(site: Self.site + "/work", space: w.browser.spaceID), LinkRoute(site: "open-fixture.example", space: w.browser.spaceID)], defaultSpace: nil)
        AwakeSites.shared.restore([Self.site, "open-fixture.example"])
        DarkPages.keepLight(host, true)
        Store.settings.set("chromium", forKey: engine)
        defer {
            LinkRoutes.shared.restore(routes.0, defaultSpace: routes.1)
            AwakeSites.shared.restore(awake)
            DarkPages.keepLight(host, false)
            Store.settings.removeObject(forKey: engine)
        }
        let live = Nest(name: "Live fixture")
        live.live = Live(source: "github.pulls", host: "git." + Self.site)
        let row = Tab(); row.restore(url: Self.open, title: "In the folder"); row.kept = true; row.nest = live
        w.browser.lay(w.browser.tabs + [row])
        await HiddenSitesTests.hiding {
            let target = ["kind": "application", "id": "app"]
            for preview in [nil, "links.set_default_space", "site.keep_awake"] as [String?] {
                var request: [String: Any] = ["do": "agent-native-context", "limit": 50]
                if let preview {
                    request["action"] = preview; request["target"] = target
                    request["arguments"] = preview == "site.keep_awake" ? ["site": "open-fixture.example", "value": true] : ["space": "recent"]
                }
                let got = await w.ask(request)
                #expect(got["error"] == nil, "\(got["error"] ?? "")")
                #expect(Self.text(got).contains("open-fixture.example"))
                #expect(!Self.leaks(got), "\(preview ?? "context"): \(got)")
            }
            // Nor by naming it: what is set there isn't an agent's to ask.
            for (action, arguments) in [("site.set_dark", ["site": host, "value": "light"]), ("site.keep_awake", ["site": host, "value": false]),
                                        ("links.set_route", ["site": host, "space": "recent"]), ("links.remove_route", ["site": Self.site + "/work"])] as [(String, [String: Any])] {
                let got = w.native(action, target: target, arguments)
                #expect(Self.text(got).contains("hidden_from_ai"), "\(action): \(got)")
            }
            // What a change answers with carries the list it is in too.
            let set = w.native("links.set_default_space", target: target, ["space": "recent"])
            #expect(set["status"] as? String == "verified", "\(set)")
            #expect(!Self.leaks(set), "\(set)")
            #expect(LinkRoutes.shared.routes.count == 2)
        }
    }

    /// Nor is a rule into a space hidden from AI an agent's to make, change
    /// or remove, and asking for one says no more than for a rule that isn't.
    @Test func aLinkRuleIntoAHiddenSpaceStaysAsItWas() async {
        let w = World(); defer { w.dispose() }
        let away = UUID(), target = ["kind": "application", "id": "app"]
        w.browser.spaces.append(Space(id: away, name: "Away", icon: "🔒", ownSignIns: false))
        let routes = LinkRoutes.shared, before = (routes.routes, routes.defaultSpace)
        defer { routes.restore(before.0, defaultSpace: before.1) }
        let rule = LinkRoute(site: "kept-fixture.example", space: away)
        routes.restore([rule], defaultSpace: nil)
        await Self.hidingSpace(away) {
            for (action, arguments) in [("links.set_route", ["site": "open-fixture.example", "space": away.uuidString]), ("links.set_default_space", ["space": away.uuidString])] {
                let got = w.native(action, target: target, arguments)
                #expect(got["code"] as? String == "hidden_from_ai", "\(action): \(got)")
            }
            let set = w.native("links.set_route", target: target, ["site": rule.site, "space": "recent"])
            #expect(set["code"] as? String == "read_only" && !Self.text(set).contains(away.uuidString), "\(set)")
            let gone = w.native("links.remove_route", target: target, ["site": rule.site])
            let none = w.native("links.remove_route", target: target, ["site": "none-fixture.example"])
            #expect(gone["code"] as? String == "not_found" && gone["code"] as? String == none["code"] as? String, "\(gone)")
            #expect((gone["error"] as? String)?.replacingOccurrences(of: "kept", with: "none") == none["error"] as? String, "\(gone)")
            #expect(routes.routes == [rule] && routes.defaultSpace == nil)
            routes.restore([rule], defaultSpace: away)
            let moved = w.native("links.set_default_space", target: target, ["space": "recent"])
            #expect(moved["code"] as? String == "read_only" && routes.defaultSpace == away, "\(moved)")
        }
        // Shown again, both are an agent's to change as they were.
        #expect(w.native("links.set_default_space", target: target, ["space": ""])["status"] as? String == "verified")
        #expect(w.native("links.remove_route", target: target, ["site": rule.site])["status"] as? String == "verified")
        #expect(routes.routes.isEmpty)
    }

    /// A live folder of a space hidden from AI is no more told of than its
    /// tabs are, nor is anything there previewed.
    @Test func nativeContextTellsNothingOfAHiddenSpacesFolders() async {
        let w = World(); defer { w.dispose() }
        let live = Nest(name: Self.secret)
        live.live = Live(source: "github.pulls", host: "github.com")
        let row = Tab(); row.restore(url: Self.open, title: "In the folder"); row.kept = true; row.nest = live
        w.browser.lay(w.browser.tabs + [row])
        await Self.hidingSpace(w.browser.spaceID) {
            let got = await w.ask(["do": "agent-native-context", "limit": 50])
            #expect(got["liveFolders"] != nil && !Self.text(got).contains(Self.secret), "\(got)")
            let listed = await w.ask(["do": "agent-tabs"])
            #expect(listed["tabs"] != nil && !Self.text(listed).contains(Self.secret), "\(listed)")
            for target in [["kind": "space", "id": w.browser.spaceID.uuidString], ["kind": "liveFolder", "id": live.id.uuidString],
                           ["kind": "folder", "id": live.id.uuidString]] {
                let got = await w.ask(["do": "agent-native-context", "target": target])
                #expect(Self.text(got).contains("hidden_from_ai"), "\(target): \(got)")
            }
        }
    }

    /// A tab's row in agent-tabs: its folder's name, then its folders' from
    /// the top.
    static func folder(of tab: Fast.Tab, in rows: [[String: Any]]) -> [String]? {
        rows.first { $0["id"] as? String == Bench.short(tab) }.map { [$0["folder"] as? String ?? ""] + ($0["folderPath"] as? [String] ?? []) }
    }

    /// A live folder is a folder too: its name and its path say the repository
    /// it follows, and no more is an agent's to do with it by its id.
    @Test func aLiveFolderOfTheSiteIsInNoFolderList() async {
        let w = World(); defer { w.dispose() }
        let live = Nest(name: Self.secret), plain = Nest(name: "Plain fixture")
        live.live = Live(source: "github.pulls", host: "github.com")
        let inner = Nest(name: "Inner fixture"); inner.parent = live
        let there = Tab(), beside = Tab()
        for (tab, nest) in [(there, live), (beside, plain)] {
            tab.restore(url: Self.open, title: "In a folder"); tab.kept = true; tab.nest = nest
        }
        let away = UUID()
        w.browser.spaces.append(Space(id: away, name: "Away", icon: "🏠", ownSignIns: false))
        w.browser.lay([there, beside, w.user])
        let wide = await w.ask(["do": "agent-native-context", "limit": 50])
        #expect(Self.text(wide).contains(Self.secret))
        let open = await w.ask(["do": "agent-tabs"])["tabs"] as? [[String: Any]] ?? []
        #expect(Self.folder(of: there, in: open) == [Self.secret, Self.secret])
        await HiddenSitesTests.hiding(["github.com"]) {
            let got = await w.ask(["do": "agent-native-context", "limit": 50])
            #expect((got["folders"] as? [[String: Any]])?.compactMap { $0["name"] as? String } == ["Plain fixture"], "\(got["folders"] ?? "")")
            #expect(!Self.text(got).contains(Self.secret) && !Self.text(got).contains(live.id.uuidString), "\(got)")
            // Its tab of another site is told of, without the folder it is in.
            #expect(Self.text(got).contains(there.id.uuidString))
            let row = await w.ask(["do": "agent-native-context", "target": ["kind": "folder", "id": plain.id.uuidString]])
            #expect(row["error"] == nil && !Self.text(row).contains(Self.secret) && !Self.text(row).contains(live.id.uuidString), "\(row)")
            let one = await w.ask(["do": "agent-native-context", "target": ["kind": "tab", "id": there.id.uuidString]])
            #expect(one["error"] == nil && !Self.text(one).contains(Self.secret), "\(one)")
            // Nor by the list of tabs, nor for one in a folder inside it.
            for nest in [live, inner] {
                there.nest = nest
                let rows = await w.ask(["do": "agent-tabs"])["tabs"] as? [[String: Any]] ?? []
                #expect(Self.folder(of: there, in: rows) == [""] && !Self.text(["rows": rows]).contains("Inner fixture"), "\(rows.map { $0["folderPath"] ?? "" })")
                #expect(Self.folder(of: beside, in: rows) == ["Plain fixture", "Plain fixture"])
            }
            there.nest = live
            let named = await w.ask(["do": "agent-native-context", "target": ["kind": "folder", "id": live.id.uuidString]])
            #expect(named["code"] as? String == "hidden_from_ai", "\(named)")
            let folder = ["kind": "folder", "id": live.id.uuidString]
            for (action, target, arguments) in [("folder.ungroup", folder, [:]), ("tabs.move_to_folder", folder, ["tabs": [beside.id.uuidString]]),
                                                ("tabs.move", ["kind": "space", "id": away.uuidString], ["folder": live.id.uuidString])] as [(String, [String: String], [String: Any])] {
                let got = w.native(action, target: target, arguments)
                #expect(got["code"] as? String == "hidden_from_ai", "\(action): \(got)")
                let preview = await w.ask(["do": "agent-native-context", "action": action, "target": target, "arguments": arguments])
                #expect(preview["code"] as? String == "hidden_from_ai", "\(action): \(preview)")
            }
            #expect(there.nest === live && beside.nest === plain)
        }
    }

    // MARK: - every tab of a row

    /// The site's tab is in no list an agent has, so it is asked of none: it
    /// stays where it is, as a private tab does, and Undo puts back the rest.
    @Test func theOtherTabsAreReorderedRoundTheSites() async throws {
        let w = World(); defer { w.dispose() }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let control = NativeControl(file: folder.appendingPathComponent("operations.json"))
        func call(_ verb: String, _ values: [String: Any]) -> [String: Any] {
            var got: [String: Any] = [:]
            control.handle("agent-native-" + verb, request: values.merging(["session": w.session.id, "requestId": UUID().uuidString]) { a, _ in a }, browser: w.browser) { got = $0 }
            return got
        }
        let row = ["kind": "space", "id": w.browser.spaceID.uuidString]
        func reorder(_ tabs: [Fast.Tab]) -> [String: Any] { call("apply", ["action": "tabs.reorder", "target": row, "arguments": ["tabs": tabs.map(\.id.uuidString)]]) }
        let first = Tab(), second = Tab(), third = Tab()
        for tab in [first, second, third] { tab.restore(url: Self.open, title: "Open") }
        w.browser.lay([first, w.user, second, third])
        await HiddenSitesTests.hiding {
            let done = reorder([third, second, first])
            #expect(done["status"] as? String == "verified", "\(done)")
            #expect(!Self.text(done).contains(w.user.id.uuidString), "\(done)")
            #expect(w.browser.tabs.map(\.id) == [third, w.user, second, first].map(\.id))
            let undone = call("undo", ["changeId": done["operationId"] ?? ""])
            #expect(undone["undone"] as? Bool == true, "\(undone)")
            #expect(w.browser.tabs.map(\.id) == [first, w.user, second, third].map(\.id))
            // Named, it is refused as it was; one of the others left out is still asked for.
            #expect(reorder([w.user, third, second, first])["code"] as? String == "hidden_from_ai")
            #expect(reorder([third, second])["code"] as? String == "invalid_arguments")
            // A folder made and taken back leaves it where it stood.
            let grouped = call("apply", ["action": "tabs.group", "target": row, "arguments": ["tabs": [first.id.uuidString, third.id.uuidString], "name": "Group"]])
            #expect(grouped["status"] as? String == "verified", "\(grouped)")
            let back = call("undo", ["changeId": grouped["operationId"] ?? ""])
            #expect(back["undone"] as? Bool == true, "\(back)")
            #expect(w.browser.tabs.map(\.id) == [first, w.user, second, third].map(\.id))
            // A folder it is in isn't parted from it.
            let nest = Nest(name: "Held")
            for tab in [first, second, w.user] { tab.kept = true }
            second.nest = nest; w.user.nest = nest
            w.browser.lay([first, second, w.user, third])
            #expect(reorder([second, first, third])["code"] as? String == "invalid_arguments")
            #expect(w.browser.tabs.map(\.id) == [first, second, w.user, third].map(\.id))
        }
    }

    // MARK: - undoing what was done before

    /// native_apply and native_undo of one journal: World.native makes a new
    /// one each time.
    @MainActor private final class Changes {
        let w: World
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let control: NativeControl
        let app = ["kind": "application", "id": "app"]
        var row: [String: String] { ["kind": "space", "id": w.browser.spaceID.uuidString] }
        var order: [UUID] { w.browser.tabs.map(\.id) }

        init(_ w: World) {
            self.w = w
            control = NativeControl(file: folder.appendingPathComponent("operations.json"))
        }

        func call(_ verb: String, _ values: [String: Any]) -> [String: Any] {
            var got: [String: Any] = [:]
            control.handle("agent-native-" + verb, request: values.merging(["session": w.session.id, "requestId": UUID().uuidString]) { a, _ in a }, browser: w.browser) { got = $0 }
            return got
        }

        /// Done while nothing is hidden: what it is undone by.
        func did(_ action: String, _ target: [String: String], _ arguments: [String: Any]) throws -> String {
            let got = call("apply", ["action": action, "target": target, "arguments": arguments])
            try #require(got["status"] as? String == "verified", "\(action): \(got)")
            return try #require(got["operationId"] as? String)
        }

        func undo(_ id: String) -> [String: Any] { call("undo", ["changeId": id]) }

        /// Refused as hidden, and nothing said of which tab or site.
        func refuses(_ id: String, _ what: String, code: String = "hidden_from_ai") {
            let got = undo(id)
            #expect(got["code"] as? String == code, "\(what): \(got)")
            #expect(!HiddenSitesReachTests.text(got).contains(w.user.id.uuidString) && !HiddenSitesReachTests.leaks(got), "\(what): \(got)")
        }

        func undoes(_ id: String, _ what: String) {
            let got = undo(id)
            #expect(got["undone"] as? Bool == true, "\(what): \(got)")
        }

        func tab(_ title: String = "Open") -> Fast.Tab {
            let tab = Tab(); tab.restore(url: HiddenSitesReachTests.open, title: title)
            return tab
        }

        func dispose() { try? FileManager.default.removeItem(at: folder) }
    }

    /// A tab an undo would move, hidden since the change: refused. One that
    /// only stands in the row keeps its place, and the undo goes ahead.
    @Test func anUndoLeavesATabHiddenSinceWhereItIs() async throws {
        let w = World(); defer { w.dispose() }
        let c = Changes(w); defer { c.dispose() }
        let first = c.tab(), second = c.tab()
        func reordered(_ from: [Fast.Tab], _ to: [Fast.Tab]) throws -> String {
            w.browser.lay(from)
            return try c.did("tabs.reorder", c.row, ["tabs": to.map(\.id.uuidString)])
        }
        let moved = try reordered([w.user, first, second], [first, w.user, second])
        await HiddenSitesTests.hiding {
            c.refuses(moved, "reorder")
            #expect(c.order == [first, w.user, second].map(\.id))
        }
        await Self.hidingSpace(w.browser.spaceID) { c.refuses(moved, "reorder in a hidden space") }
        // Shown again, it is an agent's to undo as before.
        c.undoes(moved, "reorder, shown")
        #expect(c.order == [w.user, first, second].map(\.id))
        let around = try reordered([first, w.user, second], [second, w.user, first])
        await HiddenSitesTests.hiding {
            c.undoes(around, "reorder round it")
            #expect(c.order == [first, w.user, second].map(\.id))
        }
    }

    /// Nor a folder it is in, or one round that, put back round it.
    @Test func anUndoLeavesATabHiddenSinceInItsFolder() async throws {
        let w = World(); defer { w.dispose() }
        let c = Changes(w); defer { c.dispose() }
        let first = c.tab(), second = c.tab()
        w.browser.lay([first, w.user, second])
        let grouped = try c.did("tabs.group", c.row, ["tabs": [w.user.id.uuidString, first.id.uuidString], "name": "Group"])
        let nest = try #require(w.user.nest)
        await HiddenSitesTests.hiding {
            c.refuses(grouped, "group")
            #expect(w.user.nest === nest && first.nest === nest)
        }
        // The folder inside goes with the one taken away.
        let outer = Nest(name: "Outer"), inner = Nest(name: "Inner")
        inner.parent = outer
        for tab in [first, w.user, second] { tab.kept = true }
        first.nest = outer; w.user.nest = inner; second.nest = nil
        w.browser.lay([first, w.user, second])
        let ungrouped = try c.did("folder.ungroup", ["kind": "folder", "id": outer.id.uuidString], [:])
        #expect(inner.parent == nil && w.user.nest === inner)
        await HiddenSitesTests.hiding {
            c.refuses(ungrouped, "ungroup")
            #expect(inner.parent == nil && first.nest == nil)
        }
        c.undoes(ungrouped, "ungroup, shown")
        #expect(inner.parent === outer && first.nest === outer)
    }

    /// One named that was in the folder already is no part of the change.
    @Test func anUndoGoesRoundATabThatWasInTheFolderAlready() async throws {
        let w = World(); defer { w.dispose() }
        let c = Changes(w); defer { c.dispose() }
        let first = c.tab(), second = c.tab(), nest = Nest(name: "Folder")
        for tab in [first, w.user, second] { tab.kept = true }
        w.user.nest = nest
        w.browser.lay([w.user, second, first])
        let filed = try c.did("tabs.move_to_folder", ["kind": "folder", "id": nest.id.uuidString], ["tabs": [w.user.id.uuidString, first.id.uuidString]])
        await HiddenSitesTests.hiding {
            c.undoes(filed, "move to its folder")
            #expect(w.user.nest === nest && first.nest == nil && c.order == [w.user, second, first].map(\.id))
        }
    }

    /// Undo in the corner is the person's, whatever is hidden from AI.
    @Test func thePersonsUndoTakesATabHiddenSinceToo() async throws {
        let w = World(); defer { w.dispose() }
        let c = Changes(w); defer { c.dispose() }
        let first = c.tab()
        w.browser.lay([first, w.user])
        _ = try c.did("tabs.group", c.row, ["tabs": [w.user.id.uuidString, first.id.uuidString], "name": "Group"])
        let grouped = try #require(w.browser.toaster.undo)
        await HiddenSitesTests.hiding {
            grouped()
            #expect(w.user.nest == nil && !w.user.kept)
        }
        _ = try c.did("tabs.reorder", c.row, ["tabs": [w.user.id.uuidString, first.id.uuidString]])
        let moved = try #require(w.browser.toaster.undo)
        await HiddenSitesTests.hiding {
            moved()
            #expect(c.order == [first, w.user].map(\.id))
        }
        _ = try c.did("tabs.close", c.row, ["tabs": [w.user.id.uuidString]])
        let closed = try #require(w.browser.toaster.undo)
        await HiddenSitesTests.hiding {
            closed()
            #expect(w.browser.tabs.map(\.address) == [Self.open, Self.page])
        }
    }

    /// A pin made of half a split: the undo would split the other half again.
    @Test func anUndoLeavesATabHiddenSinceOutOfASplit() async throws {
        let w = World(); defer { w.dispose() }
        let c = Changes(w); defer { c.dispose() }
        let first = c.tab(), target = ["kind": "tab", "id": first.id.uuidString]
        w.browser.lay([first, w.user])
        w.browser.pairs = [Pair(first: first.id, second: w.user.id, share: 0.5)]
        let pinned = try c.did("tabs.pin", target, ["value": true])
        #expect(w.browser.pairs.isEmpty)
        await HiddenSitesTests.hiding {
            c.refuses(pinned, "pin")
            #expect(w.browser.pairs.isEmpty && first.pin != nil)
        }
        c.undoes(pinned, "pin, shown")
        #expect(w.browser.pairs.count == 1 && first.pin == nil)
        // Nor is the split an agent's to end once half of it is hidden.
        await HiddenSitesTests.hiding {
            let got = c.call("apply", ["action": "tabs.pin", "target": target, "arguments": ["value": true]])
            #expect(got["status"] as? String == "conflict" && w.browser.pairs.count == 1, "\(got)")
        }
    }

    /// A closed page of the site isn't opened again, nor a tab opened since
    /// moved to make the row what it was.
    @Test func anUndoOpensNoPageOfASiteHiddenSince() async throws {
        let w = World(); defer { w.dispose() }
        let c = Changes(w); defer { c.dispose() }
        let first = c.tab(), second = c.tab(), third = c.tab()
        w.browser.lay([first, w.user])
        let closed = try c.did("tabs.close", c.row, ["tabs": [w.user.id.uuidString]])
        await HiddenSitesTests.hiding {
            c.refuses(closed, "close")
            #expect(c.order == [first.id])
        }
        c.undoes(closed, "close, shown")
        #expect(w.browser.tabs.map(\.address) == [Self.open, Self.page])
        let user = try #require(w.browser.tabs.last)
        w.browser.lay([first, second, third])
        let gone = try c.did("tabs.close", c.row, ["tabs": [second.id.uuidString]])
        w.browser.lay([user, first, third])
        await HiddenSitesTests.hiding {
            c.refuses(gone, "close, with one opened since")
            #expect(c.order == [user, first, third].map(\.id))
            // Where it would stand anyway, it is in nobody's way.
            w.browser.lay([first, third, user])
            c.undoes(gone, "close, with one opened since at the end")
            #expect(w.browser.tabs.count == 4 && c.order.first == first.id && c.order[2] == third.id && c.order.last == user.id)
        }
    }

    /// Nor what an agent set for the site, for a space or into one before
    /// either was hidden.
    @Test func anUndoChangesNothingOfASiteOrSpaceHiddenSince() async throws {
        let w = World(); defer { w.dispose() }
        let c = Changes(w); defer { c.dispose() }
        let away = UUID(), host = "mail." + Self.site, there = ["kind": "space", "id": away.uuidString]
        w.browser.prefs.usesSpaces = true
        w.browser.spaces.append(Space(id: away, name: "Away", icon: "🔒", ownSignIns: false))
        let routes = LinkRoutes.shared, before = (routes.routes, routes.defaultSpace), awake = AwakeSites.shared.sites
        routes.restore([], defaultSpace: nil)
        AwakeSites.shared.restore([])
        defer {
            routes.restore(before.0, defaultSpace: before.1)
            AwakeSites.shared.restore(awake)
            DarkPages.keepLight(host, false)
        }
        let rule = try c.did("links.set_route", c.app, ["site": "open-fixture.example", "space": away.uuidString])
        await Self.hidingSpace(away) {
            c.refuses(rule, "a rule into the space", code: "read_only")
            #expect(routes.routes.map(\.space) == [away])
        }
        let removed = try c.did("links.remove_route", c.app, ["site": "open-fixture.example"])
        await Self.hidingSpace(away) {
            c.refuses(removed, "a rule into the space, removed", code: "read_only")
            #expect(routes.routes.isEmpty)
        }
        let fallback = try c.did("links.set_default_space", c.app, ["space": away.uuidString])
        await Self.hidingSpace(away) {
            c.refuses(fallback, "the default space", code: "read_only")
            #expect(routes.defaultSpace == away)
        }
        // Another rule's undo is no matter of the hidden one beside it.
        routes.restore([LinkRoute(site: "kept-fixture.example", space: away)], defaultSpace: nil)
        let beside = try c.did("links.set_route", c.app, ["site": "open-fixture.example", "space": "recent"])
        await Self.hidingSpace(away) {
            c.undoes(beside, "a rule beside it")
            #expect(routes.routes.map(\.site) == ["kept-fixture.example"])
        }
        let ofSite = try c.did("links.set_route", c.app, ["site": host, "space": "recent"])
        await HiddenSitesTests.hiding { c.refuses(ofSite, "a rule of the site") }
        let kept = try c.did("site.keep_awake", c.app, ["site": host, "value": true])
        let light = try c.did("site.set_dark", c.app, ["site": host, "value": "light"])
        await HiddenSitesTests.hiding {
            c.refuses(kept, "keep awake")
            c.refuses(light, "dark pages")
            #expect(!AwakeSites.shared.sites.isEmpty && DarkPages.keptLight().contains(host))
        }
        let named = try c.did("space.rename", there, ["name": "Renamed"])
        await Self.hidingSpace(away) {
            c.refuses(named, "rename")
            #expect(w.browser.spaces.last?.name == "Renamed")
        }
        let title = try c.did("tabs.rename", ["kind": "tab", "id": w.user.id.uuidString], ["name": "Named"])
        await HiddenSitesTests.hiding {
            c.refuses(title, "a tab's name")
            #expect(w.user.name == "Named")
        }
        // Nor is a space shown, made or left by one.
        let here = w.browser.spaceID
        let shown = try c.did("space.switch", there, [:])
        await Self.hidingSpace(here) {
            c.refuses(shown, "switch back")
            #expect(w.browser.spaceID == away)
        }
        c.undoes(shown, "switch back, shown")
        // With no tabs and each with its look, a switch changes nothing an
        // undo would stop at.
        w.browser.lay([])
        for at in w.browser.spaces.indices { w.browser.spaces[at].paint = SpacePaint(w.browser.prefs) }
        let made = try c.did("space.create", c.app, ["name": "Made"])
        let new = try #require(w.browser.spaces.last?.id)
        await Self.hidingSpace(new) {
            c.refuses(made, "create")
            #expect(w.browser.spaces.contains { $0.id == new })
        }
        // On screen, the space above it would come up in its place.
        w.browser.switchSpace(to: new)
        await Self.hidingSpace(away) {
            c.refuses(made, "create, beside a hidden one")
            #expect(w.browser.spaceID == new && w.browser.spaces.contains { $0.id == new })
        }
        c.undoes(made, "create, shown")
        #expect(w.browser.spaceID == away && !w.browser.spaces.contains { $0.id == new })
    }

    /// Tabs moved to a space hidden since stay in it, and none goes back to one.
    @Test func anUndoTakesNoTabFromOrToASpaceHiddenSince() async throws {
        let w = World(); defer { w.dispose() }
        let c = Changes(w); defer { c.dispose() }
        let away = UUID(), first = c.tab()
        w.browser.prefs.usesSpaces = true
        w.browser.spaces.append(Space(id: away, name: "Away", icon: "🏠", ownSignIns: false))
        Spaces.sharing.insert(away)
        defer { Spaces.sharing.remove(away) }
        w.browser.lay([first, w.user])
        let moved = try c.did("tabs.move", ["kind": "space", "id": away.uuidString], ["tabs": [w.user.id.uuidString]])
        await HiddenSitesTests.hiding { c.refuses(moved, "move of a tab hidden since") }
        for space in [away, w.browser.spaceID] {
            await Self.hidingSpace(space) {
                c.refuses(moved, "move")
                #expect(c.order == [first.id])
            }
        }
        c.undoes(moved, "move, shown")
        #expect(c.order == [first, w.user].map(\.id))
    }

    // MARK: - a routine's folder

    /// The folder a routine fills, by the routine's id: its hidden tabs left
    /// out, and no folder at all in a space hidden from AI. Nor is its run
    /// told of them, or able to take them away by leaving them out.
    @Test func aRoutinesFolderLeavesHiddenTabsOut() async throws {
        let w = World(); defer { w.dispose() }
        let agents = Agents.shared.browser, folders = Folders.shared.browser
        Agents.shared.browser = w.browser; Folders.shared.browser = w.browser
        defer { Agents.shared.browser = agents; Folders.shared.browser = folders }
        w.browser.prefs.usesLiveFolders = true
        let made = Routine(id: "hidden-fixture-routine", when: "daily 9:00", prompt: "Fixture", title: "Fixture folder", off: true, folder: true, space: w.browser.spaceID)
        guard case .success(let routine) = Routines.shared.put(made) else { Issue.record("no routine"); return }
        defer { Routines.shared.remove(routine.id) }
        let nest = Nest(name: "Fixture folder"), beside = Tab()
        nest.live = Live(source: "routine", host: routine.id)
        beside.restore(url: Self.open, title: "Open page")
        w.user.restore(url: Self.page, title: Self.secret)
        for tab in [w.user, beside] {
            tab.kept = true; tab.nest = nest
            tab.live = LiveMark(key: LiveFolder.page(tab.address) ?? "", words: nil, seen: nil, folder: nest.id, said: LiveSaid(text: tab === w.user ? Self.secret : "$5"))
        }
        w.browser.lay([w.user, beside])
        func asked(_ more: [String: Any] = [:]) async -> [String: Any] { await w.ask(more.merging(["do": "agent-routine-folder", "id": routine.id]) { a, _ in a }) }
        func urls(_ got: [String: Any]) -> [String] { (got["tabs"] as? [[String: Any]] ?? []).compactMap { $0["url"] as? String } }
        #expect(urls(await asked()).count == 2)
        #expect(Routines.shared.folderWords(for: routine).contains(Self.secret))
        await HiddenSitesTests.hiding {
            let got = await asked(["look": Self.secret])
            #expect(got["folder"] as? Bool == true && urls(got) == [Self.open.absoluteString], "\(got)")
            #expect(!Self.text(got).contains(Self.secret) && !Self.text(got).contains(Self.site), "\(got)")
            let words = Routines.shared.folderWords(for: routine)
            #expect(words.contains(Self.open.absoluteString) && !words.contains(Self.secret) && !words.contains(Self.site), "\(words)")
        }
        await Self.hidingSpace(w.browser.spaceID) {
            let open = nest.open
            let got = await asked(["open": !open])
            #expect(got["folder"] as? Bool == false && got["tabs"] == nil && got["name"] == nil && nest.open == open, "\(got)")
            #expect(!Routines.shared.folderWords(for: routine).contains("Open page"))
        }
        // What its run hands back is only what it was told of.
        w.session.routine = routine.id
        let handed = ["do": "agent-folder-update", "items": [["url": Self.open.absoluteString, "title": "Open page", "words": "$4"]]] as [String: Any]
        await HiddenSitesTests.hiding {
            let got = await w.ask(handed)
            #expect(got["error"] == nil && !Self.text(got).contains("1 gone"), "\(got)")
            #expect(w.user.nest === nest && w.user.live?.said?.text == Self.secret && beside.live?.said?.text == "$4")
        }
        await Self.hidingSpace(w.browser.spaceID) {
            let got = await w.ask(["do": "agent-folder-update", "items": []])
            #expect(got["error"] as? String == HiddenFromAI.spaceRefusal && beside.nest === nest, "\(got)")
        }
    }

    /// What a run hands over while its folder's space is away goes in when
    /// that is back: the hidden tab stays as it is, words and mark, whether
    /// the folder was seen since the launch or not, and when the site is
    /// shown again before that.
    @Test(arguments: [true, false], [true, false])
    func aRunsListLeavesHiddenTabsAsTheyAreWhenItsSpaceIsBack(seen: Bool, stillHidden: Bool) async throws {
        let w = World(); defer { w.dispose() }
        let agents = Agents.shared.browser, folders = Folders.shared.browser
        Agents.shared.browser = w.browser; Folders.shared.browser = w.browser
        defer { Agents.shared.browser = agents; Folders.shared.browser = folders }
        w.browser.prefs.usesLiveFolders = true
        w.browser.prefs.usesSpaces = true
        let home = w.browser.spaceID, away = UUID()
        w.browser.spaces.append(Space(id: away, name: "Away", icon: "🏠", ownSignIns: false))
        let made = Routine(id: "hidden-fixture-" + UUID().uuidString, when: "daily 9:00", prompt: "Fixture", title: "Fixture folder", off: true, folder: true, space: home)
        guard case .success(let routine) = Routines.shared.put(made) else { Issue.record("no routine"); return }
        defer { Routines.shared.remove(routine.id) }
        let nest = Nest(name: "Fixture folder"), beside = Tab(), dropped = Tab()
        nest.live = Live(source: "routine", host: routine.id)
        beside.restore(url: Self.open, title: "Open page")
        dropped.restore(url: try #require(URL(string: "https://dropped-fixture.example/")), title: "Dropped page")
        let words = LiveSaid(text: "New", loud: true)
        for tab in [w.user, beside, dropped] {
            tab.kept = true; tab.nest = nest
            tab.live = LiveMark(key: LiveFolder.page(tab.address) ?? "", words: nil, seen: nil, folder: nest.id, said: words)
        }
        w.browser.lay([w.user, beside, dropped])
        // The one in front is never taken away.
        w.browser.activeID = beside.id
        if seen { _ = LiveFolders.shared.held(by: routine, in: w.browser) }
        w.browser.switchSpace(to: away)
        try #require(LiveFolders.shared.folder(of: routine, in: w.browser) == nil)
        w.session.routine = routine.id
        func back() {
            w.browser.switchSpace(to: home)
            LiveFolders.shared.settleRoutines(in: w.browser)
            let inside = w.browser.tabs.filter { $0.nest?.live?.host == routine.id }
            #expect(inside.map(\.address) == [Self.page, Self.open])
            #expect(inside.first?.live?.said == words && inside.last?.live?.said == LiveSaid(text: "$4"))
        }
        await HiddenSitesTests.hiding {
            let got = await w.ask(["do": "agent-folder-update", "items": [["url": Self.open.absoluteString, "title": "Open page", "words": "$4"]]])
            #expect(got["error"] == nil && !Self.leaks(got), "\(got)")
            if stillHidden { back() }
        }
        if !stillHidden { back() }
    }

    /// Moved whole, a folder would take the site's tab with it.
    @Test func aFolderHoldingItsTabIsNotMovedWhole() async {
        let w = World(); defer { w.dispose() }
        let nest = Nest(name: "Held"), beside = Tab(), away = UUID()
        beside.restore(url: Self.open, title: "Open")
        for tab in [w.user, beside] { tab.kept = true; tab.nest = nest }
        w.browser.prefs.usesSpaces = true
        w.browser.spaces.append(Space(id: away, name: "Away", icon: "🏠", ownSignIns: false))
        Spaces.sharing.insert(away)
        defer { Spaces.sharing.remove(away) }
        w.browser.lay([w.user, beside])
        let target = ["kind": "space", "id": away.uuidString]
        await HiddenSitesTests.hiding {
            let got = w.native("tabs.move", target: target, ["folder": nest.id.uuidString])
            #expect(got["code"] as? String == "hidden_from_ai", "\(got)")
            // Nor taken away from round it.
            let undone = w.native("folder.ungroup", target: ["kind": "folder", "id": nest.id.uuidString], [:])
            #expect(undone["code"] as? String == "hidden_from_ai" && w.user.nest === nest, "\(undone)")
            #expect(w.browser.tabs.map(\.id) == [w.user.id, beside.id])
            #expect(w.native("tabs.move", target: target, ["tabs": [beside.id.uuidString]])["status"] as? String == "verified")
            #expect(w.browser.tabs.map(\.id) == [w.user.id])
        }
    }

    // MARK: - Yab's own looks

    @Test func theLookIsNotToldOfRowsAboutTheSite() async throws {
        let file = Store.file("hints.json"), had = try? Data(contentsOf: file)
        let removed = Store.settings.object(forKey: "hints.removed")
        defer {
            if let had { try? had.write(to: file) } else { try? FileManager.default.removeItem(at: file) }
            Store.settings.set(removed, forKey: "hints.removed")
        }
        let now = Hints.now
        func found(_ id: String, _ title: String, _ change: (inout Hints.Found) -> Void) -> Hints.Found {
            var one = Hints.Found(id: id, title: title, detail: "", at: now)
            change(&one)
            return one
        }
        let rows = [found("a", Self.secret + " 1") { $0.url = Self.page.absoluteString }, found("b", Self.secret + " 2") { $0.site = "mail." + Self.site },
                    found("c", Self.secret + " 3") { $0.service = Self.site }, found("d", Self.secret + " 4") { $0.join = Self.page.absoluteString },
                    found("e", "Reply to Anna") { $0.url = Self.open.absoluteString }]
        try JSONEncoder().encode(rows).write(to: file)
        let at = now.timeIntervalSince1970
        Store.settings.set([["title": Self.secret, "site": Self.site, "at": at], ["title": "Old row", "site": "open-fixture.example", "at": at]], forKey: "hints.removed")
        await HiddenSitesTests.hiding {
            let brief = Hints.shared.brief()
            #expect(brief.live.contains("Reply to Anna") && brief.removed.contains("Old row"), "\(brief)")
            #expect(!Self.leaks(["brief": brief]), "\(brief)")
        }
        await HiddenSitesTests.hiding([]) { #expect(Hints.shared.brief().live.contains(Self.secret)) }
    }

    @Test func purchasesDontSayWhenTheSiteWasOpened() async {
        let book = Purchases()
        book.testing = [(PurchasesTests.sub("Figma", host: Self.site, title: "Figma Professional", amount: 180, period: .year, renews: -1),
                         "me@x.test", PurchasesTests.now.addingTimeInterval(-41 * PurchasesTests.day)),
                        (PurchasesTests.sub("Notion", host: "notion.so", title: "Notion Plus", amount: 10, period: .month, renews: -1),
                         "me@x.test", PurchasesTests.now.addingTimeInterval(-34 * PurchasesTests.day))]
        await HiddenSitesTests.hiding {
            book.refresh(force: true, now: PurchasesTests.now)
            let told = book.describe(kind: "subscriptions", query: "", now: PurchasesTests.now)
            #expect(told.contains("Figma") && told.contains("last opened 34 days ago") && told.contains("notion.so"), "\(told)")
            #expect(!told.contains("41 days") && !told.contains(Self.site), "\(told)")
        }
    }

    /// Counted from the diary, once for the person and once for AI: a visit
    /// in a hidden space, or to a hidden site, is in the first alone.
    @Test func theLastVisitIsCountedForAIApart() async {
        func item(_ name: String) -> Purchases.Item {
            .init(purchase: PurchasesTests.sub(name, host: name + ".example", title: name, amount: 10, period: .month, renews: -1), account: "me@x.test")
        }
        func visit(_ host: String, _ daysAgo: Double, space: UUID) -> Diary.Planted {
            var one = DayThreadsTests.page("https://\(host)/\(Int(daysAgo))", "Fixture", Date().addingTimeInterval(-daysAgo * 86_400))
            one.space = space.uuidString
            return one
        }
        let away = UUID(), home = UUID(), diary = Diary.shared
        await diary.plant([visit("visitedapart.example", 2, space: away), visit("visitedapart.example", 9, space: home),
                           visit("visitedonlyaway.example", 3, space: away), visit("visitedopenly.example", 4, space: home), visit("visitedsite.example", 5, space: home)])
        let items = ["visitedapart", "visitedonlyaway", "visitedopenly", "visitedsite", "visitednever"].map(item)
        func days(_ at: Date?) -> Int? { at.map { Int((Date().timeIntervalSince($0) / 86_400).rounded()) } }
        let told = Purchases.opened(items, for: Diary.Reader(hidden: [away.uuidString], sites: ["visitedsite.example"]))
        #expect(told.map { days($0.opened) } == [2, 3, 4, 5, nil])
        #expect(told.map { days($0.openedForAI) } == [9, nil, 4, nil, nil])
        let all = Purchases.opened(items, for: .person)
        #expect(all.allSatisfy { $0.opened == $0.openedForAI } && days(all[0].openedForAI) == 2)
        await SpaceHiddenFromAIDiaryTests.onQueue(diary) {
            diary.exec("DELETE FROM visits WHERE key IN (SELECT key FROM pages WHERE host LIKE 'visited%.example')")
            diary.exec("DELETE FROM pages WHERE host LIKE 'visited%.example'")
        }
    }

    /// Nor when a visit AI isn't told of, in a hidden space, has a part in
    /// it: "not opened" would be as wrong as the day is private.
    @Test func purchasesDontSayWhatAHiddenVisitChanges() async {
        let book = Purchases(), now = PurchasesTests.now
        let bought = PurchasesTests.sub("Notion", host: "notion.so", title: "Notion Plus", amount: 10, period: .month, renews: -1)
        func item(_ opened: Date?, _ forAI: Date?) -> Purchases.Item { .init(purchase: bought, account: "me@x.test", opened: opened, openedForAI: forAI) }
        #expect(book.tellsUse(of: item(now, now)) && book.tellsUse(of: item(nil, nil)))
        #expect(!book.tellsUse(of: item(now, nil)) && !book.tellsUse(of: item(now, now.addingTimeInterval(-9 * PurchasesTests.day))))
        // Counted before the space was hidden: not until counted again.
        await Self.hidingSpace(UUID()) { #expect(!book.tellsUse(of: item(now, now))) }
    }

    // MARK: - the page a signing-in CLI asks for

    /// A plan's sign-in under way, by a CLI that waits as `claude auth login`
    /// does.
    private func signingIn(_ w: World, _ work: () async throws -> Void) async throws {
        let cli = FileManager.default.temporaryDirectory.appendingPathComponent("hidden-login-" + UUID().uuidString)
        try "#!/bin/sh\n/bin/cat >/dev/null\n".write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        let domain = "hidden-login-" + UUID().uuidString, settings = UserDefaults(suiteName: domain)!
        let consent = ProviderConsent(settings: settings, history: [])
        consent.beginConnection("claude")
        let permit = try #require(consent.connectionPermit("claude"))
        let held = Agents.shared.browser
        Agents.shared.browser = w.browser
        let login = Task { @MainActor in
            await Agents.shared.connect("claude", binary: cli.path, env: ["PATH": "/usr/bin:/bin"], in: w.browser, limit: 30, permit: permit)
        }
        for _ in 0..<200 where !Agents.shared.signsIn(nil) { try await Task.sleep(for: .milliseconds(25)) }
        let result: Result<Void, any Error>
        do { result = .success(try await work()) } catch { result = .failure(error) }
        Agents.shared.cancelConnect("claude")
        _ = await login.value
        Agents.shared.browser = held
        consent.cancelConnections()
        settings.removePersistentDomain(forName: domain)
        try? FileManager.default.removeItem(at: cli)
        try result.get()
    }

    /// Asked as `yab browse` asks when its CLI names no session.
    private static func browse(_ url: URL) async -> [String: Any] {
        let path = Bench.socket.path
        return await withCheckedContinuation { done in
            DispatchQueue.global().async { done.resume(returning: Wire.ask(path, ["do": "agent-browse", "url": url.absoluteString])) }
        }
    }

    /// The one page of a hidden site Yab opens on a CLI's word: a sign-in the
    /// person started, and only its own.
    @Test func aSignInUnderWayOpensItsPageOnTheSite() async throws {
        let w = World(); defer { w.dispose() }
        try await signingIn(w) {
            await HiddenSitesTests.hiding {
                #expect(Agents.shared.signsIn(nil) && !Agents.shared.signsIn(w.session.id))
                let other = await w.ask(["do": "agent-browse", "url": Self.page.absoluteString])
                #expect(other["error"] as? String == HiddenFromAI.siteRefusal && other["hidden"] as? Bool == true, "\(other)")
                let got = await Self.browse(Self.page)
                #expect(got["ok"] as? Bool == true && !Self.leaks(got), "\(got)")
                let tab = w.browser.tabs.first { $0 !== w.user }
                #expect(tab.map { w.browser.whyHiddenFromAI($0) } == .site)
            }
        }
    }

    /// With no space left for an agent's tab, the page comes as a tab of the
    /// person's: they can sign in, and no agent has that space's sign-ins.
    @Test func aSignInWithEverySpaceHiddenIsInATabOfYours() async throws {
        let w = World(); defer { w.dispose() }
        try await signingIn(w) {
            try await Self.hidingSpace(w.browser.spaceID) {
                let got = await Self.browse(Self.open)
                #expect(got["ok"] as? Bool == true && got["id"] == nil, "\(got)")
                let tab = try #require(w.browser.tabs.first { $0 !== w.user })
                #expect(!tab.bench && tab.agent == nil && w.browser.whyHiddenFromAI(tab) == .space)
                #expect((tab.pending ?? tab.address) == Self.open)
                let read = await w.ask(["do": "text", "id": Bench.short(tab)])
                #expect(read["error"] as? String == HiddenFromAI.refusal, "\(read)")
                // Asked twice, it is the one tab.
                _ = await Self.browse(Self.open)
                #expect(w.browser.tabs.count == 2)
            }
        }
        #expect(w.browser.tabs.count == 1)
    }

    /// `yab browse` itself, the command a CLI runs: it stops at the refusal,
    /// and hands the page to the Mac for any other error. The address there
    /// is of a scheme nothing opens, so nothing does.
    @Test func theCommandDoesNotOpenARefusedPageAnotherWay() async throws {
        let w = World(); defer { w.dispose() }
        let command = Bundle(for: World.self).bundleURL.deletingLastPathComponent().appendingPathComponent("Fast")
        try #require(FileManager.default.isExecutableFile(atPath: command.path), "\(command.path)")
        func run(_ address: String) async throws -> (code: Int32, said: String) {
            let child = Process(), errors = Pipe()
            child.executableURL = command
            child.arguments = ["browse", "--socket", Bench.socket.path, address]
            child.standardError = errors
            try child.run()
            return await withCheckedContinuation { done in
                DispatchQueue.global().async {
                    let said = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    child.waitUntilExit()
                    done.resume(returning: (child.terminationStatus, said))
                }
            }
        }
        try await HiddenSitesTests.hiding {
            let refused = try await run(Self.page.absoluteString)
            #expect(refused.code == 1 && refused.said.contains(HiddenFromAI.siteRefusal), "\(refused)")
            let other = try await run("yab-fixture-none://nowhere")
            #expect(other.code == 0 && other.said.contains("yab-fixture-none://nowhere") && !other.said.contains("yab: "), "\(other)")
        }
    }

    @Test func aPageOpenedWithNoSessionIsRefusedToo() async {
        let w = World(); defer { w.dispose() }
        let held = Agents.shared.browser
        Agents.shared.browser = w.browser
        defer { Agents.shared.browser = held }
        await HiddenSitesTests.hiding {
            let count = w.browser.everyTab.count
            let got = await Self.browse(Self.page)
            #expect(got["error"] as? String == HiddenFromAI.siteRefusal, "\(got)")
            #expect(w.browser.everyTab.count == count)
        }
    }

    // MARK: - what matches

    /// A country's second level is refused where macOS's own list can't be
    /// asked, too.
    @Test func aPublicSuffixIsNoSiteWithoutMacOSsListEither() {
        for suffix in ["co.uk", "com.au", "gouv.fr"] { #expect(HiddenSites.isSuffix(suffix, asking: nil), "\(suffix)") }
        for site in ["example.org", "example.co.uk", "bbc.uk", "co.example", "192.168.1.4", "localhost"] { #expect(!HiddenSites.isSuffix(site, asking: nil), "\(site)") }
        #expect(HiddenSites.isSuffix("example.org", asking: { _ in true }))
    }

    @Test func aRuleNamesItsSite() async {
        await HiddenSitesTests.hiding {
            for rule in [Self.site, "mail." + Self.site, Self.site + "/work", "https://" + Self.site + "/a", "*." + Self.site, "*hidden-fixture*", "HIDDEN-fixture.example"] {
                #expect(HiddenSites.names(rule), "\(rule)")
            }
            for rule in ["", "nothidden-fixture.example", "open-fixture.example/" + Self.site, "*open*", "anthropics/yab"] { #expect(!HiddenSites.names(rule), "\(rule)") }
        }
    }

    @Test func anAddressAndALocalNameAreSitesToo() async {
        #expect(HiddenSites.site(from: "http://192.168.1.4:8123/") == "192.168.1.4")
        #expect(HiddenSites.site(from: "http://localhost:3000/") == "localhost")
        #expect(HiddenSites.site(from: "http://[::1]:8123/a") == "::1")
        await HiddenSitesTests.hiding(["192.168.1.4", "::1", "localhost", "a_b.example"]) {
            for page in ["http://192.168.1.4:8123/", "http://[::1]:9/", "http://localhost/", "http://app.localhost:3000/", "https://a_b.example/", "https://x.a_b.example/"] {
                #expect(AIUse.hidesSite(of: URL(string: page)), "\(page)")
            }
            for page in ["http://192.168.1.40/", "http://2.168.1.4/", "http://[::2]/", "http://notlocalhost/", "https://axb.example/"] {
                #expect(!AIUse.hidesSite(of: URL(string: page)), "\(page)")
            }
        }
    }

    /// `_` and `%` are a pattern to SQL's LIKE: in the diary they are
    /// letters, and an address is kept out as a name is.
    @Test func theDiaryMatchesNamesByTheirLetters() async {
        let (diary, folder) = DayThreadsTests.diary()
        defer { try? FileManager.default.removeItem(at: folder) }
        let hidden = ["http://192.168.1.4:8123/a", "http://[::1]:8123/a", "http://localhost:3000/a", "https://a_b.example/a", "https://x.a_b.example/a"]
        let shown = ["http://192.168.1.40/a", "http://[::2]/a", "https://axb.example/a", "https://open-fixture.example/a"]
        await diary.plant((hidden + shown).enumerated().map { DayThreadsTests.page($1, "Page \($0)", DayThreadsTests.at(10, $0)) })
        let reader = Diary.Reader(hidden: [], sites: ["192.168.1.4", "::1", "localhost", "a_b.example", "100%.example"])
        let told = await SpaceHiddenFromAIDiaryTests.onQueue(diary) { diary.strings("SELECT p.url FROM pages p WHERE " + reader.page("p.key"), []) }
        for page in hidden { #expect(!told.contains { $0.hasPrefix(page) }, "\(page): \(told)") }
        for page in shown { #expect(told.contains { $0.hasPrefix(page) }, "\(page): \(told)") }
    }

    // MARK: - fixtures

    /// A download an engine would hand over, from this page.
    private final class Download: PageDownload {
        let downloadID = UUID()
        let originalRequest: URLRequest?
        let isUserInitiated = true
        let progress = Progress(totalUnitCount: 10)
        weak var from: (any PageHandle)?
        var page: (any PageHandle)? { from }
        let view = NSView(frame: .zero)
        var sourceView: NSView? { view }
        let pageURL: URL?
        var pageTitle: String? { "Fixture" }
        weak var downloadEvents: (any PageDownloadEvents)?
        init(page: any PageHandle, asked: URL, from url: URL) { from = page; originalRequest = URLRequest(url: asked); pageURL = url }
        func cancelDownload(_ done: @escaping @MainActor (Data?) -> Void) { done(nil) }
        func restartDownload(from resumeData: Data?, fallback: (any PageHandle)?, done: @escaping @MainActor ((any PageDownload)?) -> Void) { done(nil) }
    }

    /// One local server under two names. `/go` sends 127.0.0.1's visitor on
    /// to localhost's `/secret`.
    final class Origin: @unchecked Sendable {
        private let listener: NWListener
        private let queue = DispatchQueue(label: "hidden-sites-origin")
        private let lock = NSLock()
        private var paths: [String] = []
        private(set) var port: UInt16 = 0

        init() throws {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: 0)!)
            listener = try NWListener(using: parameters)
            let ready = DispatchSemaphore(value: 0)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready, .failed: ready.signal()
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { return connection.cancel() }
                connection.start(queue: queue)
                read(connection, Data())
            }
            listener.start(queue: queue)
            guard ready.wait(timeout: .now() + 10) == .success, let assigned = listener.port else {
                listener.cancel()
                throw URLError(.cannotConnectToHost)
            }
            port = assigned.rawValue
        }

        func url(_ path: String) -> String { "http://127.0.0.1:\(port)\(path)" }
        func hidden(_ path: String) -> String { "http://localhost:\(port)\(path)" }
        /// What was asked for, each as the name it was asked under and its path.
        var asked: [String] { lock.withLock { paths } }
        func stop() { listener.cancel() }

        private func read(_ connection: NWConnection, _ so: Data) {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] bytes, _, finished, error in
                guard let self else { return }
                var data = so
                if let bytes { data.append(bytes) }
                guard let end = data.range(of: Data("\r\n\r\n".utf8)), let head = String(data: data[..<end.lowerBound], encoding: .utf8) else {
                    if !finished, error == nil { read(connection, data) } else { connection.cancel() }
                    return
                }
                let path = head.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                let host = head.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("host:") }?.dropFirst(5)
                    .trimmingCharacters(in: .whitespaces).split(separator: ":").first.map(String.init) ?? ""
                lock.withLock { self.paths.append(host + path) }
                let body = path == "/secret" ? "<title>\(HiddenSitesReachTests.secret)</title><p>\(HiddenSitesReachTests.secret) $41</p>" : path == "/framed"
                    ? "<iframe src='\(hidden("/secret"))'></iframe><iframe src='\(url("/open"))'></iframe>" : path == "/login"
                    ? "<form><input type=email autocomplete=username><input type=password></form>" : path == "/framedlogin"
                    ? "<p>open page</p><iframe src='\(hidden("/login"))' width=400 height=200></iframe>" : "<p>open page</p>"
                let response = path == "/go"
                    ? "HTTP/1.1 302 Found\r\nLocation: \(hidden("/secret"))\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    : "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n" + body
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
    }
}
