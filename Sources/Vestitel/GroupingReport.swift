import AppKit
import Foundation

/// A running account of where the grouping rules and the Claude assist
/// disagree, read off verdicts the assist already produces (no request of
/// its own). After every assist run, `AppStore.writeGroupingReport`
/// compares what the run decided with what the rules link:
///
/// - `ruleWrong`: a pair the rules link and the review pulled apart, with
///   the rule that linked it and the words the two share
/// - `assistWrong`: a pair the first pass (Haiku) joined and the review
///   pulled apart
/// - `ruleMissed`: a pair the assist joined that the rules do not link
/// - `review` / `joins`: the denominators (rule links inside the groups
///   reviewed; joins made, and how many the rules already had)
///
/// One JSON object per line in `grouping-report.jsonl` next to state.json,
/// per machine, never synced or exported; it holds feed headlines like the
/// assist log. Settings shows a line of totals and opens the full text
/// (`text`), which ranks the rules and words behind the wrong links.
///
/// The review is the judge here and it is not always right: the report
/// measures disagreement with Sonnet, which is the best signal on hand,
/// not truth. Nothing reads it back into the grouping; a rule changes
/// because somebody read the report and changed it.
enum GroupingReport {
    enum Kind: String, Codable {
        case review, joins, ruleWrong, assistWrong, ruleMissed
    }

    struct Entry: Codable, Equatable {
        var at: Date
        var kind: Kind
        // review: groups judged, how many were mixed, rule links inside them
        var groups: Int? = nil
        var mixed: Int? = nil
        var links: Int? = nil
        // joins: made by the assist, and of those already linked by the rules
        var joins: Int? = nil
        var known: Int? = nil
        // a pair
        var a: String? = nil
        var b: String? = nil
        var rule: String? = nil
        var words: [String]? = nil
        /// Days between the two articles.
        var gap: Double? = nil
    }

    static let maxAge: TimeInterval = 90 * 24 * 3600
    static let window: TimeInterval = 30 * 24 * 3600

    struct Totals: Equatable {
        var groups = 0, mixed = 0, links = 0, ruleWrong = 0
        var joins = 0, known = 0, ruleMissed = 0, assistWrong = 0
    }

    static func totals(_ entries: [Entry]) -> Totals {
        var t = Totals()
        for e in entries {
            switch e.kind {
            case .review: t.groups += e.groups ?? 0; t.mixed += e.mixed ?? 0; t.links += e.links ?? 0
            case .joins: t.joins += e.joins ?? 0; t.known += e.known ?? 0
            case .ruleWrong: t.ruleWrong += 1
            case .assistWrong: t.assistWrong += 1
            case .ruleMissed: t.ruleMissed += 1
            }
        }
        return t
    }

    private static func percent(_ part: Int, of whole: Int) -> String {
        whole > 0 ? String(format: " (%.1f%%)", Double(part) * 100 / Double(whole)) : ""
    }

    /// The line under the assist toggle; empty before the first review.
    static func line(_ entries: [Entry]) -> String {
        let t = totals(entries)
        guard t.groups > 0 || t.joins > 0 else { return "" }
        return "Last 30 days: the review split \(t.ruleWrong) of \(t.links) links the rules made\(percent(t.ruleWrong, of: t.links))"
            + " and \(t.assistWrong) of \(t.joins) joins Claude made; \(t.ruleMissed) joins were ones the rules had missed."
    }

    /// The report as text: totals, then the wrong links by rule and by
    /// shared word, then the joins the rules missed.
    static func text(_ entries: [Entry], now: Date = Date()) -> String {
        let t = totals(entries)
        var out: [String] = []
        out.append("Vestitel grouping report, last 30 days")
        out.append("Generated \(now.formatted(date: .abbreviated, time: .shortened))")
        out.append("")
        out.append("The judge is the Claude review pass. It is not always right, so read these as")
        out.append("disagreements worth a look, not as a score.")
        out.append("")
        out.append("Groups reviewed: \(t.groups), of which mixed: \(t.mixed)\(percent(t.mixed, of: t.groups))")
        out.append("Links the rules made inside them: \(t.links), split by the review: \(t.ruleWrong)\(percent(t.ruleWrong, of: t.links))")
        out.append("Joins Claude made: \(t.joins), already linked by the rules: \(t.known), missed by the rules: \(t.ruleMissed)")
        out.append("Joins Claude made that the review split: \(t.assistWrong)\(percent(t.assistWrong, of: t.joins))")

        func pair(_ e: Entry) -> [String] {
            var lines: [String] = []
            let words = (e.words ?? []).isEmpty ? "no shared words" : "shares: " + (e.words ?? []).joined(separator: ", ")
            lines.append("    \(words)\(e.gap.map { String(format: ", %.1f days apart", $0) } ?? "")")
            lines.append("      \(e.a ?? "")")
            lines.append("      \(e.b ?? "")")
            return lines
        }
        func ranked(_ counts: [String: Int]) -> [(key: String, value: Int)] {
            counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        }

        let wrong = entries.filter { $0.kind == .ruleWrong }.sorted { $0.at > $1.at }
        out.append("")
        out.append("WRONG LINKS BY RULE")
        if wrong.isEmpty { out.append("  none") }
        for (rule, count) in ranked(Dictionary(grouping: wrong, by: { $0.rule ?? "?" }).mapValues(\.count)) {
            out.append("")
            out.append("  \(rule): \(count)")
            for e in wrong.filter({ ($0.rule ?? "?") == rule }).prefix(8) { out += pair(e) }
        }

        var words: [String: Int] = [:]
        for e in wrong { for w in Set((e.words ?? []).map { $0.lowercased() }) { words[w, default: 0] += 1 } }
        let repeated = ranked(words).filter { $0.value >= 2 }.prefix(30)
        if !repeated.isEmpty {
            out.append("")
            out.append("WORDS SHARED IN MORE THAN ONE WRONG LINK")
            out.append("  " + repeated.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
        }

        let joined = entries.filter { $0.kind == .assistWrong }.sorted { $0.at > $1.at }
        out.append("")
        out.append("JOINS CLAUDE MADE THAT THE REVIEW SPLIT")
        if joined.isEmpty { out.append("  none") }
        for e in joined.prefix(20) { out += pair(e) }

        let missed = entries.filter { $0.kind == .ruleMissed }.sorted { $0.at > $1.at }
        out.append("")
        out.append("JOINS THE RULES MISSED (newest first, \(min(missed.count, 40)) of \(missed.count))")
        if missed.isEmpty { out.append("  none") }
        for e in missed.prefix(40) { out += pair(e) }
        return out.joined(separator: "\n") + "\n"
    }

    // MARK: File

    private static func coders() -> (JSONEncoder, JSONDecoder) {
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        decoder.dateDecodingStrategy = .iso8601
        return (encoder, decoder)
    }

    /// Entries younger than `age`; a line that does not decode is skipped.
    static func load(from url: URL, now: Date = Date(), age: TimeInterval = window) -> [Entry] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = coders().1
        return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap {
            try? decoder.decode(Entry.self, from: Data($0.utf8))
        }.filter { now.timeIntervalSince($0.at) <= age }
    }

