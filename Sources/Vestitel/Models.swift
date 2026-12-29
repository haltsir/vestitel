import Foundation

// MARK: - Feed

enum FeedKind: String, Codable {
    case rss
    /// A source that lives on this Mac: another app or a script posting
    /// "things that happened" through the events drop folder or the
    /// vestitel:// URL scheme (see LocalSources.swift). Never fetched; its
    /// URL is a synthetic vestitel://source/<slug> that only serves as a
    /// stable identity (article ids, sync matching, colour).
    case local
}

struct Feed: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var url: URL
    var title: String
    var addedAt: Date = Date()
    var lastFetched: Date? = nil
    var lastError: String? = nil
    /// Index into SourcePalette; nil = automatic (derived from the URL).
    var colorIndex: Int? = nil
    /// nil = rss (older state files decode tolerantly).
    var kind: FeedKind? = nil

    var isLocal: Bool { kind == .local }

    /// Host to look a favicon up for; nil when the feed has no site (local
    /// sources would otherwise resolve to the synthetic URL's host).
    var faviconHost: String? { isLocal ? nil : url.host }
}

// MARK: - Article

enum ArticleState: String, Codable {
    case inbox      // visible in the inbox (unread or read-and-counting-down)
    case cleared    // cleared; recoverable for 24h, then purged
}

struct Article: Identifiable, Codable, Hashable {
    var id: String              // stable: feed URL + guid/link
    var feedID: UUID
    var sourceTitle: String
    var title: String
    var link: URL?
    var summary: String?
    var imageURL: URL? = nil
    var published: Date
    var fetchedAt: Date
    /// Why a local source posted this ("last stock", "price drop"), shown as
    /// a chip in the row; nil for feed articles and events without one.
    var tag: String? = nil
    /// SF Symbol drawn next to `tag`; only stored when the name resolved on
    /// the Mac that ingested it, and re-checked before drawing.
    var symbol: String? = nil

    var state: ArticleState = .inbox
    var readAt: Date? = nil     // set when clicked; auto-clears 15 min later
    var clearedAt: Date? = nil  // set when cleared; purged 24h later
    /// The muted keyword that sent this article straight to Cleared, so the
    /// Cleared tab can show what the filters caught. nil = cleared by hand
    /// or by the read countdown.
    var filteredBy: String? = nil
    /// When the user last put this article back in the inbox. Sync treats
    /// it as the latest action on the article: a remote cleared or read
    /// record older than it is stale and does not re-clear the article
    /// here, and a remote restore newer than the local clear restores it.
    var restoredAt: Date? = nil

    var isRead: Bool { readAt != nil }
    var isFiltered: Bool { filteredBy != nil }
}

// MARK: - Archive

struct ArchiveEntry: Identifiable, Codable, Hashable {
    var id: String              // article id
    var title: String
    var link: URL?
    var sourceTitle: String
    var openedAt: Date
}

// MARK: - Bookmarks

struct BookmarkEntry: Identifiable, Codable, Hashable {
    var id: String              // article id
    var title: String
    var link: URL?
    var sourceTitle: String
    var bookmarkedAt: Date
}

// MARK: - Smart inbox

