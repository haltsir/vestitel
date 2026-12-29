# Parity ledger: macOS

What this app built that the Android app may need, and what it ported from there. The rules are in `.claude/rules/platform-parity.md`; the Android ledger is `../android/docs/parity.md`. An entry here is pending for Android until the Android ledger lists its id under "Ported here".

**Baseline.** The Android app was ported from this app at version 1.33 (commit `956c003`). Everything this app had at that point is either in the Android app or listed under "What is different from the Mac app" in its README; that list is the record for the baseline. Entries below start after it: anything built here after 1.33 that is not a port from Android belongs under "Built here".

## Built here

### adopt-keeps-device-settings
Released in 1.34.0. Adopting another device's preferences (preference sync) and importing a settings file keep this device's own value for every per-device field, not only the sync folder and the toggle: adoption used to reset the desktop widget (on/off, size, frame, screen) and the Claude assist toggle to their defaults, because the sender blanks those fields.
- Where: `AppStore.keepingLocalSettings` in `SyncEngine.swift`, used by `adoptRemoteSettings`; the list mirrors `syncableSettings`.
- For the Android app: **applies**, to check rather than to port blindly: its `adoptRemoteSettings` keeps `syncFolderPath`, `syncPreferences` and `aiGroupingEnabled`. Whatever else `syncableSettings` blanks there (the widget fields, any device setting kept inside `AppSettings`) must be kept too.
- Must not get wrong: the rule is "every field `syncableSettings` blanks is restored from the local value"; a field added to one list and not the other is this bug again.

### status-text-colour
Released in 1.34.0. Error and warning lines keep the normal text colour and carry their colour in a leading icon (green check, orange triangle, red circle). The owner, looking at the Mac's sync settings on 2026-11-26: "red/orange text on a grey background reads extremely bad".
- Where: `StatusNote` in `Views/PeerSyncSection.swift`, used for peer and folder sync status, feed errors and "Couldn't…" subtitles in Settings.
- For the Android app: **applies** if it sets status or error text in red or orange on a grey or translucent surface. Unclear from here whether it does; a Material error colour on an opaque surface may read fine, which is the Android session's call.

### grouping-cohesive-clusters
Released in 1.34.0. Topic groups no longer fuse through one stray link. Pair links are collected as edges and clustered: small groups join freely, two groups of four or more need two members on each side linked across; digest headlines ("Бизнес закуска: A; B; C") attach to one group and never bridge two; links need more the further apart the articles are (2, 7, 21 days); three shared words need a name-like word among them; a name alone never links; rarity is measured away from the pair's own days; the name of a running story (12 or more carriers within days, hardly any before) links its carriers; an assist label needs most of the group.
- Where: `TopicGrouper.swift` (`Edge`, `cluster`, `witnesses`, `isDigest`, `rare`, `storyName`, `someone`, `beyondName`, `TitleTokens.proper`, `sentenceStarts`), `GroupingHints.headline(for:plurality:)`; tests `digestNeverJoinsTwoStories`, `linksNeedMoreTheFurtherApartInTime`, `stockPhrasesAndLoneNamesDoNotLink`, `assistLabelNeedsMostOfTheGroup`, and the changed `longRunFrequenciesOverruleTheInboxLocalCount`. The "Grouping, how links become groups" paragraph in CLAUDE.md is the description.
- For the Android app: **applies**. `grouping/TopicGrouper.kt` is a line-for-line port of the old grouper and has every fault this fixes.
- Must not get wrong: digests are excluded from the witness count as well as from starting groups (two digests naming the same two stories are two witnesses otherwise); the rarity fallback below 300 titles from other days (tests put every article in one minute); edges are ordered by strength, then indices, so the result does not depend on dictionary order.

### token-frequencies-revision
Released in 1.34.0. The long-run vocabulary file carries a `revision`; a file of another revision is discarded and seeded from the articles on hand, and a title is counted once per run.
- Where: `TokenFrequencies.currentRevision`, the load in `AppStore.init`, `noteTitle`.
- For the Android app: **applies** if its table can be fed the same way (adoption in a sync merge calling `noteTitle` for an article that was purged and adopted again). Check a real `token-frequencies.json` for tokens with counts in the hundreds that belong to one headline.

