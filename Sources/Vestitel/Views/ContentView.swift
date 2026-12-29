import SwiftUI

enum Tab: String, CaseIterable {
    case inbox = "Inbox"
    case cleared = "Cleared"
    case bookmarks = "Bookmarks"
    case archive = "Archive"
    case settings = "Settings"

    var icon: String {
        switch self {
        case .inbox: return "tray.full"
        case .cleared: return "clock.arrow.circlepath"
        case .bookmarks: return "bookmark"
        case .archive: return "archivebox"
        case .settings: return "gearshape"
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var store: AppStore
    @State private var tab: Tab = .inbox

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            switch tab {
            case .inbox: InboxView()
            case .cleared: ClearedView()
            case .bookmarks: BookmarksView()
            case .archive: ArchiveView()
            case .settings: SettingsView()
            }
        }
        .frame(width: 500, height: 600)
        // Popover visibility drives the "is the app open" signal. Before
        // macOS 27 the content was built on every open and torn down on
        // close, so onAppear/onDisappear paired up; since macOS 27 the
        // window is built once and merely ordered in and out, onAppear
        // fires on the first open only and onDisappear never, which left
        // popoverOpen stuck at true and the inbox hold never lifting. The
        // probe reports the window's own visibility, so both are wired to
        // one idempotent handler and whichever fires first wins.
        .onAppear { popoverVisibilityChanged(true) }
        .onDisappear { popoverVisibilityChanged(false) }
        .background(PopoverVisibilityProbe { visible in popoverVisibilityChanged(visible) })
        .onChange(of: tab) { _, newTab in
            store.updateInboxHold(active: store.popoverOpen && newTab == .inbox)
        }
    }

    private func popoverVisibilityChanged(_ visible: Bool) {
        guard store.popoverOpen != visible else { return }
        store.popoverOpen = visible
        if visible {
            // hold before markSeen: its sync merge must land behind the hold
            store.updateInboxHold(active: tab == .inbox)
            store.markSeen()
        } else {
            store.updateInboxHold(active: false)
            // a staged update installs the moment the popover closes,
            // instead of waiting for the next sweep tick
            store.installStagedUpdateIfIdle()
        }
    }

    private var header: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                if tab == .inbox, store.inboxFilterShown {
                    // The filter takes the title's place: an inbox typed
                    // for the moment is what the tab is showing. It unfolds
                    // leftwards from the magnifier, like a toolbar search.
                    InboxFilterField()
                        .transition(.revealFromTrailing)
                } else {
                    Image(systemName: tab.icon)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .transition(.opacity)
                    Text(tab.rawValue)
                        .font(.title3.weight(.semibold))
                        .transition(.opacity)
                }

                if tab == .inbox, store.unreadCount > 0, !store.inboxFilterShown {
                    // One line always: with six header buttons, a four-digit
                    // count and the "N new" button the row is a few points
                    // short, and both capsules wrapped (the button into a
                    // ball, one character a line). The word goes first.
                    ViewThatFits(in: .horizontal) {
                        Text("\(store.unreadCount) unread").lineLimit(1).fixedSize()
                        Text("\(store.unreadCount)").lineLimit(1).fixedSize()
                    }
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.15), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                        .transition(.opacity)
                }
                // Articles fetched while reading wait behind this button so
                // the list never shifts underneath the user (see inboxHoldStart).
                if tab == .inbox, store.heldCount > 0 {
                    Button {
                        store.revealHeldArticles()
                    } label: {
                        Label("\(store.heldCount)", systemImage: "arrow.down")
                            .font(.system(size: 11, weight: .semibold))
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.accentColor, in: Capsule())
                            .foregroundStyle(.white)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Show the articles that arrived while you were reading")
                }

                if !(tab == .inbox && store.inboxFilterShown) { Spacer() }

                if tab == .inbox {
                    HeaderButton(
                        icon: store.inboxFilterShown ? "magnifyingglass.circle.fill" : "magnifyingglass",
                        help: store.inboxFilterShown ? "Hide the filter" : "Filter by title, summary or source",
                        shortcut: KeyboardShortcut("f", modifiers: .command)
                    ) {
                        withAnimation(.filterReveal) { store.toggleInboxFilter() }
                    }
                    if store.settings.groupingEnabled {
                        HeaderButton(
                            icon: store.storiesSelected ? "square.stack.3d.up.fill" : "square.stack.3d.up",
                            help: store.storiesSelected
                                ? "Show every article"
                                : "Only stories covered by more than one source"
                        ) {
                            store.storiesSelected.toggle()
                        }
                    }
                    // Stories shows topics whatever this is set to, so while
                    // it is on the button reads "off" and a click means
                    // "sources, please": out of Stories and into the blocks.
                    let bySource = store.settings.groupBySource && !store.storiesSelected
                    HeaderButton(
                        icon: bySource ? "rectangle.3.group.fill" : "rectangle.3.group",
                        help: bySource ? "Show topic groups" : "Group by source"
                    ) {
                        if store.storiesSelected {
                            store.storiesSelected = false
                            store.settings.groupBySource = true
                        } else {
                            store.settings.groupBySource.toggle()
                        }
                    }
                }
                HeaderButton(
                    icon: store.settings.compactRows ? "rectangle.expand.vertical" : "rectangle.compress.vertical",
                    help: store.settings.compactRows ? "Full article cards" : "Compact: titles only"
                ) {
                    store.settings.compactRows.toggle()
                }

                if store.isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 28, height: 28)
                } else {
                    HeaderButton(icon: "arrow.clockwise", help: "Refresh all feeds now") {
                        Task { await store.refreshAll() }
                    }
                }
                HeaderButton(icon: "power", help: "Quit Vestitel") {
                    NSApplication.shared.terminate(nil)
                }
            }

            Picker("", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { t in
                    Text(t.rawValue).tag(t)
                }
            }
            .pickerStyle(.segmented)
            .controlSize(.large)
            .labelsHidden()
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }
}