/// One rule of a smart inbox: the article's source must be one of
/// `sourceURLs` (or the list is empty) AND its title/summary must contain
/// any (or, with `matchAllKeywords`, every) keyword (or there are none).
/// Sources are referenced by feed URL, not id, so exports and the other
/// Mac resolve them.
struct SmartInboxFilter: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var keywords: [String] = []
    var matchAllKeywords: Bool = false
    var sourceURLs: [URL] = []

    init(id: UUID = UUID(), keywords: [String] = [],
         matchAllKeywords: Bool = false, sourceURLs: [URL] = []) {
        self.id = id
        self.keywords = keywords
        self.matchAllKeywords = matchAllKeywords
        self.sourceURLs = sourceURLs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        keywords = try c.decodeIfPresent([String].self, forKey: .keywords) ?? []
        matchAllKeywords = try c.decodeIfPresent(Bool.self, forKey: .matchAllKeywords) ?? false
        sourceURLs = try c.decodeIfPresent([URL].self, forKey: .sourceURLs) ?? []
    }

    /// No constraints at all (matches everything; dropped on save).
    var isEmpty: Bool { keywords.isEmpty && sourceURLs.isEmpty }

    /// One-line description of this filter's rules, for Settings.
    func summary(feedTitles: (URL) -> String?) -> String {
        var parts: [String] = []
        if !keywords.isEmpty {
            parts.append((matchAllKeywords ? "all of: " : "any of: ") + keywords.joined(separator: ", "))
        }
        if !sourceURLs.isEmpty {
            let names = sourceURLs.compactMap(feedTitles)
            parts.append(names.isEmpty ? "\(sourceURLs.count) sources" : "from " + names.joined(separator: ", "))
        }
        return parts.joined(separator: " · ")
    }
}

/// A user-defined view over the inbox, like Mail's smart mailboxes: an
/// article belongs when it matches ANY of the `filters` (or there are
/// none). Repeating a rule kind across filters is the way to OR them:
/// two source filters mean "from either source".
struct SmartInbox: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    var filters: [SmartInboxFilter] = []

    init(id: UUID = UUID(), name: String, filters: [SmartInboxFilter] = []) {
        self.id = id
        self.name = name
        self.filters = filters
    }

    /// Pre-1.11 files carry one implicit filter's fields at the top level.
    private enum LegacyKeys: String, CodingKey {
        case keywords, matchAllKeywords, sourceURLs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Smart Inbox"
        if let filters = try c.decodeIfPresent([SmartInboxFilter].self, forKey: .filters) {
            self.filters = filters
        } else {
            let l = try decoder.container(keyedBy: LegacyKeys.self)
            let legacy = SmartInboxFilter(
                keywords: try l.decodeIfPresent([String].self, forKey: .keywords) ?? [],
                matchAllKeywords: try l.decodeIfPresent(Bool.self, forKey: .matchAllKeywords) ?? false,
                sourceURLs: try l.decodeIfPresent([URL].self, forKey: .sourceURLs) ?? []
            )
            filters = legacy.isEmpty ? [] : [legacy]
        }
    }

    /// One-line description of the rules, for Settings.
    func summary(feedTitles: (URL) -> String?) -> String {
        let parts = filters.filter { !$0.isEmpty }.map { $0.summary(feedTitles: feedTitles) }
        return parts.isEmpty ? "Everything (no rules yet)" : parts.joined(separator: ", or ")
    }
}

// MARK: - Topic group

struct TopicGroup: Identifiable {
    var id: String
    var headline: String?       // nil for singleton groups
    var articles: [Article]
    /// Set when the group is "everything from this feed" (group-by-source
    /// mode) rather than a same-story cluster: the block then shows the
    /// source mark and colour, no banner, and one row style for all.
    var sourceFeedID: UUID? = nil
    /// The section a section block holds (`Sections.key`); nil for a whole
    /// feed, a feed's "Other" block and topic groups.
    var sectionKey: String? = nil
    /// In a source, section or date block: the story each article belongs
    /// to (`StoryThread`), for articles whose story has another article in
    /// the block. Such articles are adjacent in `articles`.
    var threads: [String: StoryThread] = [:]

    var newest: Date { articles.map(\.published).max() ?? .distantPast }
}

/// A story inside a source block: one outlet coming back to the same event
/// (the first report, the arrest, the court hearing). The topic grouping
/// finds these whatever the list is grouped by; group by source only keeps
/// them together and names them.
struct StoryThread: Equatable {
    /// Tells two stories apart; not stable across regroupings.
    var key: String
    var label: String
}

// MARK: - Settings

