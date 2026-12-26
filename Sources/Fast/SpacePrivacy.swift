import Foundation

// Settings › Spaces › a space › Privacy: choices of this Mac's, each on its
// own (Space.privacy).
//
// - Hide from AI: Yab records everything in the space for you, as in any
//   space (history, the day's threads, suggestions), and gives none of it
//   to an agent or a model. A private tab is hidden from AI too, but it
//   keeps nothing; here you keep it all, and only AI is kept out.
//
// Each rides one gate. A tab: Browser.whyHiddenFromAI, which a private tab
// answers too. The diary: a Diary.Reader, which every read for AI passes. A
// model: AIUse.allows, given the tab or space it is about to use. A site
// hidden from AI in every space (HiddenSites) rides the same three.

struct SpacePrivacy: OptionSet, Codable, Hashable {
    let rawValue: Int

    static let hiddenFromAI = SpacePrivacy(rawValue: 1 << 0)

    /// Taken from the list as it is read or written (Spaces.read, write):
    /// the diary's queue and the agents' read it, not only the main thread.
    static func take(_ list: [Space]) {
        AIUse.hiddenSpaces = Set(list.filter { $0.has(.hiddenFromAI) }.map(\.id.uuidString))
    }
}

extension Space {
    func has(_ choice: SpacePrivacy) -> Bool { privacy?.contains(choice) == true }
}

/// Why AI is not given a tab.
enum HiddenFromAI {
    /// A private tab: to an agent it isn't there.
    case privateTab
    /// A tab in a space hidden from AI: refused, and told why.
    case space
    /// A page on a site hidden from AI (HiddenSites), in any space: refused,
    /// and told why. An agent's own tab too, once it is on one.
    case site

    /// By a choice of the person's, not because the tab is private: the tab
    /// is there to an agent, and refused.
    var chosen: Bool { self != .privateTab }

    /// What an agent hears for it; nil for a private tab, which isn't there.
    var told: String? {
        switch self {
        case .privateTab: return nil
        case .space: return Self.refusal
        case .site: return Self.siteRefusal
        }
    }

    /// The same, in a line to the person.
    var line: String { self == .site ? "This site is hidden from AI." : "This space is hidden from AI." }

    /// What an agent hears for a page on such a site, to open or to read.
    static let siteRefusal = "the person hides this site from AI in every space: an agent can't open, read or use its pages. A tab of yours that landed there can go to another site (navigate) or be closed. Don't look for another way in; say so in your answer."

    /// What an agent hears for a tab in such a space, or a tab of its own
    /// signed in as one.
    static let refusal = "the person hides this tab's space from AI: an agent can't see or use its tabs. Ask them to move the page to another space. A tab of yours with that space's sign-ins can only be closed."

    /// What an agent hears for opening or reading in one.
    static let spaceRefusal = "the person hides that space from AI: an agent can't open pages or use its sign-ins there. Use another space."
}

extension Browser {
    /// Why no agent or model is given this tab, or nil when it may be. A
    /// page on a site hidden from AI, whoever's the tab. For its space, not
    /// a pin every space shares, nor an agent's own tab, which is no space's
    /// row and works on in whichever space is on screen (never one hidden
    /// from AI: agentHome), unless it is signed in as a hidden one. A
    /// person's tab an agent took along counts by the space it came from.
    func whyHiddenFromAI(_ tab: Tab?) -> HiddenFromAI? {
        guard let tab else { return nil }
        if tab.shy { return .privateTab }
        if tab.onHiddenSite { return .site }
        if tab.bench { return hidesSignIns(of: tab) ? .space : nil }
        guard tab.everywhere == nil, let id = tab.homeSpace ?? spaceHolding(tab) else { return nil }
        return hidesFromAI(space: id) ? .space : nil
    }

    /// The one question before an agent or a model is given a tab.
    func hiddenFromAI(_ tab: Tab?) -> Bool { whyHiddenFromAI(tab) != nil }

