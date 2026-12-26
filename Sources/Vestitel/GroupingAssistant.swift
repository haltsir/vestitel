import Foundation

/// The Claude assist for topic grouping: an optional helper, never the
/// grouper. After a refresh the articles that arrived (and have not been
/// looked at yet) go to Claude Haiku together with the stories already in
/// the inbox, and its verdicts ("A3 is the story G12 covers", "A1 and A4
/// are one new story") come back as `GroupingHints`: extra links that
/// `TopicGrouper.group` unions before its own pass, plus a headline per
/// story it formed. The heuristics stay the baseline: with the toggle off,
/// no key, no network or a refused request the grouping is exactly what it
/// is today.
///
/// A second request per run reviews the groups as they stand
/// (`runReviewPass`): members that do not belong become exclusions the
/// heuristics honour, and groups that are one story get linked. A group
/// is reviewed once per composition (`aiReviewed`, with subsets of a
/// reviewed group counting as reviewed, so a clear never costs a call).
/// That includes the groups the first pass formed or joined: they used
/// to be exempt, and a Haiku join nobody checked (a wild turkey on a
/// motorway filed under the vice-president's turkey dinner) stuck until
/// its articles purged. What the review itself merged counts as reviewed.
///
/// Verdicts are remembered per article id (`AppStore.groupingHints`,
/// `aiAssessed`) and pruned with the articles, so every arrival is asked
/// about once in its life and the grouping stays stable after the answer.
/// A verdict that lands while the inbox is held (popover open on the Inbox
/// tab) waits in `pendingHints`: regrouping under the reader would shift
/// the list the hold exists to keep still.
///
/// Every number in an answer travels with an echo of the title it names
/// (`echoRule`, the first words of the article's headline, or of a
/// group's first member), and a verdict whose echo does not open that
/// title is dropped (`echoMatches`): at low effort Haiku once wrote the
/// right headline with one index off by one, and two unrelated articles
/// with adjacent numbers became "one story". A dropped verdict costs
/// nothing; a wrong link sticks until the articles purge.
///
/// Raw HTTP to the Messages API (there is no Swift SDK): structured output
/// pins the answer to `outputSchema`, effort is low (this is
/// classification), and nothing but titles, sources and the first lines
/// of summaries ever leaves the Mac. `VESTITEL_AI_URL` points a test
/// instance at a stand-in endpoint (same response shape).
enum GroupingAssistant {
    static let model = "claude-haiku-5-5"
    /// The review pass judges whole groups at once, one request per run,
    /// and a wrong call there sticks: Sonnet at low effort reads the
    /// difference between a crash and an ailing bishop that Haiku missed,
    /// for a few cents a day.
    static let reviewModel = "claude-sonnet-5-5"
    static let apiVersion = "2026-10-21"
    static let defaultEndpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    /// Arrivals per request; a first run over a large inbox takes several.
    static let batchSize = 60
    /// Existing articles older than this (before the oldest arrival in the
    /// batch) are not shown: a same-story pair is days apart at most, and
    /// the whole inbox would be tokens for nothing.
    static let window: TimeInterval = 3 * 24 * 60 * 60
    /// Groups judged per review request. Forty in one request came back
    /// "nothing to change" in sixteen tokens, with console games of three
    /// platforms under "Nintendo Switch" among them; the same groups ten
    /// at a time got a dozen splits.
    static let reviewBatch = 10
    /// Review requests per run; the rest waits for the next refresh.
    static let reviewRounds = 4
    /// Member titles shown per existing story.
    static let titlesPerStory = 4
    static let summaryLength = 220

    static var endpoint: URL {
        if let override = ProcessInfo.processInfo.environment["VESTITEL_AI_URL"],
           let url = URL(string: override) {
            return url
        }
        return defaultEndpoint
    }

    /// A newly arrived article, not yet judged.
    struct Arrival {
        var id: String
        var title: String
        var source: String
        var summary: String?
    }

    /// A story already in the inbox: one group of the current grouping,
    /// singletons included (most are).
    struct Story {
        var ids: [String]
        var headline: String?
        /// (title, source), newest first, in the order of `ids`.
        var members: [(title: String, source: String)]
        /// The headline the assist gave this story earlier, if any: an
        /// arrival joining it adopts that label rather than renaming the
        /// story after itself ("Телефонна линия за близките" was the
        /// twelfth article of the Trakia crash, and became its title).
        var label: String? = nil
        /// What an echo of this group must open (`echoRule`).
        var firstTitle: String { members.first?.title ?? "" }
    }

    struct Verdict {
        var hints = GroupingHints()
        /// Every arrival the request covered: asked once, whatever the answer.
        var assessed: Set<String> = []
        var joined = 0
        var formed = 0
        /// Verdicts dropped because the echoed title did not match the number.
        var mismatched = 0
        /// Arrivals a dropped verdict named: worth asking about once more.
        var dropped: Set<String> = []
    }

    enum AssistError: Error, Equatable {
        case refused
        case truncated
        case badResponse
    }

    static let sameStoryDefinition = """
    Two articles belong together only when they report the same concrete event or development: \
    the same thing happened to the same people or organisations at the same time. The same topic, \
    rubric, sport, competition, politician or ongoing conflict is not enough: different matches of \
    one tournament, different days of one war, two unrelated price reports, or two statements by \
    the same minister on different matters are separate stories. So are two articles that only \
    share a subject or an occasion: a politician serving a holiday turkey and a wild turkey on a \
    motorway, two recipes for the same pan, two accidents of the same kind. A follow-up to an event (a \
    reaction, a verdict, the next step) is the same story when the headlines clearly refer to that \
    one event. When unsure, keep articles apart.
    """

    static let headlineRule = """
    A headline is the story in two to six words, in the language of its articles, sentence case, \
    no final punctuation, naming the subject (who or what happened), never a generic rubric like \
    "Политика" or "Sports".
    """

