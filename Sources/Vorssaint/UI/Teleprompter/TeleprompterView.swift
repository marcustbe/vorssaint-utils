// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

/// The teleprompter window, built like the scratchpad: the text from the top
/// down, everything else in a footer. Editing shows the script as plain text
/// with the actions, word count and Play; prompting shows it large and
/// scrolling, with edit, restart, speed, time left and play/pause.
struct TeleprompterView: View {
    @ObservedObject private var service = TeleprompterService.shared
    @AppStorage(DefaultsKey.teleprompterSpeed) private var speed = TeleprompterSupport.defaultSpeed
    @AppStorage(DefaultsKey.teleprompterTextSize) private var promptTextSize = TeleprompterSupport.defaultTextSize
    @AppStorage(DefaultsKey.teleprompterEditTextSize) private var storedEditTextSize = TeleprompterSupport.defaultEditTextSize
    @AppStorage(DefaultsKey.teleprompterMirror) private var mirror = false
    @AppStorage(DefaultsKey.teleprompterCountdown) private var countsDown = true
    @AppStorage(DefaultsKey.teleprompterReadingLine) private var showsReadingLine = true
    @AppStorage(DefaultsKey.teleprompterSkipBlankLines) private var skipsBlankLines = true
    @AppStorage(DefaultsKey.teleprompterShowsWindowButtons) private var showsWindowButtons = true
    @AppStorage(DefaultsKey.teleprompterBackgroundOpacity) private var backgroundOpacity = TeleprompterSupport.defaultBackgroundOpacity
    @Environment(\.colorScheme) private var colorScheme
    @State private var dialog: Dialog?
    @State private var renameDraft = ""
    @FocusState private var searchFocused: Bool
    @State private var lastPointer = CGPoint.zero

    private enum Dialog {
        case rename(ScratchpadPad)
        case close(ScratchpadPad)
    }

    static let cornerRadius: CGFloat = 26
    static let textLeading: CGFloat = 19
    private static let editorInset = NSSize(width: textLeading - PlainTextEditor.lineFragmentPadding, height: 12)
    private static let footerHeight: CGFloat = 48
    /// Where the eyes rest: a third of the way down, close to the camera.
    static let readingFraction: CGFloat = 0.33