extension Animation {
    /// The header filter's open/close: a settled spring, no bounce.
    static let filterReveal = Animation.spring(duration: 0.28, bounce: 0)
}

/// Reveals the view from its trailing edge: a mask whose width grows from
/// zero, so the field's pill extends leftwards instead of stretching or
/// sliding in over the header.
private struct RevealFromTrailing: ViewModifier, Animatable {
    var fraction: CGFloat
    var animatableData: CGFloat {
        get { fraction }
        set { fraction = newValue }
    }

    func body(content: Content) -> some View {
        content
            .mask(alignment: .trailing) {
                GeometryReader { geo in
                    Rectangle()
                        .frame(width: geo.size.width * fraction)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .opacity(Double(min(1, fraction * 2)))
    }
}

extension AnyTransition {
    static let revealFromTrailing = AnyTransition.modifier(
        active: RevealFromTrailing(fraction: 0),
        identity: RevealFromTrailing(fraction: 1))
}

struct HeaderButton: View {
    let icon: String
    let help: String
    var shortcut: KeyboardShortcut? = nil
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .frame(width: 28, height: 28)
                .background(hovering ? Color.primary.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(shortcut)
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// Footer button that opens every item of the current list in the browser.
/// Asks first when that means more than 20 tabs. The confirmation is inline
/// (the button swaps into a question) — a system dialog would be a second
/// window, and the menu bar popover closes on any focus change.
struct OpenAllButton: View {
    let count: Int
    /// "Open" in the Inbox footer, which has more buttons to fit.
    var title = "Open All"
    /// Told when the "Open N tabs?" question comes and goes, so a crowded
    /// footer can put its other buttons away for the duration.
    var onConfirming: (Bool) -> Void = { _ in }
    let action: () -> Void
    @State private var confirming = false

    var body: some View {
        HStack(spacing: 8) {
            if confirming {
                Text("Open \(count) tabs?")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Button("Open") {
                    confirming = false
                    action()
                }
                .buttonStyle(HoverButtonStyle(prominent: true))
                .help("Open all \(count) items in your browser")
                Button("Cancel") {
                    confirming = false
                }
                .buttonStyle(HoverButtonStyle())
                .help("Don't open anything")
            } else {
                Button {
                    if count > 20 {
                        confirming = true
                    } else {
                        action()
                    }
                } label: {
                    Label(title, systemImage: "arrow.up.forward.app")
                }
                .buttonStyle(HoverButtonStyle())
                .disabled(count == 0)
                .help("Open every item in this list in your browser")
            }
        }
        .animation(.easeOut(duration: 0.15), value: confirming)
        // popover closed or tab switched: never keep a stale question
        .onDisappear { confirming = false }
        .onChange(of: confirming) { _, asking in onConfirming(asking) }
    }
}

// MARK: - Shared row

/// Where a row sits inside a topic group. The group shows one photo as a
/// full-width banner under its header, so no member row carries a
/// thumbnail. Every row, in a group or on its own, carries its actions as
/// small icons at the end of the meta line: the lead row once had a larger
/// bar under that line, and the icons of one group sat in two places.
enum GroupPlacement {
    case standalone
    case lead
    case member
}

struct ArticleRow: View {
    @EnvironmentObject var store: AppStore
    let article: Article
    var showsActions = true
    var placement: GroupPlacement = .standalone
    /// In a source block every row is from the same feed, so the meta
    /// line skips the source mark and name.
    var hidesSource = false
    /// A member row that wears its own thumbnail all the same: the rows of
    /// a source block, which has no banner (see `SourceBlockRow`).
    var showsThumbnail = false

    @State private var hovering = false
    @State private var justCopied = false
    @State private var dragOffset: CGFloat = 0
    @State private var armed = false   // drag is past the commit point
    @State private var dragIsHorizontal: Bool? = nil  // nil until direction is known

    /// The action button behind the row is this wide, at full size from the
    /// first pixel of drag — it never resizes while dragging.
    private static let actionWidth: CGFloat = 84
    /// Dragging past 75% of the button arms the action; releasing then commits.
    private static let commitFraction: CGFloat = 0.75

    private var canClear: Bool { article.state == .inbox }
    /// The keyboard triage cursor is on this row (Inbox only).
    private var underCursor: Bool { article.state == .inbox && store.inboxCursor == article.id }
    private var compact: Bool { store.settings.compactRows }

    /// Article description shown as a tooltip on stationary hover; nil when
    /// the feed provides none or it just repeats the title.
    private var summaryTooltip: String? {
        guard let raw = article.summary else { return nil }
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.caseInsensitiveCompare(article.title) != .orderedSame else { return nil }
        if s.count > 400 {
            s = String(s.prefix(400)) + "…"
        }
        return s
    }

    var body: some View {
        ZStack {
            rowContent
                .offset(x: dragOffset)
            if dragOffset != 0 {
                targetPane
            }
        }
        .onHover { hovering = $0 }
        .hoverRefresh($hovering)
    }

    // MARK: Swipe to act — right = clear, left = bookmark.
    // A drop-target button appears at the edge you're dragging TOWARD, above
    // the row, and the article slides into it. Dragging 75% of the way in
    // highlights the target (armed); releasing while armed commits.
    // Releasing earlier springs back — nothing happens.

    @ViewBuilder
    private var targetPane: some View {
        let isBookmarked = store.isBookmarked(article.id)
        HStack(spacing: 0) {
            if dragOffset < 0 {
                actionPane(
                    icon: isBookmarked ? "bookmark.slash.fill" : "bookmark.fill",
                    text: isBookmarked ? "Remove" : "Bookmark",
                    color: .orange
                )
                Spacer(minLength: 0)
            } else {
                Spacer(minLength: 0)
                actionPane(icon: "xmark.circle.fill", text: "Clear", color: .gray)
            }
        }
    }

    private func actionPane(icon: String, text: String, color: Color) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
            Text(text)
                .font(.system(size: 10.5, weight: .semibold))
                .lineLimit(1)
        }
        .fixedSize()
        .foregroundStyle(armed ? Color.white : color)
        .frame(width: Self.actionWidth)
        .frame(maxHeight: .infinity)
        .background(
            armed ? AnyShapeStyle(color) : AnyShapeStyle(Color(nsColor: .windowBackgroundColor)),
            in: RoundedRectangle(cornerRadius: 8)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(color.opacity(armed ? 0 : 0.6), lineWidth: 1)
        )
        .opacity(min(1.0, Double(abs(dragOffset)) / 20.0))  // materializes over the first pixels
        .animation(.easeOut(duration: 0.12), value: armed)
    }

    private var swipeGesture: some Gesture {
        // .global is load-bearing: the row moves with dragOffset, so a local-
        // space translation would feed back into itself and oscillate.
        // Zero minimum distance: the row tracks from the very first pixel.
        // Clicks are detected manually in onEnded (no movement = open).
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { value in
                // classify direction once, after ~3px of movement
                if dragIsHorizontal == nil {
                    let t = value.translation
                    guard abs(t.width) + abs(t.height) >= 3 else { return }
                    dragIsHorizontal = abs(t.width) > abs(t.height)
                }
                guard dragIsHorizontal == true else { return }

                var w = value.translation.width
                if w > 0, !canClear { w /= 8 }  // nothing to clear: stiff resistance
                // soft stop just past the button's width
                let cap = Self.actionWidth
                if w > cap { w = cap + (w - cap) / 4 }
                if w < -cap { w = -cap - (-w - cap) / 4 }
                dragOffset = w

                let nowArmed = abs(w) >= cap * Self.commitFraction && (w < 0 || canClear)
                if nowArmed != armed {
                    armed = nowArmed
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                }
            }
            .onEnded { _ in
                let commit = armed
                let wasClick = dragIsHorizontal == nil  // released without moving
                armed = false
                dragIsHorizontal = nil
                if wasClick {
                    store.open(article)
                } else if commit, dragOffset > 0, canClear {
                    withAnimation(.easeOut(duration: 0.2)) {
                        store.clear(article)
                        dragOffset = 0
                    }
                } else {
                    if commit, dragOffset < 0 {
                        store.toggleBookmark(article)
                    }
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                        dragOffset = 0
                    }
                }
            }
    }

    /// The producer's reason for posting ("last stock"), with its SF Symbol
    /// when one was given. The symbol name was validated at ingest, but the
    /// article may have synced from a Mac with a newer symbol set, so it is
    /// checked again here rather than handed to Image blindly.
    @ViewBuilder
    private func tagChip(_ tag: String) -> some View {
        Group {
            if let symbol = LocalEvent.validSymbol(article.symbol) {
                Label(tag, systemImage: symbol)
            } else {
                Text(tag)
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 1)
        .background(Capsule().fill(.quaternary))
    }

    /// Bookmark, copy link, share, at the end of the meta line on every row.
    private func actionButtons(small: Bool) -> some View {
        let isBookmarked = store.isBookmarked(article.id)
        return HStack(spacing: small ? 6 : 10) {
            // The buttons end at the right edge of the meta line, so the
            // (i), shown on hover only, goes first, into the empty stretch
            // before them. Placed last, its hidden slot pushed the three
            // icons off the edge they share with every other row.
            if inTopicGroup { whyButton(small: small) }
            RowActionButton(
                icon: isBookmarked ? "bookmark.fill" : "bookmark",
                tint: isBookmarked ? .orange : .secondary,
                help: isBookmarked ? "Remove bookmark" : "Bookmark",
                small: small, quiet: true
            ) {
                store.toggleBookmark(article)
            }
            RowActionButton(
                icon: justCopied ? "checkmark" : "link",
                tint: justCopied ? .green : .secondary,
                help: "Copy link",
                disabled: article.link == nil,
                small: small, quiet: true
            ) {
                store.copyLink(article)
                justCopied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { justCopied = false }
            }
            InlineShareButton(url: article.link, small: small)
        }
    }

    /// "Why is this here?": what ties this row to the rest of its group,
    /// one line per article it is linked to. Click to put it away.
    private func explanationNote(_ explanation: AppStore.GroupingExplanation) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if explanation.loading {
                Text("Working out why this is here…")
            } else if explanation.lines.isEmpty {
                Text("Not linked to another article in this group directly: it came in with one that is.")
            } else {
                Text("In this group because of:").fontWeight(.medium)
                ForEach(explanation.lines) { line in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(line.title).lineLimit(1)
                        if !line.reason.isEmpty {
                            Text(line.reason).foregroundStyle(.tertiary).lineLimit(2)
                        }
                    }
                }
            }
        }
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)
        .padding(.vertical, 5)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
        .onTapGesture { store.groupingExplanation = nil }
    }

    /// A row of a same-story group (not a source block, not on its own).
    private var inTopicGroup: Bool {
        placement != .standalone && !hidesSource && article.state == .inbox
    }

    private func whyButton(small: Bool) -> some View {
        let open = store.groupingExplanation?.articleID == article.id
        return RowActionButton(
            icon: open ? "info.circle.fill" : "info.circle",
            help: open ? "Hide why this is here" : "Why is this here?",
            visible: hovering || open,
            small: small, quiet: true
        ) {
            store.toggleExplanation(for: article)
        }
    }

    private var openButton: some View {
        RowActionButton(
            icon: "arrow.up.forward.app",
            help: "Open in browser",
            visible: hovering
        ) {
            store.open(article)
        }
    }

    private var rowContent: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(article.isRead ? Color.clear : Color.accentColor)
                .frame(width: 8, height: 8)
                .padding(.top, 6)

            VStack(alignment: .leading, spacing: 3) {
                Text(article.title)
                    .font(.system(size: 13.5, weight: article.isRead ? .regular : .medium))
                    .foregroundStyle(article.isRead ? .secondary : .primary)
                    .lineLimit(compact ? 2 : 3)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .helpIfAvailable(summaryTooltip)

                // Compact rows drop the meta line, but the tag is what makes
                // an event row meaningful ("last stock" vs "price drop"), so
                // it keeps a line of its own.
                if compact, let tag = article.tag {
                    tagChip(tag)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if !compact {
                HStack(spacing: 5) {
                    if !hidesSource {
                        SourceMark(
                            host: store.sourceHost(feedID: article.feedID, title: article.sourceTitle),
                            color: store.sourceColor(feedID: article.feedID, title: article.sourceTitle)
                        )
                        Text(article.sourceTitle)
                            .fontWeight(.medium)
                    }
                    if let tag = article.tag {
                        if !hidesSource { Text("·") }
                        tagChip(tag)
                    }
                    if !hidesSource || article.tag != nil { Text("·") }
                    Text(article.published.articleDisplay)
                    if let minutes = store.minutesUntilClear(article) {
                        Text("·")
                        Label("clears in \(minutes) min", systemImage: "clock")
                            .foregroundStyle(.tertiary)
                    }
                    if let keyword = article.filteredBy {
                        Text("·")
                        Label("muted: \(keyword)", systemImage: "line.3.horizontal.decrease.circle")
                            .foregroundStyle(.tertiary)
                    }
                    if showsActions {
                        // Every row keeps its actions at the end of this
                        // line, small enough not to read as a bar. The
                        // first row of a group and rows on their own used
                        // to carry a larger bar under the line instead,
                        // and inside one group the icons sat in two places.
                        Spacer(minLength: 8)
                        actionButtons(small: true)
                    }
                }
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)

                }  // if !compact

                if let explanation = store.groupingExplanation, explanation.articleID == article.id {
                    explanationNote(explanation)
                }
            }

            Spacer(minLength: 0)

            // A topic group's rows have no thumbnail: the group's banner is
            // the photo. A source block is a list of unrelated articles and
            // has no banner, so its rows keep theirs.
            if !compact, placement == .standalone || showsThumbnail, let imageURL = article.imageURL {
                ArticleThumbnail(url: imageURL)
            }

            // Clear lives at the top-right corner, same spot on every card
            // regardless of how tall the article text is, with Open in
            // Browser under it (beside it in compact rows, which are too
            // short for two); shown on hover, the frames stay reserved so
            // nothing shifts.
            if showsActions, canClear || article.link != nil {
                let layout = compact ? AnyLayout(HStackLayout(spacing: 4)) : AnyLayout(VStackLayout(spacing: 4))
                layout {
                    if compact, article.link != nil { openButton }
                    if compact, inTopicGroup { whyButton(small: false) }
                    if canClear {
                        RowActionButton(
                            icon: "xmark",
                            help: "Clear now (recoverable for 24 hours)",
                            visible: hovering
                        ) {
                            store.clear(article)
                        }
                    }
                    if !compact, article.link != nil { openButton }
                }
            }
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 12)
        .contentShape(Rectangle())
        // Opaque while swiping so the full-size action button behind the row
        // is only visible in the vacated space, never through the row.
        .background(
            dragOffset != 0 ? Color(nsColor: .windowBackgroundColor) : .clear,
            in: RoundedRectangle(cornerRadius: 8)
        )
        .background(underCursor ? Color.accentColor.opacity(0.22) : hovering ? Color.primary.opacity(0.06) : .clear,
                    in: RoundedRectangle(cornerRadius: 8))
        .contextMenu {
            Button("Open in Browser") { store.open(article) }
            Button("Copy Link") { store.copyLink(article) }
                .disabled(article.link == nil)
            Button(store.isBookmarked(article.id) ? "Remove Bookmark" : "Bookmark") {
                store.toggleBookmark(article)
            }
            Divider()
            if article.state == .inbox {
                Button(article.isRead ? "Mark as Unread" : "Mark as Read") {
                    store.toggleRead(article)
                }
                Button("Clear Now") { store.clear(article) }
                if inTopicGroup {
                    Button(store.groupingExplanation?.articleID == article.id ? "Hide Why This Is Here" : "Why Is This Here?") {
                        store.toggleExplanation(for: article)
                    }
                }
                if let key = Sections.key(for: article.link),
                   store.feeds.first(where: { $0.id == article.feedID })?.isLocal == false {
                    Button("Ignore “\(store.sectionName(key))” from \(article.sourceTitle)") { store.muteSection(key) }
                }
            } else {
                Button("Restore to Inbox") { store.restore(article) }
            }
        }
        .gesture(swipeGesture)
    }
}