    static let echoRule = """
    Right after every number you give comes a field for the title it stands for (articleTitle \
    after an article number, groupTitle after a group number, memberTitle after a member number): \
    put there the first three words of that item's own line, copied exactly from the list (for a \
    group, the first three words of its first listed member). An article joining a group often \
    words the same story differently, in another script or language even: articleTitle is the \
    article's own wording, never the group's. An entry whose words do not match its number is \
    discarded.
    """

    static let systemPrompt = """
    You help a news reader cluster headlines that report the same story. You get the reader's \
    current story groups (G1, G2, …; most hold a single article) and newly arrived articles \
    (A1, A2, …), mostly Bulgarian and English news.

    \(sameStoryDefinition)

    For each new article that reports a story an existing group already covers, list it under \
    assignments with that group's number. New articles that report the same story as each other \
    and match no existing group form one entry under newGroups. Leave out every article that fits \
    nowhere; most will. Never list an article in both places or twice.

    \(echoRule)

    Give every assignment and new group a headline. \(headlineRule)
    """

    /// The closing lines about an empty "merges" are there because without
    /// them Sonnet wrote a merges entry in most answers that had nothing to
    /// merge, headline "x", naming one group or two unrelated ones (replayed
    /// on six logged requests, 2026-12-17: a two-group filler in 10 of 36
    /// answers without the lines, in none of 35 with them). The parser drops
    /// a merge without a headline either way.
    static let reviewSystemPrompt = """
    You review story groups that a news reader's app formed by matching words across headlines, \
    mostly Bulgarian and English news. Groups to review come first (G1, G2, …), each with \
    numbered members, newest first; "other recent groups" follow and are only there for merges.

    \(sameStoryDefinition)

    For every group to review that mixes different stories, add a splits entry listing its \
    stories: each story is the members that report one and the same concrete event, and a \
    member that shares its event with nobody else in the group is a story of one. Members you \
    do not list stay together as one story, so the group's main story need not be spelled out. \
    Follow-ups of one event (reactions, condolences, the toll rising, officials responding, the \
    next step) belong to that event's story; separate stories means separate events. An affair \
    that unfolds over days is one story, not one per episode: an official removed from office, \
    the court rulings on it, the protests and the parties' reactions all belong together. Split \
    only what is about something else altogether. A group that is one story needs no entry. Then, among all listed groups, add a merges entry \
    for each set of groups that report one and the same story, with a headline for the merged \
    story. \(headlineRule) When unsure, leave a group as it is and do not merge. Most reviews find \
    nothing to merge: the answer is then "merges": []. An empty list is a complete answer; never \
    write an entry to say there is nothing, and never a merge that names a single group.

    \(echoRule)
    """

    /// A number plus the echoed title it stands for (`echoRule`). The
    /// field names are chosen so that sorted keys (how `body` serialises)
    /// put each number first, its echo right after it and the headline
    /// last: the answer follows the schema's order, and from an unordered
    /// dictionary it once came out as headline, title, article, with the
    /// echo written before the number it was meant to check and worded
    /// like the headline just written („Антропик набра рекордните“ for an
    /// article titled "Anthropic набра 81 млрд.").
    private static func numbered(_ key: String) -> [String: Any] {
        [
            "type": "object",
            "properties": [key: ["type": "integer"], key + "Title": ["type": "string"]],
            "required": [key, key + "Title"],
            "additionalProperties": false,
        ]
    }

    static let reviewSchema: [String: Any] = [
        "type": "object",
        "properties": [
            "splits": [
                "type": "array",
                "items": [
                    "type": "object",
                    "properties": [
                        "group": ["type": "integer"],
                        "groupTitle": ["type": "string"],
                        "stories": ["type": "array", "items": ["type": "array", "items": numbered("member")]],
                    ],
                    "required": ["group", "groupTitle", "stories"],
                    "additionalProperties": false,
                ],
            ],
            "merges": [
                "type": "array",
                "items": [
                    "type": "object",
                    "properties": [
                        "groups": ["type": "array", "items": numbered("group")],
                        "headline": ["type": "string"],
                    ],
                    "required": ["groups", "headline"],
                    "additionalProperties": false,
                ],
            ],
        ],
        "required": ["splits", "merges"],
        "additionalProperties": false,
    ]

    static let outputSchema: [String: Any] = [
        "type": "object",
        "properties": [
            "assignments": [
                "type": "array",
                "items": [
                    "type": "object",
                    "properties": [
                        "article": ["type": "integer"],
                        "articleTitle": ["type": "string"],
                        "group": ["type": "integer"],
                        "groupTitle": ["type": "string"],
                        "headline": ["type": "string"],
                    ],
                    "required": ["article", "articleTitle", "group", "groupTitle", "headline"],
                    "additionalProperties": false,
                ],
            ],
            "newGroups": [
                "type": "array",
                "items": [
                    "type": "object",
                    "properties": [
                        "articles": ["type": "array", "items": numbered("article")],
                        "headline": ["type": "string"],
                    ],
                    "required": ["articles", "headline"],
                    "additionalProperties": false,
                ],
            ],
        ],
        "required": ["assignments", "newGroups"],
        "additionalProperties": false,
    ]

    /// The user message: numbered stories, then numbered arrivals.
    static func prompt(stories: [Story], arrivals: [Arrival]) -> String {
        var lines: [String] = []
        lines.append("Existing groups:")
        if stories.isEmpty { lines.append("(none)") }
        for (n, story) in stories.enumerated() {
            var head = "G\(n + 1)"
            if let headline = story.headline, !headline.isEmpty { head += " (\(headline))" }
            lines.append(head + ":")
            for member in story.members.prefix(titlesPerStory) {
                lines.append("  - \(oneLine(member.title)) [\(member.source)]")
            }
            if story.members.count > titlesPerStory {
                lines.append("  - (+\(story.members.count - titlesPerStory) more)")
            }
        }
        lines.append("")
        lines.append("New articles:")
        for (n, arrival) in arrivals.enumerated() {
            lines.append("A\(n + 1): \(oneLine(arrival.title)) [\(arrival.source)]")
            if let summary = arrival.summary, !summary.isEmpty {
                lines.append("    \(snippet(summary))")
            }
        }
        return lines.joined(separator: "\n")
    }

