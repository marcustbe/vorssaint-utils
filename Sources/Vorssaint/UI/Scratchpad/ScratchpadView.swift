// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

/// The floating pad, after Raycast's notes but with nothing over the text:
/// the window's own traffic lights (optional), the text from the top down,
/// and a footer holding everything else: the sidebar button, the actions menu
/// and a new pad on the left, the word count, the formats button on the
/// right. The list of pads is a sidebar on the window's left (Command-S).
struct ScratchpadView: View {
    @ObservedObject private var service = ScratchpadService.shared
    @ObservedObject private var l10n = L10n.shared
    @AppStorage(DefaultsKey.scratchpadBackgroundOpacity) private var backgroundOpacity = 0.0
    @AppStorage(DefaultsKey.scratchpadTextSize) private var storedTextSize = ScratchpadSupport.defaultTextSize
    @AppStorage(DefaultsKey.scratchpadShowsWindowButtons) private var showsWindowButtons = true
    @Environment(\.colorScheme) private var colorScheme
    @State private var dialog: ScratchpadDialog?
    @State private var renameDraft = ""
    @State private var hoveredPad: UUID?

    /// As round as Raycast's window (measured off its screenshot).
    static let cornerRadius: CGFloat = 26
    /// The text lines up with the close button's left edge (Marcus asked).
    /// One edge inset for the pad's controls: the footer capsules, the
    /// search pill. Controls are 32pt tall, so their centres sit 26pt from
    /// the edge, and the traffic lights are centred there too.
    static let edgeInset: CGFloat = 10
    static let controlHeight: CGFloat = 32
    static let controlCentre: CGFloat = edgeInset + controlHeight / 2
    /// The text and the close button share a left edge, with the close
    /// button's centre over the footer's sidebar button (10 + 2 + 15 = 27).
    static let textLeading: CGFloat = 20
    /// The sidebar's width; the window grows left by this much to make room.
    static let sidebarWidth: CGFloat = 220
    private static let editorInset = NSSize(width: textLeading - PlainTextEditor.lineFragmentPadding, height: 12)

    private var text: ScratchpadFeatureStrings { FeatureStrings.scratchpad(l10n.language) }
    private var isEmpty: Bool { service.text.isEmpty }
    private var textSize: CGFloat { CGFloat(ScratchpadSupport.sanitizedTextSize(storedTextSize)) }
    private var hidesText: Bool { service.isPreviewing }

    /// Where the text rests below the window's top: clear of the traffic
    /// lights' 28pt title bar while they show, else only a small margin so
    /// the first line sits about as far from the top as from the side.
    private static func topInset(showsWindowButtons: Bool) -> CGFloat {
        showsWindowButtons ? 42 : 6
    }
    private var topInset: CGFloat { Self.topInset(showsWindowButtons: showsWindowButtons) }

    var body: some View {
            // The text runs the full height and scrolls up to the window's
            // top edge (no fade there) and under the footer, fading out.
            HStack(spacing: 0) {
                if service.isBrowsing {
                    browser
                        .frame(width: Self.sidebarWidth)
                        .frame(maxHeight: .infinity)
                        .background(sidebarFill)
                }
            ZStack(alignment: .top) {
                editor
                    .mask(edgeFade)
                VStack(spacing: 0) {
                    if service.saveFailed {
                        Label(text.saveFailed, systemImage: "exclamationmark.triangle")
                            .font(.system(size: 10.5)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, Self.textLeading).padding(.vertical, 6)
                            .padding(.top, topInset)
                    }
                    Spacer(minLength: 0)
                    footer
                }
            }
            .frame(width: service.pinnedTextWidth)
            }
            // While the sidebar slides, the row is wider than the window and
            // runs off its left edge, so the text stays put.
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .trailing)
        .frame(minWidth: 280, maxWidth: .infinity, minHeight: 220, maxHeight: .infinity)
        .background {
            ZStack {
                HUDBackdrop(cornerRadius: Self.cornerRadius)
                Color(nsColor: .windowBackgroundColor)
                    .opacity(ScratchpadSupport.sanitizedBackgroundOpacity(backgroundOpacity))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        )
        // Last, so the backdrop and the text run up under the title bar.
        .ignoresSafeArea()
        .onChange(of: showsWindowButtons) { _, shows in
            Self.applyScrollInsets(to: service.textScrollView, showsWindowButtons: shows)
        }
        .alert(dialogTitle, isPresented: dialogIsPresented) {
            switch dialog {
            case .rename(let pad):
                TextField(pad.name, text: $renameDraft)
                Button(text.cancel, role: .cancel) { dismissDialog() }
                Button(text.saveName) {
                    service.renamePad(pad.id, to: renameDraft)
                    dismissDialog()
                }
            case .close(let pad):
                Button(text.cancel, role: .cancel) { dismissDialog() }
                Button(text.closePad, role: .destructive) {
                    _ = service.closePad(pad.id)
                    dismissDialog()
                }
            case nil:
                EmptyView()
            }
        } message: {
            if case .close(let pad) = dialog {
                Text(String(format: text.deletePadMessageFormat, pad.name))
            }
        }
        .onChange(of: service.keyboardCloseSelectedPadSerial) { _, _ in
            guard let selectedPad else { return }
            requestClose(selectedPad)
        }
    }

    // MARK: - Footer actions

