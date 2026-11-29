import AppKit
import Foundation
import Testing
import WebKit
@testable import Fast

/// A peek is the tab in front of its window while it is up. A password
/// manager finds the site you are on with tabs.query({active: true,
/// currentWindow: true}), as Bitwarden does, and was handed the page under
/// the peek: it offered that site's logins for the peek's sign-in form, and
/// only found the right ones once the peek was kept as a tab.
@MainActor
@Suite(.serialized)
struct ExtensionPeekFrontTabTests {
    private static func page(_ name: String) -> URL {
        URL(string: "http://127.0.0.1:9/\(name)")!
    }

    private func call(_ web: WKWebView, _ body: String) async throws -> [String: Any] {
        let value = try await web.callAsyncJavaScript(body, contentWorld: .page)
        let text = try #require(value as? String)
        return try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    @Test func aPeekIsTheActiveTabOfItsWindowWhileItIsUp() async throws {
        try #require(Store.testing)
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("peek-front-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try #"{"manifest_version":3,"name":"Peek front","version":"1.0","permissions":["tabs"],"host_permissions":["http://127.0.0.1/*"]}"#
            .write(to: folder.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try "<!doctype html><title>probe</title>".write(to: folder.appendingPathComponent("probe.html"), atomically: true, encoding: .utf8)

        let signIn = UUID()
        let owner = Extensions(signIn: signIn)
        let context = WKWebExtensionContext(for: try await WKWebExtension(resourceBaseURL: folder))
        context.baseURL = try #require(URL(string: "\(Extensions.scheme)://peek\(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: ""))/"))
        context.setPermissionStatus(.grantedExplicitly, for: .tabs)
        context.setPermissionStatus(.grantedExplicitly, for: try WKWebExtension.MatchPattern(string: "http://127.0.0.1/*"))
        try owner.controller.load(context)
        defer { try? owner.controller.unload(context) }
        let browser = Browser(windowID: UUID())
        owner.follow(browser)
        defer {
            owner.unfollow(browser)
            browser.letGo()
            try? FileManager.default.removeItem(at: Store.file("session-window-\(browser.windowID!.uuidString).json"))
        }

        func tab(_ name: String) -> Tab {
            let configuration = Web.configuration(store: owner.store, extensions: false)
            configuration.webExtensionController = owner.controller
            let tab = Tab(configuration: configuration, factory: .webKitOnly)
            browser.prepare(tab)
            requireNativeWebKitFixture(tab, "ExtensionPeekFrontTabTests").loadHTMLString("<!doctype html><title>\(name)</title>", baseURL: Self.page(name))
            return tab
        }
        let under = tab("under")
        browser.lay([under])
        browser.activeID = under.id
        owner.browser = browser
        let window = try #require(owner.window(of: under))
        owner.controller.didFocusWindow(window)

        let probe = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 240), configuration: try #require(context.webViewConfiguration))
        defer { probe.stopLoading() }
        probe.load(URLRequest(url: context.baseURL.appendingPathComponent("probe.html")))
        try #require(try await Loaded.until(10) {
            let ready = (try? await probe.evaluateJavaScript("location.pathname === '/probe.html' && document.readyState === 'complete' && !!chrome.tabs")) as? Bool == true
            return ready && under.address == Self.page("under") && !under.loading && owner.told(under) == browser.windowID
        })
        _ = try await call(probe, """
            globalThis.activated = [];
            chrome.tabs.onActivated.addListener(info => activated.push(info.tabId));
            return JSON.stringify({});
            """)
        // What Bitwarden asks (BrowserApi.getTabFromCurrentWindow).
        func front() async throws -> [String: Any] {
            try await call(probe, """
                const [tab] = await chrome.tabs.query({active: true, currentWindow: true});
                const all = await chrome.tabs.query({currentWindow: true});
                return JSON.stringify({url: tab ? tab.url : null, id: tab ? tab.id : null,
                    urls: all.map(t => t.url), activated});
                """)
        }
        func until(_ url: URL, activations: Int) async throws -> [String: Any] {
            var last: [String: Any] = [:]
            _ = try await Loaded.until(5) {
                last = (try? await front()) ?? [:]
                return last["url"] as? String == url.absoluteString && ((last["activated"] as? [Int])?.count ?? 0) >= activations
            }
            return last
        }

        let before = try await front()
        #expect(before["url"] as? String == Self.page("under").absoluteString)
        let underID = try #require(before["id"] as? Int)

        // A peek, as LinkPeek presents one: a page outside the row, up over the tab it came from.
        let peek = tab("peeked")
        browser.outside.append(peek)
        under.peek = peek
        browser.peeking = peek
        browser.peekFrom = under.id
        defer {
            browser.peeking = nil
            browser.peekFrom = nil
            browser.outside.removeAll { $0 === peek }
        }
        let during = try await until(Self.page("peeked"), activations: 1)
        print("EXTENSION_PEEK_FRONT_DURING " + String(decoding: try JSONSerialization.data(withJSONObject: during, options: [.sortedKeys]), as: UTF8.self))
        #expect(during["url"] as? String == Self.page("peeked").absoluteString)
        let peekID = try #require(during["id"] as? Int)
        #expect(peekID != underID)
        #expect((during["urls"] as? [String])?.contains(Self.page("under").absoluteString) == true)
        #expect((during["activated"] as? [Int])?.last == peekID)
        #expect(owner.adapter(for: peek).isSelected(for: context))
        #expect(!owner.adapter(for: under).isSelected(for: context))
        #expect(owner.adapter(for: peek).indexInWindow(for: context) != NSNotFound)
        #expect(owner.activeAdapter(in: browser)?.tab === peek)

        // Put away: the tab under it is in front again, and told so.
        browser.peeking = nil
        browser.peekFrom = nil
        under.peek = nil
        let after = try await until(Self.page("under"), activations: 2)
        print("EXTENSION_PEEK_FRONT_AFTER " + String(decoding: try JSONSerialization.data(withJSONObject: after, options: [.sortedKeys]), as: UTF8.self))
        #expect(after["url"] as? String == Self.page("under").absoluteString)
        #expect(after["id"] as? Int == underID)
        #expect((after["activated"] as? [Int])?.last == underID)
        #expect(owner.adapter(for: under).isSelected(for: context))
        #expect(!owner.adapter(for: peek).isSelected(for: context))
        withExtendedLifetime((probe, context)) {}
    }
}