    static func requestBody(stories: [Story], arrivals: [Arrival]) -> Data {
        body(model: model, system: systemPrompt, schema: outputSchema, prompt: prompt(stories: stories, arrivals: arrivals))
    }

    static func reviewRequestBody(subjects: [Story], context: [Story]) -> Data {
        body(model: reviewModel, system: reviewSystemPrompt, schema: reviewSchema, prompt: reviewPrompt(subjects: subjects, context: context))
    }

    private static func body(model: String, system: String, schema: [String: Any], prompt: String) -> Data {
        let body: [String: Any] = [
            "model": model,
            "max_tokens": 8192,
            "system": system,
            "output_config": [
                "effort": "low",
                "format": ["type": "json_schema", "schema": schema],
            ],
            "messages": [
                ["role": "user", "content": prompt],
            ],
        ]
        return (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])) ?? Data()
    }

    static func request(apiKey: String, body: Data) -> URLRequest {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue(apiVersion, forHTTPHeaderField: "anthropic-version")
        request.setValue("Vestitel", forHTTPHeaderField: "User-Agent")
        request.httpBody = body
        request.timeoutInterval = 90
        return request
    }

    /// The review message: the groups to judge, members numbered within
    /// each, then the other recent groups (merge candidates only).
    static func reviewPrompt(subjects: [Story], context: [Story]) -> String {
        var lines: [String] = []
        func emit(_ story: Story, number: Int) {
            var head = "G\(number)"
            if let headline = story.headline, !headline.isEmpty { head += " (\(headline))" }
            lines.append(head + ":")
            for (m, member) in story.members.enumerated() {
                lines.append("  \(m + 1). \(oneLine(member.title)) [\(member.source)]")
            }
        }
        lines.append("Groups to review:")
        for (n, story) in subjects.enumerated() { emit(story, number: n + 1) }
        lines.append("")
        lines.append("Other recent groups (for merges only):")
        if context.isEmpty { lines.append("(none)") }
        for (n, story) in context.enumerated() { emit(story, number: subjects.count + n + 1) }
        return lines.joined(separator: "\n")
    }

    struct ReviewVerdict {
        var hints = GroupingHints()
        /// Compositions judged (the subjects as sent, and what a split kept).
        var reviewed: [[String]] = []
        var splits = 0
        var merges = 0
        var mismatched = 0
    }

    /// A split is a partition: members in different stories (the unlisted
    /// members are one more story, together) become exclusions, each story of two
    /// or more counts as reviewed, and the label stays with the largest
    /// story only (the Spain train crash wore "Верижната катастрофа на
    /// Тракия" after leaving that group). Merges link the groups' first
    /// members and label all of them. Group numbers run over subjects
    /// then context, as in the prompt; a split may only name a subject.
    /// `apart` is the exclusions already stored: a merge of groups an
    /// earlier split separated is ignored (the model split the Spanish
    /// election in one run and merged the halves in the next; the grouper
    /// would not apply the link, and the halves would share its label).
    static func parseReview(_ data: Data, subjects: [Story], context: [Story], apart: Set<String> = []) throws -> ReviewVerdict {
        let answer = try answerObject(data)
        let all = subjects + context
        var verdict = ReviewVerdict()
        verdict.reviewed = subjects.map(\.ids)
        let subjectTitles = subjects.map(\.firstTitle), allTitles = all.map(\.firstTitle)

        for item in answer["splits"] as? [[String: Any]] ?? [] {
            guard let g = index(item, key: "group", echo: "groupTitle", in: subjectTitles, mismatched: &verdict.mismatched) else { continue }
            let story = subjects[g]
            let memberTitles = story.members.map(\.title)
            // a split with a wrong member number is not this group's verdict:
            // apply what matched, but ask about the group again next run
            let mismatchedBefore = verdict.mismatched
            defer {
                if verdict.mismatched > mismatchedBefore { verdict.reviewed.removeAll { $0 == story.ids } }
            }
            // story number per member
            var part = Array(repeating: -1, count: story.ids.count)
            var listed: [[Int]] = []
            for list in item["stories"] as? [[[String: Any]]] ?? [] {
                var members: [Int] = []
                for entry in list {
                    if let m = index(entry, key: "member", echo: "memberTitle", in: memberTitles, mismatched: &verdict.mismatched),
                       story.ids.indices.contains(m), part[m] == -1 {
                        part[m] = listed.count
                        members.append(m)
                    }
                }
                if !members.isEmpty { listed.append(members) }
            }
            // nothing matched: no story to keep, nothing to keep apart
            guard !listed.isEmpty else { continue }
            // Members nobody listed stay together, one more story. They
            // used to stand alone each, and an answer that named only the
            // two bomb-threat articles in a fifty-article story about a
            // mayor's removal would have left the other forty-eight as
            // singletons, every pair of them excluded.
            let rest = part.indices.filter { part[$0] == -1 }
            if !rest.isEmpty {
                for m in rest { part[m] = listed.count }
                listed.append(rest)
            }
            // one story holding everyone is the group as it stands
            guard listed.count > 1 else { continue }
            for members in listed where members.count > 1 { verdict.reviewed.append(members.map { story.ids[$0] }) }
            // the label stays with the largest story; everyone else leaves it behind
            let keeper = listed.indices.max { listed[$0].count < listed[$1].count } ?? 0
            for m in part.indices where part[m] != keeper { verdict.hints.unlabelled.insert(story.ids[m]) }
            for a in story.ids.indices {
                for b in story.ids.indices where a < b && part[a] != part[b] {
                    verdict.hints.exclude(GroupingHints.key(story.ids[a], story.ids[b]))
                }
            }
            verdict.splits += 1
        }

        var merged = Set<Int>()
        for item in answer["merges"] as? [[String: Any]] ?? [] {
            var groups: [Int] = []
            for entry in item["groups"] as? [[String: Any]] ?? [] {
                guard let g = index(entry, key: "group", echo: "groupTitle", in: allTitles, mismatched: &verdict.mismatched),
                      !merged.contains(g), !groups.contains(g) else { continue }
                groups.append(g)
            }
            // A merge with no headline is not a verdict. The schema requires
            // the field, and a review with nothing to merge sometimes fills
            // the array anyway: one entry, headline "x", naming a group or
            // two. One such entry joined a House vote on the Epstein files
            // to a child's death in Vratsa.
            guard groups.count >= 2, let headline = cleanHeadline(item["headline"]) else { continue }
            let separated = !apart.isEmpty && groups.contains { x in
                groups.contains { y in
                    x < y && all[x].ids.contains { a in all[y].ids.contains { apart.contains(GroupingHints.key(a, $0)) } }
                }
            }
            guard !separated else { continue }
            merged.formUnion(groups)
            for (x, y) in zip(groups, groups.dropFirst()) {
                guard let a = all[x].ids.first, let b = all[y].ids.first else { continue }
                verdict.hints.link(GroupingHints.key(a, b))
            }
            for g in groups { for id in all[g].ids { verdict.hints.headlines[id] = headline } }
            // its own verdict: not a subject of the next run
            verdict.reviewed.append(groups.flatMap { all[$0].ids })
            verdict.merges += 1
        }
        return verdict
    }

    /// Turns a Messages API response into hints. Indices are 1-based (G1,
    /// A1) as in the prompt; anything out of range, a duplicate, a number
    /// whose echoed title does not match, or a "group" of one is ignored
    /// rather than failing the batch.
    static func parse(_ data: Data, stories: [Story], arrivals: [Arrival]) throws -> Verdict {
        let answer = try answerObject(data)
        var verdict = Verdict()
        verdict.assessed = Set(arrivals.map(\.id))
        var placed = Set<Int>()
        let arrivalTitles = arrivals.map(\.title), storyTitles = stories.map(\.firstTitle)

        for item in answer["assignments"] as? [[String: Any]] ?? [] {
            let before = verdict.mismatched
            guard let a = index(item, key: "article", echo: "articleTitle", in: arrivalTitles, mismatched: &verdict.mismatched),
                  let g = index(item, key: "group", echo: "groupTitle", in: storyTitles, mismatched: &verdict.mismatched),
                  !placed.contains(a) else {
                if verdict.mismatched > before, let n = item["article"] as? Int, arrivals.indices.contains(n - 1) {
                    verdict.dropped.insert(arrivals[n - 1].id)
                }
                continue
            }
            placed.insert(a)
            let arrival = arrivals[a], story = stories[g]
            // no headline, no verdict: a placeholder ("x") is what the model
            // writes into an entry it had no reason to make (see the same
            // guard on a review merge)
            guard let anchor = story.ids.first, let written = cleanHeadline(item["headline"]) else { continue }
            verdict.hints.link(GroupingHints.key(arrival.id, anchor))
            let headline = story.label ?? written
            for id in story.ids + [arrival.id] { verdict.hints.headlines[id] = headline }
            verdict.joined += 1
        }

        for item in answer["newGroups"] as? [[String: Any]] ?? [] {
            var members: [Int] = []
            for entry in item["articles"] as? [[String: Any]] ?? [] {
                let before = verdict.mismatched
                guard let a = index(entry, key: "article", echo: "articleTitle", in: arrivalTitles, mismatched: &verdict.mismatched),
                      !placed.contains(a), !members.contains(a) else {
                    if verdict.mismatched > before, let n = entry["article"] as? Int { verdict.dropped.insert(arrivals[n - 1].id) }
                    continue
                }
                members.append(a)
            }
            guard members.count >= 2, let headline = cleanHeadline(item["headline"]) else { continue }
            placed.formUnion(members)
            for (x, y) in zip(members, members.dropFirst()) {
                verdict.hints.link(GroupingHints.key(arrivals[x].id, arrivals[y].id))
            }
            for m in members { verdict.hints.headlines[arrivals[m].id] = headline }
            verdict.formed += 1
        }
        return verdict
    }

    /// The structured answer inside a Messages response, or why there is none.
    private static func answerObject(_ data: Data) throws -> [String: Any] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AssistError.badResponse
        }
        switch json["stop_reason"] as? String {
        case "refusal": throw AssistError.refused
        case "max_tokens": throw AssistError.truncated
        default: break
        }
        guard let content = json["content"] as? [[String: Any]],
              let text = content.first(where: { $0["type"] as? String == "text" })?["text"] as? String,
              let answer = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            throw AssistError.badResponse
        }
        return answer
    }

    /// The API's error message for a non-200 answer, if it sent one.
    static func errorMessage(in data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let error = json["error"] as? [String: Any],
              let message = error["message"] as? String else { return nil }
        return message
    }

    /// The 0-based index the 1-based number under `key` names, provided the
    /// title echoed under `echo` opens that item's title. Out of range is
    /// nil; in range but echoing another title is nil and counted.
    private static func index(_ item: [String: Any], key: String, echo: String, in titles: [String], mismatched: inout Int) -> Int? {
        guard let n = item[key] as? Int, titles.indices.contains(n - 1) else { return nil }
        guard echoMatches(item[echo], titles[n - 1]) else { mismatched += 1; return nil }
        return n - 1
    }

    /// Letters and digits only, lowercased: the echo need not get quotes,
    /// dashes or spacing right, only the words.
    static func echoMatches(_ echo: Any?, _ title: String) -> Bool {
        func letters(_ s: String) -> String {
            String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
        }
        guard let echo = echo as? String else { return false }
        let key = letters(echo)
        return !key.isEmpty && letters(title).hasPrefix(key)
    }

    private static func cleanHeadline(_ raw: Any?) -> String? {
        guard var headline = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !headline.isEmpty else { return nil }
        while let last = headline.last, ".;:!".contains(last) { headline.removeLast() }
        if headline.count > 80 { headline = String(headline.prefix(80)) }
        return isHeadline(headline) ? headline : nil
    }

    /// The schema makes "headline" required, so a model with nothing to say
    /// fills it with a placeholder: a literal "x" once named a nine-article
    /// group and every arrival adopted it. A headline is two words or more
    /// (`headlineRule`); anything less leaves the heuristic label standing.
    static func isHeadline(_ text: String) -> Bool {
        text.split(whereSeparator: \.isWhitespace).filter { $0.contains { $0.isLetter || $0.isNumber } }.count >= 2
    }

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
    }

    private static func snippet(_ summary: String) -> String {
        let flat = oneLine(summary.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression))
        guard flat.count > summaryLength else { return flat }
        return String(flat.prefix(summaryLength)).trimmingCharacters(in: .whitespaces) + "…"
    }
}

