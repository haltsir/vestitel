import Foundation
import NaturalLanguage

/// Groups articles about the same topic across sources.
///
/// Two signals, either can link a pair of articles:
///  1. Keyword overlap (Jaccard over significant title tokens) — cheap, precise.
///  2. NaturalLanguage sentence-embedding cosine distance — catches paraphrased
///     headlines; gated on sharing at least one significant token to avoid
///     grouping merely same-genre stories.
/// Linked pairs are merged with union-find.
/// Same-story verdicts from outside the heuristics (today: the Claude
/// assist in GroupingAssistant.swift), fed into `TopicGrouper.group` as
/// extra links. `links` holds sorted id pairs joined by "|"
/// (`GroupingHints.key`), `headlines` a label per article id: every
/// member of a story the assist formed carries the same label, so the
/// group keeps it however its membership shifts afterwards.
struct GroupingHints: Equatable {
    var links: Set<String> = []
    var headlines: [String: String] = [:]
    /// Pairs the assist's review pass pulled apart: the heuristics never
    /// link them directly (a third article linked to both can still join
    /// them; groups are small, so that is accepted rather than solved).
    var exclusions: Set<String> = []
    /// Ids a split took the label away from (they left the story that
    /// carried it): applied on merge, before new headlines, never stored.
    var unlabelled: Set<String> = []

    static func key(_ a: String, _ b: String) -> String {
        a < b ? "\(a)|\(b)" : "\(b)|\(a)"
    }

    /// A link and an exclusion for the same pair cannot both stand: the
    /// newest verdict wins.
    mutating func link(_ key: String) {
        exclusions.remove(key)
        links.insert(key)
    }

    mutating func exclude(_ key: String) {
        links.remove(key)
        exclusions.insert(key)
    }

    mutating func merge(_ other: GroupingHints) {
        for key in other.links { link(key) }
        for key in other.exclusions { exclude(key) }
        for id in other.unlabelled { headlines.removeValue(forKey: id) }
        headlines.merge(other.headlines) { _, new in new }
    }

    var isEmpty: Bool { links.isEmpty && headlines.isEmpty && exclusions.isEmpty && unlabelled.isEmpty }

    /// The headline most members of `ids` carry, nil when none does.
    func headline(for ids: [String], plurality: Bool = false) -> String? {
        guard !headlines.isEmpty else { return nil }
        var counts: [String: Int] = [:]
        for id in ids {
            if let headline = headlines[id] { counts[headline, default: 0] += 1 }
        }
        // The label has to be the group's: one most members carry. A
        // plurality among the labelled was enough before, and a group of
        // twenty-one wore the name five of its members had been given.
        guard let best = counts.max(by: { a, b in a.value < b.value || (a.value == b.value && a.key > b.key) }),
              plurality || best.value * 2 > ids.count else { return nil }
        return best.key
    }

    /// Drop everything that refers to an id no longer in `present`.
    mutating func prune(keeping present: Set<String>) {
        func alive(_ key: String) -> Bool {
            let parts = key.split(separator: "|", maxSplits: 1)
            return parts.count == 2 && present.contains(String(parts[0])) && present.contains(String(parts[1]))
        }
        links = links.filter(alive)
        exclusions = exclusions.filter(alive)
        headlines = headlines.filter { present.contains($0.key) }
        unlabelled = unlabelled.filter(present.contains)
    }
}

enum TopicGrouper {

    /// Words too generic to link two stories (words under 3 characters are
    /// dropped before this check, so short glue like "за"/"на"/"of" never
    /// reaches it). English + Bulgarian.
    private static let stopwords: Set<String> = [
        // English: function words
        "the", "and", "for", "with", "that", "this", "from", "have", "has",
        "was", "are", "will", "you", "your", "its", "his", "her", "their",
        "but", "not", "all", "can", "how", "why", "what", "when", "who",
        "new", "says", "said", "after", "into", "over", "out", "about",
        "more", "than", "just", "now", "get", "gets", "here", "there",
        "one", "two", "amid", "may", "could", "would", "should", "been",
        "off", "our", "were", "via", "per", "top", "big",
        "also", "some", "any", "other", "others", "another", "only", "even",
        "ever", "never", "must", "might", "being", "does", "did", "doing",
        "done", "had", "having", "because", "while", "where", "which",
        "whose", "them", "they", "then", "these", "those", "still", "back",
        "again", "against", "during", "between", "around", "through",
        "under", "without", "within", "among", "before", "behind",
        "despite", "due", "since", "until", "toward", "towards", "onto",
        "above", "below", "across", "along", "beyond", "near", "upon",
        "inside", "outside", "beside", "besides", "throughout", "amidst",
        "each", "every", "both", "either", "neither", "although", "though",
        "whether",
        "very", "much", "many", "few", "own", "several", "first", "last",
        "next", "best", "worst", "most", "least", "old", "major",
        "everything", "anything", "nothing", "something", "everyone",
        "anyone", "someone",
        // English: generic verbs
        "make", "makes", "made", "making", "take", "takes", "took", "taken",
        "see", "seen", "look", "looks", "say", "saying", "tell", "tells",
        "told", "show", "shows", "showed", "shown", "announced",
        "announces", "reveals", "revealed",
        // English: news-rubric and quantity noise
        "video", "videos", "photo", "photos", "watch", "live", "news",
        "breaking", "report", "reports", "reported", "latest", "update",
        "updates", "updated", "exclusive", "opinion", "analysis",
        "explained", "million", "billion", "millions", "billions", "percent",
        "year", "years", "day", "days", "week", "weeks", "month", "months",
        "today", "tomorrow", "yesterday", "tonight", "people", "man",
        "woman", "men", "women", "way", "ways", "thing", "things",
        "january", "february", "march", "april", "june", "july", "august",
        "september", "october", "november", "december",
        "including", "dozens", "hundreds", "thousands", "together",
        // Bulgarian: prepositions and conjunctions
        "без", "във", "със", "като", "ако", "или", "нито", "обаче",
        "затова", "защото", "защо", "докато", "след", "преди", "между",
        "върху", "около", "срещу", "заради", "против", "чрез", "освен",
        "според", "въпреки", "относно", "покрай", "тъй", "пък", "ето",
        "най", "през", "включително", "към", "при", "над", "под", "пред",
        "зад", "сред", "край",
        // Bulgarian: pronouns and demonstratives
        "това", "тази", "този", "тези", "онзи", "онази", "онова", "онези",
        "какво", "каква", "какви", "какъв", "кой", "коя", "кое", "кои",
        "кого", "който", "която", "което", "които", "всичко", "всички",
        "всеки", "всяка", "всяко", "него", "нея", "тях", "нас", "вас",
        "ние", "вие", "той", "нещо", "някой", "някоя", "някои", "нищо",
        "никой", "сам", "сама", "само", "себе", "свой", "своя", "свои",
        // Bulgarian: adverbs
        "още", "вече", "също", "дори", "пак", "там", "тук", "къде",
        "кога", "как", "така", "тогава", "сега", "днес", "утре", "вчера",
        "снощи", "много", "малко", "повече", "почти", "живо",
        // Bulgarian: generic verbs
        "има", "имат", "няма", "нямат", "беше", "бяха", "бъде", "бъдат",
        "били", "било", "била", "бил", "съм", "сме", "сте", "иска",
        "искат", "може", "могат", "можем", "трябва", "трябвало", "става",
        "стават", "стана", "станала", "станало", "станаха", "случва",
        "случват", "случи", "случило", "прави", "правят", "направи",
        "каза", "казва", "казват", "казаха", "заяви", "заявиха", "съобщи",
        "съобщиха", "съобщава", "обяви", "обявиха", "обявява", "разкри",
        "разкриха", "разкрива", "показа", "показва", "показват",
        "показаха", "дойде", "идва", "идват", "вижте", "гледайте",
        "очаква", "очакват", "излезе", "излиза", "дава", "дават", "даде",
        "получи", "получава",
        // parliamentary boilerplate: "приеха на първо четене" is how
        // every bill is reported, not what the bill is about
        "прие", "приеха", "приема", "приемат", "приет", "приета", "прието",
        "приети", "приемане", "приемането", "четене", "четенето", "гласува",
        "гласуваха", "гласуване", "гласуването", "одобри", "одобриха",
        "одобрява", "внесе", "внесоха", "внася",
        // Bulgarian: news-rubric and quantity noise
        "видео", "снимки", "снимка", "новини", "новина", "нови", "новият",
        "новия", "новите", "нова", "ново", "млн", "млрд", "хил",
        "души", "човек", "хора",
        "жена", "жени", "мъж", "мъже", "година", "години", "годишен",
        "годишна", "ден", "дни", "седмица", "седмици", "месец", "месеца",
        "месеци", "час", "часа", "часът", "минути", "процент", "процента",
        "хиляди", "милиона", "милиони", "милиарда", "милиарди", "брой",
        "част", "път", "пъти", "коментар", "анализ", "мнение", "интервю",
        "официално", "десетки", "стотици", "заедно",
        // Bulgarian: ordinals (as "first"/"last" above) and scoreboard
        // noise: "точки", "първа" and "сезона" are shared by an NFL
        // opener and a Levski defeat without being the same story
        "първа", "първи", "първата", "първият", "първо", "първото",
        "първите", "последна", "последен", "последната", "последният",
        "последно", "последното", "последните", "следваща", "следващ",
        "следващата", "следващият", "следващо", "следващото",
        "следващите",
        "точки", "точка", "точките", "сезон", "сезона", "сезонът",
        "мач", "мача", "мачът", "мачове", "мачовете",
        // Bulgarian: currencies and units (as "million"/"percent" above):
        // every price story shares "долара", none of them is one story
        "долар", "долара", "долари", "доларът", "евро", "евра", "лев",
        "лева", "левът", "лв", "барел", "барела", "галон", "галона",
        "цент", "цента",
        // Bulgarian: the casualty report's stock phrases ("в тежко
        // състояние", "борят се за живота"): three injured on Trakia
        // and an ailing metropolitan shared all three words
        "състояние", "състоянието", "живота", "живот", "борят", "бори",
        // Bulgarian: months
        "януари", "февруари", "март", "април", "май", "юни", "юли",
        "август", "септември", "октомври", "ноември", "декември",
    ]

