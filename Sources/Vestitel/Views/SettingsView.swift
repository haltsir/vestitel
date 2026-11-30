import SwiftUI
import AppKit
import ServiceManagement
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject var store: AppStore

    @State private var newFeedURL = ""
    @State private var addingFeed = false
    @State private var feedError: String?
    @State private var clipboardHint: String?
    @State private var importResult: String?
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var launchAtLoginError: String?
    @State private var newMutedKeyword = ""
    @State private var aiKeyDraft = ""
    /// The smart inbox being edited (nil = editor closed); `smartInboxIsNew`
    /// decides whether Save appends or replaces.
    @State private var editingSmartInbox: SmartInbox? = nil
    @State private var smartInboxIsNew = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                feedsSection
                Divider()
                behaviorSection
                Divider()
                mutedKeywordsSection
                Divider()
                smartInboxesSection
                Divider()
                syncSection
                Divider()
                localSourcesSection
                Divider()
                importExportSection
                Divider()
                aboutSection
            }
            .padding(14)
            .overlayScrollers()
        }
        .onAppear(perform: offerClipboardFeed)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
    }

    // MARK: Feeds

    private var feedsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Feeds")

            HStack(spacing: 8) {
                TextField("https://example.com/feed.xml", text: $newFeedURL)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.large)
                    .font(.system(size: 13))
                    .onSubmit(addFeed)
                Button(action: addFeed) {
                    if addingFeed {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 34)
                    } else {
                        Text("Add")
                            .frame(width: 34)
                    }
                }
                .buttonStyle(HoverButtonStyle(prominent: true))
                .disabled(newFeedURL.trimmingCharacters(in: .whitespaces).isEmpty || addingFeed)
            }

            if let feedError {
                StatusNote(text: feedError, kind: .problem)
            } else if let clipboardHint, !newFeedURL.isEmpty {
                Label(clipboardHint, systemImage: "doc.on.clipboard")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            if store.feeds.isEmpty {
                Text("No feeds added yet.")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
            } else {
                VStack(spacing: 0) {
                    ForEach(store.feeds) { feed in
                        FeedRowView(feed: feed)
                        if feed.id != store.feeds.last?.id {
                            Divider().padding(.leading, 12)
                        }
                    }
                }
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    /// If the clipboard holds a URL that actually parses as an RSS/Atom feed,
    /// pre-fill the add-feed box with it. Never overwrites typed input and
    /// never adds anything by itself.
    private func offerClipboardFeed() {
        guard newFeedURL.isEmpty else { return }
        guard let raw = NSPasteboard.general.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        guard raw.count <= 2048, !raw.contains(" "), !raw.contains("\n"),
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.host != nil else { return }
        guard !store.feeds.contains(where: { $0.url == url }) else { return }

        Task {
            guard await store.isFeed(url: url) else { return }
            // re-check: the user may have started typing while we verified
            guard newFeedURL.isEmpty else { return }
            newFeedURL = raw
            clipboardHint = "Feed URL taken from your clipboard. Press Add to subscribe."
        }
    }

    private func addFeed() {
        let url = newFeedURL
        guard !url.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        addingFeed = true
        feedError = nil
        Task {
            let error = await store.addFeed(urlString: url)
            addingFeed = false
            if let error {
                feedError = error
            } else {
                newFeedURL = ""
                clipboardHint = nil
            }
        }
    }

    // MARK: Behavior

    private var behaviorSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeader("Behavior")

            SettingRow(
                title: "Refresh interval",
                subtitle: "How often feeds are checked for new articles."
            ) {
                Picker("", selection: $store.settings.refreshMinutes) {
                    Text("5 min").tag(5)
                    Text("15 min").tag(15)
                    Text("30 min").tag(30)
                    Text("1 hour").tag(60)
                    Text("3 hours").tag(180)
                }
                .labelsHidden()
                .frame(width: 110)
            }

            SettingRow(
                title: "Skip old articles",
                subtitle: "Articles published more than \(store.settings.maxArticleAgeDays) day\(store.settings.maxArticleAgeDays == 1 ? "" : "s") ago are never added to the inbox. Keeps slow feeds from resurfacing their back catalogue.",
                onTap: { store.settings.skipOldArticles.toggle() }
            ) {
                Toggle("", isOn: $store.settings.skipOldArticles)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }

            if store.settings.skipOldArticles {
                SettingRow(
                    title: "Maximum article age",
                    subtitle: "In days, counted from the publish date."
                ) {
                    HStack(spacing: 4) {
                        TextField("", value: maxArticleAgeDays, format: .number)
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 48)
                        Stepper("", value: maxArticleAgeDays, in: AppSettings.articleAgeDaysRange)
                            .labelsHidden()
                        Text("days")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            SettingRow(
                title: "Desktop widget",
                subtitle: "A big copy of the Inbox on the desktop, under your windows. Move it by the grabber at its top, resize it by its edges, scroll or drag the list; new articles slide in on top.",
                onTap: { store.settings.desktopWidgetEnabled.toggle() }
            ) {
                Toggle("", isOn: $store.settings.desktopWidgetEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }

            if store.settings.desktopWidgetEnabled {
                SettingRow(
                    title: "Widget text size",
                    subtitle: "Title size in points; the rest scales with it."
                ) {
                    HStack(spacing: 4) {
                        TextField("", value: widgetTitleSize, format: .number)
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 48)
                        Stepper("", value: widgetTitleSize, in: AppSettings.widgetTitleSizeRange, step: 2)
                            .labelsHidden()
                        Text("pt")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            SettingRow(
                title: "Start Vestitel at login",
                subtitle: launchAtLoginError ?? "Opens automatically when you log in to your Mac.",
                onTap: { launchAtLogin.toggle() }
            ) {
                Toggle("", isOn: $launchAtLogin)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .onChange(of: launchAtLogin) { _, wantEnabled in
                        setLaunchAtLogin(wantEnabled)
                    }
            }

            SettingRow(
                title: "Coloured menu bar icon",
                subtitle: "Colour signals new articles and an open popover. Off keeps the icon strictly monochrome.",
                onTap: { store.settings.allowColoredIcon.toggle() }
            ) {
                Toggle("", isOn: $store.settings.allowColoredIcon)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }

            SettingRow(
                title: "Group articles by topic",
                subtitle: "Cluster the same story across different sources.",
                onTap: { store.settings.groupingEnabled.toggle() }
            ) {
                Toggle("", isOn: $store.settings.groupingEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }

            if store.settings.groupingEnabled {
                SettingRow(
                    title: "Grouping sensitivity",
                    subtitle: "Strict groups only near-identical headlines; loose also groups related coverage."
                ) {
                    Picker("", selection: sensitivityLevel) {
                        Text("Strict").tag(0)
                        Text("Balanced").tag(1)
                        Text("Loose").tag(2)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 190)
                }

                SettingRow(
                    title: "Refine groups with Claude",
                    subtitle: "Asks Anthropic's Claude Haiku about new headlines and the groups formed from them: it catches same-story articles the word matching misses and splits groups it got wrong. Optional; needs an Anthropic API key.",
                    onTap: { store.settings.aiGroupingEnabled.toggle() }
                ) {
                    Toggle("", isOn: $store.settings.aiGroupingEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }

                if store.settings.aiGroupingEnabled {
                    aiKeyRow
                }
            }

            Label(
                "Clicked articles are marked read and clear after 15 minutes. Cleared articles stay recoverable for 24 hours.",
                systemImage: "info.circle"
            )
            .font(.system(size: 11.5))
            .foregroundStyle(.tertiary)
        }
    }

    /// Key entry while none is stored; status plus Run Now / Remove Key
    /// once one is. The key lives in its own file on this Mac (see
    /// AppStore.aiKeyURL), never in state.json, exports or the sync folder.
    @ViewBuilder
    private var aiKeyRow: some View {
        if store.aiKeyPresent {
            SettingRow(
                title: "Anthropic API key",
                subtitle: store.aiStatus.isEmpty
                    ? "Stored on this Mac only; the other Mac needs its own copy. Checks new arrivals after each refresh."
                    : store.aiStatus
            ) {
                HStack(spacing: 8) {
                    Button("Run Now") { store.scheduleGroupingAssist(manual: true) }
                        .disabled(store.aiTask != nil)
                    Button("Remove Key") { store.removeAIKey() }
                }
                .buttonStyle(HoverButtonStyle())
            }
            SettingRow(
                title: "Grouping report",
                subtitle: store.groupingReportLine.isEmpty
                    ? "Where the word matching and Claude disagree, collected from each review. Nothing yet."
                    : store.groupingReportLine
            ) {
                Button("Open Report") { store.openGroupingReport() }
                    .buttonStyle(HoverButtonStyle())
                    .disabled(store.groupingReportLine.isEmpty)
            }
            .onAppear { store.refreshGroupingReportLine() }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    SecureField("Paste your Anthropic API key (sk-ant-…)", text: $aiKeyDraft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(saveAIKey)
                    Button("Save", action: saveAIKey)
                        .buttonStyle(HoverButtonStyle(prominent: true))
                        .disabled(aiKeyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Text("Create one at platform.claude.com under Settings › API keys. Only titles, sources and the first lines of summaries are sent; the key stays on this Mac.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func saveAIKey() {
        store.setAIKey(aiKeyDraft)
        aiKeyDraft = ""
    }

    private var widgetTitleSize: Binding<Int> {
        Binding {
            Int(store.settings.desktopWidgetTitleSize.rounded())
        } set: { size in
            let r = AppSettings.widgetTitleSizeRange
            store.settings.desktopWidgetTitleSize = Double(min(max(size, r.lowerBound), r.upperBound))
        }
    }

    /// Clamps typed values into the allowed range; the stepper enforces it
    /// on its own.
    private var maxArticleAgeDays: Binding<Int> {
        Binding {
            store.settings.maxArticleAgeDays
        } set: { days in
            let r = AppSettings.articleAgeDaysRange
            store.settings.maxArticleAgeDays = min(max(days, r.lowerBound), r.upperBound)
        }
    }

    /// The stored 0...1 sensitivity, exposed as three discrete steps.
    private var sensitivityLevel: Binding<Int> {
        Binding {
            let s = store.settings.groupingSensitivity
            return s < 0.35 ? 0 : (s > 0.65 ? 2 : 1)
        } set: { level in
            store.settings.groupingSensitivity = [0.15, 0.5, 0.85][level]
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        let service = SMAppService.mainApp
        // no-op if the toggle already matches reality (e.g. we reverted it below)
        guard enabled != (service.status == .enabled) else { return }
        do {
            if enabled {
                try service.register()
            } else {
                try service.unregister()
            }
            launchAtLoginError = nil
        } catch {
            launchAtLoginError = "Couldn't update login item: \(error.localizedDescription)"
            launchAtLogin = service.status == .enabled
        }
    }

    // MARK: Muted keywords

    private var mutedKeywordsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Muted Keywords")

            HStack(spacing: 8) {
                TextField("e.g. horoscope, Mercury retrograde", text: $newMutedKeyword)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13))
                    .onSubmit(addMutedKeyword)
                Button("Add", action: addMutedKeyword)
                    .buttonStyle(HoverButtonStyle(prominent: true))
                    .disabled(newMutedKeyword.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            if store.settings.mutedKeywords.isEmpty {
                Text("No muted keywords.")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
            } else {
                VStack(spacing: 0) {
                    ForEach(store.settings.mutedKeywords, id: \.self) { keyword in
                        MutedKeywordRow(keyword: keyword)
                        if keyword != store.settings.mutedKeywords.last {
                            Divider().padding(.leading, 12)
                        }
                    }
                }
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
            }

            if !store.settings.mutedSections.isEmpty {
                Text("Ignored sections")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                VStack(spacing: 0) {
                    ForEach(store.settings.mutedSections, id: \.self) { key in
                        MutedSectionRow(key: key)
                        if key != store.settings.mutedSections.last {
                            Divider().padding(.leading, 12)
                        }
                    }
                }
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
            }

            Text("An article whose title, summary or tag contains a muted keyword (any case) skips the Inbox and goes straight to Cleared, tagged with the keyword. Adding a keyword also clears matching articles already in the Inbox; removing it brings back the ones it caught. A section of a feed is ignored the same way: right-click its block in Group by source, or any of its articles. Review the catch under Cleared → Filtered.")
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func addMutedKeyword() {
        store.addMutedKeyword(newMutedKeyword)
        newMutedKeyword = ""
    }

    // MARK: Smart inboxes

    private var smartInboxesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Smart Inboxes")

            if store.settings.smartInboxes.isEmpty && editingSmartInbox == nil {
                Text("No smart inboxes yet.")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
            } else if !store.settings.smartInboxes.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(store.settings.smartInboxes.enumerated()), id: \.element.id) { index, inbox in
                        SmartInboxRow(
                            inbox: inbox,
                            isFirst: index == 0,
                            isLast: index == store.settings.smartInboxes.count - 1,
                            onEdit: {
                                editingSmartInbox = inbox
                                smartInboxIsNew = false
                            }
                        )
                        if index < store.settings.smartInboxes.count - 1 {
                            Divider().padding(.leading, 12)
                        }
                    }
                }
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
            }

            if let editing = editingSmartInbox {
                SmartInboxEditor(
                    draft: editing,
                    isNew: smartInboxIsNew,
                    onSave: { inbox in
                        if smartInboxIsNew { store.addSmartInbox(inbox) } else { store.updateSmartInbox(inbox) }
                        editingSmartInbox = nil
                    },
                    onCancel: { editingSmartInbox = nil }
                )
            } else {
                Button {
                    editingSmartInbox = SmartInbox(name: "")
                    smartInboxIsNew = true
                } label: {
                    Label("New Smart Inbox", systemImage: "plus")
                }
                .buttonStyle(HoverButtonStyle())
            }

            Text("Smart inboxes are saved views of the Inbox, shown as subtabs at its top in this order; when they don't all fit, the rest go into a More menu, so move the ones you use most to the top. An article belongs to a smart inbox when it matches any of its filters; a filter matches when the article comes from one of its sources (or any, if none are chosen) and its title, summary or tag contains its keywords.")
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Sync between Macs

    private var syncSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Sync Between Devices")

            if let path = store.settings.syncFolderPath {
                VStack(alignment: .leading, spacing: 2) {
                    Text(path)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(path)
                    if let status = store.syncStatus {
                        if status.hasPrefix("Merged") || status.hasPrefix("No other") {
                            Text(status)
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        } else {
                            StatusNote(text: status, kind: .problem, size: 11)
                        }
                    }
                }
                ForEach(store.lostAndFoundCopies) { copy in
                    lostAndFoundRow(copy)
                }
                HStack(spacing: 10) {
                    Button {
                        Task { await store.syncNow() }
                    } label: {
                        Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                    }
                    Button {
                        chooseSyncFolder()
                    } label: {
                        Label("Change Folder…", systemImage: "folder")
                    }
                    Button {
                        store.deleteSyncDocument()
                        store.settings.syncFolderPath = nil
                        store.syncStatus = nil
                    } label: {
                        Label("Turn Off", systemImage: "xmark.circle")
                    }
                }
                .buttonStyle(HoverButtonStyle())

                SettingRow(
                    title: "Sync preferences too",
                    subtitle: "Smart inboxes, muted keywords and the other preferences follow the newest change from any Mac that has this on. The folder choice stays per-Mac.",
                    onTap: { store.settings.syncPreferences.toggle() }
                ) {
                    Toggle("", isOn: $store.settings.syncPreferences)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
            } else {
                Button {
                    chooseSyncFolder()
                } label: {
                    Label("Choose Sync Folder…", systemImage: "folder.badge.plus")
                }
                .buttonStyle(HoverButtonStyle())
            }

            Text("Pick a cloud-synced folder (e.g. inside Google Drive) and choose the same folder on every Mac. Feeds, read/cleared state, bookmarks and the never-show-again list merge automatically; each Mac writes only its own file, so there are no conflicts. Preferences stay per-Mac unless you turn on preference sync.")
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)

            PeerSyncSection()
        }
    }

    /// Google Drive parked an old copy of a sync file after an upload failed
    /// offline, and repeats "File not synced" at every start until the copy
    /// is gone (see AppStore.checkLostAndFound). Explain it where the user
    /// will look, and offer the reversible fix.
    private func lostAndFoundRow(_ copy: LostAndFoundCopy) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Google Drive kept an old copy of a Vestitel sync file from \(copy.date.formatted(date: .abbreviated, time: .omitted)) in its Lost & Found after an upload failed, and repeats its “File not synced” notice until that copy is gone. The live file has long replaced it, so it is safe to move to the Trash.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([copy.url])
                } label: {
                    Label("Show in Finder", systemImage: "folder")
                }
                Button {
                    store.trashLostAndFoundCopy(copy)
                } label: {
                    Label("Move to Trash", systemImage: "trash")
                }
            }
            .buttonStyle(HoverButtonStyle())
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
    }

    private func chooseSyncFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Use This Folder"
        panel.message = "Choose a synced folder, and pick the same one on every Mac."
        if store.settings.syncFolderPath == nil, let root = defaultCloudRoot {
            panel.directoryURL = root
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            store.settings.syncFolderPath = url.path
            Task { await store.syncNow() }
        }
    }

    /// Google Drive's mount if present (the panel's starting point).
    private var defaultCloudRoot: URL? {
        let cloudStorage = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/CloudStorage")
        guard let mounts = try? FileManager.default.contentsOfDirectory(
            at: cloudStorage, includingPropertiesForKeys: nil) else { return nil }
        return mounts.first { $0.lastPathComponent.hasPrefix("GoogleDrive-") }?
            .appendingPathComponent("My Drive")
    }

    // MARK: Import / export

    private var importExportSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Import & Export")

            HStack(spacing: 10) {
                Button {
                    exportSettings()
                } label: {
                    Label("Export Settings…", systemImage: "square.and.arrow.up")
                }
                Button {
                    importSettings()
                } label: {
                    Label("Import Settings…", systemImage: "square.and.arrow.down")
                }
            }
            .buttonStyle(HoverButtonStyle())

            if let importResult {
                Text(importResult)
                    .font(.system(size: 11.5))
                    .foregroundStyle(importResult.hasPrefix("Imported") || importResult.hasPrefix("Exported") ? .green : .red)
            }

            Text("Exports feeds and preferences as JSON. Importing merges feeds with your current list.")
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
        }
    }

    // MARK: Local sources

    private static let exampleEventJSON =
        #"{"source": "Ozonko", "title": "Kindle back in stock", "url": "https://example.com/kindle", "tag": "back in stock"}"#
    private static let exampleAddURL = LocalEvent.addURL(
        source: "Ozonko", title: "Kindle back in stock", url: "https://example.com/kindle"
    )?.absoluteString ?? ""

    private var localSourcesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Local Sources")

            Text("Other apps and scripts on this Mac can post things that happened. Each source name becomes a feed in the list above, and its events show up in the Inbox like articles.")
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 4) {
                Text("Drop a JSON file (one event, or an array) into:")
                    .font(.system(size: 12))
                Text(AppStore.eventsFolderURL.path)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Text(Self.exampleEventJSON)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button {
                    store.revealEventsFolder()
                } label: {
                    Label("Show in Finder", systemImage: "folder")
                }
                .buttonStyle(HoverButtonStyle())
                Button {
                    copyToClipboard(AppStore.eventsFolderURL.path)
                } label: {
                    Label("Copy Path", systemImage: "doc.on.doc")
                }
                .buttonStyle(HoverButtonStyle())
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Or open a URL (from any app, or `open` in a shell):")
                    .font(.system(size: 12))
                Text(Self.exampleAddURL)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button {
                copyToClipboard(Self.exampleAddURL)
            } label: {
                Label("Copy Example URL", systemImage: "link")
            }
            .buttonStyle(HoverButtonStyle())

            Text("Required: source, title. Optional: url, summary, image, published (ISO 8601 or Unix seconds), id (deduplication key; defaults to the url, then the title), tag (why it was posted, one or two words, shown as a chip and searchable by keyword rules) and symbol (an SF Symbol name drawn next to the tag). Processed files are deleted; files that don't parse are moved to Events/Rejected. Write files atomically (write elsewhere, then move) so they aren't read half-written.")
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func copyToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: About

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("About")
            HStack(spacing: 6) {
                Text("Vestitel")
                    .font(.system(size: 13, weight: .medium))
                Text(Self.appVersion)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            SettingRow(
                title: "Update automatically",
                subtitle: "Checks GitHub once a day and installs a signed newer version while the popover is closed.",
                onTap: { store.settings.autoUpdateEnabled.toggle() }
            ) {
                Toggle("", isOn: $store.settings.autoUpdateEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }

            SettingRow(
                title: "Check for updates",
                subtitle: store.updateStatus.isEmpty ? "Downloads from GitHub releases; only signed builds are installed." : store.updateStatus
            ) {
                if store.stagedUpdatePath != nil {
                    Button("Install Now") { store.installStagedUpdateIfIdle(force: true) }
                        .buttonStyle(HoverButtonStyle())
                } else {
                    Button("Check Now") { store.startUpdateCheck(manual: true) }
                        .buttonStyle(HoverButtonStyle())
                        .disabled(store.updaterTask != nil || !store.updaterAvailable)
                }
            }
        }
    }

    /// Reads the marketing version from Info.plist; shows the build number too
    /// when it differs (they are kept equal by the release process, so normally
    /// only the version appears).
    static var appVersion: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String
        let build = info["CFBundleVersion"] as? String
        switch (short, build) {
        case let (s?, b?) where s != b: return "\(s) (\(b))"
        case let (s?, _): return s
        case let (nil, b?): return b
        default: return "unknown"
        }
    }

    private func exportSettings() {
        guard let data = store.exportSettings() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "vestitel-settings.json"
        panel.title = "Export Vestitel Settings"
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try data.write(to: url)
                importResult = "Exported to \(url.lastPathComponent)."
            } catch {
                importResult = "Export failed: \(error.localizedDescription)"
            }
        }
    }

    private func importSettings() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.title = "Import Vestitel Settings"
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let data = try Data(contentsOf: url)
                if let error = store.importSettings(from: data) {
                    importResult = error
                } else {
                    importResult = "Imported settings from \(url.lastPathComponent)."
                }
            } catch {
                importResult = "Import failed: \(error.localizedDescription)"
            }
        }
    }
}