// MARK: - Request log

/// What was asked and what came back, one JSON object per line in
/// `grouping-assist.jsonl` next to state.json: a wrong verdict sticks until
/// its articles purge, and without the exchange it can only be guessed at
/// from its after-effects (the group named "x"). Per machine, never synced
/// or exported; holds feed headlines and summaries, never the API key.
/// Bounded by age and size, trimmed once per run.
enum AssistLog {
    static let maxAge: TimeInterval = 7 * 24 * 3600
    /// A request is ~35 KB (the prompt lists the current groups), about a
    /// hundred a day: 2 MB held 18 hours.
    static let maxBytes = 10_000_000

    /// One line: `prompt` is the user message as sent (the numbers in the
    /// answer mean nothing without it), `response` the API's body as text.
    static func line(at: Date, pass: String, model: String, status: Int, prompt: String,
                     response: Data, outcome: [String: Any]) -> Data {
        let entry: [String: Any] = [
            "at": ISO8601DateFormatter().string(from: at),
            "pass": pass,
            "model": model,
            "status": status,
            "prompt": prompt,
            "response": String(decoding: response, as: UTF8.self),
            "outcome": outcome,
        ]
        var data = (try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        data.append(0x0A)
        return data
    }

    /// Which request joined two articles, newest first: the pass and model
    /// of the logged answer that names both titles in one verdict. Nil
    /// when the log no longer holds it (it keeps a few days).
    static func origin(of a: String, _ b: String, in url: URL) -> (model: String, at: Date)? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let formatter = ISO8601DateFormatter()
        func names(_ entry: [String: Any], _ title: String) -> Bool {
            entry.contains { $0.key.hasSuffix("Title") && GroupingAssistant.echoMatches($0.value, title) }
        }
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n").reversed() {
            guard let entry = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let prompt = entry["prompt"] as? String, prompt.contains(a), prompt.contains(b),
                  let response = entry["response"] as? String,
                  let body = try? JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any],
                  let text = (body["content"] as? [[String: Any]])?.first(where: { $0["type"] as? String == "text" })?["text"] as? String,
                  let answer = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { continue }
            // an assignment names both in one entry; a new group or a merge in one list
            let single = (answer["assignments"] as? [[String: Any]] ?? []).contains { names($0, a) && names($0, b) }
            let lists = ((answer["newGroups"] as? [[String: Any]] ?? []).map { $0["articles"] }
                + (answer["merges"] as? [[String: Any]] ?? []).map { $0["groups"] }).compactMap { $0 as? [[String: Any]] }
            guard single || lists.contains(where: { list in list.contains { names($0, a) } && list.contains { names($0, b) } }),
                  let model = entry["model"] as? String,
                  let at = formatter.date(from: entry["at"] as? String ?? "") else { continue }
            return (model, at)
        }
        return nil
    }

    static func append(_ line: Data, to url: URL) {
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        } else {
            try? line.write(to: url, options: .atomic)
        }
    }

    /// The lines younger than `maxAge`, and of those the newest that fit in
    /// `maxBytes`; nil when nothing has to go. A line without a readable
    /// date goes too.
    static func trimmed(_ text: String, now: Date, maxAge: TimeInterval = maxAge, maxBytes: Int = maxBytes) -> String? {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        let formatter = ISO8601DateFormatter()
        var kept: [Substring] = []
        var bytes = 0
        for line in lines.reversed() {
            // "at" is the first key (sortedKeys): {"at":"2026-11-16T18:30:14Z",
            guard line.hasPrefix("{\"at\":\""),
                  let date = formatter.date(from: String(line.dropFirst(7).prefix(20))),
                  now.timeIntervalSince(date) <= maxAge else { continue }
            bytes += line.utf8.count + 1
            guard bytes <= maxBytes else { break }
            kept.append(line)
        }
        guard kept.count < lines.count else { return nil }
        return kept.reversed().map { $0 + "\n" }.joined()
    }

    static func trim(_ url: URL, now: Date = Date()) {
        guard let data = try? Data(contentsOf: url),
              let text = trimmed(String(decoding: data, as: UTF8.self), now: now) else { return }
        try? Data(text.utf8).write(to: url, options: .atomic)
    }
}