    private static let embedding: NLEmbedding? = NLEmbedding.sentenceEmbedding(for: .english)

    /// Guards the two memo tables below. Grouping runs on `queue` and on
    /// the main thread (a clear regroups one group in place, ingest reads
    /// tokens), so the tables are shared; held only around a dictionary
    /// access, never around the work.
    private static let cacheLock = NSLock()
    /// The embedding model and the name tagger are single objects that are
    /// not safe to call from two threads; one call at a time.
    private static let modelLock = NSLock()
    /// Where a full regrouping runs (`AppStore.groupedInbox`): over a
    /// second for a 2000-article inbox, which used to be the main thread's.
    static let queue = DispatchQueue(label: "vestitel.grouping", qos: .userInitiated)

    /// Sentence embeddings are expensive (~ms each); memoize per title so a
    /// regroup only pays for titles it hasn't seen. The cap is well above
    /// any inbox: at 2000 an inbox of 2200 emptied the table on every pass
    /// and paid for every title again.
    private static var vectorCache: [String: [Double]?] = [:]
    private static let cacheLimit = 12_000

    private static func vector(for title: String) -> [Double]? {
        let key = title.lowercased()
        cacheLock.lock()
        let cached = vectorCache[key]
        cacheLock.unlock()
        if let cached { return cached }
        // The English model maps text it can't represent (Cyrillic above
        // all) to near-identical vectors, so without this gate any two
        // Bulgarian titles measure as "semantically the same story".
        var v: [Double]?
        if isLikelyEnglish(title) {
            modelLock.lock()
            v = embedding?.vector(for: key)
            modelLock.unlock()
        }
        cacheLock.lock()
        if vectorCache.count > cacheLimit { vectorCache.removeAll() }
        vectorCache[key] = v
        cacheLock.unlock()
        return v
    }

    private static func isLikelyEnglish(_ text: String) -> Bool {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        return recognizer.dominantLanguage == .english
    }

    /// Quote pairs whose content becomes a single token: Bulgarian „…“,
    /// curly “…”, guillemets «…», straight "…". (No apostrophes — they'd
    /// swallow contractions.)
    private static let quotePairs: [(open: String, close: String)] = [
        ("„", "“"), ("“", "”"), ("«", "»"), ("\u{22}", "\u{22}"),
    ]

    /// A title's keyword set, with the multi-word phrase tokens called out by
    /// origin — quoted phrases and named entities weigh differently in
    /// group(). Both subsets contain only space-joined phrases; single words
    /// are indistinguishable from ordinary tokens on purpose.
    struct TitleTokens {
        var tokens: Set<String> = []
        var quoted: Set<String> = []
        var names: Set<String> = []
        /// What pins a title to a story beyond its single words: adjacent
        /// word pairs ("руски военни") and single quoted words („Петрохан“).
        var anchors: Set<String> = []
        /// What the long-run vocabulary counts for this title.
        var recorded: Set<String> { tokens.union(anchors) }
        /// Precise amounts with a magnitude ("#1.2 млрд"), see amountToken;
        /// also in `quoted`, as is a bare precise number ("#3.75").
        var amounts: Set<String> = []
        /// The word pairs again, with short function words skipped
        /// ("столица на туризма" → "столиц туризм"): only for recognising a
        /// phrase that another title quotes (see plainMatches). Too loose
        /// for `anchors` itself: "войната в Иран" would tie every Iran story.
        var phraseAnchors: Set<String> = []
        /// Specific items from the summary's opening sentences (multi-word
        /// names, quoted phrases, amounts), in token form. Secondary
        /// evidence, used only by the strong rules (a rare shared name
        /// plus a title word, a shared amount, one name in two scripts):
        /// a summary mentions every party to a story, so as ordinary
        /// weight it chained everything that mentioned the same minister.
        var context: Set<String> = []
        /// The multi-word names among `context`.
        var contextNames: Set<String> = []
        /// Latin key (see latinKey) → source token, for every multi-word
        /// name and quoted phrase in title and context: "Шелли груп" and
        /// "Shelly Group" meet here as "shelli grup".
        var latin: [String: String] = [:]
        /// Single words written as names: capitalised away from the start
        /// of the title or of a sentence, or all capitals ("Марсилия",
        /// "УЕФА", "Nvidia"). A subset of `tokens`.
        var proper: Set<String> = []
    }

    /// A multi-word name as a token (stemmed, lowercased) and its Latin key.
    struct NameRun {
        var token: String
        var latin: String
    }

    /// The name tagger is model-backed and not free; memoize like vectors.
    private static var tokenCache: [String: TitleTokens] = [:]
    /// Debug hook (the replay harness, `VESTITEL_LINKS`): called with both
    /// titles and the rule that linked them, for every heuristic link.
    static var trace: ((String, String, String) -> Void)?

    /// Called for every heuristic link of the pass under way (`links(of:)`).
    private static var observer: ((Int, Int, Double, String) -> Void)?

    /// One heuristic link of an article: the other end and the words the
    /// two share, as they are written in the titles.
    struct SharedWords {
        var other: Article
        var words: [String]
        var strength: Double
    }

    /// Why `id` sits where it does, as far as the heuristics go: its links
    /// to the articles in `members`, strongest first. Runs the whole pass
    /// again (rarity and the story-name rule depend on the whole inbox),
    /// so call it on `queue`, which also keeps `observer` to one pass.
    static func links(of id: String, to members: Set<String>, in articles: [Article], sensitivity: Double,
                      hints: GroupingHints, frequencies: TokenFrequencies?) -> [SharedWords] {
        guard let subject = articles.first(where: { $0.id == id }) else { return [] }
        var found: [String: Double] = [:]
        observer = { a, b, strength, _ in
            let other = articles[a].id == id ? articles[b].id : articles[b].id == id ? articles[a].id : nil
            if let other, members.contains(other) { found[other] = max(found[other] ?? 0, strength) }
        }
        _ = group(articles, sensitivity: sensitivity, hints: hints, frequencies: frequencies)
        observer = nil
        return articles.filter { found[$0.id] != nil }.map { other in
            SharedWords(other: other, words: sharedWords(subject, other), strength: found[other.id] ?? 0)
        }.sorted { $0.strength > $1.strength }
    }

    /// The words two articles share (titles and summary context), as written.
    static func sharedWords(_ a: Article, _ b: Article) -> [String] {
        let mine = tokens(a.title, summary: a.summary), theirs = tokens(b.title, summary: b.summary)
        return written(mine.tokens.union(mine.context).intersection(theirs.tokens.union(theirs.context)), in: [a, b])
    }

    /// Every pair the heuristics link in `articles`, by `GroupingHints.key`,
    /// with the rule that linked it (the strongest, when several did).
    /// A whole pass; call it on `queue` like `links(of:)`.
    static func heuristicLinks(in articles: [Article], sensitivity: Double,
                               frequencies: TokenFrequencies?) -> [String: String] {
        var found: [String: (rule: String, strength: Double)] = [:]
        observer = { a, b, strength, rule in
            let key = GroupingHints.key(articles[a].id, articles[b].id)
            if strength > found[key]?.strength ?? -1 { found[key] = (rule, strength) }
        }
        _ = group(articles, sensitivity: sensitivity, frequencies: frequencies)
        observer = nil
        return found.mapValues(\.rule)
    }