/// Hover tracking for the row buttons: a debounced, verified `onHover` plus
/// a pointer probe that re-checks the view whenever it moves.
///
/// Debounced: a `.help()` tooltip installs its tracking area the first
/// time the pointer arrives, which AppKit reports as an exit followed by an
/// enter within a frame; bound straight to a highlight that reads as a
/// double hover, a quick flash of the button background. Verified: an exit
/// is applied 40 ms later only if the probe says the pointer really is
/// outside. A click on a row's × delivers an enter to the button while its
/// row still says "not hovered" (so `enabled` is false), the next row then
/// slides under the still pointer, the probe marks its × hovered, and a
/// deferred exit scheduled from that early event would clear it again:
/// the × showed but never got its box. An enter while disabled is ignored
/// outright, and no exit is trusted over the pointer's actual position.
///
/// Probe: `onHover` only fires on pointer movement, so after clearing a
/// row the next row slides under the cursor without ever learning it is
/// hovered, and its × stays hidden until the mouse twitches. The probe
/// re-checks the pointer against the view's frame whenever that frame or
/// `enabled` changes (and when the view appears).
struct HoverTracking: ViewModifier {
    @Binding var hovering: Bool
    var enabled = true
    @State private var probe = PointerProbeHandle()
    @State private var pendingExit: DispatchWorkItem?

