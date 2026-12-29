import Foundation

/// A feed's sections ("Футбол", "Политика"), read off the article links:
/// one big feed is dozens of rubrics (Dir.bg: 89 in a 1 600-article
/// backlog, football alone 208), and group-by-source splits such a feed
/// into one block per section so a whole rubric is one decision.
///
/// The key is the link's host and first path segment
/// ("corner.dir.bg/futbol", "capital.bg/biznes"): every article already has
/// it, where a `<category>` would only exist for articles ingested after
/// the parser learned to read it, and some feeds put a number there
/// (Капитал: `<category>2274</category>`). The category, when it is text,
/// only names the key (`AppStore.sectionLabels`, learned from every fetch).
enum Sections {
    /// Smaller sections stay together in the feed's "Other" block.
    static let minimumSize = 5

    private static var keyCache: [URL: String?] = [:]

    /// Nil for a link with no section in it (a bare slug, a non-web URL).
    static func key(for link: URL?) -> String? {
        guard let link else { return nil }
        if let cached = keyCache[link] { return cached }
        let key = computeKey(link)
        if keyCache.count > 20_000 { keyCache.removeAll() }
        keyCache[link] = key
        return key
    }

    private static func computeKey(_ link: URL) -> String? {
        guard let scheme = link.scheme?.lowercased(), scheme == "http" || scheme == "https",
              var host = link.host?.lowercased() else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        let parts = link.path.split(separator: "/")
        // the last segment is the article itself
        guard parts.count >= 2 else { return nil }
        return host + "/" + parts[0].lowercased()
    }

    /// A readable stand-in until a fetch names the section: "energien pazar".
    static func slugLabel(_ key: String) -> String {
        let slug = key.split(separator: "/").last.map(String.init) ?? key
        let words = slug.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    /// A `<category>` worth showing: text, not an id, of a sane length.
    static func cleanCategory(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 40, value.contains(where: \.isLetter) else { return nil }
        return value
    }

    /// A feed without sections is split by age only when it has piled up.
    static let datedMinimum = 40

    /// One feed's articles as age buckets, newest first: today, the six
    /// days before it, the week before that, then calendar months. For a
    /// feed whose links carry no section (Булевард България: 720 articles
    /// under /articles/, one block) age is the only thing every article
    /// has, and "everything from October" is one decision. `date` is the
    /// article's place in the list (its story's newest article, so a story
    /// is never cut in two by a bucket's edge). Nil below `datedMinimum`
    /// or when everything is of one age.
    static func dateBuckets(_ articles: [Article], now: Date = Date(), calendar: Calendar = .current,
                            date: (Article) -> Date = { $0.published }) -> [(key: String, label: String, articles: [Article])]? {
        guard articles.count >= datedMinimum else { return nil }
        let today = calendar.startOfDay(for: now)
        guard let week = calendar.date(byAdding: .day, value: -6, to: today),
              let lastWeek = calendar.date(byAdding: .day, value: -13, to: today) else { return nil }
        // English like the rest of the interface, whatever the Mac's region
        var english = calendar
        english.locale = Locale(identifier: "en_US")
        let months = english.standaloneMonthSymbols
        let thisMonth = calendar.dateComponents([.year, .month], from: now)
        var order: [String] = []
        var buckets: [String: (label: String, start: Date, articles: [Article])] = [:]
        for article in articles {
            let at = date(article)
            let key: String, label: String, start: Date
            if at >= today {
                (key, label, start) = ("@today", "Today", today)
            } else if at >= week {
                (key, label, start) = ("@week", "This Week", week)
            } else if at >= lastWeek {
                (key, label, start) = ("@lastweek", "Last Week", lastWeek)
            } else {
                let month = calendar.dateComponents([.year, .month], from: at)
                let (y, m) = (month.year ?? 0, month.month ?? 1)
                key = String(format: "@%04d-%02d", y, m)
                let name = months.indices.contains(m - 1) ? months[m - 1] : key
                if month == thisMonth {
                    label = "Earlier in \(name)"
                } else {
                    label = y == thisMonth.year ? name : "\(name) \(y)"
                }
                start = calendar.date(from: month) ?? .distantPast
            }
            if buckets[key] == nil {
                order.append(key)
                buckets[key] = (label, start, [])
            }
            buckets[key]?.articles.append(article)
        }
        guard order.count >= 2 else { return nil }
        return order.sorted { (buckets[$0]?.start ?? .distantPast) > (buckets[$1]?.start ?? .distantPast) }
            .compactMap { key in buckets[key].map { (key: key, label: $0.label, articles: $0.articles) } }
    }

    /// One feed's articles (newest first) as section buckets, largest
    /// first, the small sections and section-less links together at the
    /// end under an empty key. Nil when that would be a single bucket: the
    /// feed then stays one block.
    static func buckets(_ articles: [Article]) -> [(key: String, articles: [Article])]? {
        var order: [String] = []
        var bySection: [String: [Article]] = [:]
        for article in articles {
            let key = Self.key(for: article.link) ?? ""
            if bySection[key] == nil { order.append(key) }
            bySection[key, default: []].append(article)
        }
        let big = order.filter { !$0.isEmpty && (bySection[$0]?.count ?? 0) >= minimumSize }
        let bigSet = Set(big)
        let rest = articles.filter { !bigSet.contains(Self.key(for: $0.link) ?? "") }
        guard big.count + (rest.isEmpty ? 0 : 1) >= 2 else { return nil }
        // stable: equal counts keep the order of their newest article
        let rank = Dictionary(uniqueKeysWithValues: big.enumerated().map { ($1, $0) })
        var result = big.sorted {
            let a = bySection[$0]?.count ?? 0, b = bySection[$1]?.count ?? 0
            return a == b ? (rank[$0] ?? 0) < (rank[$1] ?? 0) : a > b
        }.map { (key: $0, articles: bySection[$0] ?? []) }
        if !rest.isEmpty { result.append((key: "", articles: rest)) }
        return result
    }
}
