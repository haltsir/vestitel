import Foundation
import Testing
@testable import Vestitel

@MainActor @Suite struct TriageTests {
    private let feed = UUID()

    private func article(_ id: String, _ link: String?, feed: UUID? = nil, minutesAgo: Int = 0) -> Article {
        Article(id: id, feedID: feed ?? self.feed, sourceTitle: "Dir.bg", title: id, link: link.flatMap(URL.init(string:)),
                summary: nil, published: Date().addingTimeInterval(-Double(minutesAgo) * 60), fetchedAt: Date())
    }

    @Test func sectionKeyIsHostAndFirstSegment() {
        func key(_ s: String) -> String? { Sections.key(for: URL(string: s)) }
        #expect(key("https://corner.dir.bg/futbol/ludogorets-s-istoricheski-perdah") == "corner.dir.bg/futbol")
        #expect(key("https://www.capital.bg/biznes/imoti/2026/10/13/4960241_cenite/?ref=rss") == "capital.bg/biznes")
        #expect(key("https://svobodnatochka.bg/novini/ungariya-otmeni/") == "svobodnatochka.bg/novini")
        // nothing but the article itself, or not a web link
        #expect(key("https://www.microids.com/k-pop-rising/") == nil)
        #expect(key("svlachishte://torrent/c726e8ead800") == nil)
        #expect(Sections.key(for: nil) == nil)
        #expect(Sections.slugLabel("business.dir.bg/energien-pazar") == "Energien pazar")
    }

    @Test func categoryNamesASectionOnlyWhenItIsText() {
        #expect(Sections.cleanCategory(" Футбол ") == "Футбол")
        #expect(Sections.cleanCategory("2274") == nil)
        #expect(Sections.cleanCategory("") == nil && Sections.cleanCategory(nil) == nil)
    }

    @Test func parserReadsTheFirstCategory() throws {
        let rss = """
        <rss version="2.0"><channel><title>T</title>
        <item><title>A</title><category>Тенис</category><category>Спорт</category><link>https://corner.dir.bg/tenis/a</link></item>
        <item><title>B</title><link>https://corner.dir.bg/tenis/b</link></item>
        </channel></rss>
        """
        let items = try FeedParser.parse(data: Data(rss.utf8)).items
        #expect(items.map(\.category) == ["Тенис", nil])
        let atom = """
        <feed xmlns="http://www.w3.org/2005/Atom"><title>T</title>
        <entry><title>A</title><id>1</id><category term="news" label="Новини"/><link href="https://x.bg/novini/a"/></entry>
        <entry><title>B</title><id>2</id><category term="news"/><link href="https://x.bg/novini/b"/></entry>
        </feed>
        """
        #expect(try FeedParser.parse(data: Data(atom.utf8)).items.map(\.category) == ["Новини", "news"])
    }