    func body(content: Content) -> some View {
        content
            .background(GeometryReader { proxy in
                PointerProbe(frame: proxy.frame(in: .global), enabled: enabled, handle: probe) { inside in
                    if hovering != inside { hovering = inside }
                }
            })
            .onHover { inside in
                pendingExit?.cancel()
                guard enabled else { return }
                if inside {
                    hovering = true
                } else {
                    let work = DispatchWorkItem {
                        if probe.pointerInside() == true { return }
                        hovering = false
                    }
                    pendingExit = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.04, execute: work)
                }
            }
    }
}

extension View {
    func hoverTracking(_ hovering: Binding<Bool>, enabled: Bool = true) -> some View {
        modifier(HoverTracking(hovering: hovering, enabled: enabled))
    }

    /// The probe half of `hoverTracking` alone, for rows and group blocks
    /// that bind `onHover` directly: keeps a hover state right when the
    /// view moves under a *stationary* pointer.
    func hoverRefresh(_ hovering: Binding<Bool>, enabled: Bool = true) -> some View {
        background(GeometryReader { proxy in
            PointerProbe(frame: proxy.frame(in: .global), enabled: enabled, handle: nil) { inside in
                if hovering.wrappedValue != inside { hovering.wrappedValue = inside }
            }
        })
    }
}