    /// Tokens are stems; this is each one as a title or summary writes it
    /// (the first word that stems to it), in a stable order.
    private static func written(_ tokens: Set<String>, in articles: [Article]) -> [String] {
        let words = articles.flatMap { [$0.title, $0.summary ?? ""] }
            .flatMap { $0.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) }
        var seen = Set<String>()
        return tokens.sorted().compactMap { token in
            guard !token.hasPrefix("#") else { return nil }
            let parts = token.split(separator: " ").map { part in
                words.first { stem($0.lowercased()) == part }.map(String.init) ?? String(part)
            }
            let text = parts.joined(separator: " ")
            return seen.insert(text.lowercased()).inserted ? text : nil
        }
    }

    static func tokens(_ title: String, summary: String? = nil) -> TitleTokens {
        let cacheKey = summary.map { title + "\u{0}" + $0 } ?? title
        cacheLock.lock()
        let cached = tokenCache[cacheKey]
        cacheLock.unlock()
        if let cached { return cached }
        var result = TitleTokens()
        // Original case, not lowercased: the name tagger keys on capitals.
        var remainder = title
        if let body = rubricBodyStart(title) { remainder = String(title[body...]) }

        // Quoted text is one keyword: „Има такъв народ“ should link titles
        // quoting the same name, not leak its individual (often generic)
        // words into the keyword set.
        for (open, close) in quotePairs {
            while let openRange = remainder.range(of: open),
                  let closeRange = remainder.range(
                    of: close, range: openRange.upperBound..<remainder.endIndex) {
                let words = words(in: remainder[openRange.upperBound..<closeRange.lowerBound])
                remainder.removeSubrange(openRange.lowerBound..<closeRange.upperBound)
                if words.count > 1 {
                    let phrase = words.map { stem($0.lowercased()) }.joined(separator: " ")
                    if phrase.count >= 3 {
                        result.tokens.insert(phrase)
                        result.quoted.insert(phrase)
                        result.latin[latinKey(words)] = phrase
                    }
                } else if let word = words.first {
                    insertWord(word, into: &result.tokens)
                    result.anchors.insert(stem(word.lowercased()))
                }
            }
        }

        // Multi-word proper names ("South Korea", "Boris Johnson") become one
        // phrase token so a shared name reads as one shared thing, not two.
        // Their component words still enter the set individually — "Trump" in
        // one title must keep matching "Donald Trump" in another.
        for name in namePhrases(in: remainder) + capitalisedRuns(in: remainder) {
            result.tokens.insert(name.token)
            result.names.insert(name.token)
            result.latin[name.latin] = name.token
        }
        // A precise amount ("1,2 млрд. евро", "367 млн. евро") is as good
        // as a quoted phrase: two headlines carrying the same one within
        // a day are the same deal, loan or fine, however differently the
        // parties are named (Shelly Group / "Шелли груп" / "български
        // еднорог"). Round figures ("100 долара", "500 хил.") are not.
        let plainWords = words(in: remainder[...])
        for (index, word) in plainWords.enumerated() {
            if let amount = amountToken(word, next: index + 1 < plainWords.count ? plainWords[index + 1] : nil) {
                result.tokens.insert(amount)
                result.quoted.insert(amount)
                // A bare number ("250 мм", "250 кв. метра") is not an
                // amount: it counts like a quote but never links alone.
                if amount.contains(" ") { result.amounts.insert(amount) }
            }
        }
        var previous: String?        // last kept word, nil after any dropped word
        var previousLoose: String?   // last kept word, nil after a dropped word of 3+ letters
        let sentenceStarts = Self.sentenceStarts(in: remainder)
        for word in plainWords {
            var single = Set<String>()
            insertWord(word, into: &single)
            result.tokens.formUnion(single)
            if let token = single.first {
                if let first = word.first, first.isUppercase,
                   (word.count >= 2 && word.allSatisfy { $0.isUppercase || $0.isNumber || $0 == "-" }) || !sentenceStarts.contains(word) {
                    result.proper.insert(token)
                }
                if let previous { result.anchors.insert(previous + " " + token) }
                if let previousLoose { result.phraseAnchors.insert(previousLoose + " " + token) }
                previous = token
                previousLoose = token
            } else {
                previous = nil
                if word.count >= 3 { previousLoose = nil }
            }
        }
        if let summary { addContext(from: summary, to: &result) }
        cacheLock.lock()
        if tokenCache.count > cacheLimit { tokenCache.removeAll() }
        tokenCache[cacheKey] = result
        cacheLock.unlock()
        return result
    }

    /// Adds the specific items of a summary's opening (about two
    /// sentences) as secondary evidence: quoted phrases, multi-word names
    /// and precise amounts. Plain and single Latin words are left out on
    /// purpose: a summary mentions the city, the minister and the file
    /// name, and as evidence those chained every story of the week.
    private static func addContext(from summary: String, to result: inout TitleTokens) {
        var excerpt = String(summary.prefix(400))
        if let cut = excerpt.range(of: ". ", range: excerpt.index(excerpt.startIndex, offsetBy: min(160, excerpt.count))..<excerpt.endIndex) {
            excerpt = String(excerpt[..<cut.lowerBound])
        }
        var remainder = excerpt
        for (open, close) in quotePairs {
            while let openRange = remainder.range(of: open),
                  let closeRange = remainder.range(of: close, range: openRange.upperBound..<remainder.endIndex) {
                let words = words(in: remainder[openRange.upperBound..<closeRange.lowerBound])
                remainder.removeSubrange(openRange.lowerBound..<closeRange.upperBound)
                guard words.count > 1 else { continue }
                let phrase = words.map { stem($0.lowercased()) }.joined(separator: " ")
                guard phrase.count >= 3, !result.tokens.contains(phrase) else { continue }
                result.context.insert(phrase)
                result.contextNames.insert(phrase)
                result.latin[latinKey(words)] = phrase
            }
        }
        for name in namePhrases(in: remainder) + capitalisedRuns(in: remainder) where !result.tokens.contains(name.token) {
            result.context.insert(name.token)
            result.contextNames.insert(name.token)
            result.latin[name.latin] = name.token
        }
        let plainWords = words(in: remainder[...])
        for (index, word) in plainWords.enumerated() {
            if let amount = amountToken(word, next: index + 1 < plainWords.count ? plainWords[index + 1] : nil),
               amount.contains(" "), !result.tokens.contains(amount) {
                result.context.insert(amount)
                result.amounts.insert(amount)
            }
        }
    }

    private static let cyrillicToLatin: [Character: String] = [
        "а": "a", "б": "b", "в": "v", "г": "g", "д": "d", "е": "e", "ж": "zh", "з": "z", "и": "i",
        "й": "i", "к": "k", "л": "l", "м": "m", "н": "n", "о": "o", "п": "p", "р": "r", "с": "s",
        "т": "t", "у": "u", "ф": "f", "х": "h", "ц": "ts", "ч": "ch", "ш": "sh", "щ": "sht",
        "ъ": "a", "ь": "y", "ю": "yu", "я": "ya", "ё": "yo", "э": "e", "ы": "i",
    ]

    /// A script-independent key for a name: Cyrillic is transliterated,
    /// then both scripts are flattened to a rough phonetic form ("sch"→"sh",
    /// "c"→"k"/"s", "y"→"i", "ou"→"u", doubles collapsed), so "Шелли груп"
    /// and "Shelly Group" both become "shelli grup", "Шнайдер Електрик"
    /// and "Schneider Electric" both "shnaider elektrik".
    static func latinKey(_ words: [String]) -> String {
        words.map { word -> String in
            var latin = ""
            for ch in word.lowercased() {
                if let t = cyrillicToLatin[ch] { latin += t }
                else if ch.isLetter { latin.append(ch) }
            }
            let rules: [(String, String)] = [
                ("sch", "sh"), ("tsch", "ch"), ("tch", "ch"), ("ph", "f"), ("th", "t"), ("ck", "k"),
                ("ce", "se"), ("ci", "si"), ("cy", "si"), ("c", "k"), ("q", "k"), ("x", "ks"),
                ("w", "v"), ("ou", "u"), ("oo", "u"), ("ee", "i"), ("y", "i"), ("j", "i"),
            ]
            for (from, to) in rules { latin = latin.replacingOccurrences(of: from, with: to) }
            var collapsed = ""
            for ch in latin where collapsed.last != ch { collapsed.append(ch) }
            return collapsed
        }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Edit distance, for the Latin keys the flattening leaves a letter
    /// apart ("shnaider" / "shneider").
    static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        var current = Array(repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            swap(&previous, &current)
        }
        return previous[b.count]
    }

    /// True when two Latin keys are the same name give or take a letter
    /// in five (and they are not identical, which the index handles).
    static func similarLatin(_ a: String, _ b: String) -> Bool {
        guard a != b, a.count >= 5, b.count >= 5 else { return false }
        return editDistance(a, b) * 5 <= max(a.count, b.count)
    }

    /// Where the title proper starts after a rubric label ("Бизнес глобус:",
    /// "Три минути:", "Снимка на деня:", "Гледайте на живо:"), or nil.
    /// A column name shared by a feed's daily digests would otherwise count
    /// as two shared tokens between every pair of them and chain unrelated
    /// digests into one group. A rubric is two or three words before the
    /// first colon or bar, every word after the first lowercase, no digit;
    /// a speaker attribution ("Асен Василев:", "Радев:", "Официално от
    /// ЦСКА:") carries a capital or is a single word and stays, as does a
    /// score ("0:0").
    private static func rubricBodyStart(_ title: String) -> String.Index? {
        let window = title.index(title.startIndex, offsetBy: 40, limitedBy: title.endIndex) ?? title.endIndex
        guard let colon = title[..<window].firstIndex(where: { $0 == ":" || $0 == "|" }) else { return nil }
        let prefix = title[..<colon]
        guard !prefix.contains(where: \.isNumber) else { return nil }
        let words = words(in: prefix)
        guard (2...3).contains(words.count),
              words.dropFirst().allSatisfy({ $0.first?.isLowercase == true })
        else { return nil }
        return title.index(after: colon)
    }

    private static let nameTagger = NLTagger(tagSchemes: [.nameType])

    /// Multi-word named entities (people, places, organizations), lowercased
    /// and space-joined. English-only in practice — the nameType scheme has
    /// no Bulgarian model, so Bulgarian titles simply return nothing.
    private static func namePhrases(in text: String) -> [NameRun] {
        guard text.contains(where: \.isUppercase) else { return [] }
        let nameTags: Set<NLTag> = [.personalName, .placeName, .organizationName]
        modelLock.lock()
        defer { modelLock.unlock() }
        nameTagger.string = text
        var phrases: [NameRun] = []
        nameTagger.enumerateTags(
            in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType,
            options: [.omitWhitespace, .omitPunctuation, .joinNames]
        ) { tag, range in
            if let tag, nameTags.contains(tag) {
                let raw = words(in: text[range])
                if raw.count > 1 {
                    phrases.append(NameRun(token: raw.map { stem($0.lowercased()) }.joined(separator: " "),
                                           latin: latinKey(raw)))
                }
            }
            return true
        }
        return phrases
    }

    /// The Bulgarian stand-in for the name tagger: in a Cyrillic title, a
    /// run of two or more capitalised words is a name ("Матилд Арсел",
    /// "Северна Корея") or a foreign title ("Woman Unknown", "Steam Deck"),
    /// since Bulgarian doesn't capitalise anything else mid-sentence. The
    /// sentence-initial word is skipped unless it is Latin script (a foreign
    /// name opening the title). Not applied to Latin-script titles, where
    /// Title Case headlines would turn every title into one phrase.
    private static func capitalisedRuns(in text: String) -> [NameRun] {
        // Any Cyrillic makes it a Bulgarian title, however many Latin
        // names it carries ("Shelly Group може да бъде продадена на
        // Schneider Electric"). A Latin-only title is used too unless it
        // is in Title Case, where every word would join one run.
        let chunks = text.split(whereSeparator: { $0.isWhitespace })
        if !text.unicodeScalars.contains(where: { (0x400...0x4FF).contains($0.value) }) {
            let capitalised = chunks.dropFirst().filter { $0.first?.isUppercase == true }.count
            guard chunks.count >= 3, capitalised * 2 < chunks.count else { return [] }
        }

        var phrases: [NameRun] = []
        var run: [String] = []
        func flush() {
            if run.count > 1 {
                let phrase = run.map { stem($0.lowercased()) }.joined(separator: " ")
                if phrase.count >= 3 { phrases.append(NameRun(token: phrase, latin: latinKey(run))) }
            }
            run = []
        }
        for (index, chunk) in chunks.enumerated() {
            let chunkWords = words(in: chunk)
            guard let first = chunkWords.first, let letter = first.first, letter.isUppercase else {
                flush()
                continue
            }
            // The sentence-initial word is capitalised anyway: it opens a
            // run only when the next word is capitalised too ("Шнайдер
            // Електрик купува", "Асен Василев:"), never on its own.
            // Only a two-word run ("Шнайдер Електрик купува", "Асен
            // Василев:"): a longer one starts with a common noun ("Филмът
            // Woman Unknown", "Актрисата Матилд Арсел").
            if index == 0, !letter.isASCII {
                let pair = chunks.count > 1 && chunks[1].first?.isUppercase == true
                    && !(chunk.last.map { !($0.isLetter || $0.isNumber) } ?? false)
                    && (chunks.count == 2 || chunks[2].first?.isUppercase != true
                        || chunks[1].last.map { !($0.isLetter || $0.isNumber) } == true)
                if !pair { continue }
            }
            run.append(contentsOf: chunkWords)
            // punctuation after the word ends the name: "Арсел, която"
            if let last = chunk.last, !(last.isLetter || last.isNumber) { flush() }
        }
        flush()
        return phrases
    }

    /// The words that open the text or a sentence in it (after ". ",
    /// "? ", "! ", a colon, a dash or an opening quote): their capital
    /// letter says nothing about whether they are names.
    private static func sentenceStarts(in text: String) -> Set<String> {
        var starts = Set<String>()
        var expecting = true
        var current = ""
        for ch in text {
            if ch.isLetter || ch.isNumber || (ch == "-" && !current.isEmpty) {
                current.append(ch)
                continue
            }
            if !current.isEmpty {
                if expecting { starts.insert(current) }
                expecting = false
                current = ""
            }
            if ".?!:;|–—".contains(ch) { expecting = true }
        }
        if !current.isEmpty, expecting { starts.insert(current) }
        return starts
    }

    private static func words(in text: Substring) -> [String] {
        // A hyphen between alphanumerics is part of the word: "22-годишна"
        // and "Е-79" are single, highly distinctive tokens — split apart,
        // the number is dropped and (for ages) the noun is a stopword.
        var words: [String] = []
        var current = String.UnicodeScalarView()
        let scalars = Array(text.unicodeScalars)
        for (i, s) in scalars.enumerated() {
            if CharacterSet.alphanumerics.contains(s) {
                current.append(s)
            } else if s == "-", !current.isEmpty, i + 1 < scalars.count,
                      CharacterSet.alphanumerics.contains(scalars[i + 1]) {
                current.append(s)
            } else if s == "," || s == ".", !current.isEmpty, i + 1 < scalars.count,
                      CharacterSet.decimalDigits.contains(scalars[i + 1]),
                      CharacterSet.decimalDigits.contains(scalars[i - 1]) {
                // a decimal separator inside a number: "1,2" and "3.75" are
                // one word, normalised to a dot by amountToken
                current.append(".")
            } else if !current.isEmpty {
                words.append(String(current))
                current = String.UnicodeScalarView()
            }
        }
        if !current.isEmpty { words.append(String(current)) }
        return words
    }

    /// Light Bulgarian stemmer, so the inflected forms of one word compare
    /// as one token: "точки"/"точка"/"точките" → "точк", "хусите"/"хуси" →
    /// "хус", "сезона"/"сезонът" → "сезон", "градът"/"градове" → "град".
    /// A fresh implementation of the suffix-stripping algorithm in J. Savoy,
    /// "Searching strategies for the Bulgarian language" (Information
    /// Retrieval 10, 2007), the one Lucene ships for Bulgarian: strip the
    /// definite article, then plural endings, then a final vowel, then the
    /// fleeting "е"/"ъ" of "-ен"/"-ъN" stems. Nouns and adjectives are the
    /// target; verb conjugation is left alone. Applied only to all-Cyrillic
    /// words of four or more letters; everything else (Latin words,
    /// hyphenated compounds, numbers) is returned unchanged. Stems are
    /// internal keys, never shown: the headline recovers the display form
    /// from the titles.
    static func stem(_ word: String) -> String {
        guard word.count >= 4, word.unicodeScalars.allSatisfy({ (0x400...0x4FF).contains($0.value) })
        else { return word }
        var s = Array(word)
        func ends(_ suffix: String) -> Bool { s.count >= suffix.count && s.suffix(suffix.count).elementsEqual(suffix) }

        if s.count > 5, ends("ища") { return String(s.dropLast(3)) }

        // definite article
        if s.count > 6, ends("ият") {
            s.removeLast(3)
        } else if s.count > 5, ends("ът") || ends("то") || ends("те") || ends("та") || ends("ия") {
            s.removeLast(2)
        } else if s.count > 4, ends("ят") {
            s.removeLast(2)
        }

        // plural
        if s.count > 6, ends("овци") {
            s.removeLast(3)
        } else if s.count > 6, ends("ове") {
            s.removeLast(3)
        } else if s.count > 6, ends("еве") {
            s.removeLast(3); s.append("й")
        } else if s.count > 5, ends("ища") {
            s.removeLast(3)
        } else if s.count > 5, ends("та") {
            s.removeLast(2)
        } else if s.count > 5, ends("ци") {
            s.removeLast(2); s.append("к")
        } else if s.count > 4, ends("си") {
            s.removeLast(2); s.append("х")
        } else if s.count > 4, ends("и") {
            s.removeLast()
        }

        // final vowel
        if s.count > 3 {
            if ends("я") { s.removeLast() }
            if ends("а") || ends("о") || ends("е") { s.removeLast() }
        }
        // fleeting vowels: "студен" → "студн", "театър" → "театр"
        if s.count > 4, ends("ен") {
            s.removeLast(2); s.append("н")
        }
        if s.count > 5, s[s.count - 2] == "ъ" {
            s.remove(at: s.count - 2)
        }
        return String(s)
    }

    private static let magnitudes: [String: String] = [
        "млн": "млн", "милион": "млн", "милиона": "млн", "милиони": "млн", "million": "млн", "mln": "млн",
        "млрд": "млрд", "милиард": "млрд", "милиарда": "млрд", "милиарди": "млрд", "billion": "млрд", "bn": "млрд",
        "хил": "хил", "хиляди": "хил", "thousand": "хил",
    ]

    /// "#1.2 млрд" for a number worth matching on: one with a decimal
    /// part, or three or more digits that are neither a year (1900–2099)
    /// nor a round hundred. A following magnitude word is folded in and
    /// normalised, so "1,2 млрд." and "1.2 милиарда" are one token while
    /// "1.2 млн" stays apart. Nil for anything else.
    static func amountToken(_ word: String, next: String?) -> String? {
        guard let first = word.unicodeScalars.first, CharacterSet.decimalDigits.contains(first),
              word.unicodeScalars.allSatisfy({ CharacterSet.decimalDigits.contains($0) || $0 == "." })
        else { return nil }
        let precise: Bool
        if word.contains(".") {
            precise = true
        } else if let value = Int(word), word.count >= 3 {
            precise = !(1900...2099).contains(value) && value % 100 != 0
        } else {
            precise = false
        }
        guard precise else { return nil }
        if let next, let magnitude = magnitudes[next.lowercased()] {
            return "#\(word) \(magnitude)"
        }
        return "#\(word)"
    }

    private static func insertWord(_ word: String, into result: inout Set<String>) {
        let raw = word.lowercased()
        // The stopword list holds surface forms and is checked before
        // stemming, so a stopword's stem never swallows a real word that
        // happens to share it ("прави" → "прав" must not drop "право").
        guard raw.count >= 3, !stopwords.contains(raw), Int(raw) == nil,
              !raw.unicodeScalars.allSatisfy({ CharacterSet.decimalDigits.contains($0) || $0 == "." })
        else { return }
        result.insert(stem(raw))
    }

    /// How many of `phrases` (multi-word quoted phrases) occur as plain
    /// running text in `other`, i.e. every adjacent word pair of the phrase
    /// is one of its phrase anchors. Phrases already shared as tokens are skipped.
    private static func plainMatches(of phrases: Set<String>, in other: TitleTokens, except shared: Set<String>) -> Int {
        var count = 0
        for phrase in phrases where !shared.contains(phrase) {
            // Phrase words are stemmed but unfiltered, so drop what the
            // anchors never carry: function words and numbers
            // ("европейск столиц на туризм 2027" → европейск столиц туризм).
            let words = phrase.components(separatedBy: " ").filter { $0.count >= 3 && Int($0) == nil }
            guard words.count >= 2 else { continue }
            let pairs = zip(words, words.dropFirst()).map { "\($0) \($1)" }
            if pairs.allSatisfy(other.phraseAnchors.contains) { count += 1 }
        }
        return count
    }

    static func group(_ articles: [Article], sensitivity: Double, hints: GroupingHints = GroupingHints(),
                      frequencies: TokenFrequencies? = nil) -> [TopicGroup] {
        guard articles.count > 1 else {
            return articles.map { singleton($0) }
        }

        let tokenSets = articles.map { tokens($0.title, summary: $0.summary) }
        // sensitivity 0..1 maps to: jaccard threshold 0.6..0.3, embedding distance 0.55..0.95
        let jaccardThreshold = 0.6 - 0.3 * sensitivity
        let distanceThreshold = 0.55 + 0.4 * sensitivity

        var vectors: [[Double]?] = Array(repeating: nil, count: articles.count)
        if embedding != nil {
            for i in articles.indices {
                vectors[i] = vector(for: articles[i].title)
            }
        }

        var parent = Array(articles.indices)
        // Per component root, the articles some member is excluded from
        // (the assist's split verdicts); merged on union.
        var apart: [Int: Set<Int>] = [:]
        func find(_ x: Int) -> Int {
            var x = x
            while parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }
            return x
        }
        func union(_ a: Int, _ b: Int) {
            let ra = find(a), rb = find(b)
            guard ra != rb else { return }
            parent[ra] = rb
            if let moved = apart.removeValue(forKey: ra) { apart[rb, default: []].formUnion(moved) }
        }

        // Verdicts from the Claude assist (GroupingAssistant) are links
        // like any other: two articles it called the same story end up in
        // one component together with whatever the heuristics link to
        // either. Nothing below is skipped because of them, and with no
        // hints the result is exactly the heuristic grouping.
        if !hints.links.isEmpty || !hints.exclusions.isEmpty {
            let index = Dictionary(articles.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
            func pair(_ key: String) -> (Int, Int)? {
                let parts = key.split(separator: "|", maxSplits: 1)
                guard parts.count == 2,
                      let a = index[String(parts[0])], let b = index[String(parts[1])] else { return nil }
                return (a, b)
            }
            for key in hints.exclusions {
                if let (a, b) = pair(key) { apart[a, default: []].insert(b); apart[b, default: []].insert(a) }
            }
            // A join never fuses two sets of articles a split pulled
            // apart: the review split the Spanish election into the
            // campaign and the result, merged the halves again on a later
            // run, and that one link overrode fourteen excluded pairs.
            // Between the same model's two answers the split wins, a
            // wrong merge being the worse mistake. Sorted, so the result
            // does not depend on set order.
            for key in hints.links.sorted() {
                guard let (a, b) = pair(key) else { continue }
                let ra = find(a), rb = find(b)
                let kept = (apart[ra]?.contains { find($0) == rb } ?? false) || (apart[rb]?.contains { find($0) == ra } ?? false)
                if !kept { union(a, b) }
            }
        }
        // The heuristic pass does not union as it goes: every pair it
        // would link becomes an edge with a strength, and `cluster`
        // below decides which edges may join what (see there).
        var edges: [Edge] = []
        let days = articles.map { $0.published.timeIntervalSince1970 / 86_400 }
        let digest = articles.map { isDigest($0.title) }
        // `rule` names the rule that linked the pair, for the grouping
        // report (`GroupingReport`): short, stable, one per call below.
        func link(_ a: Int, _ b: Int, _ strength: Double, _ rule: String, _ why: @autoclosure () -> String) {
            edges.append(Edge(a: a, b: b, strength: strength))
            trace?(articles[a].title, articles[b].title, why())
            observer?(a, b, strength, rule)
        }

        // Inverted index: a pair can only link with shared weight >= 2, i.e.
        // two shared tokens or one shared quoted phrase, so every other
        // pair is skipped without touching a Set. Against all-pairs this is
        // the difference between ~400k intersections and a few thousand for
        // an inbox of ~900 titles.
        var postings: [String: [Int]] = [:]
        for i in articles.indices {
            for token in tokenSets[i].tokens { postings[token, default: []].append(i) }
        }
        // Everything an article can be matched on: its tokens, its context
        // and the Latin keys of its names ("~" so they never collide with
        // a word). Only for finding candidate pairs and for how common a
        // thing is; the weighting below reads the sets themselves.
        var evidence: [String: [Int]] = [:]
        for i in articles.indices {
            for item in tokenSets[i].tokens.union(tokenSets[i].context) { evidence[item, default: []].append(i) }
            for key in tokenSets[i].latin.keys { evidence["~" + key, default: []].append(i) }
        }
        // Three shared words link a pair outright, but only when something
        // pins them to one story: a word found in few titles ("Waracle",
        // "iX5", "котка"), a quoted phrase or name, or a shared anchor
        // (an adjacent pair like "руски военни", a quoted „Петрохан“).
        // "нов" + "план" + "София" are each in dozens of headlines and
        // scattered through both titles, and chained a company's office
        // move to the city's transport loan. "Few titles" is the long-run
        // table's call once it has seen enough (TokenFrequencies); until
        // then it is a count over this inbox, where anything in four
        // titles of nine hundred passes, "борят" included.
        // How common a thing is, is asked away from the pair's own days:
        // a story of fifty articles puts its own name in fifty titles, and
        // counted over the whole inbox that name looked as common as
        // "София". Rare is: hardly carried outside the days around the
        // pair, or (a name that was around before, like a mayor's)
        // carried several times more often in those days than outside.
        var carrierDays: [String: [Double]] = [:]
        for (item, list) in evidence { carrierDays[item] = list.map { days[$0] }.sorted() }
        var anchorCarriers: [String: [Double]] = [:]
        for (i, set) in tokenSets.enumerated() {
            for anchor in set.anchors where carrierDays[anchor] == nil { anchorCarriers[anchor, default: []].append(days[i]) }
        }
        for (anchor, list) in anchorCarriers { carrierDays[anchor] = list.sorted() }
        let sortedDays = days.sorted()
        func countBetween(_ list: [Double], _ lo: Double, _ hi: Double) -> Int {
            func lowerBound(_ value: Double, strict: Bool) -> Int {
                var l = 0, r = list.count
                while l < r {
                    let m = (l + r) / 2
                    if list[m] < value || (strict && list[m] == value) { l = m + 1 } else { r = m }
                }
                return l
            }
            return lowerBound(hi, strict: true) - lowerBound(lo, strict: false)
        }
        func rare(_ token: String, _ i: Int, _ j: Int) -> Bool {
            let lo = min(days[i], days[j]) - nearDays, hi = max(days[i], days[j]) + nearDays
            let carriers = carrierDays[token] ?? []
            let inside = countBetween(carriers, lo, hi), outside = carriers.count - inside
            let around = countBetween(sortedDays, lo, hi), elsewhere = sortedDays.count - around
            let bursting = inside >= 6 && elsewhere > 0 && Double(outside) * Double(around) * 5 <= Double(inside) * Double(elsewhere)
            if let longRun = frequencies?.isRare(token) { return longRun || bursting }
            // With too few titles from other days to compare against (a
            // young inbox, or all of it from one morning) the count over
            // the whole inbox stands, as it did before.
            if elsewhere < 300 { return carriers.count <= max(3, sortedDays.count / 300) }
            return outside <= max(3, elsewhere / 300) || bursting
        }
        func storyName(_ token: String, _ i: Int, _ j: Int) -> Bool {
            let lo = min(days[i], days[j]) - nearDays, hi = max(days[i], days[j]) + nearDays
            let carriers = carrierDays[token] ?? []
            let inside = countBetween(carriers, lo, hi), outside = carriers.count - inside
            let around = countBetween(sortedDays, lo, hi), elsewhere = sortedDays.count - around
            guard elsewhere >= 300 else { return false }
            return inside >= storyNameCarriers && outside * 5 <= inside
                && Double(outside) * Double(around) * 5 <= Double(inside) * Double(elsewhere)
        }
        var sharedCount: [Int: Int] = [:]
        var quotedHit = Set<Int>()
        for i in articles.indices {
            sharedCount.removeAll(keepingCapacity: true)
            quotedHit.removeAll(keepingCapacity: true)
            for token in tokenSets[i].tokens.union(tokenSets[i].context) {
                guard let list = evidence[token] else { continue }
                let quoted = tokenSets[i].quoted.contains(token) || tokenSets[i].amounts.contains(token)
                for j in list where j > i {
                    sharedCount[j, default: 0] += 1
                    if quoted || tokenSets[j].quoted.contains(token) || tokenSets[j].amounts.contains(token) { quotedHit.insert(j) }
                }
            }
            for key in tokenSets[i].latin.keys {
                guard let list = evidence["~" + key] else { continue }
                // a name in two scripts is worth a pair look on its own
                for j in list where j > i { sharedCount[j, default: 0] += 2 }
            }
            for (j, count) in sharedCount where count >= 2 || quotedHit.contains(j) {
                let shared = tokenSets[i].tokens.intersection(tokenSets[j].tokens)

                let unionCount = tokenSets[i].tokens.union(tokenSets[j].tokens).count
                let jaccard = unionCount == 0 ? 0 : Double(shared.count) / Double(unionCount)
                // A shared quoted phrase is a much stronger signal than a
                // shared word: count it double. A shared multi-word name is
                // the opposite — one shared thing, not several: the phrase
                // token absorbs its component words ("south korea" + "south"
                // + "korea" weigh 1, not 3).
                let quoted = tokenSets[i].quoted.union(tokenSets[j].quoted)
                let names = tokenSets[i].names.union(tokenSets[j].names)
                var sharedWeight = shared.count + shared.lazy.filter { quoted.contains($0) }.count
                for name in shared where names.contains(name) {
                    sharedWeight -= name.split(separator: " ")
                        .filter { shared.contains(String($0)) }.count
                }
                // Context: a name, Latin word, quote or amount that one
                // article's summary shares with the other's title or
                // summary. Component words of a name already counted are
                // skipped, as above.
                let ti = tokenSets[i], tj = tokenSets[j]
                var contextShared = ti.context.intersection(tj.tokens)
                    .union(tj.context.intersection(ti.tokens))
                    .union(ti.context.intersection(tj.context))
                    .subtracting(shared)
                let contextNames = ti.contextNames.union(tj.contextNames).union(names)
                for name in contextShared.union(shared) where contextNames.contains(name) {
                    for part in name.split(separator: " ") { contextShared.remove(String(part)) }
                }
                // The same name in two scripts: Latin keys that agree, or
                // differ by a letter in five ("shnaider" / "shneider").
                var scriptNames: [(token: String, rare: Bool)] = []
                for (keyA, tokenA) in ti.latin where !shared.contains(tokenA) && !contextShared.contains(tokenA) {
                    for (keyB, tokenB) in tj.latin where !shared.contains(tokenB) && !contextShared.contains(tokenB) && tokenA != tokenB {
                        if keyA == keyB || similarLatin(keyA, keyB) {
                            scriptNames.append((tokenA, rare(tokenA, i, j) && rare(tokenB, i, j)))
                            break
                        }
                    }
                }
                // Strong things: rare names, quoted phrases and amounts the
                // two share anywhere (titles, summaries, across scripts).
                // Two of them make a story on their own; one is only the
                // cast list of a match report or a summary's passing
                // mention, and never adds to the title rules below.
                // Strong things both found only in summaries count once:
                // a party and its leader, named in the second paragraph
                // of anything the party says, are one thing, not two
                // (condolences from „Да, България“ met Mirchev's vote).
                func strong(_ token: String) -> Bool {
                    ti.amounts.contains(token) || tj.amounts.contains(token) || quoted.contains(token)
                        || (contextNames.contains(token) && rare(token, i, j))
                }
                let strongCount = shared.filter(strong).count + min(1, contextShared.filter(strong).count)
                    + scriptNames.filter(\.rare).count
                // An amount links alone only when both titles carry it; in
                // a summary it is one strong thing among others (Škoda's
                // 1.8 million cars sold met a city's €1,8 million in damages).
                let sharedAmount = shared.contains { ti.amounts.contains($0) }
                // Time: nearly every same-story pair is under two days
                // apart. Past that a link needs something that names the
                // story, and past a week nothing but a rare full name.
                let gap = abs(days[i] - days[j])
                if gap > farDays { continue }
                if strongCount >= 2 || sharedAmount {
                    if gap <= midDays {
                        link(i, j, 4, "strong tokens", "strong \(shared.union(contextShared).sorted()) scripts \(scriptNames.map(\.token))")
                        continue
                    }
                }
                // One shared word or name is never the same story — it takes
                // at least two shared things (or one quoted phrase) to link.
                // (The one exception, a running story's name, is below.)
                guard sharedWeight >= 2 else { continue }
                // A phrase quoted in one title and written plainly in the
                // other ("дело шамар" / „дело шамар“) is the same phrase:
                // it matches when every adjacent pair of its words is an
                // anchor of the other title, and counts like a shared quote.
                let plainPhrases = plainMatches(of: tokenSets[i].quoted, in: tokenSets[j], except: shared)
                    + plainMatches(of: tokenSets[j].quoted, in: tokenSets[i], except: shared)
                sharedWeight += 2 * plainPhrases
                let specific = shared.contains {
                    quoted.contains($0) || names.contains($0) || rare($0, i, j)
                } || plainPhrases > 0
                    || tokenSets[i].anchors.intersection(tokenSets[j].anchors).contains { rare($0, i, j) }
                // A shared full name plus one more shared word is the same
                // story: "Пресли Гербер" + "смъртта" across two obituaries
                // whose wording otherwise differs too much for Jaccard.
                // Only a name found in few titles counts: "US Open" or
                // "Лига Европа" names a tournament every match report
                // carries, and would gather a whole rubric into one group.
                let sharedName = shared.contains {
                    names.contains($0) && rare($0, i, j)
                }
                // A name alone is a person or a place, not a story (a drone
                // attack on Saint Petersburg met a hotel of that name, the
                // quote marks counting the one phrase twice): something
                // outside the name has to be shared with it.
                let nameParts = Set(shared.filter { names.contains($0) || quoted.contains($0) }
                    .flatMap { $0.split(separator: " ").map(String.init) })
                let beyondName = shared.contains { !names.contains($0) && !quoted.contains($0) && !nameParts.contains($0) }
                    || shared.filter({ names.contains($0) || quoted.contains($0) }).count >= 2 || plainPhrases > 0
                let named = sharedName && beyondName
                let pinned = shared.contains { quoted.contains($0) || names.contains($0) } || plainPhrases > 0
                // Three shared words are a story only when one of them is
                // somebody or something: "акция", "полицията" and
                // "фалшиви" tied a raid on fake perfumes to one on fake
                // disability rulings, "съдът остави в ареста" every
                // custody hearing of the week to the next.
                let someone = pinned || shared.contains { ti.proper.contains($0) || tj.proper.contains($0) }
                let why = "tokens \(shared.sorted()) jaccard \((jaccard * 100).rounded() / 100) weight \(sharedWeight) specific \(specific) name \(named) gap \((gap * 10).rounded() / 10)d"
                if gap <= nearDays {
                    if named || (sharedWeight >= 3 && specific && beyondName && someone) {
                        link(i, j, 3 + jaccard, named ? "name and more" : "three shared words", why)
                        continue
                    }
                    if jaccard >= jaccardThreshold, shared.count >= 3 || (shared.count >= 2 && someone) {
                        link(i, j, 2 + jaccard, "similar titles", why)
                        continue
                    }
                } else if gap <= midDays {
                    if named || (sharedWeight >= 3 && specific && pinned && beyondName) || (jaccard >= jaccardThreshold && specific && someone && shared.count >= 3) {
                        link(i, j, 2 + jaccard, "within a week", why)
                    }
                    continue
                } else {
                    if named, sharedWeight >= 3 { link(i, j, 1 + jaccard, "within three weeks", why) }
                    continue
                }
                // Embedding link: loose semantic similarity backs up the
                // shared tokens to catch paraphrased headlines.
                if let va = vectors[i], let vb = vectors[j],
                   cosineDistance(va, vb) <= distanceThreshold {
                    link(i, j, 1, "embedding", "embedding \(shared.sorted())")
                }
            }
        }

        // The name of a story that is running right now links on its own.
        // "Марсилия" was in thirty titles in two days and in none before:
        // whatever else those titles say, they are that story. It has to
        // be written as a name, and nearly all of its carriers have to be
        // from these days (`storyName`). Each carrier is tied to the few
        // that follow it in time, weakly, so these links are the last to
        // be used and a group still needs two of them to take in another.
        var linked: [Int: Set<Int>] = [:]
        for edge in edges {
            linked[edge.a, default: []].insert(edge.b)
            linked[edge.b, default: []].insert(edge.a)
        }
        for (token, list) in postings.sorted(by: { $0.key < $1.key }) where list.count >= storyNameCarriers {
            // Written as a name nearly every time: "Кос" in "де Кос"
            // shares its stem with "коса", and a first name ("Кейт") or a
            // platform ("PS5") is in many titles that have nothing to do
            // with each other, so half the carriers must already be
            // linked to another carrier by the ordinary rules.
            let isName = token.contains(" ")
                ? list.contains { tokenSets[$0].names.contains(token) || tokenSets[$0].quoted.contains(token) }
                : list.filter { tokenSets[$0].proper.contains(token) }.count * 5 >= list.count * 4
            guard isName, !token.hasPrefix("#") else { continue }
            let ordered = list.filter { !digest[$0] }.sorted { days[$0] != days[$1] ? days[$0] < days[$1] : $0 < $1 }
            let carriers = Set(ordered)
            guard ordered.filter({ !(linked[$0]?.isDisjoint(with: carriers) ?? true) }).count * 2 >= ordered.count else { continue }
            for (k, a) in ordered.enumerated() {
                for b in ordered[(k + 1)...].prefix(3) where days[b] - days[a] <= nearDays && storyName(token, a, b) {
                    link(a, b, 0.5, "story name", "story name \(token)")
                }
            }
        }

        cluster(edges, count: articles.count, digest: digest, find: find, union: union,
                excluded: { ra, rb in
                    (apart[ra]?.contains { find($0) == rb } ?? false) || (apart[rb]?.contains { find($0) == ra } ?? false)
                })

        var clusters: [Int: [Int]] = [:]
        for i in articles.indices {
            clusters[find(i), default: []].append(i)
        }

        var groups: [TopicGroup] = clusters.values.map { indices in
            let members = indices.map { articles[$0] }
                .sorted { $0.published > $1.published }
            if members.count == 1 {
                return singleton(members[0])
            }
            // A group the assist formed or joined wears the headline it
            // wrote (the one most of its members carry); members linked by
            // the heuristics alone keep the token-derived label.
            let ids = members.map(\.id)
            let own = headline(for: indices.map { tokenSets[$0] }, titles: indices.map { articles[$0].title })
            // An assist label has to name something in the group
            // (`labelFits`): one written for another story comes along
            // by adoption (two election-day reports wore the name of a
            // motorway crash).
            let texts = indices.flatMap { [articles[$0].title, articles[$0].summary ?? ""] }
            func fitting(_ label: String?) -> String? {
                guard let label, labelFits(label, texts: texts) else { return nil }
                return label
            }
            let headline = fitting(hints.headline(for: ids)) ?? own ?? fitting(hints.headline(for: ids, plurality: true)) ?? "Related stories"
            return TopicGroup(
                id: members.map(\.id).sorted().joined(separator: "|"),
                headline: headline,
                articles: members
            )
        }
        groups.sort { $0.newest > $1.newest }
        return groups
    }

    /// Whether a label written by the assist shares a word with what it
    /// labels: any word of four letters or more (or an acronym) that some
    /// title or summary has too, compared on the first five letters so
    /// that inflection does not matter. Deliberately loose, a label is
    /// a paraphrase („Новият състав на ВСС“ over "Висш съдебен съвет");
    /// it only has to tell a foreign label from the group's own.
    static func labelFits(_ label: String, texts: [String]) -> Bool {
        func stems(_ text: String) -> Set<String> {
            Set(text.split { !$0.isLetter && !$0.isNumber }.compactMap { word in
                let acronym = word.count >= 2 && word.allSatisfy { $0.isUppercase || $0.isNumber }
                guard word.count >= 4 || acronym else { return nil }
                return String(word.lowercased().prefix(5))
            })
        }
        let wanted = stems(label)
        return texts.contains { !stems($0).isDisjoint(with: wanted) }
    }

    /// A pair the heuristics would link, and how sure they are of it.
    private struct Edge {
        var a: Int
        var b: Int
        var strength: Double
    }

    /// Links closer than this many days apart follow the ordinary rules.
    private static let nearDays = 2.0
    /// Up to here a link needs a name or phrase that pins the story.
    private static let midDays = 7.0
    /// Past this nothing links: a story that went quiet for three weeks
    /// and came back is a new group.
    private static let farDays = 21.0

    /// A name has to be in this many titles within a few days to count
    /// as a running story's name.
    private static let storyNameCarriers = 12

    /// How many members of a group of `size` must each have a link into
    /// the other group before the two may join.
    private static func witnesses(_ size: Int) -> Int {
        size < 4 ? 1 : 2
    }

    /// A headline that lists several stories ("Бизнес закуска: 🥐 A; B;
    /// C", "Три минути: A. B"): parts divided by semicolons, or a rubric
    /// followed by more than one sentence. It shares a name with each of
    /// its stories and used to weld them into one group.
    static func isDigest(_ title: String) -> Bool {
        let parts = title.split(separator: ";").filter { words(in: $0).count >= 2 }
        if parts.count >= 2 { return true }
        guard let body = rubricBodyStart(title) else { return false }
        var sentences = 0
        var current = 0
        let scalars = Array(title[body...])
        for (i, ch) in scalars.enumerated() {
            if ch.isLetter || ch.isNumber { current += 1 }
            let ends = (ch == "." || ch == "?" || ch == "!") && (i + 1 == scalars.count || scalars[i + 1] == " ")
            if ends || i + 1 == scalars.count {
                if current >= 8 { sentences += 1 }
                current = 0
            }
        }
        return sentences >= 2
    }

    /// Turns the pair links into groups. Plain union-find made every
    /// link a merge, so one stray pair fused two stories: a digest naming
    /// both the Varna mayor and Nvidia joined fifty articles to fifteen.
    /// Here the strongest links go first, a lone article joins whatever
    /// it links to, and two groups that both have three or more members
    /// join only when enough members on each side (`witnesses`) have a
    /// link across. A digest never counts as a witness and never starts
    /// a group: at the end it is attached, alone, to the group of its
    /// strongest link.
    private static func cluster(_ edges: [Edge], count: Int, digest: [Bool], find: (Int) -> Int,
                                union: (Int, Int) -> Void, excluded: (Int, Int) -> Bool) {
        let ordered = edges.sorted {
            $0.strength != $1.strength ? $0.strength > $1.strength : ($0.a != $1.a ? $0.a < $1.a : $0.b < $1.b)
        }
        var adjacent: [Int: Set<Int>] = [:]
        for edge in ordered where !digest[edge.a] && !digest[edge.b] {
            adjacent[edge.a, default: []].insert(edge.b)
            adjacent[edge.b, default: []].insert(edge.a)
        }
        var members: [Int: [Int]] = [:]
        for i in 0..<count { members[find(i), default: []].append(i) }
        func mayJoin(_ ra: Int, _ rb: Int) -> Bool {
            guard let a = members[ra], let b = members[rb], !excluded(ra, rb) else { return false }
            if a.count < 4 || b.count < 4 { return true }
            let inB = Set(b), inA = Set(a)
            let fromA = a.filter { !(adjacent[$0]?.isDisjoint(with: inB) ?? true) }.count
            let fromB = b.filter { !(adjacent[$0]?.isDisjoint(with: inA) ?? true) }.count
            return fromA >= witnesses(a.count) && fromB >= witnesses(b.count)
        }
        func join(_ ra: Int, _ rb: Int) {
            let all = (members.removeValue(forKey: ra) ?? []) + (members.removeValue(forKey: rb) ?? [])
            union(ra, rb)
            members[find(ra)] = all
        }
        // A refused pair is looked at again once the groups have grown:
        // a later link can be the second witness an earlier one lacked.
        var changed = true
        while changed {
            changed = false
            for edge in ordered where !digest[edge.a] && !digest[edge.b] {
                let ra = find(edge.a), rb = find(edge.b)
                if ra != rb, mayJoin(ra, rb) {
                    join(ra, rb)
                    changed = true
                }
            }
        }
        for edge in ordered where digest[edge.a] != digest[edge.b] {
            let (leaf, other) = digest[edge.a] ? (edge.a, edge.b) : (edge.b, edge.a)
            let rl = find(leaf), ro = find(other)
            if rl != ro, members[rl]?.count == 1, !excluded(rl, ro) { join(rl, ro) }
        }
    }

    private static func singleton(_ article: Article) -> TopicGroup {
        TopicGroup(id: article.id, headline: nil, articles: [article])
    }

    private static func cosineDistance(_ a: [Double], _ b: [Double]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 2 }
        var dot = 0.0, na = 0.0, nb = 0.0
        for k in a.indices {
            dot += a[k] * b[k]
            na += a[k] * a[k]
            nb += b[k] * b[k]
        }
        let denom = (na.squareRoot() * nb.squareRoot())
        guard denom > 0 else { return 2 }
        return 1 - dot / denom
    }

    /// Regroup the members of one group after some were removed (exact:
    /// clusters are connected components of the link graph, so losing a
    /// member can only split its own component). Same output shape as
    /// `group`, sorted newest first.
    static func regroup(_ members: [Article], sensitivity: Double, hints: GroupingHints = GroupingHints(),
                        frequencies: TokenFrequencies? = nil) -> [TopicGroup] {
        group(members, sensitivity: sensitivity, hints: hints, frequencies: frequencies)
    }

    /// Human-readable label for a group: the tokens shared by most member
    /// titles, rendered in their original casing from the first title that
    /// contains them. Names come first: a quoted title or a named entity
    /// labels a story, a shared verb ("спечели") or common noun does not,
    /// so phrases rank above capitalised words, which rank above the rest,
    /// and two or more phrases make a complete label on their own. The
    /// picks are shown in the order they appear in the newest title.
    /// In how many titles the word stemming to `first` is directly
    /// followed by the word stemming to `second`, with nothing but
    /// whitespace, brackets or quotes between them: "Локо (София)" is one
    /// name, "Иран: Войната" is not.
    private static func adjacentCount(_ first: String, _ second: String, in titles: [String]) -> Int {
        titles.filter { title in
            let words = title.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            return zip(words, words.dropFirst()).contains { a, b in
                stem(a.lowercased()) == first && stem(b.lowercased()) == second
                    && title[a.endIndex..<b.startIndex].allSatisfy { $0.isWhitespace || "()„“”\"«»".contains($0) }
            }
        }.count
    }

    private static func headline(for tokenSets: [TitleTokens], titles: [String]) -> String? {
        var counts: [String: Int] = [:]
        var quotedTokens = Set<String>()
        for set in tokenSets { quotedTokens.formUnion(set.quoted) }
        for set in tokenSets {
            for t in set.tokens { counts[t, default: 0] += 1 }
            // a phrase another member quotes and this one writes plainly
            // is shared with it too (see plainMatches)
            for phrase in quotedTokens where !set.tokens.contains(phrase)
                && plainMatches(of: [phrase], in: set, except: []) > 0 {
                counts[phrase, default: 0] += 1
            }
        }
        let majority = (tokenSets.count + 1) / 2
        var candidates = counts.filter { $0.value > majority || $0.value == tokenSets.count }
        // A big story is told from many sides and may have no word most
        // of its titles share: a third of them is a label too.
        if candidates.isEmpty, tokenSets.count >= 6 {
            candidates = counts.filter { $0.value * 3 >= tokenSets.count }
        }
        let ranked = candidates
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .map(\.key)
        // A common phrase makes its component words redundant: without this
        // a name group would label itself "South Korea · Korea · South".
        let phrases = ranked.filter { $0.contains(" ") }
        let common = ranked.filter { token in
            token.contains(" ") || !phrases.contains { phrase in
                phrase.split(separator: " ").contains(Substring(token))
            }
        }
        guard !common.isEmpty else { return nil }

        struct Pick {
            var token: String
            var display: String
            var isPhrase: Bool
            var isQuoted: Bool   // a quoted phrase: shown in „…“ so "Да, България" reads as one unit
            var isProper: Bool   // capitalised somewhere other than a title's first word
            var order: Int       // candidate rank (count, then alphabetical)
            var position: Int    // word index in the newest title (Int.max if absent)
            var words: Int       // how many words the pick spans there
        }
        var picks: [Pick] = []
        for (order, token) in common.enumerated() {
            var display: String? = nil
            var proper = false
            var position = Int.max
            let words = token.split(separator: " ").count
            if token.hasPrefix("#") {
                // An amount: show it as the newest title writes it ("1,2
                // млрд"), number plus the magnitude word that follows.
                let parts = token.dropFirst().components(separatedBy: " ")
                let number = parts[0].replacingOccurrences(of: ".", with: "[.,]")
                let pattern = parts.count > 1 ? "\\b\(number)\\s*\\p{L}+" : "\\b\(number)\\b"
                let regex = try? NSRegularExpression(pattern: pattern)
                outer: for (t, title) in titles.enumerated() {
                    let range = NSRange(title.startIndex..., in: title)
                    if let match = regex?.firstMatch(in: title, range: range),
                       let found = Range(match.range, in: title) {
                        display = String(title[found])
                        if t == 0 { position = self.words(in: title[..<found.lowerBound]).count }
                        break outer
                    }
                }
            } else if token.contains(" ") {
                // Phrase tokens are stemmed word by word, so find the run of
                // title words with the same stems and show it as written
                // ("златн лъв" is recovered as „Златен лъв“).
                let parts = token.split(separator: " ").map(String.init)
                outer: for (t, title) in titles.enumerated() {
                    let titleWords = title.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                    guard titleWords.count >= parts.count else { continue }
                    for start in 0...(titleWords.count - parts.count) {
                        let window = titleWords[start..<start + parts.count]
                        if window.map({ stem($0.lowercased()) }) == parts {
                            display = String(title[window.first!.startIndex..<window.last!.endIndex])
                            if t == 0 { position = start }
                            break outer
                        }
                    }
                }
            } else {
                outer: for (t, title) in titles.enumerated() {
                    for (w, word) in title.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).enumerated() {
                        // stemmed compare: token "детск" is recovered from
                        // a title that spells it "Детската"
                        if stem(word.lowercased()) == token {
                            display = String(word)
                            // capitalised mid-title, or an acronym anywhere ("САЩ", "ВСС")
                            proper = (w > 0 && (word.first?.isUppercase ?? false))
                                || (word.count >= 2 && word.allSatisfy(\.isUppercase))
                            if t == 0 { position = w }
                            break outer
                        }
                    }
                }
            }
            picks.append(Pick(token: token, display: display ?? token.capitalized, isPhrase: token.contains(" ") || token.hasPrefix("#"),
                              isQuoted: quotedTokens.contains(token) && !token.hasPrefix("#"),
                              isProper: proper, order: order, position: position, words: words))
        }
        // A capitalised word that opens the newest title right before a
        // proper pick is the first half of that name ("Асен" before
        // "Василев"): rank it with the names so the pair survives the cut.
        for i in picks.indices where !picks[i].isProper && picks[i].position == 0
            && picks[i].display.first?.isUppercase == true {
            let next = picks[i].position + picks[i].words
            if picks.contains(where: { $0.isProper && $0.position == next }) {
                picks[i].isProper = true
            }
        }
        picks.sort {
            if $0.isPhrase != $1.isPhrase { return $0.isPhrase }
            if $0.isProper != $1.isProper { return $0.isProper }
            return $0.order < $1.order
        }
        let phraseCount = picks.filter(\.isPhrase).count
        let names = Array(picks.filter { $0.isPhrase || $0.isProper }.prefix(3))
        let plainPicks = picks.filter { !($0.isPhrase || $0.isProper) }
        var chosen: [Pick]
        if phraseCount >= 2 {
            chosen = Array(picks.prefix(min(phraseCount, 3)))
        } else if names.isEmpty {
            chosen = Array(plainPicks.prefix(3))
        } else {
            // Once a name or phrase identifies the story, one plain word is
            // enough to say what about it: "„Да, България“ · помилвани", not
            // "Да, България · документи · помилвани". The plain word that
            // completes a name ("Стара планина", "Шампионската лига") beats
            // a better-ranked one elsewhere: it must follow that name in
            // most of the titles, so a one-off "Русия атака" doesn't pass
            // for a name, and the name must be a capitalised word rather
            // than an acronym: "ЕЦБ повиши" is a sentence, not a name.
            let completing = plainPicks.first { plain in
                names.contains { name in
                    !name.isPhrase && !name.display.allSatisfy(\.isUppercase)
                        && adjacentCount(name.token, plain.token, in: titles) * 2 > titles.count
                }
            }
            chosen = names
            if names.count < 3, let plain = completing ?? plainPicks.first { chosen.append(plain) }
        }
        chosen.sort { $0.position < $1.position }
        // Adjacent capitalised picks are one name: "Асен Василев" opens its
        // titles, so the tokenizer (which skips the sentence-initial word)
        // never made it a phrase, but shown side by side it reads as one.
        var parts: [String] = []
        var previous: Pick? = nil
        for pick in chosen {
            let display = pick.isQuoted ? "„" + pick.display + "“" : pick.display
            // Adjacent picks join when both are capitalised (and really
            // adjacent somewhere: "Иран: Войната" is not "Иран Войната"),
            // or when a plain word follows a name it completes in most
            // titles ("Стара планина").
            let adjacent = previous.map { adjacentCount($0.token, pick.token, in: titles) } ?? 0
            if let last = previous, !parts.isEmpty, !pick.isQuoted, !last.isQuoted,
               !pick.isPhrase, !last.isPhrase,
               pick.position != Int.max, pick.position == last.position + last.words,
               last.display.first?.isUppercase == true,
               (pick.display.first?.isUppercase == true && adjacent > 0)
                || (last.isProper && !pick.isProper && adjacent * 2 > titles.count) {
                parts[parts.count - 1] += " " + display
            } else {
                parts.append(display)
            }
            previous = pick
        }
        return parts.joined(separator: " · ")
    }
}