    /// One glass capsule at the footer's left: the sidebar (leftmost), the
    /// actions menu, a new pad. Always shown.
    private var actionsCapsule: some View {
        HStack(spacing: 0) {
            footerIconButton(symbol: "sidebar.left",
                             label: text.browsePads, help: "\(text.browsePads) (⌘S)") {
                service.toggleBrowse()
            }
            actionsMenu
            footerIconButton(symbol: "plus", label: text.newPad, help: "\(text.newPad) (⌘T)") {
                service.createPad(defaultName: text.pageTitle)
            }
        }
        .padding(.horizontal, 2)
        .modifier(ScratchpadRoundButtonBackground(shape: Capsule(), interactive: false))
    }

    private static let footerIconSize = CGSize(width: 30, height: 32)

    private func footerIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(Color.primary)
            .frame(width: Self.footerIconSize.width, height: Self.footerIconSize.height)
            .contentShape(Rectangle())
    }

    private func footerIconButton(symbol: String, label: String, help: String,
                                  action: @escaping () -> Void) -> some View {
        Button(action: action) {
            footerIcon(symbol)
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(label)
    }

    /// Everything the old header and footer held, in one menu like Raycast's
    /// ⌘ button: the pad's own actions, then the window's.
    private var actionsMenu: some View {
        Menu {
            Button(service.isPreviewing ? text.editText : text.previewFormatting) {
                service.togglePreview()
            }
            .disabled(isEmpty)
            Button(text.addImage) { service.chooseImages() }
            Button(text.copyAll) {
                service.copyAll()
                QuickToolHUD.show(icon: "doc.on.doc", message: text.copied)
            }
            .disabled(isEmpty)
            Button(text.exportAction) {
                service.exportText(suggestedName:
                    ScratchpadSupport.exportFileName(title: service.selectedPadName, date: Date()))
            }
            .disabled(isEmpty)
            Divider()
            Toggle(text.keepOpen, isOn: Binding(get: { service.isPinned },
                                                set: { _ in service.togglePin() }))
            Divider()
            if let selectedPad {
                Button(selectedPad.isPinned ? text.unpinPad : text.pinPad) { service.togglePadPin(selectedPad.id) }
                Button(text.renamePad) { presentRename(selectedPad) }
            }
            Button(text.clearAction) { service.clear() }
                .disabled(isEmpty)
            if let selectedPad {
                Button(text.closePad, role: .destructive) { requestClose(selectedPad) }
                    .disabled(!service.canClosePad)
            }
            if !service.recentlyDeleted.isEmpty {
                Divider()
                Menu(text.recentlyDeleted) {
                    ForEach(service.recentlyDeleted) { entry in
                        Button(deletedLabel(entry)) { service.restoreDeleted(entry.id) }
                    }
                }
            }
        } label: {
            footerIcon("command")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(text.padActions)
        .accessibilityLabel(text.padActions)
    }

    // MARK: - Text

    /// What `/` at the start of a line offers: the capsule's line formats and
    /// a picture.
    private var slashCommands: [SlashCommand] {
        let keywords: [ScratchpadMark: [String]] = [
            .heading1: ["h1", "#", "title", "heading"], .heading2: ["h2", "##", "heading"],
            .heading3: ["h3", "###", "heading"], .task: ["todo", "task", "check", "[]", "checkbox"],
            .bullet: ["bullet", "list", "-", "ul"], .numbered: ["number", "list", "1.", "ol"],
            .quote: ["quote", ">", "blockquote"], .codeBlock: ["code", "```", "snippet"]
        ]
        let marks: [ScratchpadMark] = [.heading1, .heading2, .heading3, .task, .bullet, .numbered, .quote, .codeBlock]
        return marks.map { mark in
            SlashCommand(id: mark.rawValue, title: text.label(for: mark), symbol: mark.symbol,
                         keywords: keywords[mark] ?? []) { ScratchpadService.shared.apply(mark, through: $0) }
        } + [SlashCommand(id: "image", title: text.addImage.replacingOccurrences(of: "…", with: ""), symbol: "photo",
                          keywords: ["image", "picture", "photo", "img"]) { _ in ScratchpadService.shared.chooseImages() }]
    }

    private var editor: some View {
        ZStack {
            PlainTextEditor(text: $service.text,
                            fontSize: textSize,
                            textColor: .labelColor,
                            textContainerInset: Self.editorInset,
                            usesFindBar: true,
                            completesTaskBoxes: true,
                            continuesLists: true,
                            onCommandReturn: { service.togglePreview() },
                            isActive: !hidesText,
                            onCreate: {
                                ScratchpadService.shared.registerTextView($0)
                                Self.applyScrollInsets(to: $0.enclosingScrollView,
                                                       showsWindowButtons: ScratchpadService.showsWindowButtons)
                            },
                            pictures: PlainTextEditor.Pictures(
                                find: { ScratchpadImageStore.shared.pictures(in: $0) },
                                importMarkdown: { ScratchpadImageStore.shared.importMarkdown(from: $0) },
                                scrollsPastEnd: true,
                                checklistTitle: text.markTask,
                                slashCommands: slashCommands,
                                placeholder: text.placeholder,
                                editPicture: { ScratchpadImageStore.shared.editPicture(markdown: $0, replace: $1) }),
                            undoKey: service.selectedPadID)
                .opacity(hidesText ? 0 : 1)
                .allowsHitTesting(!hidesText)
                .accessibilityHidden(hidesText)

            if service.isPreviewing {
                MarkdownPreview(source: service.text,
                                baseSize: textSize,
                                taskStates: (done: text.taskDone, notDone: text.taskNotDone),
                                document: { [service] in service.previewDocument },
                                isCurrent: { [service, id = service.selectedPadID] in
                                    service.isPreviewing && service.selectedPadID == id
                                },
                                onToggleTask: { service.toggleTask(box: $0) },
                                textInset: Self.editorInset,
                                loadImage: { ScratchpadImageStore.shared.image(for: $0) },
                                configureScroll: {
                                    Self.applyScrollInsets(to: $0, showsWindowButtons: ScratchpadService.showsWindowButtons)
                                })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    /// Clear behind the footer, ramping to full over about 24pt, so text
    /// scrolled under it fades away. The top has no fade: the text runs to
    /// the window's edge. At rest the last line sits clear of the ramp.
    private var edgeFade: some View {
        VStack(spacing: 0) {
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 24)
            Color.clear.frame(height: 28)
        }
    }

    /// The text scrolls under the footer (and up to the top edge), so the
    /// scroll view leaves the footer and the traffic lights' strip out of
    /// where the text rests.
    private static let footerHeight: CGFloat = controlHeight + edgeInset * 2

    fileprivate static func applyScrollInsets(to scroll: NSScrollView?, showsWindowButtons: Bool) {
        guard let scroll else { return }
        let insets = NSEdgeInsets(top: topInset(showsWindowButtons: showsWindowButtons), left: 0,
                                  bottom: footerHeight, right: 0)
        let atTop = scroll.contentView.bounds.origin.y <= -scroll.contentInsets.top + 1
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = insets
        scroll.scrollerInsets = NSEdgeInsets()
        guard atTop else { return }
        DispatchQueue.main.async {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: -insets.top))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    /// The actions capsule on the left, the word count in the middle (or the
    /// formats capsule while it is open, which takes the whole row), and the
    /// formats button in the corner, 8pt from the edges as on Raycast. The
    /// footer's empty space drags the window.
    private var footer: some View {
        ZStack {
            if service.marksExpanded, !service.isPreviewing {
                ScratchpadFormatCapsule()
            } else if !isEmpty {
                Text(wordCountLabel)
                    .font(.system(size: 12.5))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                    .allowsHitTesting(false)
            }
            HStack {
                if !service.marksExpanded { actionsCapsule }
                Spacer()
                formatsButton
            }
        }
        .padding(Self.edgeInset)
        .frame(height: Self.footerHeight)
        .background(WindowDragHandle())
    }

    private var wordCountLabel: String {
        let count = ScratchpadSupport.wordCount(service.text)
        return count == 1 ? text.wordCountOne : String(format: text.wordCountFormat, count)
    }

    private var formatsButton: some View {
        Button {
            service.toggleMarks()
        } label: {
            // Raycast swaps its formats button for a close mark while the
            // capsule is open.
            Image(systemName: service.marksExpanded ? "xmark.circle.fill" : "textformat")
                .font(.system(size: service.marksExpanded ? 17 : 14, weight: .medium))
                .foregroundStyle(Color.primary)
                .frame(width: 32, height: 32)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .modifier(ScratchpadRoundButtonBackground(shape: Circle()))
        .disabled(service.isPreviewing)
        .help(text.formatMarks)
        .accessibilityLabel(text.formatMarks)
    }

    // MARK: - Browse

    /// The sidebar: every pad beside the text. Type to filter, arrows to
    /// move, Return or a click to open, Esc back to the text, Command-S to
    /// close it.
    private var browser: some View {
        let results = service.browseResults
        // The pill sits 10pt from the top and sides. Rows rest 6pt under it
        // and scroll on up behind it, and are gone once they leave its top:
        // the list is clipped to the pill's own outline above its middle, so
        // there is no cut line under the pill and nothing in the gap above.
        let restGap = Self.controlHeight + 6
        return ZStack(alignment: .top) {
            ScrollViewReader { proxy in
                ScrollView {
                    // Lazy, so any number of pads stays quick. Each row's scroll
                    // target reaches up by the pill's height, so arrowing up
                    // brings the row out below the pill, not behind it.
                    LazyVStack(spacing: 2) {
                        ForEach(results) { pad in
                            browseRow(pad)
                                .background(alignment: .bottom) {
                                    Color.clear
                                        .id(pad.id)
                                        .padding(.top, -restGap)
                                }
                        }
                    }
                    .padding(.horizontal, Self.edgeInset)
                    .padding(.bottom, 4)
                    // No rubber band at the ends: finger travel spent pulling
                    // past the last row had to be undone before the list would
                    // scroll back up (Marcus: "hard to scroll up again").
                    .background(ScrollBounceDisabler())
                }
                .contentMargins(.top, restGap, for: .scrollContent)
                .contentMargins(.top, restGap, for: .scrollIndicators)
                // The scroll bar stops at the same 10pt inset as the controls.
                .contentMargins(.bottom, Self.edgeInset, for: .scrollIndicators)
                .scrollIndicators(.automatic)
                .clipShape(SidebarListClip(inset: Self.edgeInset, pillHeight: Self.controlHeight))
                .onChange(of: service.browseSelection) { _, selection in
                    guard let selection else { return }
                    proxy.scrollTo(selection)
                }
            }
            .padding(.top, Self.edgeInset)
            SidebarSearchField(text: $service.browseQuery,
                               placeholder: text.searchPads,
                               height: Self.controlHeight)
                .padding([.horizontal, .top], Self.edgeInset)
        }
        .overlay {
            if results.isEmpty {
                Text(text.noPadsFound)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// A shade darker than the pad, so the sidebar reads as its own column
    /// without a line.
    private var sidebarFill: Color {
        colorScheme == .dark ? Color.black.opacity(0.18) : Color.black.opacity(0.04)
    }

    private func browseRow(_ pad: ScratchpadPad) -> some View {
        let selected = service.browseSelection == pad.id
        return Button {
            service.openFromBrowse(pad.id)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    (Text(headingMarks(of: pad)).foregroundStyle(.tertiary)
                        + Text(title(of: pad)).foregroundStyle(.primary))
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                    if pad.isPinned {
                        Spacer(minLength: 0)
                        Image(systemName: "pin.fill")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                }
                Text(subtitle(of: pad))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Text 20pt from the edge, as the main text from the divider.
            .padding(.horizontal, Self.textLeading - Self.edgeInset)
            .frame(height: 44)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? rowSelectionFill
                                   : hoveredPad == pad.id ? rowSelectionFill.opacity(0.5) : Color.clear)
            }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        // No pressed look: a click only moves the selection, the hover
        // fill stays as it is (Marcus: no on-click effect on the rows).
        .buttonStyle(SidebarRowButtonStyle())
        .onHover { hovering in
            if hovering { hoveredPad = pad.id } else if hoveredPad == pad.id { hoveredPad = nil }
        }
        .contextMenu {
            Button(pad.isPinned ? text.unpinPad : text.pinPad) { service.togglePadPin(pad.id) }
            Button(text.renamePad) { presentRename(pad) }
            Button(text.closePad, role: .destructive) { requestClose(pad) }
                .disabled(!service.canClosePad)
        }
        .accessibilityLabel(title(of: pad))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// Plain colours, since hierarchical fills wash out on the glass.
    private var rowSelectionFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.1) : Color.black.opacity(0.07)
    }

    private func subtitle(of pad: ScratchpadPad) -> String {
        let count = ScratchpadSupport.wordCount(pad.text)
        let words = count == 1 ? text.wordCountOne : String(format: text.wordCountFormat, count)
        guard let modified = pad.modifiedAt else { return words }
        return "\(editTime(modified)) · \(words)"
    }

    /// When a pad was last edited, as Notes lists it: the time today,
    /// "Yesterday", the weekday this week, else the date. Nothing that
    /// counts up while the list is open.
    private func editTime(_ date: Date) -> String {
        let calendar = Calendar.current
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: l10n.language.rawValue)
        if calendar.isDateInToday(date) {
            formatter.timeStyle = .short
        } else if calendar.isDateInYesterday(date) {
            formatter.dateStyle = .medium
            formatter.doesRelativeDateFormatting = true
        } else if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                                     to: calendar.startOfDay(for: Date())).day, days < 7 {
            formatter.setLocalizedDateFormatFromTemplate("EEEE")
        } else if calendar.isDate(date, equalTo: Date(), toGranularity: .year) {
            formatter.setLocalizedDateFormatFromTemplate("d MMM")
        } else {
            formatter.setLocalizedDateFormatFromTemplate("d MMM yyyy")
        }
        return formatter.string(from: date)
    }

    /// A Recently Deleted row: what the pad's title would be, then when.
    private func deletedLabel(_ entry: ScratchpadDeletedText) -> String {
        let pad = ScratchpadPad(id: entry.id, name: entry.name, text: entry.text, modifiedAt: nil)
        var title = ScratchpadSupport.displayTitle(of: pad, defaultName: text.pageTitle)
        if title.count > 40 { title = String(title.prefix(39)) + "…" }
        return "\(title) · \(editTime(entry.deletedAt))"
    }

    /// The # marks of a pad titled by a heading line, in front of its title.
    private func headingMarks(of pad: ScratchpadPad) -> String {
        guard ScratchpadSupport.isGeneratedName(pad.name, defaultName: text.pageTitle) else { return "" }
        let level = ScratchpadSupport.firstLineHeadingLevel(of: pad.text)
        return level == 0 ? "" : String(repeating: "#", count: level) + " "
    }

    // MARK: - Pads

    private var selectedPad: ScratchpadPad? {
        service.pads.first(where: { $0.id == service.selectedPadID })
    }

    private func title(of pad: ScratchpadPad?) -> String {
        guard let pad else { return text.pageTitle }
        return ScratchpadSupport.displayTitle(of: pad, defaultName: text.pageTitle)
    }

    private var dialogTitle: String {
        switch dialog {
        case .rename: return text.renamePad
        case .close: return text.closePad
        case nil: return ""
        }
    }

    private var dialogIsPresented: Binding<Bool> {
        Binding(
            get: { dialog != nil },
            set: { if !$0 { dismissDialog() } }
        )
    }

    private func presentRename(_ pad: ScratchpadPad) {
        renameDraft = pad.name
        dialog = .rename(pad)
        service.setModalInteractionActive(true)
    }

    private func requestClose(_ pad: ScratchpadPad) {
        guard service.canClosePad else { return }
        if !ScratchpadSupport.requiresCloseConfirmation(pad) {
            _ = service.closePad(pad.id)
        } else {
            dialog = .close(pad)
            service.setModalInteractionActive(true)
        }
    }

    private func dismissDialog() {
        dialog = nil
        service.setModalInteractionActive(false)
    }
}

/// Empty footer space that moves the pad, as a title bar would.
private struct WindowDragHandle: NSViewRepresentable {
    final class HandleView: NSView {
        override func mouseDown(with event: NSEvent) {
            ScratchpadService.shared.dragWindow(with: event)
        }
    }

    func makeNSView(context: Context) -> HandleView { HandleView() }
    func updateNSView(_ nsView: HandleView, context: Context) {}
}

private enum ScratchpadDialog {
    case rename(ScratchpadPad)
    case close(ScratchpadPad)
}

/// The formats button's round backdrop: Liquid Glass like the toolbar's
/// buttons on macOS 26 (tinted while the formats show), a soft grey circle
/// with a hover before it.
struct ScratchpadRoundButtonBackground<S: Shape>: ViewModifier {
    let shape: S
    var interactive = true
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false

    func body(content: Content) -> some View {
#if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            content.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            classic(content)
        }
#else
        classic(content)
#endif
    }

    private func classic(_ content: Content) -> some View {
        content
            .background(shape.glassFill(hovering && interactive ? .hover : .control))
            .onHover { hovering = $0 }
    }
}

/// A selectable native preview. NSTextView keeps Markdown links interactive in
/// the nonactivating scratchpad panel, where SwiftUI's Text link handling does
/// not receive clicks reliably.
/// Shared with the island's page, which shows the same formatted reading.
struct MarkdownPreview: NSViewRepresentable {
    let source: String
    var baseSize: CGFloat = PlainTextEditor.defaultFontSize
    /// How a task's checkbox tells VoiceOver it is done or not.
    let taskStates: (done: String, notDone: String)
    var document: () -> (text: String, editor: NSTextView?)
    let isCurrent: () -> Bool
    /// Called with the text offset of the box whose checkbox is clicked; the
    /// owner edits the text, and the preview follows from it.
    var onToggleTask: ((Int) -> Void)?
    /// Matches the editor it stands in for, so the text does not move.
    var textInset = NSSize(width: 7, height: 2)
    /// Draws the pictures a pad's Markdown names; without it they show as
    /// their alt text.
    var loadImage: ((URL) -> NSImage?)?
    /// Lets the floating pad scroll the reading under its title bar.
    var configureScroll: ((NSScrollView) -> Void)?

    func makeNSView(context: Context) -> NSScrollView {
        // The same text view `scrollableTextView()` makes, as the subclass that
        // answers a click on a checkbox and points its cursor at it.
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let textView = TaskPreviewTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        textView.minSize = NSSize(width: 0, height: scroll.contentSize.height)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        scroll.documentView = textView
        connect(textView, to: context.coordinator)
        textView.delegate = context.coordinator
        textView.drawsBackground = false
        textView.isEditable = false
        textView.allowsUndo = true
        textView.isSelectable = true
        textView.isRichText = true
        textView.textContainerInset = textInset
        textView.linkTextAttributes = [.foregroundColor: NSColor.controlAccentColor]
        context.coordinator.loadImage = loadImage
        context.coordinator.show(source, base: baseSize, taskStates: taskStates, in: textView)
        configureScroll?(scroll)
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = nsView.documentView as? TaskPreviewTextView else { return }
        connect(textView, to: context.coordinator)
        context.coordinator.loadImage = loadImage
        context.coordinator.show(source, base: baseSize, taskStates: taskStates, in: textView)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    private func connect(_ view: TaskPreviewTextView, to coordinator: Coordinator) {
        coordinator.documentUndo = { [document] in document().editor?.undoManager }
        view.onToggleTask = { [weak view, source, document, isCurrent, onToggleTask] box in
            // Different tabs can have identical text. A pending click belongs
            // only to the note whose preview is still open.
            guard let view, view.window != nil, isCurrent() else { return }
            view.focusForUndo()
            // A tab change or undo can reach the editor before the preview
            // redraws. Only apply offsets to the exact source we rendered.
            let (text, editor) = document()
            guard (source as NSString).isEqual(to: text),
                  (source as NSString).isEqual(to: editor?.string ?? text) else { return }
            onToggleTask?(box)
        }
        coordinator.onToggleTask = view.onToggleTask
    }

    /// Where a list item's text starts, which is where the items nested under
    /// it start. `indented` marks an item placed by paragraph indents, a task
    /// or an item under one, rather than by the leading spaces bullets use.
    private struct ListLevel {
        let column: CGFloat
        let indented: Bool
    }

    private static func rendered(_ blocks: [ScratchpadMarkdownBlock],
                                 base: CGFloat,
                                 taskStates: (done: String, notDone: String),
                                 loadImage: ((URL) -> NSImage?)? = nil) -> NSAttributedString {
        let result = NSMutableAttributedString()
        // The latest item at each depth of the list being drawn.
        var levels: [ListLevel] = []
        for (index, block) in blocks.enumerated() {
            if index > 0 {
                let sameContainer = block.containerID != nil
                    && block.containerID == blocks[index - 1].containerID
                result.append(NSAttributedString(string: sameContainer ? "\n" : "\n\n"))
                if !sameContainer { levels = [] }
            }
            result.append(rendered(block, base: base, taskStates: taskStates, levels: &levels, loadImage: loadImage))
        }
        return result
    }

    private static func rendered(_ block: ScratchpadMarkdownBlock,
                                 base: CGFloat,
                                 taskStates: (done: String, notDone: String),
                                 levels: inout [ListLevel],
                                 loadImage: ((URL) -> NSImage?)?) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2
        var font = NSFont.systemFont(ofSize: base)
        var color = NSColor.labelColor
        var prefix = ""
        var marker = ""
        var listDepth = 0
        var checkbox: (checked: Bool, box: Int)?
        let boxSize = base + 3
        var text = block.text
        text.presentationIntent = nil

        switch block.kind {
        case .heading(let level):
            // Steps above the body rather than fixed points, so the
            // document keeps its shape at whatever size the pad is set to.
            let size: CGFloat = base + (level == 1 ? 5 : (level == 2 ? 3 : 1))
            font = .systemFont(ofSize: size, weight: .semibold)
        case .unorderedListItem(let depth):
            listDepth = depth
            marker = "• "
        case .taskListItem(let depth, let checked, let box):
            listDepth = depth
            checkbox = (checked, box)
            if checked { color = .secondaryLabelColor }
        case .orderedListItem(let ordinal, let depth):
            listDepth = depth
            marker = "\(ordinal). "
        case .quote(let depth):
            prefix = String(repeating: "  ", count: depth - 1) + "▏ "
            color = .secondaryLabelColor
        case .code:
            // A point under the body, as inline code is, since monospace
            // reads larger than the system face at the same size.
            font = .monospacedSystemFont(ofSize: base - 1, weight: .regular)
        case .thematicBreak:
            text = AttributedString(String(repeating: "─", count: 24))
            color = .secondaryLabelColor
        case .paragraph:
            break
        }

        // A list inside a quote keeps the quote's bar and colour ahead of
        // its own marker.
        let quote = block.quoteDepth > 0 ? String(repeating: "  ", count: block.quoteDepth - 1) + "▏ " : ""
        if block.quoteDepth > 0 { color = .secondaryLabelColor }
        var quoteGap: CGFloat = 0
        if listDepth > 0 {
            func width(_ string: String) -> CGFloat { (string as NSString).size(withAttributes: [.font: font]).width }
            // The items above this one. A list can open below depth 1, as
            // `- - [ ] a` does; the levels it skips hold no text, so each
            // takes two spaces, as bullets do, and the item still lands at
            // its own depth for its siblings to find.
            levels = Array(levels.prefix(listDepth - 1))
            while levels.count < listDepth - 1 {
                let above = levels.last ?? ListLevel(column: width(quote), indented: false)
                levels.append(ListLevel(column: above.column + width("  "), indented: above.indented))
            }
            let parent = levels.last
            if checkbox != nil || parent?.indented == true {
                // As in Notes, a task's circle, or an item under a task, sits
                // under its parent's text, and a task's wrapped lines hang
                // under its own text rather than under the circle. A quote's
                // bar can be wider than a parent's marker, and then the item
                // starts after the bar.
                let lead = max(parent?.column ?? 0, width(quote))
                let column = lead + (checkbox != nil ? boxSize + width(" ") : width(marker))
                if quote.isEmpty { paragraph.firstLineHeadIndent = lead } else { quoteGap = lead - width(quote) }
                paragraph.headIndent = checkbox != nil ? column : lead
                prefix = quote + marker
                levels.append(ListLevel(column: column, indented: true))
            } else {
                prefix = quote + String(repeating: "  ", count: listDepth - 1) + marker
                levels.append(ListLevel(column: width(prefix), indented: false))
            }
        }

        let result = NSMutableAttributedString()
        if !prefix.isEmpty {
            result.append(NSAttributedString(string: prefix, attributes: [
                .font: font,
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: paragraph
            ]))
            // The quote's bar stays at the line's start, so a nested item
            // in a quote reaches its column by widening the space after it.
            if quoteGap > 0 {
                result.addAttribute(.kern, value: quoteGap,
                                    range: NSRange(location: (quote as NSString).length - 1, length: 1))
            }
        }

        let content = NSMutableAttributedString(attributedString: NSAttributedString(text))
        let fullRange = NSRange(location: 0, length: content.length)
        content.removeAttribute(NSAttributedString.Key("NSPresentationIntent"), range: fullRange)
        content.addAttributes([
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph
        ], range: fullRange)
        if block.kind == .code {
            content.addAttribute(.backgroundColor,
                                 value: NSColor.labelColor.withAlphaComponent(0.07),
                                 range: fullRange)
        }
        if let checkbox {
            // The glyph is a link, so a click on it reaches the coordinator.
            let attachment = TaskBoxAttachment(checked: checkbox.checked, size: boxSize,
                                               description: checkbox.checked ? taskStates.done : taskStates.notDone)
            let box = NSMutableAttributedString(attachment: attachment)
            box.append(NSAttributedString(string: " "))
            box.addAttributes([
                .font: font,
                .paragraphStyle: paragraph,
                .link: URL(string: "\(ScratchpadSupport.taskScheme)://\(checkbox.box)") as Any
            ], range: NSRange(location: 0, length: box.length))
            result.append(box)
            if case .taskListItem(_, true, _) = block.kind {
                content.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: fullRange)
            }
        }
        applyInlineFormatting(to: content, baseFont: font)
        if let loadImage { replaceImages(in: content, load: loadImage) }
        result.append(content)
        return result
    }

    /// A picture's alt text gives way to the picture, fitted to 240x150
    /// with rounded corners. A folded one stays its name behind a link icon.
    private static func replaceImages(in content: NSMutableAttributedString, load: (URL) -> NSImage?) {
        var found: [(NSRange, URL)] = []
        content.enumerateAttribute(.imageURL, in: NSRange(location: 0, length: content.length)) { value, range, _ in
            if let url = value as? URL { found.append((range, url)) }
        }
        for (range, url) in found.reversed() {
            if url.fragment == "collapsed" {
                let link = NSTextAttachment()
                // Tinted, or a symbol in an attachment draws black in dark mode.
                link.image = NSImage(systemSymbolName: "link", accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(paletteColors: [.secondaryLabelColor]))
                content.insert(NSAttributedString(string: " "), at: range.location)
                content.insert(NSAttributedString(attachment: link), at: range.location)
                continue
            }
            guard let image = load(url), image.size.width > 0, image.size.height > 0 else { continue }
            let scale = min(1, 240 / image.size.width, 150 / image.size.height)
            let size = NSSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
            let rounded = NSImage(size: size, flipped: false) { rect in
                NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8).addClip()
                image.draw(in: rect)
                return true
            }
            let attachment = NSTextAttachment()
            attachment.image = rounded
            attachment.bounds = NSRect(origin: .zero, size: size)
            content.replaceCharacters(in: range, with: NSAttributedString(attachment: attachment))
        }
    }

    private static func applyInlineFormatting(to content: NSMutableAttributedString,
                                              baseFont: NSFont) {
        let fullRange = NSRange(location: 0, length: content.length)
        var intents: [(InlinePresentationIntent, NSRange)] = []
        content.enumerateAttribute(.inlinePresentationIntent, in: fullRange) { value, range, _ in
            guard let rawValue = (value as? NSNumber)?.uintValue else { return }
            intents.append((InlinePresentationIntent(rawValue: rawValue), range))
        }

        for (intent, range) in intents {
            var font = intent.contains(.code)
                ? NSFont.monospacedSystemFont(ofSize: max(9, baseFont.pointSize - 1), weight: .regular)
                : baseFont
            if intent.contains(.stronglyEmphasized) {
                font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
            }
            if intent.contains(.emphasized) {
                font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
            }
            content.addAttribute(.font, value: font, range: range)
            if intent.contains(.code) {
                content.addAttribute(.backgroundColor,
                                     value: NSColor.labelColor.withAlphaComponent(0.07),
                                     range: range)
            }
            if intent.contains(.strikethrough) {
                content.addAttribute(.strikethroughStyle,
                                     value: NSUnderlineStyle.single.rawValue,
                                     range: range)
            }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var onToggleTask: ((Int) -> Void)?
        var loadImage: ((URL) -> NSImage?)?
        var documentUndo: (() -> UndoManager?)?

        func undoManager(for view: NSTextView) -> UndoManager? { documentUndo?() }
        /// What the reading was last drawn from. Every render makes new
        /// checkbox attachments, and two attachments never compare equal, so
        /// the drawn text cannot tell an unchanged reading from a new one;
        /// replacing it on every view update would drop its selection.
        private var shown: (source: String, blocks: [ScratchpadMarkdownBlock], base: CGFloat,
                            done: String, notDone: String)?

        func show(_ source: String, base: CGFloat, taskStates: (done: String, notDone: String),
                  in textView: NSTextView,
                  parse: (String) -> [ScratchpadMarkdownBlock] = ScratchpadSupport.markdownPreview) {
            // SwiftUI updates a preview again just after making it. Task offsets
            // are in UTF-16, so even equivalent spellings can need a new parse.
            let blocks: [ScratchpadMarkdownBlock]
            if let shown, (shown.source as NSString).isEqual(to: source) {
                blocks = shown.blocks
            } else {
                blocks = parse(source)
            }
            // Keep the latest spelling for the next redraw even if the
            // rendered blocks compare equal and the selection can stay put.
            let previous = shown
            shown = (source, blocks, base, taskStates.done, taskStates.notDone)
            if let previous, previous.blocks == blocks, previous.base == base,
               previous.done == taskStates.done, previous.notDone == taskStates.notDone { return }
            textView.textStorage?.setAttributedString(MarkdownPreview.rendered(blocks, base: base, taskStates: taskStates,
                                                                               loadImage: loadImage))
        }

        func textView(_ textView: NSTextView,
                      clickedOnLink link: Any,
                      at charIndex: Int) -> Bool {
            guard let url = link as? URL else { return false }
            if url.scheme == ScratchpadSupport.taskScheme {
                if let box = url.host.flatMap(Int.init) { onToggleTask?(box) }
                return true
            }
            return NSWorkspace.shared.open(url)
        }
    }
}

/// A task's checkbox as Notes draws its checklist: an empty ring, filled
/// with the accent colour and a check once the task is done. The system
/// colours resolve as the box is drawn, so it follows the light or dark
/// appearance, and `description` names which of the two it is.
final class TaskBoxAttachment: NSTextAttachment {
    let checked: Bool

    init(checked: Bool, size: CGFloat, description: String) {
        self.checked = checked
        super.init(data: nil, ofType: nil)
        // A palette lays a colour's alpha over the ring's own, which leaves
        // tertiary label at a faint 7%; hierarchical draws it as Notes does.
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: .regular)
            .applying(checked
                ? NSImage.SymbolConfiguration(paletteColors: [.white, .controlAccentColor])
                : NSImage.SymbolConfiguration(hierarchicalColor: .tertiaryLabelColor))
        let symbol = NSImage(systemSymbolName: checked ? "checkmark.circle.fill" : "circle",
                             accessibilityDescription: description)?
            .withSymbolConfiguration(configuration)
        symbol?.isTemplate = false
        image = symbol
        bounds = CGRect(x: 0, y: -(size * 0.2), width: size, height: size)
    }

    required init?(coder: NSCoder) { nil }
}