    private var text: TeleprompterStrings { FeatureStrings.teleprompter(.enUS) }
    private var editTextSize: CGFloat { CGFloat(TeleprompterSupport.sanitizedEditTextSize(storedEditTextSize)) }
    private var isEmpty: Bool { service.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var hidesEditor: Bool { service.isPrompting || service.isBrowsing }

    private static func topInset(showsWindowButtons: Bool) -> CGFloat {
        showsWindowButtons ? 35 : 6
    }
    private var topInset: CGFloat { Self.topInset(showsWindowButtons: showsWindowButtons) }

    var body: some View {
        ZStack(alignment: .top) {
            editor
            if service.isPrompting {
                prompter
            }
            if service.isBrowsing {
                browser
                    .padding(.top, topInset)
                    .padding(.bottom, Self.footerHeight)
            }
            VStack(spacing: 0) {
                if service.saveFailed {
                    Label(text.saveFailed, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 10.5)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Self.textLeading).padding(.vertical, 6)
                        .padding(.top, topInset)
                }
                Spacer(minLength: 0)
                footer
            }
            if let count = service.countdown {
                Text("\(count)")
                    .font(.system(size: 96, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            }
        }
        .frame(minWidth: 360, maxWidth: .infinity, minHeight: 220, maxHeight: .infinity)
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
        .ignoresSafeArea()
        .onChange(of: showsWindowButtons) { _, shows in
            Self.applyScrollInsets(to: service.textScrollView, showsWindowButtons: shows)
            service.windowPreferencesDidChange()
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
                Button(text.closeScript, role: .destructive) {
                    _ = service.closePad(pad.id)
                    dismissDialog()
                }
            case nil:
                EmptyView()
            }
        } message: {
            if case .close(let pad) = dialog {
                Text(String(format: text.deleteScriptMessageFormat, pad.name))
            }
        }
        .onChange(of: service.keyboardCloseSelectedPadSerial) { _, _ in
            guard let selectedPad else { return }
            requestClose(selectedPad)
        }
        .onChange(of: service.isBrowsing) { _, browsing in
            if browsing {
                lastPointer = NSEvent.mouseLocation
                searchFocused = true
            } else {
                searchFocused = false
                service.focusTextAfterBrowsing()
            }
        }
    }

    // MARK: - Editing

    private var editor: some View {
        PlainTextEditor(text: $service.text,
                        fontSize: editTextSize,
                        textColor: .labelColor,
                        textContainerInset: Self.editorInset,
                        usesFindBar: true,
                        isActive: !hidesEditor,
                        onCreate: {
                            TeleprompterService.shared.registerTextView($0)
                            Self.applyScrollInsets(to: $0.enclosingScrollView,
                                                   showsWindowButtons: TeleprompterService.showsWindowButtons)
                        })
            .opacity(hidesEditor ? 0 : 1)
            .allowsHitTesting(!hidesEditor)
            .accessibilityHidden(hidesEditor)
            .overlay(alignment: .topLeading) {
                if service.text.isEmpty, !hidesEditor {
                    Text(text.placeholder)
                        .font(.system(size: editTextSize))
                        .foregroundStyle(.tertiary)
                        .padding(.leading, Self.editorInset.width + PlainTextEditor.lineFragmentPadding)
                        .padding(.top, topInset + Self.editorInset.height)
                        .allowsHitTesting(false)
                }
            }
    }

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

    // MARK: - Prompting

    private var prompter: some View {
        GeometryReader { geometry in
            let line = geometry.size.height * Self.readingFraction
            ZStack(alignment: .topLeading) {
                TeleprompterPrompter(text: TeleprompterSupport.promptText(service.text,
                                                                          skipsBlankLines: skipsBlankLines),
                                     fontSize: CGFloat(TeleprompterSupport.sanitizedTextSize(promptTextSize)),
                                     pointsPerSecond: TeleprompterSupport.pointsPerSecond(speed: speed,
                                                                                          textSize: promptTextSize),
                                     isPlaying: service.isPlaying,
                                     readingFraction: Self.readingFraction)
                    .scaleEffect(x: mirror ? -1 : 1, y: 1)
                if showsReadingLine {
                    readingMarks
                        .frame(width: geometry.size.width, height: 14)
                        .offset(y: line - 7)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    /// Two small arrowheads at the window's edges, pointing at the line.
    private var readingMarks: some View {
        HStack {
            Image(systemName: "arrowtriangle.right.fill")
            Spacer()
            Image(systemName: "arrowtriangle.left.fill")
        }
        .font(.system(size: 11))
        .foregroundStyle(Color.accentColor.opacity(0.85))
        .padding(.horizontal, 8)
    }

    // MARK: - Footer

    private var footer: some View {
        ZStack {
            if !service.isBrowsing {
                if service.isPrompting { speedCapsule } else { editStats }
            }
            HStack(spacing: 8) {
                if service.isPrompting {
                    promptCapsule
                } else {
                    actionsCapsule
                }
                Spacer()
                if service.isPrompting, !service.isBrowsing {
                    Text(String(format: text.leftFormat, TeleprompterSupport.clock(
                        TeleprompterSupport.timeLeft(remainingPoints: service.remainingPoints,
                                                     speed: speed, textSize: promptTextSize))))
                        .font(.system(size: 12.5))
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                        .allowsHitTesting(false)
                }
                if !service.isBrowsing { playButton }
            }
        }
        .padding(8)
        .frame(height: Self.footerHeight)
        .background(TeleprompterDragHandle())
        .opacity(service.showsChrome || service.countdown != nil ? 1 : 0)
        .animation(.easeOut(duration: 0.15), value: service.showsChrome)
    }

    private var editStats: some View {
        Group {
            if !isEmpty {
                let words = ScratchpadSupport.wordCount(service.text)
                let wordLabel = words == 1 ? text.wordCountOne : String(format: text.wordCountFormat, words)
                Text("\(wordLabel) · \(String(format: text.readTimeFormat, TeleprompterSupport.clock(TeleprompterSupport.readingTime(words: words))))")
                    .font(.system(size: 12.5))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                    .allowsHitTesting(false)
            }
        }
    }

    private var actionsCapsule: some View {
        HStack(spacing: 0) {
            actionsMenu
            iconButton(service.isBrowsing ? "rectangle.on.rectangle.angled.fill" : "rectangle.on.rectangle.angled",
                       label: text.browseScripts, help: "\(text.browseScripts) (⌘P)") {
                service.toggleBrowse()
            }
            iconButton("plus", label: text.newScript, help: "\(text.newScript) (⌘T)") {
                service.endBrowsing()
                service.createPad()
            }
        }
        .padding(.horizontal, 2)
        .modifier(ScratchpadRoundButtonBackground(shape: Capsule(), interactive: false))
    }

    private var promptCapsule: some View {
        HStack(spacing: 0) {
            iconButton("pencil", label: text.edit, help: "\(text.edit) (Esc)") {
                service.stopPrompting()
            }
            iconButton("backward.end.fill", label: text.restart, help: "\(text.restart) (⌘↑)") {
                service.restart()
            }
        }
        .padding(.horizontal, 2)
        .modifier(ScratchpadRoundButtonBackground(shape: Capsule(), interactive: false))
    }

    private var speedCapsule: some View {
        HStack(spacing: 0) {
            iconButton("minus", label: text.slower, help: "\(text.slower) (↓)") {
                service.stepSpeed(by: -TeleprompterSupport.speedStep)
            }
            .disabled(speed <= TeleprompterSupport.speedRange.lowerBound)
            Text(TeleprompterSupport.speedLabel(speed))
                .font(.system(size: 13, weight: .medium))
                .monospacedDigit()
                .frame(minWidth: 34)
                .help(text.speed)
                .accessibilityLabel("\(text.speed) \(TeleprompterSupport.speedLabel(speed))")
            iconButton("plus", label: text.faster, help: "\(text.faster) (↑)") {
                service.stepSpeed(by: TeleprompterSupport.speedStep)
            }
            .disabled(speed >= TeleprompterSupport.speedRange.upperBound)
        }
        .padding(.horizontal, 2)
        .modifier(ScratchpadRoundButtonBackground(shape: Capsule(), interactive: false))
    }

    private var playButton: some View {
        let running = service.isPlaying || service.countdown != nil
        let label = service.isPrompting ? (running ? text.pause : text.play) : text.startPrompting
        return Button {
            service.togglePlaying()
        } label: {
            Image(systemName: running ? "pause.fill" : "play.fill")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Color.primary)
                .frame(width: 32, height: 32)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .modifier(ScratchpadRoundButtonBackground(shape: Circle()))
        .disabled(isEmpty)
        .help(service.isPrompting ? "\(label) (Space)" : "\(label) (⌘↩)")
        .accessibilityLabel(label)
    }

    private var actionsMenu: some View {
        Menu {
            Button(service.isPrompting ? text.edit : text.startPrompting) {
                service.togglePrompting()
            }
            .disabled(isEmpty)
            Divider()
            Toggle(text.mirror, isOn: $mirror)
            Toggle(text.countdown, isOn: $countsDown)
            Toggle(text.readingLine, isOn: $showsReadingLine)
            Toggle(text.skipBlankLines, isOn: $skipsBlankLines)
            Divider()
            Button(text.copyAll) {
                service.copyAll()
                QuickToolHUD.show(icon: "doc.on.doc", message: text.copied)
            }
            .disabled(isEmpty)
            Button(text.exportAction) { service.exportText() }
                .disabled(isEmpty)
            Divider()
            if let selectedPad {
                Button(text.renameScript) { presentRename(selectedPad) }
            }
            Button(text.clearAction) { service.clear() }
                .disabled(service.text.isEmpty)
            if let selectedPad {
                Button(text.closeScript, role: .destructive) { requestClose(selectedPad) }
                    .disabled(!service.canClosePad)
            }
        } label: {
            footerIcon("command")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(text.actions)
        .accessibilityLabel(text.actions)
    }

    private func footerIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(Color.primary)
            .frame(width: 30, height: 32)
            .contentShape(Rectangle())
    }

    private func iconButton(_ symbol: String, label: String, help: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) { footerIcon(symbol) }
            .buttonStyle(.plain)
            .help(help)
            .accessibilityLabel(label)
    }

    // MARK: - Browse

    private var browser: some View {
        let results = service.browseResults
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField(text.searchScripts, text: $service.browseQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .focused($searchFocused)
            }
            .padding(.horizontal, Self.textLeading)
            .frame(height: 40)
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 1)
                .padding(.horizontal, 16)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(results) { pad in
                            browseRow(pad).id(pad.id)
                        }
                    }
                    .padding(8)
                }
                .onChange(of: service.browseSelection) { _, selection in
                    guard let selection else { return }
                    proxy.scrollTo(selection)
                }
            }
            .overlay {
                if results.isEmpty {
                    Text(text.noScriptsFound)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .onAppear { searchFocused = true }
    }

    private func browseRow(_ pad: ScratchpadPad) -> some View {
        let selected = service.browseSelection == pad.id
        return Button {
            service.openFromBrowse(pad.id)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title(of: pad))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(subtitle(of: pad))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? rowSelectionFill : Color.clear)
            }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            let pointer = NSEvent.mouseLocation
            guard hovering, pointer != lastPointer else { return }
            lastPointer = pointer
            service.selectInBrowse(pad.id)
        }
        .contextMenu {
            Button(text.renameScript) { presentRename(pad) }
            Button(text.closeScript, role: .destructive) { requestClose(pad) }
                .disabled(!service.canClosePad)
        }
        .accessibilityLabel(title(of: pad))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var rowSelectionFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.1) : Color.black.opacity(0.07)
    }

    /// Edit time, words and how long it takes to read.
    private func subtitle(of pad: ScratchpadPad) -> String {
        let count = ScratchpadSupport.wordCount(pad.text)
        let words = count == 1 ? text.wordCountOne : String(format: text.wordCountFormat, count)
        let time = TeleprompterSupport.clock(TeleprompterSupport.readingTime(words: count))
        guard let modified = pad.modifiedAt else { return "\(words) · \(time)" }
        return "\(editTime(modified)) · \(words) · \(time)"
    }

    private func editTime(_ date: Date) -> String {
        let calendar = Calendar.current
        let formatter = DateFormatter()
        if calendar.isDateInToday(date) {
            formatter.timeStyle = .short
        } else if calendar.isDateInYesterday(date) {
            formatter.dateStyle = .medium
            formatter.doesRelativeDateFormatting = true
        } else if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                                     to: calendar.startOfDay(for: Date())).day, days < 7 {
            formatter.setLocalizedDateFormatFromTemplate("EEEE")
        } else {
            formatter.setLocalizedDateFormatFromTemplate("d MMM yyyy")
        }
        return formatter.string(from: date)
    }

    // MARK: - Scripts

    private var selectedPad: ScratchpadPad? {
        service.pads.first(where: { $0.id == service.selectedPadID })
    }

    private func title(of pad: ScratchpadPad) -> String {
        ScratchpadSupport.displayTitle(of: pad, defaultName: text.scriptName)
    }

    private var dialogTitle: String {
        switch dialog {
        case .rename: return text.renameScript
        case .close: return text.closeScript
        case nil: return ""
        }
    }

    private var dialogIsPresented: Binding<Bool> {
        Binding(get: { dialog != nil }, set: { if !$0 { dismissDialog() } })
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

/// Empty footer space moves the window, as a title bar would.
private struct TeleprompterDragHandle: NSViewRepresentable {
    final class HandleView: NSView {
        override func mouseDown(with event: NSEvent) {
            TeleprompterService.shared.dragWindow(with: event)
        }
    }

    func makeNSView(context: Context) -> HandleView { HandleView() }
    func updateNSView(_ nsView: HandleView, context: Context) {}
}