// MARK: - Store side

extension AppStore {
    /// The key lives in its own file next to state.json, readable by this
    /// user only (0600): state.json is plain JSON that gets exported, read
    /// by tests and mirrored by sync, and the Keychain prompts for every
    /// ad-hoc-signed rebuild and self-update. A test instance
    /// (VESTITEL_STATE_DIR) has its own file.
    static var aiKeyURL: URL { stateDirectory.appendingPathComponent("anthropic-api-key") }

    static var assistLogURL: URL { stateDirectory.appendingPathComponent("grouping-assist.jsonl") }

    private func logAssist(pass: String, model: String, status: Int, prompt: String, response: Data, outcome: [String: Any]) {
        AssistLog.append(AssistLog.line(at: Date(), pass: pass, model: model, status: status, prompt: prompt,
                                        response: response, outcome: outcome), to: Self.assistLogURL)
    }

    static func loadAIKey() -> String? {
        guard let data = try? Data(contentsOf: aiKeyURL) else { return nil }
        let key = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : key
    }

    func setAIKey(_ raw: String) {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        try? Data(key.utf8).write(to: Self.aiKeyURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.aiKeyURL.path)
        aiKey = key
        aiStatus = ""
        scheduleGroupingAssist()
    }

    func removeAIKey() {
        try? FileManager.default.removeItem(at: Self.aiKeyURL)
        aiKey = nil
        aiTask?.cancel()
        aiStatus = ""
    }