/// The preview's text view: a click on a checkbox toggles its task, and the
/// pointer over one becomes a hand, as over any button of the island.
final class TaskPreviewTextView: NSTextView {
    var onToggleTask: ((Int) -> Void)?

    // The hidden editor gives up focus when preview opens. Keep Undo and
    // Redo on its document without taking focus from another field.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        focusForUndo()
    }

    func focusForUndo() {
        guard let window, window.isKeyWindow, window.firstResponder === window else { return }
        window.makeFirstResponder(self)
    }

    private var pointerArea: NSTrackingArea?
    /// Kept while their boxes stay, so the one VoiceOver is on lives on.
    private var boxElements: [Int: BoxElement] = [:]
    /// A link element of the text view asks the view for its children to
    /// answer its own attributes, so that inner call gets the plain list.
    private var listingChildren = false

    /// A task's checkbox as VoiceOver meets it: named by its task, valued by
    /// whether it is done, and pressed as a click on it is.
    private final class BoxElement: NSAccessibilityElement {
        weak var view: TaskPreviewTextView?
        var box = 0
        var character = 0

        init(view: TaskPreviewTextView) {
            self.view = view
            super.init()
            setAccessibilityRole(.checkBox)
            setAccessibilityParent(view)
            setAccessibilityElement(true)
        }

        override func accessibilityFrame() -> NSRect {
            view?.firstRect(forCharacterRange: NSRange(location: character, length: 1), actualRange: nil) ?? .zero
        }

        override func accessibilityPerformPress() -> Bool {
            guard let toggle = view?.onToggleTask else { return false }
            toggle(box)
            return true
        }
    }

    /// The text view offers a box only as a link named by the attachment's
    /// object replacement character, so the box's link leaves the children
    /// and the box stands there as a checkbox of its own.
    override func accessibilityChildren() -> [Any]? {
        let children = super.accessibilityChildren() ?? []
        guard !listingChildren, let storage = textStorage else { return children }
        listingChildren = true
        defer { listingChildren = false }
        let text = storage.string as NSString
        var boxes: [BoxElement] = []
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let attachment = value as? TaskBoxAttachment,
                  let url = storage.attribute(.link, at: range.location, effectiveRange: nil) as? URL,
                  url.scheme == ScratchpadSupport.taskScheme, let box = url.host.flatMap(Int.init) else { return }
            let element = boxElements[box] ?? BoxElement(view: self)
            let line = text.paragraphRange(for: range)
            let task = NSRange(location: range.upperBound, length: line.upperBound - range.upperBound)
            element.box = box
            element.character = range.location
            element.setAccessibilityLabel(text.substring(with: task).trimmingCharacters(in: .whitespacesAndNewlines))
            element.setAccessibilityValue(attachment.checked ? 1 : 0)
            element.setAccessibilityValueDescription(attachment.image?.accessibilityDescription)
            boxes.append(element)
        }
        boxElements = Dictionary(boxes.map { ($0.box, $0) }, uniquingKeysWith: { first, _ in first })
        return children.filter {
            ($0 as? NSAccessibilityElement)?.accessibilityURL()?.scheme != ScratchpadSupport.taskScheme
        } + boxes
    }

    /// The text offset of the box whose checkbox is under `point`.
    private func taskBox(at point: NSPoint) -> Int? {
        guard let layout = layoutManager, let container = textContainer, let storage = textStorage,
              storage.length > 0 else { return nil }
        let origin = textContainerOrigin
        let inContainer = NSPoint(x: point.x - origin.x, y: point.y - origin.y)
        let glyph = layout.glyphIndex(for: inContainer, in: container, fractionOfDistanceThroughGlyph: nil)
        guard glyph < layout.numberOfGlyphs,
              layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).contains(inContainer)
        else { return nil }
        let character = layout.characterIndexForGlyph(at: glyph)
        guard let url = storage.attribute(.link, at: character, effectiveRange: nil) as? URL,
              url.scheme == ScratchpadSupport.taskScheme else { return nil }
        return url.host.flatMap(Int.init)
    }

    override func mouseDown(with event: NSEvent) {
        if let box = taskBox(at: convert(event.locationInWindow, from: nil)) {
            onToggleTask?(box)
        } else {
            super.mouseDown(with: event)
        }
    }

    /// NSTextView puts its text cursor back on every move over selectable
    /// text, past any cursor rect, so the pointer is set here instead, as the
    /// pointer moves and when it enters.
    private func pointer(for event: NSEvent) -> Bool {
        guard taskBox(at: convert(event.locationInWindow, from: nil)) != nil else { return false }
        NSCursor.pointingHand.set()
        return true
    }

    override func cursorUpdate(with event: NSEvent) {
        if !pointer(for: event) { super.cursorUpdate(with: event) }
    }

    override func mouseMoved(with event: NSEvent) {
        if !pointer(for: event) { super.mouseMoved(with: event) }
    }

    /// AppKit asks again whenever the view's geometry changes, so the area
    /// added last time goes before the next one, or they pile up and each
    /// pointer move runs the hit test once per area.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerArea { removeTrackingArea(pointerArea) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        pointerArea = area
    }
}

