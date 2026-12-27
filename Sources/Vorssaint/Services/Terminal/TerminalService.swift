// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Carbon.HIToolbox
import Combine
import SwiftTerm
import SwiftUI

/// A pop-up terminal on a shortcut (Hyper+T by default). The window is the
/// teleprompter's: a titled clear panel on the HUD backdrop that never
/// activates Vorssaint. The shell lives as long as the app, so hiding the
/// window leaves whatever runs in it running; `exit` hides the window and the
/// next show starts a fresh shell. ⌘T hangs up whatever runs (Claude included)
/// and starts a fresh shell on a clean screen in the open window.
final class TerminalService: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = TerminalService()

    @Published private(set) var shortcutRegistrationFailed = false

    private let hotkey = QuickToolHotkey(id: 92)
    private var panel: NSPanel?
    private var terminalView: LocalProcessTerminalView?
    private var backdrop: NSHostingView<TerminalBackdrop>?
    private var buttonInset: WindowButtonInset?
    private var keyMonitor: Any?
    private var localClickMonitor: Any?
    private var outsideClickMonitor: Any?
    private var appearanceObservation: NSKeyValueObservation?
    private var shellRunning = false
    /// Set while ⌘T waits for the old shell to end; the new one starts then.
    private var restartPending = false
    /// SwiftTerm's delegate protocol is main-actor bound; a separate object
    /// keeps that from spreading to the service.
    private lazy var shellDelegate = ShellDelegate { [weak self] in self?.shellEnded() }

    static let cornerRadius: CGFloat = 16
    /// One inset for everything: the traffic lights sit this far from the left
    /// and top edges, and the text this far from the left, right and bottom.
    static let edgeInset: CGFloat = 14
    /// Between the bottom of the traffic lights and the first line of text.
    static let buttonGap: CGFloat = 12

    private var strings: TerminalStrings { FeatureStrings.terminal(L10n.shared.language) }

    private override init() {
        super.init()
        hotkey.onPress = { [weak self] in self?.toggle() }
    }

    func syncWithPreferences() {
        let available = AppFeature.terminal.isAvailable
        let enabled = available
            && UserDefaults.standard.bool(forKey: DefaultsKey.terminalShortcutEnabled)
        let shortcut = GlobalShortcut.saved(for: DefaultsKey.terminalShortcut,
                                            fallback: .terminalDefault)
        shortcutRegistrationFailed = !hotkey.sync(enabled: enabled, shortcut: shortcut,
                                                  storageKey: DefaultsKey.terminalShortcut)
        if !available {
            hide()
            endShell()
            panel = nil
            terminalView = nil
        }
    }

    func suspend() {
        hotkey.unregister()
        hide()
        endShell()
    }

    var isVisible: Bool { panel?.isVisible == true }

    /// Visible but not key, the shortcut brings it forward instead of hiding it.
    func toggle() {
        if TerminalSupport.Style.saved == .app {
            hide()
            toggleTerminalApp()
            return
        }
        if isVisible, panel?.isKeyWindow == true {
            hide()
        } else {
            show()
        }
    }

    func show() {
        guard AppFeature.terminal.isAvailable else { return }
        let panel = ensurePanel()
        if !isVisible { installMonitors(for: panel) }
        // Also when it is up but not key: it follows to the screen in use.
        placeOnFocusedScreen(panel)
        applyWindowPreferences(to: panel)
        if !shellRunning { startShell() }
        panel.orderFrontRegardless()
        panel.makeKey()
        if let terminalView { panel.makeFirstResponder(terminalView) }
    }

    /// The native mode: Terminal.app comes forward (opening a window if it has
    /// none), or hides when it is already in front.
    private func toggleTerminalApp() {
        let bundleID = "com.apple.Terminal"
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first,
           running.isActive {
            running.hide()
            return
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }

    func hide() {
        guard let panel, panel.isVisible else { return }
        removeMonitors()
        panel.orderOut(nil)
    }

    // MARK: - Shell

    private func startShell() {
        guard let terminalView else { return }
        let environment = ProcessInfo.processInfo.environment
        let shell = TerminalSupport.shellPath(environment: environment,
                                              isExecutable: { FileManager.default.isExecutableFile(atPath: $0) })
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        shellRunning = true
        terminalView.startProcess(executable: shell,
                                  args: [],
                                  environment: TerminalSupport.environment(from: environment, home: home),
                                  execName: TerminalSupport.loginExecName(for: shell),
                                  currentDirectory: home)
    }

    private func endShell() {
        guard shellRunning else { return }
        restartPending = false
        hangUp()
    }

    /// A fresh shell on a clean screen. The old one has to end first (SwiftTerm
    /// refuses a new process until then), so the new one starts in `shellEnded`.
    func restartShell() {
        guard let terminalView else { return }
        guard shellRunning else {
            terminalView.resetToInitialState()
            startShell()
            return
        }
        restartPending = true
        hangUp()
    }

    /// What closing a Terminal tab does: SIGHUP, which a login zsh passes on to
    /// its jobs (an interactive shell ignores the SIGTERM `terminate()` sends).
    /// SIGKILL follows if the shell is still there a moment later.
    private func hangUp() {
        guard let terminalView else { return }
        let pid = terminalView.process.shellPid
        guard pid > 0 else {
            terminalView.terminate()
            return
        }
        kill(pid, SIGHUP)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.shellRunning,
                  self.terminalView?.process.shellPid == pid else { return }
            kill(pid, SIGKILL)
        }
    }

    /// `exit` (or the shell dying) puts the window away like closing a tab;
    /// the next show starts a new shell on a clean screen. After ⌘T the new
    /// shell starts straight away in the open window.
    private func shellEnded() {
        shellRunning = false
        terminalView?.resetToInitialState()
        if restartPending {
            restartPending = false
            startShell()
        } else {
            hide()
        }
    }

    private final class ShellDelegate: LocalProcessTerminalViewDelegate {
        let onEnd: () -> Void
        nonisolated init(onEnd: @escaping () -> Void) { self.onEnd = onEnd }
        func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
        func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func processTerminated(source: TerminalView, exitCode: Int32?) {
            DispatchQueue.main.async { self.onEnd() }
        }
    }

    // MARK: - Window

    private final class KeyableTerminalPanel: OverlayPanel {
        override var canBecomeKey: Bool { true }
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let size = NSSize(width: 480, height: 480)
        let panel = KeyableTerminalPanel(contentRect: NSRect(origin: .zero, size: size),
                                         styleMask: [.titled, .closable, .resizable,
                                                     .fullSizeContentView, .nonactivatingPanel],
                                         backing: .buffered,
                                         defer: false)
        panel.settingsFeature = .terminal
        panel.title = strings.pageTitle
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.minSize = NSSize(width: 360, height: 200)
        panel.delegate = self
        panel.standardWindowButton(.zoomButton)?.isEnabled = false

        let container = NSView(frame: NSRect(origin: .zero, size: size))
        container.autoresizingMask = [.width, .height]
        let backdrop = NSHostingView(rootView: TerminalBackdrop(opacity: Self.backgroundOpacity))
        backdrop.frame = container.bounds
        backdrop.autoresizingMask = [.width, .height]
        container.addSubview(backdrop)

        let terminalView = LocalProcessTerminalView(frame: container.bounds)
        terminalView.autoresizingMask = [.width, .height]
        terminalView.processDelegate = shellDelegate
        // Option types characters (@, $, {, [, | on a Danish layout) instead
        // of acting as Meta, as in Terminal.app.
        terminalView.optionAsMetaKey = false
        terminalView.font = Self.font(size: Self.fontSize)
        container.addSubview(terminalView)

        panel.contentView = container
        self.panel = panel
        self.terminalView = terminalView
        self.backdrop = backdrop
        applyColors()
        appearanceObservation = panel.observe(\.effectiveAppearance) { [weak self] _, _ in
            DispatchQueue.main.async { self?.applyColors() }
        }
        buttonInset = WindowButtonInset(window: panel, inset: Self.edgeInset)
        layoutTerminal()
        return panel
    }

    private static var fontSize: CGFloat {
        CGFloat(TerminalSupport.sanitizedFontSize(UserDefaults.standard.double(forKey: DefaultsKey.terminalFontSize)))
    }

    private static var backgroundOpacity: Double {
        TerminalSupport.sanitizedOpacity(UserDefaults.standard.double(forKey: DefaultsKey.terminalBackgroundOpacity))
    }

    private static func font(size: CGFloat) -> NSFont {
        NSFont(name: "SF Mono", size: size)
            ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    private func applyWindowPreferences(to panel: NSPanel) {
        let hidden = !(UserDefaults.standard.object(forKey: DefaultsKey.terminalShowsWindowButtons) as? Bool ?? true)
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(kind)?.isHidden = hidden
        }
        layoutTerminal()
        backdrop?.rootView = TerminalBackdrop(opacity: Self.backgroundOpacity)
        let size = Self.fontSize
        if let terminalView, terminalView.font.pointSize != size {
            terminalView.font = Self.font(size: size)
        }
    }

    /// The text keeps the window's edge inset on three sides and starts a
    /// clear gap under the traffic lights (or at the inset without them).
    private func layoutTerminal() {
        guard let panel, let terminalView, let container = terminalView.superview else { return }
        let close = panel.standardWindowButton(.closeButton)
        let buttonsShown = close.map { !$0.isHidden } ?? false
        let top = buttonsShown
            ? Self.edgeInset + (close?.frame.height ?? 14) + Self.buttonGap
            : Self.edgeInset
        let bounds = container.bounds
        let frame = NSRect(x: Self.edgeInset,
                           y: Self.edgeInset,
                           width: max(bounds.width - Self.edgeInset * 2, 0),
                           height: max(bounds.height - top - Self.edgeInset, 0))
        if terminalView.frame != frame { terminalView.frame = frame }
    }

    func windowPreferencesDidChange() {
        if TerminalSupport.Style.saved == .app { hide() }
        guard let panel else { return }
        applyWindowPreferences(to: panel)
    }

    /// Text and palette follow the window's light or dark look; the default
    /// background stays clear so the HUD backdrop shows through.
    private func applyColors() {
        guard let panel, let terminalView else { return }
        let dark = panel.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        terminalView.installColors(dark ? Self.darkPalette : Self.lightPalette)
        terminalView.nativeForegroundColor = dark
            ? NSColor(white: 0.92, alpha: 1)
            : NSColor(white: 0.12, alpha: 1)
        terminalView.nativeBackgroundColor = NSColor(white: dark ? 0 : 1, alpha: 0)
        terminalView.caretColor = dark ? NSColor(white: 0.85, alpha: 1) : NSColor(white: 0.25, alpha: 1)
        terminalView.selectedTextBackgroundColor = NSColor.selectedTextBackgroundColor
    }

    private static func palette(_ hex: [UInt32]) -> [SwiftTerm.Color] {
        hex.map {
            SwiftTerm.Color(red8: UInt16(($0 >> 16) & 0xFF),
                            green8: UInt16(($0 >> 8) & 0xFF),
                            blue8: UInt16($0 & 0xFF))
        }
    }

    // Readable on the dark glass: no navy blue, no near-black grey.
    private static let darkPalette = palette([
        0x3A3A3C, 0xFF6B60, 0x5DD879, 0xF5C451, 0x5EA1FF, 0xD088F5, 0x5FD3E0, 0xD8D8DC,
        0x8E8E93, 0xFF8A80, 0x7EE89A, 0xFFD875, 0x82B8FF, 0xE0A6FA, 0x86E3EE, 0xFFFFFF,
    ])
    // Readable on the light glass: deeper hues, yellow turned ochre.
    private static let lightPalette = palette([
        0x1C1C1E, 0xC4271C, 0x1E8A3A, 0x9A6A00, 0x1F5FD1, 0x9535C2, 0x0E7F8C, 0x8E8E93,
        0x636366, 0xE0362B, 0x26A647, 0xB37D00, 0x2F74F0, 0xAD4BDB, 0x13979F, 0x3A3A3C,
    ])

    /// Centred on the screen being worked on (the front window's, else the
    /// pointer's), like the scratchpad. A spot the user dragged it to on that
    /// same screen is kept.
    private func placeOnFocusedScreen(_ panel: NSPanel) {
        guard let screen = NSScreen.withFocus ?? NSScreen.screens.first else { return }
        if panel.frame.origin != .zero, panel.screen?.displayID == screen.displayID { return }
        let target = screen.visibleFrame
        let size = panel.frame.size
        panel.setFrame(NSRect(x: (target.midX - size.width / 2).rounded(),
                              y: (target.midY - size.height / 2).rounded(),
                              width: size.width,
                              height: size.height),
                       display: true,
                       animate: false)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        hide()
        return false
    }

    /// Like the scratchpad: a click anywhere outside the window puts it
    /// away (Settings › Terminal can keep it floating instead). Read at click
    /// time, so flipping it takes effect on an open window.
    private var closesOnClickOutside: Bool {
        UserDefaults.standard.bool(forKey: DefaultsKey.terminalHidesOnDeactivate)
    }

    /// A click on the window's own edge (its resize border) still belongs to it.
    private static func mouseIsInside(_ panel: NSPanel) -> Bool {
        panel.frame.insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation)
    }

    // MARK: - Keyboard

    private func installMonitors(for panel: NSPanel) {
        removeMonitors()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak panel] event in
            guard let self, let panel, event.window === panel else { return event }
            return self.handleKey(event) ? nil : event
        }
        let mouseEvents: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: mouseEvents) { [weak self, weak panel] event in
            guard let self, let panel, panel.isVisible, self.closesOnClickOutside else { return event }
            if event.window !== panel, !Self.mouseIsInside(panel) { self.hide() }
            return event
        }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: mouseEvents) { [weak self, weak panel] event in
            guard let self, let panel, panel.isVisible, self.closesOnClickOutside else { return }
            if event.windowNumber != panel.windowNumber, !Self.mouseIsInside(panel),
               !AssistiveKeyboard.ownsCocoaPoint(NSEvent.mouseLocation) {
                self.hide()
            }
        }
    }

    private func removeMonitors() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if let localClickMonitor {
            NSEvent.removeMonitor(localClickMonitor)
            self.localClickMonitor = nil
        }
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
            self.outsideClickMonitor = nil
        }
    }

    /// The window's own ⌘ keys; everything else, Esc included, goes to the shell.
    private func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard flags == .command || flags == [.command, .shift], let terminalView else { return false }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "w":
            hide()
        case "t":
            restartShell()
        case "c":
            terminalView.copy(self)
        case "v":
            terminalView.paste(self)
        case "a":
            terminalView.selectAll(self)
        case "k":
            terminalView.clearScrollback()
            terminalView.send(data: ArraySlice([0x0C])) // ^L: the shell redraws its prompt on a clean screen
        case "=", "+":
            stepFontSize(by: 1)
        case "-":
            stepFontSize(by: -1)
        case "0":
            setFontSize(TerminalSupport.defaultFontSize)
        default:
            return false
        }
        return true
    }

    private func stepFontSize(by step: Double) {
        setFontSize(Double(Self.fontSize) + step)
    }

    private func setFontSize(_ size: Double) {
        UserDefaults.standard.set(TerminalSupport.sanitizedFontSize(size), forKey: DefaultsKey.terminalFontSize)
        windowPreferencesDidChange()
    }
}

/// The scratchpad's backdrop at the terminal's corner radius.
struct TerminalBackdrop: View {
    var opacity: Double

    var body: some View {
        HUDBackdrop(cornerRadius: TerminalService.cornerRadius, contrast: .high, opacity: opacity)
            .ignoresSafeArea()
    }
}
