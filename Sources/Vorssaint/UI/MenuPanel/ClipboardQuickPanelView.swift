// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import SwiftUI
import UniformTypeIdentifiers

struct ClipboardQuickPanelView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var history = ClipboardHistoryService.shared
    @AppStorage(DefaultsKey.clipboardHistoryShowSourceAppIcons) private var showSourceAppIcons = false
    @FocusState private var searchFocused: Bool
    @State private var previewSelection = QuickPreviewSelection()
    @State private var previewIsEditing = false
    @State private var clearingIDs: [UUID: Date]?
    /// The shelf's search starts as a magnifier. Typing opens it too: the
    /// field keeps the keyboard while it is folded away.
    @State private var searchExpanded = false

    private var text: ClipboardFeatureStrings {
        FeatureStrings.clipboard(l10n.language)
    }

    private var filtered: [ClipboardHistoryEntry] {
        history.filteredQuickEntries
    }

    private var canReorderEntries: Bool {
        history.quickQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var searchTokens: [String] {
        ClipboardHistorySearch.searchTokens(for: history.quickQuery)
    }

    private var layout: ClipboardHistoryLayout {
        history.quickLayout
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            if layout == .list {
                GlassDivider()
                    .padding(.horizontal, 20)
            }
            HStack(spacing: 0) {
                content
                if history.quickPreviewPresented, layout == .list {
                    GlassDivider(vertical: true)
                    QuickPreviewPane(text: text,
                                     selection: previewSelection,
                                     isEditing: $previewIsEditing)
                        .frame(width: 280)
                        .transition(.opacity)
                }
            }
            // Only a multi-select pick needs a bar at the bottom; otherwise
            // the list simply fades out at the window's edge.
            if layout == .list, history.quickBatchCount > 0 {
                GlassDivider()
                batchBar
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { HUDBackdrop(cornerRadius: cornerRadius, contrast: .high) }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .ignoresSafeArea(.container, edges: .top)
        .onAppear {
            previewSelection.select(history.selectedQuickEntryID)
            DispatchQueue.main.async { searchFocused = true }
        }
        .onDisappear {
            previewSelection.select(nil)
            previewIsEditing = false
        }
        .onChange(of: history.quickSelectionID) { _, _ in
            previewSelection.select(history.selectedQuickEntryID)
        }
        .onChange(of: history.quickQuery) { _, _ in
            previewSelection.select(history.selectedQuickEntryID)
        }
        .onChange(of: history.quickWindowPresentationID) { _, _ in
            previewSelection.select(history.selectedQuickEntryID)
            searchExpanded = false
        }
    }

    private static let windowCornerRadius: CGFloat = 26
    private static let shelfCornerRadius: CGFloat = 24

    private var cornerRadius: CGFloat {
        layout == .cards ? Self.shelfCornerRadius : Self.windowCornerRadius
    }

    @ViewBuilder
    private var toolbar: some View {
        if layout == .cards { shelfToolbar } else { listToolbar }
    }

    /// The shelf keeps one slim row above the cards: the search in the
    /// middle, the window's own controls behind a menu on the right.
    private var shelfToolbar: some View {
        // The search sits in the exact middle whatever the menu at the right
        // measures.
        ZStack {
            HStack(spacing: 4) {
                shelfSearch
            }
            .fixedSize()
            HStack {
                Spacer(minLength: 0)
                shelfMenu
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .modifier(ClipboardClearRecentConfirmation(entryIDs: $clearingIDs))
    }

    /// The window's own controls wait behind one menu at the right.
    private var shelfMenu: some View {
        Menu {
            Toggle(text.previewLabel, isOn: Binding(get: { history.quickPreviewPresented },
                                                    set: { history.setQuickPreviewPresented($0) }))
            Divider()  // glass-fill: a menu separator, drawn by the menu
            Button(text.clearRecent, role: .destructive) {
                clearingIDs = history.recentEntriesSnapshot
            }
            .disabled(history.recentEntries.isEmpty)
            Divider()  // glass-fill: a menu separator, drawn by the menu
            Button(l10n.s.menuSettings) { history.openClipboardSettings() }
            Button(l10n.s.menuClose) { history.hideHistoryWindow() }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 28, height: 26)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .foregroundStyle(.secondary)
        .help(l10n.s.menuSettings)
    }

    private var searchIsOpen: Bool {
        searchExpanded || !history.quickQuery.isEmpty
    }

    private var shelfSearch: some View {
        HStack(spacing: 4) {
            Button {
                searchExpanded = true
                searchFocused = true
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12.5, weight: .semibold))
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(searchIsOpen ? .secondary : .primary)
            .help(text.search)
            .accessibilityLabel(text.search)
            TextField(text.search, text: $history.quickQuery)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($searchFocused)
                .frame(width: searchIsOpen ? 190 : 0)
                .opacity(searchIsOpen ? 1 : 0)
                .accessibilityHidden(!searchIsOpen)
            if searchIsOpen {
                Button {
                    history.quickQuery = ""
                    searchExpanded = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help(l10n.s.menuClose)
                .padding(.trailing, 5)
            }
        }
        .frame(height: 28)
        .background(Capsule(style: .continuous).glassFill(searchIsOpen ? .hover : .clear))
        .animation(.easeOut(duration: 0.15), value: searchIsOpen)
    }

    /// Spotlight's header: the clipboard symbol, a large bare search field,
    /// then the sidebar toggle and a … menu. Esc or a click outside closes.
    private var listToolbar: some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.on.doc")
                .font(.system(size: 20))
                .foregroundStyle(.secondary)
                .frame(width: 26)
                .accessibilityHidden(true)
            TextField(text.search, text: $history.quickQuery)
                .textFieldStyle(.plain)
                .font(.system(size: 22))
                .focused($searchFocused)
            Button {
                history.toggleQuickPreview()
            } label: {
                Image(systemName: "sidebar.right")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.secondary)
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(PanelHoverButtonStyle(cornerRadius: 15))
            .disabled(history.selectedQuickEntry == nil && !history.quickPreviewPresented)
            .help(text.previewLabel)
            .accessibilityLabel(text.previewLabel)
            Menu {
                Button(text.clearRecent, role: .destructive) {
                    clearingIDs = history.recentEntriesSnapshot
                }
                .disabled(history.recentEntries.isEmpty)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 30)
            }
            // A borderless menu draws its own darker glyph with no hover; as a
            // button it matches the sidebar toggle beside it.
            .menuStyle(.button)
            .buttonStyle(PanelHoverButtonStyle(cornerRadius: 15))
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.leading, 20)
        .padding(.trailing, 14)
        .frame(height: 60)
        .modifier(ClipboardClearRecentConfirmation(entryIDs: $clearingIDs))
    }

    @ViewBuilder
    private var content: some View {
        if filtered.isEmpty {
            emptyState(history.entries.isEmpty ? text.empty : text.noResults)
        } else {
            ScrollViewReader { proxy in
                // A plain stack for an ordinary history: with every entry
                // already laid out, scrolling is the clip view moving and
                // nothing else, which is what makes it smooth. Only a very
                // large history goes lazy, where building every entry (and
                // decoding every thumbnail) on open would cost more than the
                // placement work a lazy stack does per tick.
                Group {
                    if layout == .list {
                        ScrollView {
                            Group {
                                if filtered.count <= Self.eagerRowLimit {
                                    VStack(alignment: .leading, spacing: 0) { topAnchor; sections }
                                } else {
                                    LazyVStack(alignment: .leading, spacing: 0) { topAnchor; sections }
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.bottom, Self.bottomFadeHeight)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .mask {
                            VStack(spacing: 0) {
                                Rectangle()
                                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                                    .frame(height: Self.bottomFadeHeight)
                            }
                        }
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            Group {
                                if filtered.count <= Self.eagerRowLimit {
                                    HStack(spacing: Self.cardSpacing) { topAnchor; sections }
                                } else {
                                    LazyHStack(spacing: Self.cardSpacing) { topAnchor; sections }
                                }
                            }
                            .padding(.trailing, Self.listInset)
                            .padding(.vertical, 10)
                            .frame(maxHeight: .infinity)
                            // A copy made while the shelf is open slides in at
                            // the front and pushes the others along.
                            .animation(.spring(response: 0.35, dampingFraction: 0.86),
                                       value: filtered.map(\.id))
                        }
                    }
                }
                .background(ScrollBounceDisabler(turnsVerticalWheel: layout == .cards))
                .onChange(of: history.quickSelectionID) { _, _ in
                    scrollSelectedEntry(with: proxy)
                }
                .onChange(of: history.quickSelectionIsVisible) { _, _ in
                    scrollSelectedEntry(with: proxy)
                }
                .onChange(of: history.quickQuery) { _, _ in
                    scrollSelectedEntry(with: proxy)
                }
                // The preview takes its width out of the strip, so a card
                // near the trailing edge would slide out of view under it.
                // The next pass has the strip at its new width.
                .onChange(of: history.quickPreviewPresented) { _, _ in
                    guard layout == .cards else { return }
                    DispatchQueue.main.async { scrollSelectedEntry(with: proxy) }
                }
                // The window is only hidden between uses, so without this it
                // reopens wherever it was scrolled, while the selection and
                // ⌘1 to ⌘9 already start from the first entries.
                .onChange(of: history.quickWindowPresentationID) { _, _ in
                    proxy.scrollTo(Self.topAnchorID, anchor: layout == .list ? .top : .leading)
                }
            }
        }
    }

    /// Emits the headers, rows and cards straight into the enclosing lazy
    /// stack. If wrapped, the whole section becomes one lazy unit and builds
    /// every entry.
    private static let eagerRowLimit = 300

    private static let listVerticalInset: CGFloat = 6
    private static let bottomFadeHeight: CGFloat = 16
    private static let listInset: CGFloat = 20
    private static let cardSpacing: CGFloat = 18

    /// The list's top inset, above the first section's header that
    /// scrolling to the first row would leave cut off, or the strip's
    /// leading inset. Scrolling it into place lands exactly where a first
    /// open starts.
    private static let topAnchorID = "clipboard-list-top"

    private var topAnchor: some View {
        Color.clear
            .frame(width: layout == .list ? nil : Self.listInset - Self.cardSpacing,
                   height: layout == .list ? Self.listVerticalInset : 1)
            .id(Self.topAnchorID)
    }

    /// Pinned entries first, then a rule, then the recent ones; the list
    /// heads each group with its name. A search lists its matches by
    /// relevance with no rule.
    @ViewBuilder
    private var sections: some View {
        let context = renderContext
        if history.quickQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let pinned = history.pinnedEntries
            let recent = history.recentEntries
            if layout == .list {
                rows(title: nil, entries: pinned, context: context)
                rows(title: nil, entries: recent, context: context)
            } else {
                cards(pinned, context: context)
                if !pinned.isEmpty, !recent.isEmpty {
                    GlassDivider(vertical: true).frame(height: QuickEntryView.cardSize.height - 24)
                }
                cards(recent, context: context)
            }
        } else if layout == .list {
            rows(title: nil, entries: context.filtered, context: context)
        } else {
            cards(context.filtered, context: context)
        }
    }

    /// What every entry of one render shares, worked out once rather than
    /// once per entry: on a long history the per-entry lookups, each a walk
    /// through the whole history, made every click wait.
    private struct RenderContext {
        let filtered: [ClipboardHistoryEntry]
        let selectedID: UUID?
        let previewID: UUID?
        let shortcutIndexes: [UUID: Int]
        let tokens: [String]
    }

    private var renderContext: RenderContext {
        let filtered = self.filtered
        let selected = history.selectedQuickEntryID
        let showsShortcuts = layout == .list || history.quickCommandHeld
        return RenderContext(
            filtered: filtered,
            selectedID: history.quickSelectionIsVisible ? selected : nil,
            previewID: layout == .cards && history.quickPreviewPresented ? selected : nil,
            shortcutIndexes: showsShortcuts
                ? Dictionary(uniqueKeysWithValues: filtered.prefix(9).enumerated().map { ($1.id, $0) }) : [:],
            tokens: searchTokens)
    }

    @ViewBuilder
    private func rows(title: String?, entries: [ClipboardHistoryEntry],
                      followsSection: Bool = false, context: RenderContext) -> some View {
        if !entries.isEmpty {
            if let title {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.top, followsSection ? 10 : 4)
                    .padding(.bottom, 4)
            }
            ForEach(entries) { entry in
                entryView(entry, context: context)
            }
        }
    }

    private func cards(_ entries: [ClipboardHistoryEntry], context: RenderContext) -> some View {
        ForEach(entries) { entry in
            entryView(entry, context: context)
                .transition(.asymmetric(insertion: .move(edge: .leading).combined(with: .opacity),
                                        removal: .opacity))
        }
    }

    private func entryView(_ entry: ClipboardHistoryEntry, context: RenderContext) -> some View {
        QuickEntryView(layout: layout,
                       showSourceAppIcons: showSourceAppIcons,
                       entry: entry,
                       tokens: context.tokens,
                       shortcutIndex: context.shortcutIndexes[entry.id],
                       isSelected: context.selectedID == entry.id,
                       showsPreview: context.previewID == entry.id,
                       isBatchSelected: history.isQuickBatchSelected(entry),
                       canReorderEntries: canReorderEntries,
                       previewIsEditing: previewIsEditing,
                       presentationID: history.quickWindowPresentationID,
                       language: l10n.language,
                       previewSelection: previewSelection)
            .equatable()
            .id(entry.id)
    }

    private func emptyState(_ message: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "doc.on.clipboard")
                .font(.system(size: 27, weight: .light))
                .foregroundStyle(.tertiary)
            Text(message)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }


    private var batchBar: some View {
        HStack(spacing: 8) {
            Button(String(format: text.pasteSelectedFormat, history.quickBatchCount)) {
                history.copySelectedQuickEntry()
            }
            .buttonStyle(.borderedProminent)
            Button(String(format: text.copySelectedFormat, history.quickBatchCount)) {
                history.copySelectedQuickEntryOnly()
            }
            Button(String(format: text.deleteSelectedFormat, history.quickBatchCount), role: .destructive) {
                history.removeSelectedQuickEntries()
            }
            Button(text.clearSelection) {
                history.clearQuickBatchSelection()
            }
            Spacer()
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func scrollSelectedEntry(with proxy: ScrollViewProxy) {
        guard history.quickSelectionIsVisible, let id = history.selectedQuickEntryID else { return }
        // No anchor and no animation: the list moves only when the selected
        // row is off screen, and then straight to it, so every arrow press
        // costs the same and the rows never redraw mid-slide.
        proxy.scrollTo(id)
    }
}

/// The sidebar alone observes hover selection. Changing its entry never
/// invalidates the enclosing list.
private final class QuickPreviewSelection: ObservableObject {
    @Published private(set) var entryID: UUID?

    func select(_ id: UUID?) {
        guard entryID != id else { return }
        entryID = id
    }
}

private struct QuickPreviewPane: View {
    let text: ClipboardFeatureStrings
    @ObservedObject var selection: QuickPreviewSelection
    @Binding var isEditing: Bool
    @ObservedObject private var history = ClipboardHistoryService.shared

    var body: some View {
        ClipboardEntryPreviewSidebar(text: text,
                                     entry: ClipboardHistorySelection.previewEntry(
                                        preferredID: selection.entryID,
                                        visibleEntries: history.filteredQuickEntries,
                                        selectedEntry: history.selectedQuickEntry),
                                     isEditing: $isEditing)
    }
}

/// One entry, as a row of the list or a card of the shelf. Keep hover within
/// it so moving the pointer does not rebuild the others. Value inputs let
/// SwiftUI skip entries unaffected by selection or history changes.
private struct QuickEntryView: View, Equatable {
    static let cardSize = CGSize(width: 236, height: 236)
    private static let cardCornerRadius: CGFloat = 13
    private static let cardHeaderHeight: CGFloat = 48
    let layout: ClipboardHistoryLayout
    let showSourceAppIcons: Bool
    let entry: ClipboardHistoryEntry
    let tokens: [String]
    let shortcutIndex: Int?
    let isSelected: Bool
    /// The shelf's Quick Look: the chosen card opens a large preview over itself.
    let showsPreview: Bool
    let isBatchSelected: Bool
    let canReorderEntries: Bool
    let previewIsEditing: Bool
    let presentationID: UUID
    let language: AppLanguage
    let previewSelection: QuickPreviewSelection
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false
    @State private var previewIsEditingHere = false
    /// The pane follows a row only once the pointer has rested on it: while
    /// rows stream under a still pointer during a scroll, every one of them
    /// would otherwise redraw the pane, and a long entry costs a frame or two
    /// each time.
    @State private var previewFollowTask: Task<Void, Never>?
    private static let previewFollowDelay: Duration = .milliseconds(120)

    private var history: ClipboardHistoryService { .shared }
    private var l10n: L10n { .shared }
    private var text: ClipboardFeatureStrings { FeatureStrings.clipboard(language) }

    private var isRow: Bool { layout == .list }

    // Preview selection is a channel to the sidebar, not part of this row's
    // appearance, so it stays out of the comparison.
    static func == (lhs: QuickEntryView, rhs: QuickEntryView) -> Bool {
        lhs.layout == rhs.layout
            && lhs.showSourceAppIcons == rhs.showSourceAppIcons
            && lhs.entry == rhs.entry
            && lhs.tokens == rhs.tokens
            && lhs.shortcutIndex == rhs.shortcutIndex
            && lhs.isSelected == rhs.isSelected
            && lhs.showsPreview == rhs.showsPreview
            && lhs.isBatchSelected == rhs.isBatchSelected
            && lhs.canReorderEntries == rhs.canReorderEntries
            && lhs.previewIsEditing == rhs.previewIsEditing
            && lhs.presentationID == rhs.presentationID
            && lhs.language == rhs.language
    }

    var body: some View {
        Group {
            if isRow { row } else { card }
        }
        .contentShape(Rectangle())
        .contextMenu { entryActions(entry) }
        .onHover { hovering in
            // A row arriving under a pointer that has not moved since the
            // arrow keys took over is not a hover.
            if hovering, NSEvent.mouseLocation == history.keyboardSelectionPointer { return }
            withAnimation(.easeOut(duration: 0.1)) {
                isHovered = hovering
            }
            previewFollowTask?.cancel()
            guard hovering, !previewIsEditing else { return }
            let id = entry.id
            previewFollowTask = Task { @MainActor in
                try? await Task.sleep(for: Self.previewFollowDelay)
                guard !Task.isCancelled else { return }
                previewSelection.select(id)
            }
        }
        .onChange(of: previewIsEditing) { _, editing in
            if editing { previewFollowTask?.cancel() }
        }
        .onChange(of: presentationID) { _, _ in
            isHovered = false
            previewFollowTask?.cancel()
        }
        .onDisappear {
            isHovered = false
            previewFollowTask?.cancel()
        }
        .popover(isPresented: Binding(get: { showsPreview },
                                      set: { if !$0, showsPreview { history.setQuickPreviewPresented(false) } }),
                 arrowEdge: .top) {
            ClipboardEntryPreviewSidebar(text: text, entry: entry, isEditing: $previewIsEditingHere,
                                         onClose: { history.setQuickPreviewPresented(false) })
                .frame(width: 520, height: 420)
        }
        .onTapGesture { activate(entry) }
    }

    /// Spotlight's row: what was copied with the app's badge, a title and a
    /// quiet subtitle, and a round copy button that is always there, so hover
    /// never moves anything. A click on the row pastes; the button only copies.
    /// The keyboard's pick is filled with the accent.
    private var row: some View {
        HStack(alignment: .center, spacing: 12) {
            Button {
                history.toggleQuickBatchSelection(entry)
            } label: {
                rowIcon
            }
            .buttonStyle(.plain)
            .help(isBatchSelected ? text.unselectMultiple : (sourceApp?.name ?? text.selectMultiple))
            VStack(alignment: .leading, spacing: 2) {
                if let note = entry.note {
                    SearchHighlightText.text(note, tokens: tokens, fontSize: 12)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                rowTitle
                rowSubtitle
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                history.copyOnlyQuickEntry(entry)
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isSelected ? Color.white : Color.secondary)
                    .frame(width: 28, height: 28)
                    .background(Circle().glassFill(isSelected ? GlassFill(light: 0.25, dark: 0.25, lifts: true)
                                                   : .hover))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(text.copy)
            .accessibilityLabel(text.copy)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .glassFill(listRowFill)
        )
    }

    private var listRowFill: GlassFill {
        if isSelected { return .color(.accentColor) }
        if isBatchSelected { return .accent(isHovered ? 0.17 : 0.13) }
        return isHovered ? .hover : .clear
    }

    /// A text document for text, a file's own icon, or a picture's thumbnail,
    /// with the source app's icon as a badge in the corner.
    private var rowIcon: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if isBatchSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(isSelected ? Color.white : Color.accentColor)
                } else if let picture = rowPicture {
                    ClipboardThumbnailImage(source: picture.source, aspectRatio: picture.aspectRatio,
                                            contentMode: .fill)
                        .frame(width: 32, height: 32)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                } else {
                    Image(nsImage: fileIcon(for: entry) ?? Self.textDocumentIcon)
                        .resizable()
                        .frame(width: 32, height: 32)
                }
            }
            .frame(width: 36, height: 36)
            if !isBatchSelected, showSourceAppIcons, let app = sourceApp {
                Image(nsImage: app.icon)
                    .resizable()
                    .frame(width: 16, height: 16)
                    .offset(x: 2, y: 2)
            }
        }
        .frame(width: 36, height: 36)
    }

    private static let textDocumentIcon = NSWorkspace.shared.icon(for: .plainText)

    private var rowPicture: (source: ClipboardImageStore.ThumbnailSource, aspectRatio: CGFloat?)? {
        if entry.kind == .image, let name = entry.imageFile {
            return (.stored(name: name), entry.imageAspectRatio)
        }
        if entry.kind == .files, entry.filePaths.count == 1, let path = entry.filePaths.first,
           ClipboardImageStore.isImageFile(atPath: path) {
            return (.file(path: path), ClipboardImageStore.imageAspectRatio(atPath: path))
        }
        return nil
    }

    private var rowTitle: some View {
        let title: String
        var titleTokens = tokens
        switch entry.kind {
        case .text: title = entry.preview
        case .image: title = text.imageEntryLabel
        case .files:
            title = fileTitle(entry)
            // A count of several files is no text the search reads.
            if entry.filePaths.count > 1 { titleTokens = [] }
        }
        return HStack(spacing: 6) {
            if let color = entry.color {
                ColorSwatch(color: color, size: 13)
            }
            SearchHighlightText.text(title, tokens: titleTokens, fontSize: 14)
                .font(.system(size: 14))
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .lineLimit(1)
                .truncationMode(entry.kind == .text ? .tail : .middle)
        }
        .help(entry.kind == .files ? entry.filePaths.joined(separator: "\n") : "")
    }

    /// What it is (a picture's size, the files, or the app it came from),
    /// when it was copied, and its ⌘ shortcut.
    private var rowSubtitle: some View {
        HStack(spacing: 0) {
            if entry.isPinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 9, weight: .semibold))
                    .padding(.trailing, 4)
            }
            if let detail = rowDetail {
                Text(detail + " · ")
            }
            Text(entry.copiedAt, style: .time)
            if let shortcutIndex {
                Text("  ⌘\(shortcutIndex + 1)")
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(isSelected ? Color.white.opacity(0.75) : Color.secondary)
        .lineLimit(1)
    }

    private var rowDetail: String? {
        switch entry.kind {
        case .image:
            return entry.imageDimensionsLabel.isEmpty ? sourceApp?.name : entry.imageDimensionsLabel
        case .files:
            if let path = entry.filePaths.first, entry.filePaths.count == 1,
               let dimensions = ClipboardImageStore.imageDimensionsLabel(atPath: path) {
                return "\(text.imageEntryLabel) · \(dimensions)"
            }
            return entry.filePaths.count > 1 ? entry.preview : sourceApp?.name
        case .text:
            return sourceApp?.name
        }
    }

    /// A card: a header in the source app's color naming the kind and the
    /// time, the content on a plain body, and one line of detail under it.
    private var card: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cardCornerRadius, style: .continuous)
        let marked = isBatchSelected || isSelected
        return VStack(spacing: 0) {
            cardHeader
            // A fixed box: however much the content asks for, the header and
            // the footer keep their places.
            contentWithNote { cardBody }
                .frame(width: Self.cardSize.width, height: bodyHeight, alignment: .topLeading)
                .clipped()
            cardFooter
        }
        .frame(width: Self.cardSize.width, height: Self.cardSize.height)
        .background(Color(nsColor: .textBackgroundColor))
        .overlay {
            if marked {
                Color.accentColor.opacity(isBatchSelected ? 0.10 : 0.06).allowsHitTesting(false)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)) // glass-fill: on the card, not the glass
        .shadow(color: .black.opacity(isHovered ? 0.22 : 0.12), radius: isHovered ? 8 : 4,
                y: isHovered ? 3 : 1.5)
        .overlay {
            if marked {
                RoundedRectangle(cornerRadius: Self.cardCornerRadius + 4, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .padding(-5)
                    .allowsHitTesting(false)
            }
        }
    }

    private var selectionButton: some View {
        Button {
            history.toggleQuickBatchSelection(entry)
        } label: {
            leadingMarker(entry: entry, isBatchSelected: isBatchSelected)
        }
        .buttonStyle(.plain)
        .help(isBatchSelected ? text.unselectMultiple : text.selectMultiple)
    }

    private var cardHeader: some View {
        HStack(alignment: .center, spacing: 7) {
            VStack(alignment: .leading, spacing: 1) {
                Text(cardKindTitle)
                    .font(.system(size: 13.5, weight: .bold))
                Text(Self.relativeTime(of: entry.copiedAt, language: language))
                    .font(.system(size: 10.5, weight: .medium))
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            if isHovered {
                cardHoverActions
                    .padding(.trailing, 5)
            } else {
                cardHeaderIcon
            }
        }
        .foregroundStyle(.white)
        .padding(.leading, 11)
        .padding(.trailing, 2)
        .frame(height: Self.cardHeaderHeight)
        .background(headerColor)
    }

    /// The source app's icon in the corner, or a file's own icon, or the
    /// kind's symbol when the app is unknown.
    @ViewBuilder
    private var cardHeaderIcon: some View {
        if showsFileIcon, let icon = fileIcon(for: entry) {
            Image(nsImage: icon).resizable().frame(width: 44, height: 44)
        } else if let app = sourceApp {
            Image(nsImage: app.icon).resizable().frame(width: 44, height: 44)
                .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
        } else {
            Image(systemName: entry.linkURL != nil ? "link" : kindSymbol(entry.kind))
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 44, height: 44)
        }
    }

    private var cardHoverActions: some View {
        HStack(spacing: 4) {
            headerAction("doc.on.doc", help: text.copy) { history.copyOnlyQuickEntry(entry) }
            Menu {
                entryActions(entry)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 11, weight: .bold))
                    .frame(width: 24, height: 24)
                    .background(Color.white.opacity(0.24), in: RoundedRectangle(cornerRadius: 6, style: .continuous)) // glass-fill: on the card, not the glass
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }

    private func headerAction(_ symbol: String, help: String,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .bold))
                .frame(width: 24, height: 24)
                .background(Color.white.opacity(0.24), in: RoundedRectangle(cornerRadius: 6, style: .continuous)) // glass-fill: on the card, not the glass
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    private var cardKindTitle: String {
        ClipboardCardAppearance.kindTitle(for: entry, language: language)
    }

    private static var relativeFormatters: [AppLanguage: RelativeDateTimeFormatter] = [:]

    /// "2 minutes ago" in the app's language. The window re-renders each card
    /// on every opening, which is as fresh as a glance at the shelf needs.
    private static func relativeTime(of date: Date, language: AppLanguage) -> String {
        let formatter = relativeFormatters[language] ?? {
            let made = RelativeDateTimeFormatter()
            made.locale = Locale(identifier: language.rawValue)
            made.unitsStyle = .full
            relativeFormatters[language] = made
            return made
        }()
        return formatter.localizedString(for: min(date, Date()), relativeTo: Date())
    }

    private var headerColor: Color {
        ClipboardCardAppearance.headerColor(for: entry)
    }

    @ViewBuilder
    private var cardBody: some View {
        if let color = entry.color {
            ZStack {
                Color(.sRGB, red: color.red, green: color.green, blue: color.blue, opacity: color.alpha)
                SearchHighlightText.text(entry.preview, tokens: tokens, fontSize: 12)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .lineLimit(2)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.regularMaterial, in: Capsule(style: .continuous))
            }
        } else if let url = entry.linkURL {
            LinkCardBody(url: url, tint: headerColor, tokens: tokens)
        } else {
            switch entry.kind {
            case .text:
                textCardBody
            case .image:
                if let name = entry.imageFile {
                    ClipboardThumbnailImage(source: .stored(name: name),
                                            aspectRatio: entry.imageAspectRatio)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(10)
                        .help("\(text.imageEntryLabel) · \(entry.imageDimensionsLabel)")
                }
            case .files:
                if entry.filePaths.count == 1, let path = entry.filePaths.first,
                   ClipboardImageStore.isImageFile(atPath: path) {
                    ClipboardThumbnailImage(source: .file(path: path),
                                            aspectRatio: ClipboardImageStore.imageAspectRatio(atPath: path))
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(10)
                        .help(path)
                } else {
                    entryBody(entry)
                        .padding(11)
                }
            }
        }
    }

    /// A short first line over more text reads as a title, like a note's
    /// heading above its body.
    @ViewBuilder
    private var textCardBody: some View {
        let parts = entry.cardPreview.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        VStack(alignment: .leading, spacing: 4) {
            if parts.count == 2, parts[0].count <= 60,
               !parts[0].trimmingCharacters(in: .whitespaces).isEmpty,
               !parts[1].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                SearchHighlightText.text(String(parts[0]), tokens: tokens, fontSize: 13.5)
                    .font(.system(size: 13.5, weight: .bold))
                    .lineLimit(2)
                SearchHighlightText.text(String(parts[1]).trimmingCharacters(in: .newlines),
                                         tokens: tokens, fontSize: 11.5)
                    .font(.system(size: 11.5))
                    .lineLimit(8)
            } else {
                SearchHighlightText.text(entry.cardPreview, tokens: tokens, fontSize: 12)
                    .font(.system(size: 12))
                    .lineLimit(10)
            }
        }
        .truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(11)
    }

    private var sourceApp: (name: String, icon: NSImage)? {
        ClipboardCardAppearance.sourceApp(for: entry)
    }

    /// A copied file keeps its own icon over the app's: that app is nearly
    /// always the file manager, and the card's one line of name tells files
    /// apart no better. A single picture shows itself in the card instead.
    private var showsFileIcon: Bool {
        guard entry.kind == .files else { return false }
        if entry.filePaths.count == 1, let path = entry.filePaths.first,
           ClipboardImageStore.isImageFile(atPath: path) { return false }
        return fileIcon(for: entry) != nil
    }

    /// What the content measures, centered between the pin and the paste
    /// shortcut.
    private var cardFooter: some View {
        ZStack {
            Text(cardDetail)
                .multilineTextAlignment(.center)
                .lineLimit(entry.kind == .files ? 2 : 1)
                .truncationMode(entry.kind == .files ? .head : .middle)
                .padding(.horizontal, 34)
            HStack(spacing: 6) {
                if entry.isPinned {
                    Image(systemName: "pin.fill")
                        .foregroundStyle(Color.accentColor)
                }
                Spacer(minLength: 4)
                if let shortcutIndex {
                    Text("⌘\(shortcutIndex + 1)")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule(style: .continuous).fill(Color.accentColor))
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.12), value: shortcutIndex)
        }
        .font(.system(size: 10.5))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .frame(height: cardFooterHeight)
    }

    /// Two lines for a file's folder, one for anything else.
    private var cardFooterHeight: CGFloat { entry.kind == .files ? 34 : 26 }

    private var bodyHeight: CGFloat { Self.cardSize.height - Self.cardHeaderHeight - cardFooterHeight }

    private var cardDetail: String {
        switch entry.kind {
        case .text:
            return entry.color != nil ? "" : String(format: text.cardCharacterCountFormat, entry.characterCount)
        case .image:
            return entry.imageDimensionsLabel
        case .files:
            // Where the file lives; the name is in the body.
            guard let path = entry.filePaths.first else { return "" }
            let folder = ((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
            return entry.filePaths.count == 1 ? folder
                : String(format: text.fileCountFormat, entry.filePaths.count)
        }
    }

    /// A row puts a picture beside its label, a card above it.
    private var pictureStack: AnyLayout {
        isRow ? AnyLayout(HStackLayout(alignment: .center, spacing: 8))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
    }

    /// Every picture takes the same small box in the list, so a tall
    /// screenshot doesn't make its row tall; a card gives it the room it has.
    private static let rowThumbnailSize = CGSize(width: 40, height: 28)

    @ViewBuilder
    private func picture(_ source: ClipboardImageStore.ThumbnailSource, aspectRatio: CGFloat?) -> some View {
        if isRow {
            ClipboardThumbnailImage(source: source, aspectRatio: aspectRatio, contentMode: .fill)
                .frame(width: Self.rowThumbnailSize.width, height: Self.rowThumbnailSize.height)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        } else {
            ClipboardThumbnailImage(source: source, aspectRatio: aspectRatio)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
    }

    @ViewBuilder
    private func contentWithNote<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if let note = entry.note {
            VStack(alignment: .leading, spacing: 3) {
                SearchHighlightText.text(note, tokens: tokens, fontSize: 11.5)
                    .font(.system(size: 11.5))
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, isRow ? 0 : 11)
                    .padding(.top, isRow ? 0 : 8)
                    .layoutPriority(1)
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            content()
        }
    }

    @ViewBuilder
    private func entryBody(_ entry: ClipboardHistoryEntry) -> some View {
        switch entry.kind {
        case .text:
            HStack(alignment: isRow ? .center : .top, spacing: 8) {
                if let color = entry.color {
                    ColorSwatch(color: color, size: 14)
                }
                SearchHighlightText.text(isRow ? entry.preview : entry.cardPreview, tokens: tokens, fontSize: 12)
                    .font(.system(size: 12))
                    .lineLimit(isRow ? 2 : 7)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .image:
            pictureStack {
                if let name = entry.imageFile {
                    picture(.stored(name: name), aspectRatio: entry.imageAspectRatio)
                }
                SearchHighlightText.text("\(text.imageEntryLabel) · \(entry.imageDimensionsLabel)",
                                         tokens: tokens, fontSize: 11.5)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .help("\(text.imageEntryLabel) · \(entry.imageDimensionsLabel)")
        case .files:
            if entry.filePaths.count == 1,
               let path = entry.filePaths.first,
               ClipboardImageStore.isImageFile(atPath: path) {
                pictureStack {
                    picture(.file(path: path), aspectRatio: ClipboardImageStore.imageAspectRatio(atPath: path))
                    VStack(alignment: .leading, spacing: 2) {
                        SearchHighlightText.text(entry.fileNames.first ?? entry.preview, tokens: tokens, fontSize: 12)
                            .font(.system(size: 12))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let dim = ClipboardImageStore.imageDimensionsLabel(atPath: path) {
                            Text("\(text.imageEntryLabel) · \(dim)")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(path)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    // A count of several files is no text the search reads.
                    SearchHighlightText.text(fileTitle(entry),
                                             tokens: entry.filePaths.count == 1 ? tokens : [],
                                             fontSize: 12)
                        .font(.system(size: 12))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if entry.filePaths.count > 1 {
                        SearchHighlightText.text(entry.preview, tokens: tokens, fontSize: 10)
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                            .lineLimit(isRow ? 1 : 5)
                            .truncationMode(.tail)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(entry.filePaths.joined(separator: "\n"))
            }
        }
    }

    /// A card's header end: its actions on hover, else the pin when the
    /// app's or the file's icon took the pin's place on the left.
    @ViewBuilder
    private func entryTrailing(_ entry: ClipboardHistoryEntry, isHovered: Bool) -> some View {
        if isHovered {
            hoverActions(entry)
        } else if entry.isPinned, sourceApp != nil || showsFileIcon {
            Image(systemName: "pin.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color.accentColor)
        }
    }


    private func hoverActions(_ entry: ClipboardHistoryEntry) -> some View {
        HStack(spacing: 4) {
            Button {
                history.copyOnlyQuickEntry(entry)
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 10.5, weight: .semibold))
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(PanelHoverButtonStyle(cornerRadius: 12))
            .help(text.copy)
            Menu {
                entryActions(entry)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 24, height: 24)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }

    @ViewBuilder
    private func entryActions(_ entry: ClipboardHistoryEntry) -> some View {
        Button(l10n.s.menuPaste) {
            history.copyQuickEntry(entry)
        }
        Button(l10n.s.pastePlainName) {
            history.pasteQuickEntryAsPlainText(entry, presentation: presentationID)
        }
        .disabled(!history.canPastePlainText(entry, presentation: presentationID))
        Button(text.copy) {
            history.copyOnlyQuickEntry(entry)
        }
        Button(text.previewLabel) {
            history.previewQuickEntry(entry)
        }
        Divider()  // glass-fill: a context menu separator, drawn by the menu
        Button(entry.isPinned ? text.unpin : text.pin) {
            history.togglePin(entry)
        }
        Button(entry.note == nil ? text.addNote : text.editNote) { history.promptNote(for: entry) { history.historyWindow } }
        Button(text.moveUp) {
            history.move(entry, .up)
        }
        .disabled(!canReorderEntries || !history.canMove(entry, .up))
        Button(text.moveDown) {
            history.move(entry, .down)
        }
        .disabled(!canReorderEntries || !history.canMove(entry, .down))
        Divider()  // glass-fill: a context menu separator, drawn by the menu
        Button(text.delete, role: .destructive) {
            history.remove(entry)
        }
    }

    private func activate(_ entry: ClipboardHistoryEntry) {
        let modifiers = NSEvent.modifierFlags.intersection([.command, .shift, .option, .control])
        if !isRow {
            history.activateQuickCard(entry, selectingOnly: !modifiers.isEmpty)
            return
        }
        // Finder muscle memory: ⌘-click and ⇧-click build a selection.
        // A plain click pastes; on a selected row it pastes the selection.
        if modifiers.contains(.command) {
            history.toggleQuickBatchSelection(entry)
        } else if modifiers.contains(.shift) {
            history.extendQuickBatchSelection(to: entry)
        } else if history.isQuickBatchSelected(entry) {
            history.copySelectedQuickEntry()
        } else {
            history.copyQuickEntry(entry)
        }
    }

    private func fileTitle(_ entry: ClipboardHistoryEntry) -> String {
        if entry.filePaths.count == 1 {
            return entry.fileNames.first ?? entry.preview
        }
        return String(format: text.fileCountFormat, entry.filePaths.count)
    }

    @ViewBuilder
    private func leadingMarker(entry: ClipboardHistoryEntry,
                               isBatchSelected: Bool) -> some View {
        if isBatchSelected {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Color.accentColor)
                .frame(width: 25, height: 25)
        } else if !isRow || showSourceAppIcons, let app = sourceApp, !showsFileIcon {
            Image(nsImage: app.icon)
                .resizable()
                .frame(width: 18, height: 18)
                .frame(width: 25, height: 25)
        } else if entry.kind == .files,
                  entry.filePaths.count == 1,
                  let path = entry.filePaths.first,
                  ClipboardImageStore.isImageFile(atPath: path) {
            Image(systemName: entry.isPinned ? "pin.fill" : "photo")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(entry.isPinned ? Color.accentColor : Color.secondary)
                .frame(width: 25, height: 25)
        } else if let icon = fileIcon(for: entry) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 20, height: 20)
                .frame(width: 25, height: 25)
        } else {
            Image(systemName: entry.isPinned ? "pin.fill" : kindSymbol(entry.kind))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(entry.isPinned ? Color.accentColor : Color.secondary)
                .frame(width: 25, height: 25)
        }
    }

    private func fileIcon(for entry: ClipboardHistoryEntry) -> NSImage? {
        guard entry.kind == .files,
              let path = entry.filePaths.first(where: { FileManager.default.fileExists(atPath: $0) })
        else { return nil }
        return ClipboardImageStore.fileIcon(atPath: path)
    }

    private func kindSymbol(_ kind: ClipboardHistoryEntryKind) -> String {
        switch kind {
        case .text: return "doc.text"
        case .image: return "photo"
        case .files: return "folder"
        }
    }

    private func rowBackground(isSelected: Bool,
                               isBatchSelected: Bool,
                               isHovered: Bool) -> GlassFill {
        if isBatchSelected { return .accent(isHovered ? 0.17 : 0.13) }
        if isSelected { return .selected }
        if isHovered { return GlassFill(light: 0.05, dark: 0.07) }
        return .clear
    }
}

/// Turns off the rubber-band bounce of the enclosing scroll view. SwiftUI's
/// `scrollBounceBehavior` still bounces once the content is larger than the
/// view, and neither the list nor the strip of cards has anything to show
/// past its ends.
struct ScrollBounceDisabler: NSViewRepresentable {
    var turnsVerticalWheel = false
    func makeNSView(context: Context) -> BounceDisablingView { BounceDisablingView() }
    func updateNSView(_ view: BounceDisablingView, context: Context) {
        view.turnsVerticalWheel = turnsVerticalWheel
        view.apply()
    }

    final class BounceDisablingView: NSView {
        private weak var observed: NSScrollView?
        private var observations: [NSKeyValueObservation] = []

        /// The strip of cards only scrolls sideways, so a mouse wheel's up
        /// and down moves it along. Trackpad swipes that already go sideways
        /// pass through untouched.
        var turnsVerticalWheel = false
        private var wheelMonitor: Any?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let wheelMonitor {
                NSEvent.removeMonitor(wheelMonitor)
                self.wheelMonitor = nil
            }
            if window != nil {
                wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                    self?.turnWheel(event) == true ? nil : event
                }
            }
            apply()
        }

        private func turnWheel(_ event: NSEvent) -> Bool {
            guard turnsVerticalWheel, let window, event.window === window,
                  let scrollView = enclosingScrollView, let documentView = scrollView.documentView,
                  abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX),
                  scrollView.bounds.contains(scrollView.convert(event.locationInWindow, from: nil))
            else { return false }
            let clip = scrollView.contentView
            let step = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 12
            var origin = clip.bounds.origin
            origin.x = max(0, min(origin.x - step, documentView.frame.width - clip.bounds.width))
            clip.scroll(to: origin)
            scrollView.reflectScrolledClipView(clip)
            return true
        }

        func apply() {
            // The scroll view is an ancestor only once SwiftUI has placed
            // this view, which is after the current layout pass.
            DispatchQueue.main.async { [weak self] in
                guard let self, let scrollView = self.enclosingScrollView else { return }
                scrollView.verticalScrollElasticity = .none
                scrollView.horizontalScrollElasticity = .none
                guard self.observed !== scrollView else { return }
                self.observed = scrollView
                // SwiftUI sets the bounce back on a later update of its own
                // (seen in the scratchpad's sidebar about a second in), so it
                // is held off for as long as this view is there.
                self.observations = [
                    scrollView.observe(\.verticalScrollElasticity) { view, _ in
                        if view.verticalScrollElasticity != .none { view.verticalScrollElasticity = .none }
                    },
                    scrollView.observe(\.horizontalScrollElasticity) { view, _ in
                        if view.horizontalScrollElasticity != .none { view.horizontalScrollElasticity = .none }
                    }
                ]
            }
        }
    }
}

/// A link's card body: a globe in the card's color over the page's host
/// and address.
private struct LinkCardBody: View {
    let url: URL
    let tint: Color
    let tokens: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(tint.opacity(0.12))
                Image(systemName: "globe")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(tint)
            }
            .frame(maxHeight: .infinity)
            .padding([.horizontal, .top], 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(url.host ?? url.absoluteString)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                SearchHighlightText.text(url.absoluteString, tokens: tokens, fontSize: 11)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            .padding([.horizontal, .bottom], 10)
        }
    }
}