/// Lets `HoverTracking` ask the probe's NSView where the pointer is.
final class PointerProbeHandle {
    weak var view: NSView?

    /// nil when there is no visible window to ask.
    func pointerInside() -> Bool? {
        guard let view, let window = view.window, window.isVisible else { return nil }
        let local = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return view.bounds.contains(local)
    }
}

/// AppKit side of the probe: sized to the view it backs, it asks its
/// window where the pointer is and reports whether that is inside. `frame`
/// and `enabled` are stored (not just captured by `report`) so SwiftUI
/// calls `updateNSView` when either changes: a row's × is gated on the
/// row's hover, and after a clear the row's probe and the button's probe
/// fire in the same pass, the button's while the row still says "not
/// hovered"; the row flipping to hovered must re-run the button's check.
struct PointerProbe: NSViewRepresentable {
    var frame: CGRect
    var enabled: Bool
    var handle: PointerProbeHandle?
    var report: (Bool) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        handle?.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        let enabled = enabled
        DispatchQueue.main.async {
            guard enabled else { report(false); return }
            guard let window = view.window, window.isVisible else { return }
            let local = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            report(view.bounds.contains(local))
        }
    }
}

/// Small square icon button used at the trailing edge of rows. It always
/// occupies its frame; `visible` only fades it and gates hit-testing, so
/// row layout is identical whether or not the pointer is over the row.
struct RowActionButton: View {
    let icon: String
    var tint: Color = .secondary
    let help: String
    var visible = true
    var disabled = false
    /// Meta-line size for group members, where a full-height button would
    /// grow the line.
    var small = false
    /// No box at rest and no hover animation (see `rowActionLook`).
    var quiet = false
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .rowActionLook(hovering: hovering, tint: tint, small: small, quiet: quiet)
        }
        .buttonStyle(.plain)
        .disabled(disabled || !visible)
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
        .hoverTracking($hovering, enabled: visible)

        .help(help)
    }
}