    @Test func aFeedSplitsIntoItsLargeSections() {
        var articles: [Article] = []
        for n in 0..<7 { articles.append(article("f\(n)", "https://corner.dir.bg/futbol/f\(n)")) }
        for n in 0..<5 { articles.append(article("p\(n)", "https://dnes.dir.bg/politika/p\(n)")) }
        for n in 0..<2 { articles.append(article("r\(n)", "https://vkusotii.dir.bg/retsepti/r\(n)")) }
        articles.append(article("bare", "https://dir.bg/bare"))
        // newest first overall, politics leading
        articles.swapAt(0, 7)
        let groups = AppStore.sourceGroups(articles, labels: ["corner.dir.bg/futbol": "Футбол"])
        #expect(groups.map(\.headline) == ["Dir.bg · Футбол", "Dir.bg · Politika", "Dir.bg · Other"])
        #expect(groups.map(\.articles.count) == [7, 5, 3])
        #expect(groups.map(\.id) == ["source|\(feed.uuidString)|corner.dir.bg/futbol",
                                     "source|\(feed.uuidString)|dnes.dir.bg/politika",
                                     "source|\(feed.uuidString)|"])
        #expect(groups.allSatisfy { $0.sourceFeedID == feed })
        #expect(Set(groups[2].articles.map(\.id)) == ["r0", "r1", "bare"])
    }

    @Test func sectionsSharingANameShowTheirSubdomain() {
        var articles = (0..<6).map { article("a\($0)", "https://auto.dir.bg/novini/a\($0)") }
        articles += (0..<5).map { article("t\($0)", "https://trip.dir.bg/novini/t\($0)") }
        articles += (0..<5).map { article("f\($0)", "https://corner.dir.bg/futbol/f\($0)") }
        let labels = ["auto.dir.bg/novini": "Новини", "trip.dir.bg/novini": "Новини", "corner.dir.bg/futbol": "Футбол"]
        #expect(AppStore.sourceGroups(articles, labels: labels).map(\.headline)
                == ["Dir.bg · Новини (auto)", "Dir.bg · Новини (trip)", "Dir.bg · Футбол"])
    }

    @Test func aFeedWithOneSectionStaysOneBlock() {
        let other = UUID()
        var articles = (0..<9).map { article("b\($0)", "https://boulevardbulgaria.bg/articles/b\($0)", feed: other) }
        // small sections only: not worth blocks of their own
        articles += (0..<3).map { article("s\($0)", "https://svobodnatochka.bg/novini/s\($0)") }
        articles += (0..<2).map { article("i\($0)", "https://svobodnatochka.bg/istorii/i\($0)") }
        let groups = AppStore.sourceGroups(articles)
        #expect(groups.map(\.id) == ["source|\(other.uuidString)", "source|\(feed.uuidString)"])
        #expect(groups.map(\.articles.count) == [9, 5])
    }

    @Test func aStoryIsAGroupMoreThanOneSourceCovers() {
        let other = UUID()
        let two = TopicGroup(id: "a|b", headline: "h",
                             articles: [article("a", nil), article("b", nil, feed: other)])
        let oneSource = TopicGroup(id: "c|d", headline: "h", articles: [article("c", nil), article("d", nil)])
        let alone = TopicGroup(id: "e", headline: nil, articles: [article("e", nil)])
        #expect(AppStore.isStory(two))
        #expect(!AppStore.isStory(oneSource))
        #expect(!AppStore.isStory(alone))
        // what the view already shows stays: "b" was cleared, "a" is still a story
        let rest = TopicGroup(id: "a", headline: nil, articles: [article("a", nil)])
        #expect(!AppStore.isStory(rest))
        #expect(AppStore.isStory(rest, known: ["a", "b"]))
        // a feed's block is never a story, however it came to be known
        let block = TopicGroup(id: "source|x", headline: "h", articles: [article("a", nil)], sourceFeedID: feed)
        #expect(!AppStore.isStory(block, known: ["a"]))
    }

    @Test func aClearNeverMovesASourceBlock() {
        let other = UUID()
        // Dir.bg's newest article leads, so its block is first
        var articles = [article("d0", "https://dir.bg/d0")]
        articles += (0..<3).map { article("b\($0)", "https://boulevardbulgaria.bg/articles/b\($0)", feed: other) }
        articles.append(article("d1", "https://dir.bg/d1"))
        let before = AppStore.sourceGroups(articles)
        #expect(before.map(\.id) == ["source|\(feed.uuidString)", "source|\(other.uuidString)"])
        // d0 cleared: computed afresh the other feed is the newer one
        let after = AppStore.sourceGroups(Array(articles.dropFirst()))
        #expect(after.map(\.id) == ["source|\(other.uuidString)", "source|\(feed.uuidString)"])
        #expect(AppStore.keepingOrder(after, previous: before.map(\.id)).map(\.id) == before.map(\.id))
        // a feed's section blocks giving way to one block: it takes their place
        let sections = ["source|\(feed.uuidString)|a", "source|\(feed.uuidString)|b", "source|\(other.uuidString)"]
        #expect(AppStore.keepingOrder(after, previous: sections).map(\.id) == before.map(\.id))
    }

    private func group(_ ids: [String], source: Bool = false) -> TopicGroup {
        TopicGroup(id: source ? "source|x" : ids.sorted().joined(separator: "|"), headline: "h",
                   articles: ids.map { article($0, nil) }, sourceFeedID: source ? feed : nil)
    }

    @Test func itemsFollowTheListAsDrawn() {
        let groups = [group(["a"]), group(["b", "c"]), group(["d"], source: true)]
        let open = TriageItem.items(groups: groups, collapsed: [])
        #expect(open.map(\.cursor) == ["a", "group:b|c", "b", "c", "group:source|x", "d"])
        let folded = TriageItem.items(groups: groups, collapsed: ["b|c"])
        #expect(folded.map(\.cursor) == ["a", "group:b|c", "group:source|x", "d"])
    }

    @Test func cursorMovesOnToWhatTookTheClearedItemsPlace() {
        let before = TriageItem.items(groups: [group(["a"]), group(["b", "c", "d"]), group(["e"])], collapsed: [])
        // "b" cleared: the group is now c|d under a new id
        var after = TriageItem.items(groups: [group(["a"]), group(["c", "d"]), group(["e"])], collapsed: [])
        #expect(TriageItem.successor(of: 2, in: before, now: after) == "c")
        // the header itself cleared: on to the next row
        after = TriageItem.items(groups: [group(["a"]), group(["e"])], collapsed: [])
        #expect(TriageItem.successor(of: 1, in: before, now: after) == "e")
        // the last row cleared: back to the one before
        after = TriageItem.items(groups: [group(["a"]), group(["b", "c", "d"])], collapsed: [])
        #expect(TriageItem.successor(of: 5, in: before, now: after) == "d")
        // "a" cleared with the cursor on it and the next group's id unchanged
        after = TriageItem.items(groups: [group(["b", "c", "d"]), group(["e"])], collapsed: [])
        #expect(TriageItem.successor(of: 0, in: before, now: after) == "group:b|c|d")
        // a pair losing a member is a lone row: its old header resolves to the survivor
        let pair = TriageItem.items(groups: [group(["a"]), group(["b", "c"])], collapsed: ["b|c"])
        after = TriageItem.items(groups: [group(["b"])], collapsed: [])
        #expect(TriageItem.successor(of: 0, in: pair, now: after) == "b")
        #expect(TriageItem.successor(of: 0, in: [.article(id: "a", groupID: nil)], now: []) == nil)
    }

    // MARK: Date blocks and stories inside a source block

    /// A fixed noon, so "today" and the month edges do not depend on when
    /// the test runs.
    private var noon: Date {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        return utc.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 12))!
    }
    private func dated(_ id: String, daysAgo: Double) -> Article {
        Article(id: id, feedID: feed, sourceTitle: "Булевард България", title: id,
                link: URL(string: "https://boulevardbulgaria.bg/articles/\(id)"),
                summary: nil, published: noon.addingTimeInterval(-daysAgo * 86_400), fetchedAt: noon)
    }

    /// The real case: 720 articles under /articles/, one block. A large
    /// feed without sections is one block per age, newest first.
    @Test func aLargeFeedWithoutSectionsSplitsByAge() {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        var ages: [Double] = [0.1, 0.2]
        for day in 1...58 { ages.append(Double(day)) }
        ages.append(70)
        let articles = ages.enumerated().map { dated("a\($0)", daysAgo: $1) }
        let buckets = Sections.dateBuckets(articles, now: noon, calendar: utc)
        #expect(buckets?.map(\.label) == ["Today", "This Week", "Last Week", "Earlier in December", "November", "October"])
        #expect(buckets?.map(\.articles.count) == [2, 6, 7, 15, 30, 1])
        #expect(buckets?.map(\.key) == ["@today", "@week", "@lastweek", "@2026-12", "@2026-11", "@2026-10"])
        // a small feed, or one of a single age, stays one block
        #expect(Sections.dateBuckets(Array(articles.prefix(Sections.datedMinimum - 1)), now: noon, calendar: utc) == nil)
        #expect(Sections.dateBuckets((0..<50).map { dated("t\($0)", daysAgo: 0.01 * Double($0)) }, now: noon, calendar: utc) == nil)
        // a month of another year says which
        let old = Sections.dateBuckets(articles + [dated("x", daysAgo: 400)], now: noon, calendar: utc)
        #expect(old?.last?.label == "November 2025")

        let groups = AppStore.sourceGroups(articles, now: noon)
        #expect(groups.count >= 5 && groups.allSatisfy { $0.sourceFeedID == feed && $0.sectionKey == nil })
        #expect(groups.first?.headline == "Булевард България · Today")
        #expect(groups.first?.id == "source|\(feed.uuidString)|@today")
    }

    /// One outlet coming back to an event: the story's articles stand
    /// together at its newest one, in that one's block, and are named.
    @Test func aStoryStaysTogetherInsideItsSourceBlock() {
        var articles = (0..<50).map { dated("a\($0)", daysAgo: 0.5 + Double($0)) }
        // a1 (yesterday), a9 (last week) and a20 (earlier this month)
        let story = StoryThread(key: "a1", label: "Хуанг пред Конгреса")
        let stories = ["a1": story, "a9": story, "a20": story,
                       // a story whose other article is in another feed: no thread here
                       "a3": StoryThread(key: "a3", label: "Сам")]
        let groups = AppStore.sourceGroups(articles, stories: stories, now: noon)
        let week = groups[1]
        #expect(week.headline == "Булевард България · This Week")
        #expect(week.articles.map(\.id) == ["a1", "a9", "a20", "a2", "a3", "a4", "a5", "a6"])
        #expect(Set(week.threads.keys) == ["a1", "a9", "a20"])
        #expect(groups.dropFirst(2).allSatisfy { g in !g.articles.contains { ["a9", "a20"].contains($0.id) } })
        let runs = week.threadRuns()
        #expect(runs["a1"]?.members?.map(\.id) == ["a1", "a9", "a20"] && runs["a1"]?.label == "Хуанг пред Конгреса")
        #expect(runs["a9"]?.members == nil && runs["a9"]?.isLast == false && runs["a20"]?.isLast == true)
        #expect(runs["a2"] == nil && runs["a3"] == nil)
        // one photo for the story: that of its first article with an image
        #expect(runs["a1"]?.photo == nil)
        var pictured = week
        pictured.articles[1].imageURL = URL(string: "https://x.bg/a9.jpg")
        pictured.articles[2].imageURL = URL(string: "https://x.bg/a20.jpg")
        #expect(pictured.threadRuns().values.allSatisfy { $0.photo?.absoluteString == "https://x.bg/a9.jpg" })
        // narrowed to one article (a smart inbox, the filter) it is a plain row
        var narrowed = week
        narrowed.articles.removeAll { ["a9", "a20"].contains($0.id) }
        #expect(narrowed.threadRuns().isEmpty)

        // A clear never moves it: with the places the list was drawn with,
        // the story stays where it stood when its newest article goes
        // (worked out afresh it would drop to last week, to a9's own date).
        let places = AppStore.storyPlaces(articles, stories: stories)
        #expect(places.keys.sorted() == ["a20", "a9"])
        articles.removeAll { $0.id == "a1" }
        let after = AppStore.sourceGroups(articles, stories: ["a9": story, "a20": story], places: places, now: noon)
        #expect(after[1].articles.map(\.id) == ["a9", "a20", "a2", "a3", "a4", "a5", "a6"])
        let afresh = AppStore.sourceGroups(articles, stories: ["a9": story, "a20": story], now: noon)
        #expect(afresh[1].articles.map(\.id) == ["a2", "a3", "a4", "a5", "a6"])
    }
}