/// Settings' sidebar search, as the system draws it on macOS 26 and later:
/// a Liquid Glass capsule with the magnifier, the prompt and a clear button.
/// (The system field itself, `.searchable(placement: .sidebar)`, only lives
/// in a split view's sidebar or a toolbar, which this panel has neither of.)
private struct SidebarSearchField: View {
    @Binding var text: String
    var placeholder: String
    var height: CGFloat
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .focused($focused)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, ScratchpadView.textLeading - ScratchpadView.edgeInset)
        .frame(height: height)
        .contentShape(Capsule())
        .modifier(ScratchpadRoundButtonBackground(shape: Capsule(), interactive: false))
        .onAppear { DispatchQueue.main.async { focused = true } }
    }
}

/// A sidebar row's button: the label as it is, with no pressed dimming, so
/// a click never changes the row's hover fill.
private struct SidebarRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

/// The sidebar list's visible area: everything from the search pill's middle
/// down, plus the pill's own capsule. A row scrolling up passes behind the
/// pill and is gone once it leaves the pill's top, and never peeks out past
/// its rounded ends. The list's top sits at the pill's top edge.
private struct SidebarListClip: Shape {
    var inset: CGFloat
    var pillHeight: CGFloat

    func path(in rect: CGRect) -> Path {
        let below = Path(CGRect(x: rect.minX, y: rect.minY + pillHeight / 2,
                                width: rect.width, height: max(rect.height - pillHeight / 2, 0)))
        let pill = Path(roundedRect: CGRect(x: rect.minX + inset, y: rect.minY,
                                            width: max(rect.width - inset * 2, 0), height: pillHeight),
                        cornerRadius: pillHeight / 2, style: .continuous)
        return below.union(pill)
    }
}