struct AppSettings: Codable, Equatable {
    var refreshMinutes: Int = 15
    var groupingEnabled: Bool = true
    /// 0...1 — higher groups more aggressively (looser similarity threshold)
    var groupingSensitivity: Double = 0.5
    var maxArticlesPerFeed: Int = 50
    /// When true, items published more than `maxArticleAgeDays` ago are never
    /// added to the inbox (marked seen instead). Keeps a slow feed's long
    /// back catalogue from resurfacing once its seen entries expire. Local
    /// sources are exempt.
    var skipOldArticles: Bool = false
    var maxArticleAgeDays: Int = 30
    /// A big, always-visible copy of the Inbox on the desktop (a borderless
    /// window under every other window): huge titles, new articles slide in
    /// on top as they arrive. Per-Mac, like the frame it remembers.
    var desktopWidgetEnabled: Bool = false
    /// Title point size in the desktop widget; the meta line scales with it.
    var desktopWidgetTitleSize: Double = 32
    /// Last window frame (x, y, width, height in points), so the widget
    /// comes back where it was left. With `desktopWidgetScreen` set, x and
    /// y are relative to that screen's origin; without it (frames saved
    /// before 1.24) they are global. Never synced: screens differ.
    var desktopWidgetFrame: [Double]? = nil
    /// The screen `desktopWidgetFrame` is relative to (`NSScreen.stableKey`).
    /// Global coordinates are re-based whenever a display sleeps, wakes or
    /// unplugs (a side display alone sits at 0,0), so a global frame can
    /// name the wrong display after a wake; a screen plus an offset can't.
    var desktopWidgetScreen: String? = nil
    /// When true the menu bar icon may use colour (new-article signal,
    /// popover-open head, arrival animation); when false it is strictly
    /// monochrome in every state.
    var allowColoredIcon: Bool = true
    var compactRows: Bool = false
    /// Inbox shown as one block per source (feed) instead of topic groups;
    /// toggled from the Inbox header. Topic grouping is not applied while
    /// this is on.
    var groupBySource: Bool = false
    /// Absolute path of a cloud-synced folder shared between Macs (Google
    /// Drive etc.); nil = sync off. Each machine writes only its own
    /// vestitel-<machineID>.json there and merges the others'.
    var syncFolderPath: String? = nil
    /// When true (and a sync folder is set) this Mac shares its preferences
    /// through its sync document and adopts the newest change from other
    /// Macs that also have this on. Per-machine, like the folder path.
    var syncPreferences: Bool = false
    /// Check GitHub releases once a day and install a signed newer build
    /// while the app is idle (see Updater.swift).
    var autoUpdateEnabled: Bool = true
    /// Articles whose title or summary contains one of these (case-
    /// insensitive substring) never reach the Inbox: they are cleared on
    /// arrival, tagged with the keyword, and reviewable in the Cleared tab.
    var mutedKeywords: [String] = []
    /// Sections (`Sections.key`, "corner.dir.bg/basketbol") whose articles
    /// are cleared on arrival like a muted keyword's.
    var mutedSections: [String] = []
    /// User-defined filtered views of the inbox, in display order: the
    /// first ones get subtabs, the rest go into the "More" menu.
    var smartInboxes: [SmartInbox] = []
    /// Ask Claude Haiku to refine topic groups: after each refresh the new
    /// arrivals and the recent inbox are sent to Anthropic's API and its
    /// same-story verdicts become extra links for the grouper (see
    /// GroupingAssistant.swift). Off by default; needs an API key, which is
    /// stored per Mac next to the state file and never synced. Per-machine
    /// like the key: a Mac without a key would otherwise show the toggle on
    /// and do nothing.
    var aiGroupingEnabled: Bool = false
    /// Sync directly with paired devices on the same network (PeerSync.swift):
    /// this Mac listens, advertises itself through Bonjour and exchanges
    /// its sync document with the devices it was paired with. Per-machine.
    var peerSyncEnabled: Bool = false
    /// Let paired devices reach this Mac from other networks: ask the router
    /// to forward the listener's port and announce the outside address to
    /// paired devices (PortMapper.swift). Per-machine, off by default: it
    /// puts the listener on the internet.
    var peerOutsideAccess: Bool = false
    /// "host" or "host:port" to announce instead of what the router reports
    /// (a dynamic-DNS name, a fixed address, a port forwarded by hand).
    var peerOutsideAddress: String = ""