    var aiKeyPresent: Bool { aiKey != nil }

    /// On, keyed, and grouping is on at all.
    var aiAssistActive: Bool {
        settings.groupingEnabled && settings.aiGroupingEnabled && aiKey != nil
    }

    /// The hints the grouper sees right now: none while the assist is off,
    /// so turning it off returns the inbox to the plain heuristics (the
    /// verdicts are kept, turning it on again costs nothing).
    var activeHints: GroupingHints {
        settings.aiGroupingEnabled ? groupingHints : GroupingHints()
    }

    /// Runs the assist over every inbox article not judged yet, in batches,
    /// at most one run at a time. Called after every refresh; a no-op
    /// unless the assist is active.
    func scheduleGroupingAssist(manual: Bool = false) {
        guard aiAssistActive, aiTask == nil else { return }
        if manual { aiStatus = "Checking…" }
        aiTask = Task { [weak self] in
            await self?.runGroupingAssist(manual: manual)
            self?.aiTask = nil
        }
    }

    /// A status line for a non-200 answer, and whether asking again could
    /// help (a 400 is ours to fix; the rest is the network's or Anthropic's).
    private func describeHTTPFailure(_ status: Int, data: Data) -> (message: String, permanent: Bool) {
        let message = GroupingAssistant.errorMessage(in: data)
        switch status {
        case 401: return ("The API key was rejected.", false)
        case 429: return ("Rate limited; will retry after the next refresh.", false)
        case 400: return ("Anthropic API: \(message ?? "request rejected").", true)
        case 500...: return ("Anthropic API unavailable; will retry.", false)
        default: return ("Anthropic API answered \(status).", false)
        }
    }

    private func runGroupingAssist(manual: Bool) async {
        var rounds = 0
        var checked = 0, joined = 0, formed = 0, mismatched = 0
        var failure: String?
        while rounds < 20, let key = aiKey, aiAssistActive, !Task.isCancelled {
            let all = articles.filter { $0.state == .inbox }
            let waiting = all.filter { !aiAssessed.contains($0.id) }.sorted { $0.published < $1.published }
            guard !waiting.isEmpty else { break }
            let batch = Array(waiting.prefix(GroupingAssistant.batchSize))
            let batchIDs = Set(batch.map(\.id))
            let cutoff = (batch.map(\.published).min() ?? Date()) - GroupingAssistant.window
            let stories = existingStories(excluding: batchIDs, since: cutoff, in: all, groups: await topicGroups())
            let arrivals = batch.map {
                GroupingAssistant.Arrival(id: $0.id, title: $0.title, source: $0.sourceTitle, summary: $0.summary)
            }

            var answered: (status: Int, data: Data)?
            var outcome: [String: Any] = [:]
            defer {
                if let answered {
                    logAssist(pass: "assign", model: GroupingAssistant.model, status: answered.status,
                              prompt: GroupingAssistant.prompt(stories: stories, arrivals: arrivals),
                              response: answered.data, outcome: outcome)
                }
            }
            do {
                let body = GroupingAssistant.requestBody(stories: stories, arrivals: arrivals)
                let (data, response) = try await session.data(for: GroupingAssistant.request(apiKey: key, body: body))
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                answered = (status, data)
                guard status == 200 else {
                    let (message, permanent) = describeHTTPFailure(status, data: data)
                    failure = message
                    outcome = ["error": message]
                    if permanent { aiAssessed.formUnion(batchIDs) }
                    break
                }
                let verdict = try GroupingAssistant.parse(data, stories: stories, arrivals: arrivals)
                // a verdict dropped for its echo was most likely right about
                // the story (the Anthropic IPO under a Latin and a Cyrillic
                // name was joined correctly and thrown away): its article
                // is asked about once more, then counts as assessed
                let again = verdict.dropped.subtracting(aiRetried)
                aiRetried.formUnion(again)
                aiAssessed.formUnion(verdict.assessed.subtracting(again))
                reportDraft.joins.formUnion(verdict.hints.links)
                stage(verdict.hints)
                checked += arrivals.count
                joined += verdict.joined
                formed += verdict.formed
                mismatched += verdict.mismatched
                outcome = ["joined": verdict.joined, "formed": verdict.formed, "mismatched": verdict.mismatched,
                           "retry": again.count,
                           "links": verdict.hints.links.count,
                           "headlines": Set(verdict.hints.headlines.values).sorted(),
                           "held": inboxHoldStart != nil]
            } catch GroupingAssistant.AssistError.refused {
                aiAssessed.formUnion(batchIDs)   // asking again changes nothing
                failure = "Claude declined one batch."
                outcome = ["error": "refused"]
            } catch GroupingAssistant.AssistError.truncated, GroupingAssistant.AssistError.badResponse {
                aiAssessed.formUnion(batchIDs)
                failure = "Couldn't read Claude's answer for one batch."
                outcome = ["error": "unreadable"]
            } catch is CancellationError {
                break
            } catch {
                failure = "Couldn't reach the Anthropic API."
                break
            }
            rounds += 1
        }
        // the heuristic groups, as they stand after the arrivals were placed
        let review: ReviewOutcome = failure == nil && !Task.isCancelled ? await runReviewPass() : ReviewOutcome()
        mismatched += review.mismatched
        AssistLog.trim(Self.assistLogURL)
        let draft = reportDraft
        reportDraft = ReportDraft()
        await writeGroupingReport(draft)
        if checked > 0 || review.reviewed > 0 || failure != nil || review.failure != nil { save() }

        var parts: [String] = []
        if checked > 0 {
            parts.append(joined + formed == 0
                ? "Checked \(checked) new article\(checked == 1 ? "" : "s"), no new stories."
                : "Checked \(checked) new article\(checked == 1 ? "" : "s"): \(joined) joined a story, \(formed) new.")
        }
        if review.reviewed > 0 {
            parts.append("Reviewed \(review.reviewed) group\(review.reviewed == 1 ? "" : "s"): \(review.splits) split, \(review.merges) merged.")
        }
        if mismatched > 0 {
            parts.append("\(mismatched) verdict\(mismatched == 1 ? "" : "s") dropped: title did not match.")
        }
        if let failure = failure ?? review.failure {
            aiStatus = failure
        } else if !parts.isEmpty {
            aiStatus = parts.joined(separator: " ")
        } else if manual {
            aiStatus = "Everything in the inbox has been checked."
        }
    }