    /// Appends `entries` and drops what is older than `maxAge`.
    static func append(_ entries: [Entry], to url: URL, now: Date = Date()) {
        guard !entries.isEmpty else { return }
        let encoder = coders().0
        let all = load(from: url, now: now, age: maxAge) + entries
        let lines = all.compactMap { try? encoder.encode($0) }.map { String(decoding: $0, as: UTF8.self) }
        try? Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url, options: .atomic)
    }
}

// MARK: - Store side

extension AppStore {
    static var groupingReportURL: URL { stateDirectory.appendingPathComponent("grouping-report.jsonl") }

    /// What one assist run decided, kept until the run ends
    /// (`writeGroupingReport`).
    struct ReportDraft {
        /// Pairs the assist joined (first pass and review merges).
        var joins = Set<String>()
        /// Pairs the review pulled apart, and of those the ones the assist had joined.
        var split = Set<String>()
        var assistWrong = Set<String>()
        /// The groups reviewed, as sent.
        var subjects: [[String]] = []
        var mixed = 0
        var isEmpty: Bool { joins.isEmpty && subjects.isEmpty }
    }

    func refreshGroupingReportLine() {
        groupingReportLine = GroupingReport.line(GroupingReport.load(from: Self.groupingReportURL))
    }

    /// Writes the report as text next to the data and opens it.
    func openGroupingReport() {
        let url = Self.stateDirectory.appendingPathComponent("grouping-report.txt")
        let text = GroupingReport.text(GroupingReport.load(from: Self.groupingReportURL))
        try? Data(text.utf8).write(to: url, options: .atomic)
        NSWorkspace.shared.open(url)
    }

    /// Turns a run's verdicts into report entries: one pass of the rules
    /// over the inbox (off the main thread) says which of the pairs the
    /// run touched the rules link, and by which rule.
    func writeGroupingReport(_ draft: ReportDraft) async {
        guard !draft.isEmpty else { return }
        let inbox = self.inbox, sensitivity = settings.groupingSensitivity, frequencies = tokenFrequencies
        let url = Self.groupingReportURL
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            TopicGrouper.queue.async {
                let entries = Self.reportEntries(draft, inbox: inbox,
                                                 rules: TopicGrouper.heuristicLinks(in: inbox, sensitivity: sensitivity, frequencies: frequencies))
                GroupingReport.append(entries, to: url)
                continuation.resume()
            }
        }
        refreshGroupingReportLine()
    }

    nonisolated static func reportEntries(_ draft: ReportDraft, inbox: [Article], rules: [String: String],
                                          now: Date = Date()) -> [GroupingReport.Entry] {
        let byID = Dictionary(inbox.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func pair(_ key: String, _ kind: GroupingReport.Kind) -> GroupingReport.Entry? {
            let ids = key.split(separator: "|", maxSplits: 1).map(String.init)
            guard ids.count == 2, let a = byID[ids[0]], let b = byID[ids[1]] else { return nil }
            return .init(at: now, kind: kind, a: a.title, b: b.title, rule: rules[key],
                         words: TopicGrouper.sharedWords(a, b),
                         gap: (abs(a.published.timeIntervalSince(b.published)) / 8640).rounded() / 10)
        }
        var entries: [GroupingReport.Entry] = []
        if !draft.subjects.isEmpty {
            var links = 0
            for ids in draft.subjects {
                for (n, a) in ids.enumerated() {
                    for b in ids[(n + 1)...] where rules[GroupingHints.key(a, b)] != nil { links += 1 }
                }
            }
            entries.append(.init(at: now, kind: .review, groups: draft.subjects.count, mixed: draft.mixed, links: links))
        }
        if !draft.joins.isEmpty {
            entries.append(.init(at: now, kind: .joins, joins: draft.joins.count,
                                 known: draft.joins.filter { rules[$0] != nil }.count))
        }
        for key in draft.split.sorted() where rules[key] != nil && !draft.assistWrong.contains(key) {
            if let entry = pair(key, .ruleWrong) { entries.append(entry) }
        }
        for key in draft.assistWrong.sorted() { if let entry = pair(key, .assistWrong) { entries.append(entry) } }
        for key in draft.joins.sorted() where rules[key] == nil { if let entry = pair(key, .ruleMissed) { entries.append(entry) } }
        return entries
    }
}