/// Small article image preview, sized to sit inside the card next to the ×.
struct ArticleThumbnail: View {
    let url: URL

    var body: some View {
        AsyncImage(url: url) { phase in
            switch phase {
            case .success(let image):
                // clipped here, not only by the clipShape below: a filled
                // image overflows its frame, and the invisible overflow
                // still takes clicks meant for the × beside it
                image
                    .resizable()
                    .scaledToFill()
                    .frame(width: 52, height: 52)
                    .clipped()
            default:
                Color.primary.opacity(0.05)
            }
        }
        .frame(width: 52, height: 52)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
        )
    }
}

/// A topic group's one photo, full width under the header. The band takes
/// the photo's own aspect ratio so nothing is cropped, until the photo is
/// taller than `minAspect` (about 2.4:1, ~190 pt in the popover): from
/// there it is a centred cover crop, like CSS object-fit: cover. A fixed
/// wide band would throw away half of a 16:9 news photo.
struct GroupBanner: View {
    let url: URL
    /// Edge to edge under the group's header band: square corners, no
    /// hairline (the block's own border frames it).
    var flush = false
    @State private var image: NSImage? = nil

    private static let minAspect: CGFloat = 2.4
    /// Decoded photos, kept for the life of the process so a group that
    /// scrolls in and out doesn't re-fetch. Main-thread only.
    private static var cache: [URL: NSImage] = [:]