    /// Sends the multi-member groups nobody has judged yet as they stand,
    /// whoever formed them, newest first, with the other recent groups as
    /// merge candidates: `reviewBatch` groups to a request, `reviewRounds`
    /// requests a run, whatever is left over waits for the next run. Subjects have no age limit (a wrong join from last week
    /// is still on screen); merge candidates keep the window.
    struct ReviewOutcome {
        var reviewed = 0, splits = 0, merges = 0, mismatched = 0
        var failure: String?
    }

    private func runReviewPass() async -> ReviewOutcome {
        guard let key = aiKey, aiAssistActive else { return ReviewOutcome() }
        let cutoff = Date() - GroupingAssistant.window
        var subjects: [GroupingAssistant.Story] = []
        var context: [GroupingAssistant.Story] = []
        for group in await topicGroups() where group.articles.count > 1 {
            let ids = group.articles.map(\.id)
            let story = GroupingAssistant.Story(ids: ids, headline: group.headline,
                                                members: group.articles.map { ($0.title, $0.sourceTitle) })
            if !isReviewed(ids) {
                subjects.append(story)
            } else if group.newest >= cutoff {
                context.append(story)
            }
        }
        context = Array(context.prefix(60))
        var total = ReviewOutcome()
        var rest = subjects[...]
        for _ in 0..<GroupingAssistant.reviewRounds where !rest.isEmpty && !Task.isCancelled {
            let batch = Array(rest.prefix(GroupingAssistant.reviewBatch))
            rest = rest.dropFirst(batch.count)
            let outcome = await review(batch, context: context, key: key)
            total.reviewed += outcome.reviewed
            total.splits += outcome.splits
            total.merges += outcome.merges
            total.mismatched += outcome.mismatched
            if let failure = outcome.failure { total.failure = failure; break }
        }
        return total
    }

    private func review(_ subjects: [GroupingAssistant.Story], context: [GroupingAssistant.Story], key: String) async -> ReviewOutcome {
        var answered: (status: Int, data: Data)?
        var outcome: [String: Any] = [:]
        defer {
            if let answered {
                logAssist(pass: "review", model: GroupingAssistant.reviewModel, status: answered.status,
                          prompt: GroupingAssistant.reviewPrompt(subjects: subjects, context: context),
                          response: answered.data, outcome: outcome)
            }
        }
        do {
            let body = GroupingAssistant.reviewRequestBody(subjects: subjects, context: context)
            let (data, response) = try await session.data(for: GroupingAssistant.request(apiKey: key, body: body))
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            answered = (status, data)
            guard status == 200 else {
                let (message, permanent) = describeHTTPFailure(status, data: data)
                outcome = ["error": message]
                if permanent { markReviewed(subjects.map(\.ids)) }
                return ReviewOutcome(failure: message)
            }
            let verdict = try GroupingAssistant.parseReview(data, subjects: subjects, context: context,
                                                            apart: groupingHints.exclusions.union(pendingHints?.exclusions ?? []))
            markReviewed(verdict.reviewed)
            // for the report: what was judged, and which of the pairs now
            // pulled apart the assist itself had joined
            let joinedBefore = groupingHints.links.union(pendingHints?.links ?? [])
            reportDraft.subjects += subjects.map(\.ids)
            reportDraft.mixed += verdict.splits
            reportDraft.split.formUnion(verdict.hints.exclusions)
            reportDraft.assistWrong.formUnion(verdict.hints.exclusions.intersection(joinedBefore))
            reportDraft.joins.formUnion(verdict.hints.links)
            stage(verdict.hints)
            outcome = ["splits": verdict.splits, "merges": verdict.merges, "mismatched": verdict.mismatched,
                       "links": verdict.hints.links.count, "exclusions": verdict.hints.exclusions.count,
                       "headlines": Set(verdict.hints.headlines.values).sorted(),
                       "held": inboxHoldStart != nil]
            return ReviewOutcome(reviewed: subjects.count, splits: verdict.splits, merges: verdict.merges, mismatched: verdict.mismatched)
        } catch GroupingAssistant.AssistError.refused {
            markReviewed(subjects.map(\.ids))
            outcome = ["error": "refused"]
            return ReviewOutcome(failure: "Claude declined the group review.")
        } catch GroupingAssistant.AssistError.truncated, GroupingAssistant.AssistError.badResponse {
            markReviewed(subjects.map(\.ids))
            outcome = ["error": "unreadable"]
            return ReviewOutcome(failure: "Couldn't read Claude's group review.")
        } catch is CancellationError {
            return ReviewOutcome()
        } catch {
            return ReviewOutcome(failure: "Couldn't reach the Anthropic API.")
        }
    }

    /// The topic groups the assist reasons about (hints included). With
    /// "group by source" on, the list shows feeds, so the topic grouping
    /// is worked out here: the verdicts are kept for when the reader
    /// switches back, and before this the mode showed Haiku every article
    /// as a story of its own and skipped the review altogether.
    private func topicGroups() async -> [TopicGroup] {
        guard settings.groupBySource else { return await settledGroupedInbox() }
        let inbox = self.inbox, sensitivity = settings.groupingSensitivity
        let hints = activeHints, frequencies = tokenFrequencies
        return await withCheckedContinuation { continuation in
            TopicGrouper.queue.async {
                continuation.resume(returning: TopicGrouper.group(inbox, sensitivity: sensitivity, hints: hints, frequencies: frequencies))
            }
        }
    }