    /// This window's list says so, or the one last written by any window.
    func hidesFromAI(space id: UUID) -> Bool {
        spaces.contains { $0.id == id && $0.has(.hiddenFromAI) } || AIUse.hides(id.uuidString)
    }

    /// A live folder of a site hidden from AI, or of a space that is.
    func hidesFromAI(_ live: Live, space: UUID?) -> Bool {
        space.map { hidesFromAI(space: $0) } == true || HiddenSites.names(live.host) || AIUse.hidesSite(host: LiveSource.of(live.source)?.site)
    }

    /// The same for a folder as an ordinary one: a live folder is among
    /// those too, and one in it goes with it.
    func hidesFromAI(_ nest: Nest, space: UUID?) -> Bool {
        nest.chain.contains { $0.live.map { hidesFromAI($0, space: space) } == true }
    }

    /// The folder an agent is told a tab is in: a tab of another site in a
    /// hidden live folder is told of, without it.
    func nestForAI(_ tab: Tab) -> Nest? {
        tab.nest.flatMap { hidesFromAI($0, space: tab.homeSpace ?? spaceHolding(tab)) ? nil : $0 }
    }

    /// An agent's tab opened with a space's own sign-ins before that space
    /// was hidden keeps them for as long as it is open. Not the shared
    /// sign-ins, nor those another space, not hidden, signs in with too.
    private func hidesSignIns(of tab: Tab) -> Bool {
        guard !AIUse.hiddenSpaces.isEmpty || spaces.contains(where: { $0.has(.hiddenFromAI) }),
              let own = Spaces.ownSpace(of: tab.store) else { return false }
        let signedIn = spaces.filter { $0.ownSignIns && Spaces.signIn(of: $0.id) == own }
        return signedIn.isEmpty ? hidesFromAI(space: own) : signedIn.allSatisfy { hidesFromAI(space: $0.id) }
    }

    /// Where an agent's page goes when it names no space: the one on
    /// screen, unless that is hidden from AI, whose sign-ins it would use;
    /// then the first that isn't. Nil when every space is.
    func spaceForAgent(_ named: UUID?) -> UUID?? {
        guard named == nil, hidesFromAI(space: spaceID) else { return .some(named) }
        guard let open = spaces.first(where: { !hidesFromAI(space: $0.id) }) else { return nil }
        return .some(open.id)
    }

    /// Where an agent's tab is kept while a space hidden from AI is on
    /// screen, as a tab signed in as a space's own sign-ins is kept in that
    /// space: the space it was opened for (spaceForAgent), or the first not
    /// hidden. Its row is never a hidden space's, whose tabs the person
    /// reads as theirs alone, and a sign-in handed to them there would be
    /// made in a tab they can't tell from one of that space's.
    func agentHome(for tab: Tab) -> Space? {
        if let id = tab.assistantSpace, !hidesFromAI(space: id), let opened = spaces.first(where: { $0.id == id }) { return opened }
        return spaces.first { !hidesFromAI(space: $0.id) }
    }

    /// Going from a space into one hidden from AI: the tabs that would go
    /// along (travels) and are an agent's, its own or one of yours it is at
    /// work in. They stay in the space left; an agent's own takes it for
    /// its home (assistantSpace), so it stays there from then on.
    func keptOut(goingTo id: UUID) -> [Tab] {
        guard hidesFromAI(space: id), !hidesFromAI(space: spaceID) else { return [] }
        let out = tabs.filter { travels($0) && ($0.bench || Browser.hosts($0)) }
        for tab in out where tab.bench { tab.assistantSpace = spaceID }
        return out
    }