### assist-reviews-its-own-joins
Released in 1.34.0. The review pass now also checks the groups the first (Haiku) pass formed or joined, once per composition, with no age limit on what it reviews; it runs in group-by-source mode too, on a topic grouping worked out for it; and a label from the assist is shown only when it shares a word with a member's title or summary, and handed to a joining arrival only when the group wears it. The review goes out ten groups to a request (four requests a run), and in a split the members the answer does not list stay together instead of each standing alone.
- Where: `GroupingAssistant.swift` (`runReviewPass`, `review`, `reviewBatch`, `reviewRounds`, `topicGroups`, `existingStories`, the remainder story and the merged composition in `parseReview`, `sameStoryDefinition` and `reviewSystemPrompt`), `TopicGrouper.labelFits`; tests `labelHasToNameSomethingInTheGroup`, `membersASplitDoesNotListStayTogether`, the changed `parseReviewTurnsSplitsIntoExclusionsAndMergesIntoLinks`.
- For the Android app: **applies**. It has the assist (`grouping/GroupingAssistant.kt`, `data/GroupingAssist.kt`); whether it has a by-source mode that skips the review is for the session there to check.
- Must not get wrong: a composition the review merged is marked reviewed, or the two models take turns over the same group every run; a split wins over a later join (the grouper skips an assist link between components with an exclusion across them, `parseReview(apart:)` ignores such a merge; tests `joinDoesNotFuseWhatASplitPulledApart` and the `held` case in `parseReviewTurnsSplitsIntoExclusionsAndMergesIntoLinks`), because the review merged back halves it had split two runs earlier; the prompt and the parser change together (a parser that keeps unlisted members together under the old prompt, which said to leave loners out, never separates a pair).

### why-is-this-here
Released in 1.34.0. A row in a topic group has "Why Is This Here?" in its context menu and as an (i) button on hover: a note under the row lists the articles it is linked to, with the words the two titles share, or the Claude model that joined them and when.
- Where: `TopicGrouper.links(of:to:in:)`, `AssistLog.origin`, `AppStore.toggleExplanation` (in `GroupingAssistant.swift`), `ArticleRow.explanationNote`; tests `linksOfAnArticleNameTheSharedWordsAsWritten`, `logTellsWhichModelJoinedTwoArticles`.
- For the Android app: **applies**, behind whatever the phone uses for row actions (a long press).
- Must not get wrong: the links are worked out over the whole inbox, not the group's members alone (rarity changes with what else is there, and the answer would name links the real grouping never made).