/// How a card looks: the source app, the header color taken from its icon,
/// and the kind's name.
enum ClipboardCardAppearance {
    /// Looked up once per app. An app removed since the copy has nothing to
    /// show, and the card keeps the kind's symbol. A miss is not kept, so an
    /// app installed later shows up without a restart.
    private static var sourceApps: [String: (name: String, icon: NSImage)] = [:]
    /// The source app's color, read once per app from its icon.
    private static var appTints: [String: Color] = [:]

    static func sourceApp(for entry: ClipboardHistoryEntry) -> (name: String, icon: NSImage)? {
        guard let bundleID = entry.sourceBundleID else { return nil }
        if let cached = sourceApps[bundleID] { return cached }
        let app = InstalledApps.url(for: bundleID).map {
            (name: InstalledApps.name(for: bundleID), icon: NSWorkspace.shared.icon(forFile: $0.path))
        }
        if let app { sourceApps[bundleID] = app }
        return app
    }

    /// A copy with no known app, or an app whose icon has no color, takes
    /// its kind's.
    static func headerColor(for entry: ClipboardHistoryEntry) -> Color {
        if let bundleID = entry.sourceBundleID {
            if let cached = appTints[bundleID] { return cached }
            if let app = sourceApp(for: entry), let tint = tint(of: app.icon) {
                appTints[bundleID] = tint
                return tint
            }
        }
        let fallback: NSColor
        if entry.linkURL != nil {
            fallback = .systemTeal
        } else {
            switch entry.kind {
            case .text: fallback = .systemBlue
            case .image: fallback = .systemPink
            case .files: fallback = .systemOrange
            }
        }
        guard let rgb = fallback.usingColorSpace(.sRGB) else { return .black }
        let tint = ClipboardCardTint.readable(.init(red: Double(rgb.redComponent),
                                                   green: Double(rgb.greenComponent),
                                                   blue: Double(rgb.blueComponent)))
        return Color(.sRGB, red: tint.red, green: tint.green, blue: tint.blue, opacity: 1)
    }

    static func kindTitle(for entry: ClipboardHistoryEntry, language: AppLanguage) -> String {
        let text = FeatureStrings.clipboard(language)
        if entry.color != nil { return text.cardKindColor }
        if entry.linkURL != nil { return text.cardKindLink }
        switch entry.kind {
        case .text: return text.cardKindText
        case .image: return text.imageEntryLabel
        case .files:
            return entry.filePaths.count == 1 ? text.cardKindFile
                : String(format: text.fileCountFormat, entry.filePaths.count)
        }
    }

    private static func tint(of icon: NSImage) -> Color? {
        let side = 24
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side,
                                          bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let image = icon.cgImage(forProposedRect: nil, context: nil, hints: nil)
            else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn, let color = ClipboardCardTint.headerColor(rgba: pixels) else { return nil }
        return Color(.sRGB, red: color.red, green: color.green, blue: color.blue, opacity: 1)
    }
}