    var body: some View {
        let aspect = image.map { max($0.size.width / max($0.size.height, 1), Self.minAspect) }
            ?? Self.minAspect
        Color.clear
            .aspectRatio(aspect, contentMode: .fit)
            .overlay {
                if let image {
                    // clipped inside the overlay: the clipShape below only
                    // trims what is drawn, and a photo cropped to the band
                    // otherwise keeps intercepting clicks above and below
                    // it, including the group's × in the header
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .clipped()
                } else {
                    Color.primary.opacity(0.05)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: flush ? 0 : 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.primary.opacity(flush ? 0 : 0.1), lineWidth: 1)
            )
            .allowsHitTesting(false)
            .task(id: url) { await load() }
    }

    private func load() async {
        if let cached = Self.cache[url] {
            image = cached
            return
        }
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let loaded = NSImage(data: data), loaded.size.height > 0 else { return }
        Self.cache[url] = loaded
        image = loaded
    }
}

/// The one look for every icon button on a row: nothing at rest, a box
/// that appears in one step on hover (no animation, because a background
/// fading in from transparent is what reads as a blink). `quiet` only
/// dims the icon a little more at rest (the bookmark/link/share bar).
extension Image {
    func rowActionLook(hovering: Bool, tint: Color, small: Bool = false, quiet: Bool = false) -> some View {
        font(.system(size: small ? 11 : 13, weight: .medium))
            .frame(width: small ? 22 : 26, height: small ? 20 : 26)
            .background(
                Color.primary.opacity(hovering ? 0.18 : 0),
                in: RoundedRectangle(cornerRadius: small ? 5 : 6)
            )
            .foregroundStyle(hovering ? tint.opacity(1) : tint.opacity(quiet ? 0.7 : 0.85))
    }
}

/// Share via the system share sheet, styled like RowActionButton.
struct InlineShareButton: View {
    let url: URL?
    var small = false
    @State private var hovering = false

    var body: some View {
        if let url {
            ShareLink(item: url) {
                Image(systemName: "square.and.arrow.up")
                    .rowActionLook(hovering: hovering, tint: .secondary, small: small, quiet: true)
            }
            .buttonStyle(.plain)
            .hoverTracking($hovering)
            .help("Share")
        }
    }
}

extension View {
    /// `.help(_:)` without an optional overload workaround: applies the
    /// tooltip only when there is text to show.
    @ViewBuilder
    func helpIfAvailable(_ text: String?) -> some View {
        if let text {
            help(text)
        } else {
            self
        }
    }
}

extension Date {
    /// Absolute display for article dates: time for today, day + time for
    /// this year, full date otherwise. No ticking "x min ago" counters.
    var articleDisplay: String {
        let cal = Calendar.current
        if cal.isDateInToday(self) {
            return formatted(date: .omitted, time: .shortened)
        }
        if cal.isDate(self, equalTo: Date(), toGranularity: .year) {
            return formatted(.dateTime.day().month(.abbreviated)) + ", "
                + formatted(date: .omitted, time: .shortened)
        }
        return formatted(.dateTime.day().month(.abbreviated).year())
    }
}