### grouping-report
Released in 1.34.0. After each assist run the app records where the rules and the assist disagree: links the rules made that the review split (with the rule and the shared words), joins Claude made that the review split, and joins the rules missed. Settings shows a line of totals for the last 30 days and opens the full report as text.
- Where: `GroupingReport.swift` (entries, totals, text, the store side), `TopicGrouper.heuristicLinks` and the rule name on every `link(...)`, the `reportDraft` lines in `GroupingAssistant.swift`, the row in `SettingsView.aiKeyRow`; tests `GroupingReportTests`.
- For the Android app: **applies** where it runs the assist. The file is per device and never synced, so the two reports are separate; the rule names should match so they can be read side by side.
- Must not get wrong: nothing reads the report back into the grouping (the owner's decision); a split pair that no rule links directly is not a wrong link.

### clear-keeps-group-order
Released in 1.34.1. Clearing an article never moves its group in the Inbox: a topic group whose newest article was cleared used to drop down the list to the place its next article's date gave it, under a reader going through that group (the owner, 2026-12-05: "a bad user experience"). The group now stays where it is, what it splits into takes its place, and newest-first order returns with the next full regrouping (arrivals, a new verdict from the assist). The same in group-by-source mode: a feed's block keeps its place when its newest article goes, and a section block when it stops being the largest.
- Where: the removals branch and the stand-in branch of `AppStore.groupedInbox` (no sort after a clear; arrivals merged in by date around the groups as they stand), `stableSourceGroups` and `AppStore.keepingOrder`; test `aClearNeverMovesASourceBlock`.
- For the Android app: **applies** wherever its grouped inbox is sorted again after a clear (`groupedInbox` in `data/AppStore.kt` was ported from the code this changes).
- Must not get wrong: the order is only kept while the inbox loses articles; anything arriving sorts newest first again, or a group cleared down to an old article sits at the top for good. An undo should put the group back where it was.

### open-whole-group
Released in 1.35.0. A group (a topic group, a source block, a section block) can be opened in the browser all at once: a button in its header (on hover, before the ×) and "Open N Articles" in the header's context menu. More than 10 articles and the header asks first, in place ("Open 145 tabs?", Open, Cancel). Opening marks the articles read and records them in the archive, like opening them one by one.
- Where: `GroupBlock.openGroup`, `openWithoutAsking`, `confirmingOpen` and `HeaderTextButton` in `Views/InboxView.swift`; the opening itself is `AppStore.openAll`, which the Inbox footer's Open already used. No test (view code).
- For the Android app: **applies**, behind whatever a group header offers there (its menu or a long press), with the same limit of 10 before asking.
- Must not get wrong: the group is the one drawn, so under a smart inbox or the filter only the shown members open; one save for the batch, not one per article.

### stories-view
Released in 1.36.0. "Stories only", a toggle in the Inbox header next to group by source: the list shows only the topic groups that more than one source covers. Made for a large backlog (3,339 unread on 2026-12-16, 349 of them in stories): what several outlets report is read first, the single-source rest is left for later. It shows topics also when the Inbox is grouped by source, it combines with the selected smart inbox and the filter, and Open / Clear act on what it shows. Not persisted: every launch starts with it off.
- Where: `AppStore.storiesSelected`, `isStory`, `storyGroups`, `topicGroupedInbox`, `InboxScope.storiesOnly` in `AppStore.swift`; the header button in `Views/ContentView.swift`, the empty state in `Views/InboxView.swift`; test `aStoryIsAGroupMoreThanOneSourceCovers`.
- For the Android app: **applies**, as a toggle wherever group by source is switched there. It is deliberately not one of the views in the strip (the owner asked for a button; as a toggle it works inside a smart inbox).
- Must not get wrong: a story is judged on the whole group and only then narrowed by the smart inbox and the filter; an article the list has shown stays in it until Stories is turned off or the app goes out of sight (`stickyStoryIDs`), or a two-source story loses its second article the moment the first is cleared; hidden with grouping off.

### review-merge-needs-a-headline
Released in 1.36.1. A verdict of the assist is applied only when it comes with a real headline (two words or more): a review merge, and a first-pass join or new group alike. The review prompt also says that an empty "merges" list is a complete answer. With nothing to merge, Sonnet sometimes still writes one merges entry with the placeholder headline "x" (5 of 44 logged reviews; two of them named two groups), and that entry was applied as a link: a House vote on the Epstein files was joined to a child's death in Vratsa.
- Where: `parseReview` and `parse` in `GroupingAssistant.swift` (the `cleanHeadline` guards), the last lines of `reviewSystemPrompt`; tests `mergeWithPlaceholderHeadlineIsIgnored` and the changed `placeholderHeadlineIsDropped`.
- For the Android app: **applies**, if its parsers link before looking at the headline; the prompt lines come across verbatim. Replayed on six logged review requests on 2026-12-17: without the lines 10 of 36 answers carried a two-group filler merge, with them none of 35.
- Must not get wrong: the dropped merge is not counted as mismatched and records no merged composition as reviewed; the subjects of the request still count as reviewed. A join into a story that already has a label still needs the model's own headline to be real, even though the label is what gets shown. Do not add "and many nothing to split" to the prompt: that wording brought the fillers back on one request.

### source-block-date-buckets
Released in 1.37.0. In group by source, a feed with no sections and 40 articles or more is one block per age: Today, This Week, Last Week, then calendar months ("Earlier in December", "November"). Made for Булевард България: 720 articles, every link under /articles/, no categories, one block.
- Where: `Sections.dateBuckets`, the `dated` branch of `AppStore.sourceGroups`; test `aLargeFeedWithoutSectionsSplitsByAge`.
- For the Android app: **applies**, wherever it has section blocks.
- Must not get wrong: only for a feed that has no section buckets; the bucket of an article in a story is the one of the story's newest article (see `source-block-story-threads`); month names do not follow the device's region unless the rest of the interface does.

### source-block-story-threads
Released in 1.37.0. In group by source, the articles of one story (as the topic grouping finds them) stand together inside their block, at the story's newest article, under the story's name with a count and buttons to open or clear the story. One outlet returning to an event (three pieces on one hearing over three days) is read as one thing.
- Where: `TopicGroup.threads`, `StoryThread`, `AppStore.storyPlaces`, `stableSourceGroups` and `block` in `AppStore.sourceGroups`; `threadRuns()`, `ThreadLabel` and `SourceBlockRow.thread` in `Views/InboxView.swift`; test `aStoryStaysTogetherInsideItsSourceBlock`.
- For the Android app: **applies**.
- Must not get wrong: a clear never moves a story (the places are kept while the inbox only loses articles, like the block order); a story is a run only among the articles shown, so one left alone by a smart inbox or the filter is a plain row; in a feed split into sections an article whose story continues in another section keeps its own date; the name is part of the first row, not a list item of its own.

### atom-content-as-summary
Released in 1.37.0. An Atom entry with `<content>` (text or html) and no `<summary>` gets the opening of the content as its summary, cut to 500 characters at a word. Such a feed had no summaries, so grouping, the filter and muted keywords saw only its titles.
- Where: `FeedParser` (the `content` cases, `excerpt`); tests `atomContentStandsInForAMissingSummary`, the summary line in `repairsStrayApostropheInAttribute`.
- For the Android app: **applies**, if its parser skips Atom `<content>` the same way.
- Must not get wrong: `<summary>` wins wherever it stands in the entry; an xhtml body is not read; the cut matters (the feed carries whole articles); muted keywords now match in that text too, for new arrivals only.

### source-block-thumbnails
Released in 1.37.1. In group by source every row shows its article's thumbnail (not in compact rows); a story inside a block shows one, as a banner under the story's name (since 1.37.2; in 1.37.1 a thumbnail on its first article), and its rows none. The rows had no image at all: they were drawn like the rows of a topic group, whose photo is the group's banner, and a source block has no banner.
- Where: `ArticleRow.showsThumbnail` in `Views/ContentView.swift`, `ThreadRun.photo` and `SourceBlockRow` in `Views/InboxView.swift`; the photo lines of test `aStoryStaysTogetherInsideItsSourceBlock`.
- For the Android app: **applies**, if its source blocks draw rows without images.
- Must not get wrong: topic groups keep one photo per story (the owner, 2026-12-29: "for stories it should stay one image per story").

## Ported here

- `peer-sync`: released in 1.34.0. `PeerProtocol.swift`, `PeerSync.swift`, `Views/PeerSyncSection.swift`; tests `PeerProtocolTests` (the spec's vectors, both roles over an in-memory pipe). Paired and synced both ways with the Android repo's `PeerHarness`; not yet tried against the Android app itself. Differences: the Mac listens whenever it runs with the toggle on; pairing requests are accepted while the popover is open on Settings; a device that cannot be reached shows no error; there is no per-device typed outside address (the address typed at pairing is "where it last answered").
- `peer-sync-outside-endpoints`: released in 1.34.0. `PortMapper.swift` (NAT-PMP, then UPnP IGD), `refreshOutsideAccess` and `peerAddresses(for:)` in `PeerSync.swift`; tests `PortMapperTests`, and the frame-limit and endpoint cases in `PeerProtocolTests`. The Mac announces (router's address, or a typed host[:port] override) and consumes. Off by default. Mapping, announcing and unmapping were exercised against a real UPnP router; NAT-PMP only through its byte-level tests.
- `about-build-number`: not ported. The Mac's two version keys are always equal, so there is no build number to show.

- `undo-every-clear`: released in 1.34.0. Every clear records a batch in `AppStore.noteClear` (a row's ×, a swipe, a block's ×, Clear, "older than", the desktop widget, the keys); U undoes the last one as before, and the Inbox footer shows an undo button for 8 seconds after a clear. Differences: a button in the footer where the phone shows a bar, and the test `clearsAreUndoable` did not come across, because no test here builds an `AppStore` (it reads the real state directory and starts refreshing); the undo itself is the code keyboard undo already used.

Nothing pending from Android as of 2026-11-30.