    init() {}

    // Tolerant decoding: missing keys (older state files / exports) fall back
    // to defaults instead of failing the whole state load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        refreshMinutes = try c.decodeIfPresent(Int.self, forKey: .refreshMinutes) ?? 15
        groupingEnabled = try c.decodeIfPresent(Bool.self, forKey: .groupingEnabled) ?? true
        groupingSensitivity = try c.decodeIfPresent(Double.self, forKey: .groupingSensitivity) ?? 0.5
        maxArticlesPerFeed = try c.decodeIfPresent(Int.self, forKey: .maxArticlesPerFeed) ?? 50
        skipOldArticles = try c.decodeIfPresent(Bool.self, forKey: .skipOldArticles) ?? false
        maxArticleAgeDays = try c.decodeIfPresent(Int.self, forKey: .maxArticleAgeDays) ?? 30
        desktopWidgetEnabled = try c.decodeIfPresent(Bool.self, forKey: .desktopWidgetEnabled) ?? false
        desktopWidgetTitleSize = try c.decodeIfPresent(Double.self, forKey: .desktopWidgetTitleSize) ?? 32
        desktopWidgetFrame = try c.decodeIfPresent([Double].self, forKey: .desktopWidgetFrame)
        desktopWidgetScreen = try c.decodeIfPresent(String.self, forKey: .desktopWidgetScreen)
        allowColoredIcon = try c.decodeIfPresent(Bool.self, forKey: .allowColoredIcon) ?? true
        compactRows = try c.decodeIfPresent(Bool.self, forKey: .compactRows) ?? false
        groupBySource = try c.decodeIfPresent(Bool.self, forKey: .groupBySource) ?? false
        syncFolderPath = try c.decodeIfPresent(String.self, forKey: .syncFolderPath)
        syncPreferences = try c.decodeIfPresent(Bool.self, forKey: .syncPreferences) ?? false
        autoUpdateEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoUpdateEnabled) ?? true
        mutedKeywords = try c.decodeIfPresent([String].self, forKey: .mutedKeywords) ?? []
        mutedSections = try c.decodeIfPresent([String].self, forKey: .mutedSections) ?? []
        smartInboxes = try c.decodeIfPresent([SmartInbox].self, forKey: .smartInboxes) ?? []
        aiGroupingEnabled = try c.decodeIfPresent(Bool.self, forKey: .aiGroupingEnabled) ?? false
        peerSyncEnabled = try c.decodeIfPresent(Bool.self, forKey: .peerSyncEnabled) ?? false
        peerOutsideAccess = try c.decodeIfPresent(Bool.self, forKey: .peerOutsideAccess) ?? false
        peerOutsideAddress = try c.decodeIfPresent(String.self, forKey: .peerOutsideAddress) ?? ""
    }

    static let readClearInterval: TimeInterval = 15 * 60       // 15 minutes
    static let clearedRetention: TimeInterval = 24 * 60 * 60   // 24 hours
    /// How long a seen id outlives the last fetch that still listed the
    /// item (ingest refreshes the date on every fetch), so purged articles
    /// never resurrect while a feed keeps carrying them.
    static let seenRetention: TimeInterval = 30 * 24 * 60 * 60
    /// Bounds for `maxArticleAgeDays`.
    static let articleAgeDaysRange = 1...365
    /// Bounds for `desktopWidgetTitleSize`, in points.
    static let widgetTitleSizeRange = 16...96
}

// MARK: - Import/export document

struct SettingsExport: Codable {
    var app: String = "Vestitel"
    var version: Int = 1
    var exportedAt: Date = Date()
    var settings: AppSettings
    var feeds: [ExportedFeed]

    struct ExportedFeed: Codable {
        var url: URL
        var title: String
        var colorIndex: Int? = nil
        var kind: FeedKind? = nil
    }
}