/// Text button with a proper hover state (macOS bordered buttons have none).
/// `prominent` renders it filled with the accent color.
struct HoverButtonStyle: ButtonStyle {
    /// Which side keeps its rounded corners: a split button's halves are
    /// square where they meet.
    enum Corners { case all, leading, trailing }
    var prominent = false
    var corners = Corners.all
    var horizontalPadding: CGFloat = 12

    func makeBody(configuration: Configuration) -> some View {
        HoverBody(configuration: configuration, prominent: prominent, corners: corners,
                  horizontalPadding: horizontalPadding)
    }

    private struct HoverBody: View {
        let configuration: Configuration
        let prominent: Bool
        let corners: Corners
        let horizontalPadding: CGFloat
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.system(size: 12.5, weight: .medium))
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, 6)
                .background(background, in: UnevenRoundedRectangle(
                    topLeadingRadius: corners == .trailing ? 0 : 7,
                    bottomLeadingRadius: corners == .trailing ? 0 : 7,
                    bottomTrailingRadius: corners == .leading ? 0 : 7,
                    topTrailingRadius: corners == .leading ? 0 : 7))
                .foregroundStyle(prominent ? Color.white : .primary)
                .opacity(configuration.isPressed ? 0.7 : (isEnabled ? 1 : 0.4))
                .onHover { hovering = isEnabled && $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
        }

        private var background: Color {
            if prominent {
                return Color.accentColor.opacity(hovering ? 1 : 0.82)
            }
            return Color.primary.opacity(hovering ? 0.16 : 0.08)
        }
    }
}

struct EmptyStateView: View {
    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: icon)
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.title3.weight(.medium))
                .foregroundStyle(.secondary)
            Text(subtitle)
                .font(.system(size: 12.5))
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 40)
    }
}

/// Forces overlay-style scrollers on the enclosing NSScrollView. With
/// legacy (always-visible) scrollers, which macOS turns on whenever a mouse
/// is connected, the content area narrows by the scroller's width the
/// moment a list overflows, and every trailing × jumps 15 pt to the left.
/// Overlay scrollers draw over the content instead, so the row layout is
/// the same whether or not the list scrolls. Applied when the probe view
/// lands in a window (a one-shot dispatch from updateNSView ran before the
/// hierarchy existed and silently did nothing) and again whenever AppKit
/// re-applies the system preference.
struct OverlayScrollers: NSViewRepresentable {
    final class Probe: NSView {
        private var observer: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
            if observer == nil {
                observer = NotificationCenter.default.addObserver(
                    forName: NSScroller.preferredScrollerStyleDidChangeNotification,
                    object: nil, queue: .main
                ) { [weak self] _ in self?.apply() }
            }
        }

        func apply() {
            var current: NSView? = self
            while let candidate = current, !(candidate is NSScrollView) {
                current = candidate.superview
            }
            guard let scrollView = current as? NSScrollView else { return }
            if scrollView.scrollerStyle != .overlay {
                scrollView.scrollerStyle = .overlay
            }
            scrollView.autohidesScrollers = true
        }

        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }
    }

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.setFrameSize(.zero)
        return view
    }

    func updateNSView(_ view: Probe, context: Context) {
        view.apply()
    }
}

extension View {
    /// Put this on the content of a ScrollView (see `OverlayScrollers`).
    func overlayScrollers() -> some View {
        background(OverlayScrollers().frame(width: 0, height: 0))
    }
}

/// Reports whether the hosting window is on screen: once when the view
/// lands in a window, then on every order-in/out (the window's occlusion
/// state changes with them) and when the window closes. Needed because a
/// MenuBarExtra window is reused across opens on macOS 27, so SwiftUI's
/// onAppear/onDisappear no longer track the popover (see ContentView).
private struct PopoverVisibilityProbe: NSViewRepresentable {
    let onChange: (Bool) -> Void

    final class Probe: NSView {
        var onChange: ((Bool) -> Void)?
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else {
                onChange?(false)
                return
            }
            let center = NotificationCenter.default
            observers.append(center.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self, weak window] _ in
                guard let self, let window else { return }
                self.onChange?(window.isVisible)
            })
            observers.append(center.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main
            ) { [weak self] _ in
                self?.onChange?(false)
            })
            onChange?(window.isVisible)
        }

        deinit {
            observers.forEach(NotificationCenter.default.removeObserver)
        }
    }

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ nsView: Probe, context: Context) {
        nsView.onChange = onChange
    }
}