    /// Settings › Spaces › Privacy. Hide from AI writes the day notes
    /// agents read again, the space's threads out of them or back in.
    func setPrivacy(_ id: UUID, _ choice: SpacePrivacy, _ on: Bool) {
        guard let at = spaces.firstIndex(where: { $0.id == id }), spaces[at].has(choice) != on else { return }
        var privacy = spaces[at].privacy ?? []
        if on { privacy.insert(choice) } else { privacy.remove(choice) }
        spaces[at].privacy = privacy.isEmpty ? nil : privacy
        Spaces.write(spaces)
        guard choice == .hiddenFromAI else { return }
        PageWatches.shared.objectWillChange.send()
        Diary.shared.rewriteDayNotes(keptFrom: Diary.Reader(hidden: [id.uuidString]))
    }
}

extension Tab {
    /// Why AI is not given it, in whichever window holds it: for the places
    /// that ask of a tab alone.
    @MainActor var whyHiddenFromAI: HiddenFromAI? {
        if shy { return .privateTab }
        if onHiddenSite { return .site }
        return BrowserWindows.shared.browsers.lazy.compactMap { $0.whyHiddenFromAI(self) }.first
    }

    @MainActor var hiddenFromAI: Bool { whyHiddenFromAI != nil }

    /// Its page is on a site hidden from AI: the one it is going to, or the
    /// one still shown until that arrives.
    @MainActor var onHiddenSite: Bool {
        guard !AIUse.hiddenSites.isEmpty else { return false }
        return [address, pending, builtPage?.url, builtPage?.committedURL].contains { AIUse.hidesSite(of: $0) }
    }
}

extension AIUse {
    /// `allows`, and the tab is not in a space hidden from AI, nor on a site
    /// that is. A private tab is the caller's to weigh: some models may
    /// still read one on this Mac.
    @MainActor static func allows(_ use: Use, for tab: Tab?) -> Bool {
        allows(use) && tab?.whyHiddenFromAI?.chosen != true
    }

    static func allows(_ use: Use, space: UUID?) -> Bool { allows(use, space: space?.uuidString) }
}

extension Diary {
    /// Who a read of the diary is for. The person reads it all; anything
    /// that goes to an agent or a model reads as `.ai`, which leaves out
    /// every page a visit in a space hidden from AI reached, even one also
    /// opened elsewhere: a page's title and words are one row, not one per
    /// space. So is every page of a site hidden from AI. A thread holding
    /// such a page is left out too, as its name may be that page's title.
    struct Reader: Sendable, Equatable {
        /// The spaces whose pages it is not given.
        let hidden: Set<String>
        /// The sites whose pages it is not given, whichever space opened them.
        var sites: Set<String> = []

        static let person = Reader(hidden: [])
        static var ai: Reader { Reader(hidden: AIUse.hiddenSpaces, sites: Set(AIUse.hiddenSites)) }

        /// SQL true for a page it may read, by the page's key column.
        func page(_ key: String) -> String {
            all ? "1" : "\(key) NOT IN (\(heldKeys))"
        }

        /// SQL true for a thread it may read, by the thread's id column.
        func thread(_ id: String) -> String {
            all ? "1" : "\(id) NOT IN (SELECT thread FROM visits WHERE thread IS NOT NULL AND key IN (\(heldKeys)))"
        }

        /// Nothing is kept from it.
        private var all: Bool { hidden.isEmpty && sites.isEmpty }

        private var heldKeys: String {
            var held: [String] = []
            if !hidden.isEmpty { held.append("SELECT key FROM visits WHERE space IN (" + hidden.sorted().map(Self.quoted).joined(separator: ", ") + ")") }
            // The site and every name under it, as AIUse.hidesSite matches a host.
            if !sites.isEmpty {
                held.append("SELECT key FROM pages WHERE " + sites.sorted().map { site in
                    "substr('.' || rtrim(host, '.'), -\(site.unicodeScalars.count + 1)) = \(Self.quoted("." + site))"
                }.joined(separator: " OR "))
            }
            return held.joined(separator: " UNION ")
        }

        private static func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "''") + "'" }
    }
}