    /// Judged already, as this composition or as part of a larger one that
    /// was found to be one story (a clear shrinks groups; it must not cost
    /// a request).
    private func isReviewed(_ ids: [String]) -> Bool {
        let set = Set(ids)
        return aiReviewed.contains { $0.count >= set.count && set.isSubset(of: $0) }
    }

    private func markReviewed(_ compositions: [[String]]) {
        for ids in compositions where ids.count > 1 { aiReviewed.insert(Set(ids)) }
    }

    /// The current topic groups (hints included) with the batch and
    /// anything older than the window removed. A story hands its label to
    /// an arrival only when the group wears it (`TopicGroup.headline`):
    /// a label left on a few members by a group that has since come apart
    /// is not the story's name.
    private func existingStories(excluding batch: Set<String>, since cutoff: Date, in all: [Article],
                                 groups: [TopicGroup]) -> [GroupingAssistant.Story] {
        var covered = Set<String>()
        var stories: [GroupingAssistant.Story] = []
        if settings.groupingEnabled {
            for group in groups {
                let label = groupingHints.headline(for: group.articles.map(\.id))
                let members = group.articles.filter { !batch.contains($0.id) && $0.published >= cutoff }
                guard !members.isEmpty else { continue }
                covered.formUnion(members.map(\.id))
                stories.append(.init(ids: members.map(\.id),
                                     headline: members.count > 1 ? group.headline : nil,
                                     members: members.map { ($0.title, $0.sourceTitle) },
                                     label: label == group.headline ? label : nil))
            }
        }
        // held arrivals that are not in this batch
        for article in all where !batch.contains(article.id) && !covered.contains(article.id) && article.published >= cutoff {
            stories.append(.init(ids: [article.id], headline: nil, members: [(article.title, article.sourceTitle)]))
        }
        return stories
    }

    /// Verdicts apply at once unless the inbox is held; then they wait for
    /// the hold to lift (`inboxHoldStart` didSet calls `applyPendingHints`).
    private func stage(_ hints: GroupingHints) {
        guard !hints.isEmpty else { return }
        if inboxHoldStart != nil {
            var pending = pendingHints ?? GroupingHints()
            pending.merge(hints)
            pendingHints = pending
        } else {
            merge(hints)
        }
    }

    func applyPendingHints() {
        guard let pending = pendingHints else { return }
        pendingHints = nil
        merge(pending)
        save()
    }

    private func merge(_ hints: GroupingHints) {
        groupingHints.merge(hints)
        hintsVersion += 1
    }

    /// "Why is this here?" for a row of a topic group: what ties the
    /// article to the other members. The heuristics' links come with the
    /// words the two titles share, the assist's with the model that made
    /// the call when the request is still in the log. Worked out on
    /// demand, off the main thread; nothing is stored with the groups.
    struct GroupingExplanation: Equatable {
        struct Line: Equatable, Identifiable {
            var id: String          // the other article
            var title: String
            /// "shares: Марсилия, Левски" or "Claude (Haiku) joined them"
            var reason: String
        }
        var articleID: String
        var lines: [Line] = []
        var loading = true
    }

    func toggleExplanation(for article: Article) {
        if groupingExplanation?.articleID == article.id { groupingExplanation = nil; return }
        groupingExplanation = GroupingExplanation(articleID: article.id)
        Task { [weak self] in
            guard let self else { return }
            let lines = await self.explain(article)
            guard self.groupingExplanation?.articleID == article.id else { return }
            self.groupingExplanation = GroupingExplanation(articleID: article.id, lines: lines, loading: false)
        }
    }

    private func explain(_ article: Article) async -> [GroupingExplanation.Line] {
        guard let group = await topicGroups().first(where: { $0.articles.contains { $0.id == article.id } }) else { return [] }
        let members = Set(group.articles.map(\.id)).subtracting([article.id])
        let inbox = self.inbox, sensitivity = settings.groupingSensitivity
        let hints = activeHints, frequencies = tokenFrequencies, log = Self.assistLogURL
        let joined: [Article] = group.articles.filter {
            members.contains($0.id) && hints.links.contains(GroupingHints.key(article.id, $0.id))
        }
        return await withCheckedContinuation { continuation in
            TopicGrouper.queue.async {
                var lines: [GroupingExplanation.Line] = joined.map { other in
                    var reason = "Claude joined them"
                    if let origin = AssistLog.origin(of: article.title, other.title, in: log) {
                        let model = origin.model.contains("haiku") ? "Haiku" : origin.model.contains("sonnet") ? "Sonnet" : origin.model
                        reason = "Claude (\(model)) joined them, \(origin.at.formatted(date: .abbreviated, time: .shortened))"
                    }
                    return .init(id: other.id, title: other.title, reason: reason)
                }
                let shared = TopicGrouper.links(of: article.id, to: members, in: inbox, sensitivity: sensitivity,
                                                hints: hints, frequencies: frequencies)
                for link in shared {
                    let words = link.words.isEmpty ? "similar wording" : "shares: " + link.words.joined(separator: ", ")
                    if let both = lines.firstIndex(where: { $0.id == link.other.id }) {
                        lines[both].reason += " · " + words
                    } else {
                        lines.append(.init(id: link.other.id, title: link.other.title, reason: words))
                    }
                }
                // a big story links a member to dozens; the strongest few say why
                let extra = lines.count - 6
                if extra > 0 {
                    lines = Array(lines.prefix(6))
                    lines.append(.init(id: "more", title: "and \(extra) more in this group", reason: ""))
                }
                continuation.resume(returning: lines)
            }
        }
    }

    /// Forget verdicts about articles that are gone (purged); called from
    /// `sweep()` whenever articles were removed.
    func pruneGroupingHints() {
        let present = Set(articles.map(\.id))
        groupingHints.prune(keeping: present)
        pendingHints?.prune(keeping: present)
        aiAssessed = aiAssessed.intersection(present)
        aiReviewed = Set(aiReviewed.compactMap { ids in
            let alive = ids.intersection(present)
            return alive.count > 1 ? alive : nil
        })
    }
}