/// Title + explanatory subtitle on the left, control on the right.
/// Highlights on hover so every setting reads as interactive; the negative
/// padding keeps the highlight from shifting the layout. When `onTap` is set
/// (toggle rows), clicking anywhere on the row activates the control.
struct SettingRow<Control: View>: View {
    let title: String
    let subtitle: String
    var onTap: (() -> Void)? = nil
    @ViewBuilder let control: Control

    @State private var hovering = false

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13))
                if subtitle.hasPrefix("Couldn't") {
                    StatusNote(text: subtitle, kind: .problem)
                } else {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            control
        }
        .padding(7)
        .contentShape(Rectangle())
        .background(hovering ? Color.primary.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .padding(-7)
        .onHover { hovering = $0 }
        .onTapGesture { onTap?() }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

struct SmartInboxRow: View {
    @EnvironmentObject var store: AppStore
    let inbox: SmartInbox
    let isFirst: Bool
    let isLast: Bool
    let onEdit: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "tray.full")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(inbox.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Text(inbox.summary(feedTitles: { url in store.feeds.first { $0.url == url }?.title }))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
            }
            Spacer()
            RowActionButton(icon: "chevron.up", help: "Move up", visible: hovering, disabled: isFirst) {
                store.moveSmartInbox(inbox, by: -1)
            }
            RowActionButton(icon: "chevron.down", help: "Move down", visible: hovering, disabled: isLast) {
                store.moveSmartInbox(inbox, by: 1)
            }
            RowActionButton(icon: "pencil", help: "Edit smart inbox", visible: hovering) {
                onEdit()
            }
            RowActionButton(icon: "trash", tint: .red, help: "Delete smart inbox (articles are not affected)", visible: hovering) {
                store.removeSmartInbox(inbox)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .background(hovering ? Color.primary.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { onEdit() }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// Inline form for one smart inbox: a name and a list of OR-combined
/// filters. Keywords are typed comma-separated; sources are picked from
/// the feed list through a checkmark menu.
struct SmartInboxEditor: View {
    @EnvironmentObject var store: AppStore

    /// One filter row being edited (keywords stay free text until save).
    struct FilterDraft: Identifiable {
        let id: UUID
        var keywordText: String
        var matchAll: Bool
        var sourceURLs: [URL]

        init(_ filter: SmartInboxFilter) {
            id = filter.id
            keywordText = filter.keywords.joined(separator: ", ")
            matchAll = filter.matchAllKeywords
            sourceURLs = filter.sourceURLs
        }

        init() {
            id = UUID()
            keywordText = ""
            matchAll = false
            sourceURLs = []
        }

        var parsedKeywords: [String] {
            keywordText.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }

        var filter: SmartInboxFilter {
            SmartInboxFilter(id: id, keywords: parsedKeywords,
                             matchAllKeywords: matchAll, sourceURLs: sourceURLs)
        }
    }

    @State private var name: String
    @State private var filterDrafts: [FilterDraft]
    private let inboxID: UUID
    let isNew: Bool
    let onSave: (SmartInbox) -> Void
    let onCancel: () -> Void

    init(draft: SmartInbox, isNew: Bool, onSave: @escaping (SmartInbox) -> Void, onCancel: @escaping () -> Void) {
        _name = State(initialValue: draft.name)
        let drafts = draft.filters.map(FilterDraft.init)
        _filterDrafts = State(initialValue: drafts.isEmpty ? [FilterDraft()] : drafts)
        inboxID = draft.id
        self.isNew = isNew
        self.onSave = onSave
        self.onCancel = onCancel
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func sourcesLabel(_ draft: FilterDraft) -> String {
        if draft.sourceURLs.isEmpty { return "Any source" }
        let names = draft.sourceURLs.compactMap { url in store.feeds.first { $0.url == url }?.title }
        return names.isEmpty ? "\(draft.sourceURLs.count) sources" : names.joined(separator: ", ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(isNew ? "New smart inbox" : "Edit smart inbox")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)

            TextField("Name (e.g. Sports)", text: $name)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13))

            ForEach($filterDrafts) { $draft in
                if draft.id != filterDrafts.first?.id {
                    Text("or")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 4)
                }
                filterBox($draft)
            }

            HStack(spacing: 8) {
                Button(isNew ? "Add" : "Save") {
                    onSave(SmartInbox(
                        id: inboxID,
                        name: name.trimmingCharacters(in: .whitespaces),
                        filters: filterDrafts.map(\.filter).filter { !$0.isEmpty }
                    ))
                }
                .buttonStyle(HoverButtonStyle(prominent: true))
                .disabled(!canSave)
                .keyboardShortcut(.defaultAction)
                Button("Cancel", action: onCancel)
                    .buttonStyle(HoverButtonStyle())
                Spacer()
                Button {
                    filterDrafts.append(FilterDraft())
                } label: {
                    Label("Add Filter", systemImage: "plus")
                }
                .buttonStyle(HoverButtonStyle())
                .help("Add another filter; an article matches when any filter does")
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
    }

    private func filterBox(_ draft: Binding<FilterDraft>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Keywords, comma-separated (leave empty for all articles)",
                      text: draft.keywordText)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13))

            HStack(spacing: 10) {
                Picker("", selection: draft.matchAll) {
                    Text("Any keyword").tag(false)
                    Text("All keywords").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .disabled(draft.wrappedValue.parsedKeywords.count < 2)

                Menu {
                    Button {
                        draft.wrappedValue.sourceURLs = []
                    } label: {
                        if draft.wrappedValue.sourceURLs.isEmpty { Image(systemName: "checkmark") }
                        Text("Any source")
                    }
                    Divider()
                    ForEach(store.feeds) { feed in
                        Button {
                            if let i = draft.wrappedValue.sourceURLs.firstIndex(of: feed.url) {
                                draft.wrappedValue.sourceURLs.remove(at: i)
                            } else {
                                draft.wrappedValue.sourceURLs.append(feed.url)
                            }
                        } label: {
                            if draft.wrappedValue.sourceURLs.contains(feed.url) { Image(systemName: "checkmark") }
                            Text(feed.title)
                        }
                    }
                } label: {
                    Label(sourcesLabel(draft.wrappedValue), systemImage: "dot.radiowaves.up.forward")
                        .lineLimit(1)
                }
                .menuStyle(.borderlessButton)
                .fixedSize(horizontal: false, vertical: true)
                .help("Limit this filter to particular sources")

                Spacer(minLength: 0)

                if filterDrafts.count > 1 {
                    Button {
                        filterDrafts.removeAll { $0.id == draft.wrappedValue.id }
                    } label: {
                        Image(systemName: "trash")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Remove this filter")
                }
            }
        }
        .padding(8)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
    }
}

struct MutedSectionRow: View {
    @EnvironmentObject var store: AppStore
    let key: String
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "rectangle.3.group")
                .foregroundStyle(.secondary)
            Text(store.sectionName(key))
                .font(.system(size: 13))
                .lineLimit(1)
            Text(key)
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            RowActionButton(
                icon: "trash",
                tint: .red,
                help: "Stop ignoring this section (articles it caught return to the inbox)",
                visible: hovering
            ) {
                store.unmuteSection(key)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .background(hovering ? Color.primary.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

struct MutedKeywordRow: View {
    @EnvironmentObject var store: AppStore
    let keyword: String
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .foregroundStyle(.secondary)
            Text(keyword)
                .font(.system(size: 13))
                .lineLimit(1)
            Spacer()
            RowActionButton(
                icon: "trash",
                tint: .red,
                help: "Stop muting this keyword (articles it caught return to the inbox)",
                visible: hovering
            ) {
                store.removeMutedKeyword(keyword)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .background(hovering ? Color.primary.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

struct FeedRowView: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject private var favicons = FaviconStore.shared
    let feed: Feed
    @State private var hovering = false
    @State private var editing = false
    @State private var draftTitle = ""
    @FocusState private var titleFieldFocused: Bool

    var body: some View {
        HStack(spacing: 10) {
            colorMenu

            VStack(alignment: .leading, spacing: 2) {
                if editing {
                    TextField("Source name", text: $draftTitle)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))
                        .frame(maxWidth: 260)
                        .focused($titleFieldFocused)
                        .onSubmit(commitRename)
                        .onExitCommand { editing = false }  // Esc cancels
                } else {
                    HStack(spacing: 6) {
                        Text(feed.title)
                            .font(.system(size: 13, weight: .medium))
                            .lineLimit(1)
                            .onTapGesture(count: 2) { beginRename() }
                            .help("Double-click to rename")
                        if feed.isLocal {
                            Text("LOCAL")
                                .font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Color.accentColor.opacity(0.15), in: Capsule())
                                .foregroundStyle(Color.accentColor)
                                .help("Local source: another app on this Mac posts events here (see Local Sources below)")
                        }
                    }
                }
                Text(feed.url.absoluteString)
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                if let error = feed.lastError {
                    StatusNote(text: error, kind: .problem, size: 11)
                        .lineLimit(2)
                }
            }
            Spacer()
            if feed.isLocal {
                // nothing to fetch: events are pushed in by the producer
            } else if store.refreshingFeedIDs.contains(feed.id) {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 26, height: 26)
            } else {
                // always offered on a failing feed, so retry is discoverable
                RowActionButton(
                    icon: "arrow.clockwise",
                    help: "Fetch this feed now",
                    visible: (hovering || feed.lastError != nil) && !editing
                ) {
                    Task { await store.refreshFeed(feed) }
                }
            }
            if editing {
                RowActionButton(icon: "checkmark", tint: .green, help: "Save name") {
                    commitRename()
                }
            } else {
                RowActionButton(
                    icon: "pencil",
                    help: "Rename source",
                    visible: hovering
                ) {
                    beginRename()
                }
            }
            RowActionButton(
                icon: "trash",
                tint: .red,
                help: "Remove feed (keeps read/cleared history)",
                visible: hovering && !editing
            ) {
                store.removeFeed(feed)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .background(hovering ? Color.primary.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }

    /// Colour swatch; clicking opens the palette. "Automatic" restores the
    /// URL-derived colour.
    private var colorMenu: some View {
        Menu {
            Button {
                store.setFeedColor(feed, to: nil)
            } label: {
                Image(nsImage: SourcePalette.swatchImage(at: SourcePalette.autoIndex(forURL: feed.url)))
                Text(feed.colorIndex == nil ? "Automatic ✓" : "Automatic")
            }
            Divider()
            ForEach(0..<SourcePalette.count, id: \.self) { i in
                Button {
                    store.setFeedColor(feed, to: i)
                } label: {
                    Image(nsImage: SourcePalette.swatchImage(at: i))
                    Text(feed.colorIndex == i ? "\(SourcePalette.entries[i].name) ✓" : SourcePalette.entries[i].name)
                }
            }
        } label: {
            // favicon when the site has one; coloured swatch otherwise.
            // (Menu labels only render NSImages, at intrinsic size, so the
            // favicon must be pre-resized, not framed.)
            if let host = feed.faviconHost, let icon = favicons.menuIcon(for: host) {
                Image(nsImage: icon)
            } else {
                Image(nsImage: SourcePalette.swatchImage(at: store.resolvedColorIndex(feed)))
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Source colour (used when the site has no icon)")
        .onAppear {
            if let host = feed.faviconHost {
                FaviconStore.shared.load(host: host)
            }
        }
    }

    private func beginRename() {
        draftTitle = feed.title
        editing = true
        titleFieldFocused = true
    }

    private func commitRename() {
        store.renameFeed(feed, to: draftTitle)
        editing = false
    }
}
