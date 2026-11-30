import Foundation
import Testing
@testable import Vestitel

/// The grouping report: what an assist run's verdicts say about the rules.
struct GroupingReportTests {
    private func article(_ id: String, _ title: String, hoursAgo: Double = 0) -> Article {
        Article(id: id, feedID: UUID(), sourceTitle: "Dir.bg", title: title, link: nil,
                summary: nil, published: Date(timeIntervalSince1970: 1_800_000_000 - hoursAgo * 3600), fetchedAt: Date())
    }

    @Test @MainActor func runBecomesEntriesAgainstWhatTheRulesLink() {
        let inbox = [
            article("t1", "Полицаи преследваха дива пуйка по магистрала"),
            article("t2", "Ванс сервира печена пуйка на пилоти", hoursAgo: 48),
            article("k1", "Танкерът „Кайрос“ заседна до Созопол"),
            article("k2", "Вижте заседналия край Созопол танкер „Кайрос“"),
            article("k3", "Три минути: Снегът блокира България. Танкер заседна до Созопол"),
            article("m1", "Отиде си основателят на The Beach Boys"),
            article("m2", "Почина Майк Лав"),
        ]
        let k = GroupingHints.key
        // what the rules link: the tanker pair, and the digest to the tanker
        let rules = [k("k1", "k2"): "name and more", k("k1", "k3"): "three shared words"]
        var draft = AppStore.ReportDraft()
        draft.subjects = [["k1", "k2", "k3"], ["t1", "t2"]]
        draft.mixed = 2
        draft.split = [k("k1", "k3"), k("k2", "k3"), k("t1", "t2")]
        draft.assistWrong = [k("t1", "t2")]
        draft.joins = [k("m1", "m2"), k("k1", "k2")]
        let entries = AppStore.reportEntries(draft, inbox: inbox, rules: rules)

        let totals = GroupingReport.totals(entries)
        // two rule links were judged; one of them was split
        #expect(totals == .init(groups: 2, mixed: 2, links: 2, ruleWrong: 1, joins: 2, known: 1, ruleMissed: 1, assistWrong: 1))
        let wrong = entries.first { $0.kind == .ruleWrong }
        #expect(wrong?.rule == "three shared words")
        #expect(wrong?.words?.contains("Созопол") == true)
        // k2|k3 was split too, but no rule linked that pair: nobody's mistake
        #expect(entries.filter { $0.kind == .ruleWrong }.count == 1)
        #expect(entries.first { $0.kind == .assistWrong }?.gap == 2.0)
        #expect(entries.first { $0.kind == .ruleMissed }?.b == "Почина Майк Лав")

        let text = GroupingReport.text(entries)
        #expect(text.contains("three shared words: 1"))
        #expect(text.contains("split by the review: 1 (50.0%)"))
        #expect(GroupingReport.line(entries).contains("1 of 2 links"))
    }

    @Test func fileKeepsWhatIsYoungEnough() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("report-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let now = Date()
        GroupingReport.append([.init(at: now.addingTimeInterval(-100 * 86_400), kind: .ruleMissed, a: "old", b: "old")], to: url, now: now)
        GroupingReport.append([.init(at: now.addingTimeInterval(-40 * 86_400), kind: .review, groups: 3, mixed: 1, links: 5),
                               .init(at: now, kind: .ruleWrong, a: "x", b: "y", rule: "similar titles", words: ["z"], gap: 0.5)], to: url, now: now)
        // the report covers 30 days, the file 90
        #expect(GroupingReport.load(from: url, now: now).map(\.kind) == [.ruleWrong])
        #expect(GroupingReport.load(from: url, now: now, age: GroupingReport.maxAge).map(\.kind) == [.review, .ruleWrong])
    }
}
