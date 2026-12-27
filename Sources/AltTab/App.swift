import AltTabObjC
import Cocoa
import Darwin
import ShortcutRecorder

final class App: NSObject {
    /// Embedded in Vorssaint: the host owns NSApplication, so `App.shared` is the host app.
    static var shared: NSApplication { NSApp }
    /// Held for the process lifetime. `static let` is lazy, so `init` has to touch it or App Nap is never
    /// disabled.
    private static let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
        reason: "Prevent App Nap to preserve responsiveness")
    /// Own defaults domain, so AltTab's keys and its "reset preferences" never touch the host's settings.
    static let bundleIdentifier = (Bundle.main.bundleIdentifier ?? "com.vorssaint.utils") + ".alttab"
    static let bundleURL = Bundle.main.bundleURL
    static let name = "AltTab"
    static let appVersion = AltTabResources.version
    static let licence = "GPL-3.0"
    static let repository = "https://github.com/lwouis/alt-tab-macos"
    static let appIcon: CGImage = {
        let url = AltTabResources.bundle.url(forResource: "app", withExtension: "png")!
        let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
        return CGImageSourceCreateImageAtIndex(source, 0, nil)!
    }()

    static var isTerminating = false
    private static var isVeryFirstSummon = true
    /// How long the panel waits for the launch inventory when the very first summon arrives before it
    /// (`showUiOrCycleSelection`). One inventory lands ~280ms after it is asked for, measured.
    private static let launchInventoryGraceInMs = 400
    private static var pendingShowSettingsWindow = false
    /// Written once and never read: AppCenter holds its delegate weakly, so this is the strong reference
    /// that keeps the crash handler alive for the process lifetime.
    private static var delayedDisplayWork: DispatchWorkItem?
    private static let switcherUiRepaintCoalescer = RepaintCoalescer()


    /// we put application code here which should be executed on init() and Preferences change
    /// The switcher UI only exists once permissions are granted. Activating a license through the
    /// `alt-tab://activate` url launches the app and can land its callback before that, so we bail
    /// instead of resetting a UI that isn't built yet (`TilesView.reset` traps on `TilesPanel.shared`).
    static func resetPreferencesDependentComponents() {
        guard TilesPanel.shared != nil else { return }
        TilesView.reset()
    }

    static func restart() {
        AltTabHost.requestRestart()
    }

    static func hideUi(_ keepPreview: Bool = false) {
        guard beginHideUi(keepPreview) else { return }
        endHideUi()
    }

    /// The part of the dismissal the user can see, with the focus the user is waiting for, so both are out
    /// before any bookkeeping. Returns false when the switcher was already hidden.
    private static func beginHideUi(_ keepPreview: Bool, focusing window: Window? = nil) -> Bool {
        MainThreadStall.step()
        Logger.debug { "active:\(SwitcherSession.isActive)" }
        guard SwitcherSession.current != nil else { return false } // already hidden
        DismissalInput.begin()
        SwitcherSession.current = nil
        // The badge read only runs while a session is open, so once this one closes its quiet period has no
        // next call left to throttle: all it can still do is delay the FIRST read of the next session by up
        // to a second. An app that cleared its badge in between was drawn with the badge it had cleared for
        // that whole second (QA DB-02).
        Applications.dockBadgeThrottler.reset()
        if let window {
            window.focus(TilesPanel.shared.orderOutOnceFronted())
        } else {
            hideTilesPanelWithoutChangingKeyWindow()
        }
        if !keepPreview {
            PreviewPanel.hide()
        }
        return true
    }

    /// Reset session state now; AppKit cleanup waits until the panel has given the keyboard back.
    private static func endHideUi(didSwitchWindow: Bool = false) {
        MainThreadStall.step()
        UsageStats.resetSession()
        ContextMenuEvents.toggle(false)
        TrackpadEvents.reset()
        TilesPanel.shared.whenOrderedOut(finishHideUi)
    }

    private static func finishHideUi() {
        MainThreadStall.step()
        // Two event-server round trips (`tapIsEnabled`, then `tapEnable`), measured at up to 8ms on
        // macOS 26.6.2. Behind the focus request rather than in front of it: the tap's callback passes Esc
        // through once `SwitcherSession.isActive` is false. The local monitor discards keys still sent here.
        KeyboardEvents.updateEscapeAbsorptionTap() // session closed: stop tapping keyDown (#5766)
        TilesView.endSearchSession()
        CursorEvents.toggle(false)
        Tooltips.hideAll()
        MainMenu.toggle(true)
    }

    /// we don't want another window to become key when the TilesPanel is hidden
    static func hideTilesPanelWithoutChangingKeyWindow() {
        SecondaryWindows.canBecomeKey = false
        TilesPanel.shared.orderOut(nil)
        SecondaryWindows.canBecomeKey = true
    }

    static func focusTarget() {
        guard SwitcherSession.isActive else { return } // already hidden
        let selectedWindow = Windows.selectedWindow()
        #if DEBUG
        CliServer.recordSelectionCommit(selectedWindow?.cgWindowId)
        #endif
        Logger.info { selectedWindow?.debugId }
        focusSelectedWindow(selectedWindow)
    }

    // periphery:ignore:parameters sender - NSMenuItem target/action signature
    @objc static func checkPermissions(_ sender: NSMenuItem) {
        showPermissionsWindow()
    }

    @objc static func supportProject() {
        NSWorkspace.shared.open(URL(string: Endpoints.supportUrl)!)
    }

    @objc static func showDebugLogsWindow() {
        initializeDebugLogsWindowIfNeeded()
        showSecondaryWindow(DebugLogsWindow.shared!)
    }

    @objc static func showSettingsWindow() {
        if let handler = AltTabHost.showSettingsHandler { handler(); return }
        guard Menubar.isInitialized else {
            pendingShowSettingsWindow = true
            return
        }
        initializeSettingsWindowIfNeeded()
        showSecondaryWindow(SettingsWindow.shared!)
        if SettingsWindow.shared!.isVisible != true {
            let window = SettingsWindow()
            showSecondaryWindow(window)
            window.orderFrontRegardless()
        }
    }

    @objc static func showAboutWindow() {
        initializeAboutWindowIfNeeded()
        showSecondaryWindow(AboutWindow.shared!)
    }

    static func showSecondaryWindow(_ window: NSWindow) {
        DismissalInput.cancel()
        NSScreen.updatePreferred()
        App.shared.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        // if the window was resized/repositioned by the user, restore the window the way it was.
        // ObjCExceptionCatcher guards a corrupt persisted frame (non-finite / out of Int32 bounds):
        // applying it throws NSInternalInconsistencyException and would abort the app (f481d5b0).
        var restored = false
        ObjCExceptionCatcher.catching { restored = window.setFrameUsingName(window.frameAutosaveName) }
        if !restored {
            NSScreen.preferred.repositionPanel(window)
            // Use the center function to continue to center, the `repositionPanel` function cannot center, it may be a system bug
            window.center()
        }
    }

    private static func initializeSettingsWindowIfNeeded() {
        if SettingsWindow.shared == nil { _ = SettingsWindow() }
    }

    private static func initializeAboutWindowIfNeeded() {
        if AboutWindow.shared == nil { _ = AboutWindow() }
    }

    private static func initializeDebugLogsWindowIfNeeded() {
        if DebugLogsWindow.shared == nil { _ = DebugLogsWindow() }
    }

    private static func initializePermissionsWindowIfNeeded() {
        if PermissionsWindow.shared == nil { _ = PermissionsWindow() }
    }

    /// `showSettingsWindow()` relies on a saved autosave frame to position the window. On first
    /// launch there's no saved frame, and `showSecondaryWindow`'s fallback centering doesn't always
    /// stick (the window has been observed at the lower-left corner). Force a center pass after
    /// showing so the user sees the window in the middle of the screen.
    static func showAndCenterSettingsWindow() {
        showSettingsWindow()
        if let window = SettingsWindow.shared {
            NSScreen.preferred.repositionPanel(window)
            window.center()
        }
    }

    static func showPermissionsWindow() {
        initializePermissionsWindowIfNeeded()
        PermissionsWindow.show()
    }

    static func showUi(_ shortcutIndex: Int) {
        showUiOrCycleSelection(shortcutIndex, true)
    }

    @objc static func showUiFromShortcut0() {
        showUi(0)
    }

    static func cycleSelection(_ direction: Direction, allowWrap: Bool = true) {
        SwitcherSession.current?.searchDiscovery.lastNavigationAt = ProcessInfo.processInfo.systemUptime
        (TilesView.scrollView?.documentView as? TilesDocumentView)?.cancelDraggingTimer()
        CursorEvents.resetDeadzone()
        if direction == .up || direction == .down {
            TilesView.navigateUpOrDown(direction, allowWrap: allowWrap)
        } else {
            Windows.cycleSelectedWindowIndex(direction.step(), allowWrap: allowWrap)
        }
    }

    static func previousWindowShortcutWithRepeatingKey() {
        cycleSelection(.trailing)
        KeyRepeatTimer.startRepeatingKeyPreviousWindow()
    }

    static func focusSelectedWindow(_ selectedWindow: Window?) {
        MainThreadStall.step()
        let missionControl = MissionControl.state()
        let window = missionControl == .inactive || missionControl == .showDesktop ? selectedWindow : nil
        guard beginHideUi(window != nil, focusing: window) else { return } // already hidden
        if let window, Preferences.cursorFollowFocus == .always || (
            Preferences.cursorFollowFocus == .differentScreen && (Spaces.screenSpacesMap.first { $0.value.contains { space in window.spaceIds.contains(space) } })?.key != NSScreen.active()?.cachedUuid()) {
            moveCursorToSelectedWindow(window)
        }
        endHideUi(didSwitchWindow: window != nil)
    }

    static func moveCursorToSelectedWindow(_ window: Window) {
        let referenceWindow = window.referenceWindowForTabbedWindow()
        guard let position = referenceWindow?.position, let size = referenceWindow?.size else { return }
        let point = CGPoint(x: position.x + size.width / 2, y: position.y + size.height / 2)
        CGWarpMouseCursorPosition(point)
    }

    static func refreshOpenUiAfterExternalEvent(_ windowsToScreenshot: [Window], windowRemoved: Bool = false,
                                              immediately: Bool = false) {
        WindowThumbnails.refreshAsync(windowsToScreenshot, .refreshUiAfterExternalEvent, windowRemoved: windowRemoved)
        let repaint = {
            guard SwitcherSession.isActive else { return }
            if !Windows.updatesBeforeShowing() { hideUi(); return }
            refreshUi(true)
        }
        if immediately { switcherUiRepaintCoalescer.requestImmediately(repaint) }
        else { switcherUiRepaintCoalescer.request(repaint) }
    }

    #if DEBUG
    static func deferRepaintsForQa(_ milliseconds: Int) {
        switcherUiRepaintCoalescer.deferRepaints(milliseconds: milliseconds)
    }
    #endif

    static func refreshUi(_ preserveScrollPosition: Bool = false) {
        MainThreadStall.step()
        guard SwitcherSession.isActive else { return }
        let preservedScrollOrigin = preserveScrollPosition ? TilesView.currentScrollOrigin() : nil
        Windows.updateSelectedWindow()
        Windows.logTileDump("refreshUi")
        guard SwitcherSession.isActive else { return }
        TilesPanel.shared.updateContents(preservedScrollOrigin)
        guard SwitcherSession.isActive else { return }
        Windows.voiceOverWindow() // at this point TileViews are assigned to the window, and ready
        guard SwitcherSession.isActive else { return }
        WindowThumbnails.previewSelectedIfNeeded()
        guard SwitcherSession.isActive else { return }
        Applications.refreshBadgesAsync()
    }

    static func showUiOrCycleSelection(_ shortcutIndex: Int, _ forceDoNothingOnRelease_: Bool) {
        guard !StartupRecovery.isRecovering else { return }
        MainThreadStall.step()
        if !SwitcherSession.isActive { DismissalInput.cancel() }
        let session = SwitcherSession.current ?? {
            let new = SwitcherSession()
            // The window set as it stood at the press. Only something ABSENT from it can be a newcomer that
            // the default pick steps over — see `SwitcherSession.windowIdsAtSummon`.
            new.windowIdsAtSummon = Set(Windows.list.map { $0.id })
            SwitcherSession.current = new
            KeyboardEvents.updateEscapeAbsorptionTap() // session opened: enable Esc keyDown tap if bound (#5585)
            return new
        }()
        session.forceDoNothingOnRelease = forceDoNothingOnRelease_
        Logger.debug { "isFirstSummon:\(session.isFirstSummon) shortcutIndex:\(shortcutIndex)" }
        UsageStats.recordTrigger(shortcutIndex)
        if session.isFirstSummon || shortcutIndex != session.shortcutIndex {
            delayedDisplayWork?.cancel()
            delayedDisplayWork = nil
            NSScreen.updatePreferred()
            let isLaunchSummon = isVeryFirstSummon
            if isVeryFirstSummon {
                Windows.endStartupOrderSeeding()
                isVeryFirstSummon = false
            }
            if !session.isFirstSummon { SearchDiscoveryHint.shared.cancel() }
            session.isFirstSummon = false
            session.shortcutIndex = shortcutIndex
            // Hide instantly so the rebuild for a different shortcut (Appearance change, layout
            // recalc) is invisible. `TilesPanel.show()` flips alpha back to 1 once everything is
            // in its final state. No-op on first summon (panel was orderOut'd with alpha=0).
            TilesPanel.shared.alphaValue = 0
            let shouldStartInSearchMode = Preferences.effectiveShortcutStyle(shortcutIndex) == .searchOnRelease
            TilesView.startSearchSession(shouldStartInSearchMode)
            if shouldStartInSearchMode {
                session.forceDoNothingOnRelease = true
            }
            if !Windows.updatesBeforeShowing() { hideUi(); return }
            Windows.setInitialSelectedAndHoveredWindowIndex()
            // Discovery lands one window at a time: a nonempty list can still omit the front app. C-01
            // caught TextEdit arriving 13ms before Finder and bypassing the empty-list grace. Wait for a
            // pending inventory too, capped so an unavailable app cannot hold the first summon forever.
            let awaitingLaunchInventory = isLaunchSummon && (Windows.list.isEmpty || WindowSurfaceInventory.isDiscoveryPending)
            if awaitingLaunchInventory { Applications.manuallyRefreshAllWindows() }
            let displayDelay = awaitingLaunchInventory
                ? DispatchTimeInterval.milliseconds(max(Preferences.windowDisplayDelayInMs, launchInventoryGraceInMs))
                : Preferences.windowDisplayDelay
            if displayDelay == DispatchTimeInterval.milliseconds(0) {
                buildUiAndShowPanel()
            } else {
                let work = DispatchWorkItem { [weak session] in
                    guard let session, SwitcherSession.current === session else { return }
                    delayedDisplayWork = nil
                    buildUiAndShowPanel(true)
                }
                delayedDisplayWork = work
                DispatchQueue.main.asyncAfter(deadline: DispatchTime.now() + displayDelay, execute: work)
            }
        } else {
            cycleSelection(.leading)
            KeyRepeatTimer.startRepeatingKeyNextWindow()
        }
    }

    static func buildUiAndShowPanel(_ listChangedSincePress: Bool = false) {
        MainThreadStall.step()
        guard SwitcherSession.isActive else { return }
        // A delayed show renders a list that was filtered at the PRESS. Windows discovered during the delay
        // are appended with `shouldShowTheUser` still at its default `true`, and the repaint that would
        // filter them is coalesced onto a trailing edge, so the first frame can draw a window the filters exclude.
        // Measured on a cold start: three tabs of a 4-tab Finder group were adopted 28ms before the grace
        // expired, and the group opened unfolded as 3 tiles, then folded a beat later (measured live).
        if listChangedSincePress, !Windows.updatesBeforeShowing() { hideUi(); return }
        Appearance.update()
        guard SwitcherSession.isActive else { return }
        TilesView.swapBackgroundViewIfNeeded()
        guard SwitcherSession.isActive else { return }
        refreshUi()
        guard SwitcherSession.isActive else { return }
        TilesPanel.shared.show()
        WindowThumbnails.previewSelectedIfNeeded()
        // enqueue the full-res Preview fetches BEFORE the thumbnail pass below, so the Preview sharpens first
        WindowThumbnails.fetchPreviewFrames()
        if TilesView.isSearchEditing {
            TilesView.enableSearchEditing()
        }
        KeyRepeatTimer.startRepeatingKeyNextWindow()
        let prioritizedIds = TilesView.windowIdsInViewport()
        WindowThumbnails.refreshAsync(Windows.list, .refreshOnlyThumbnailsAfterShowUi, prioritizedIds: prioritizedIds)
        #if DEBUG
        let shownSession = SwitcherSession.current
        // CoreAnimation cannot commit the first frame until this main-runloop turn ends.
        DispatchQueue.main.async { [weak shownSession] in
            guard let shownSession, SwitcherSession.current === shownSession else { return }
            Logger.debug { "show[firstFrameReady]" }
        }
        #endif
    }

    static func checkIfShortcutsShouldBeDisabled(_ activeWindow: Window?, _ activeApp: Application?) {
        let app = activeWindow?.application ?? activeApp!
        let isFullscreen = attendedWindowIsFullscreen(app, activeWindow)
        let shortcutsShouldBeDisabled = ExceptionMatcher.disablesShortcuts(
            app.state,
            isFullscreen: isFullscreen,
            exceptions: Preferences.exceptions)
        KeyboardEvents.toggleGlobalShortcuts(shortcutsShouldBeDisabled)
        if shortcutsShouldBeDisabled && SwitcherSession.isActive {
            hideUi()
        }
    }

    private static func attendedWindowIsFullscreen(_ app: Application, _ activeWindow: Window?) -> Bool {
        ShortcutExceptionContextResolver.isFullscreen(AttentionEngine.currentUserContext, appPid: app.pid,
            activeWindowIsFullscreen: activeWindow?.isFullscreen == true,
            windows: Windows.list.compactMap {
                guard let wid = $0.cgWindowId else { return nil }
                return FullscreenWindowEvidence(pid: $0.application.pid, wid: wid,
                    isFullscreen: $0.isFullscreen, isOnCurrentSpace: $0.spaceIds.contains(Spaces.currentSpaceId))
            })
    }

    private static var didContinueAppLaunch = false

    /// Exactly once, whatever asks. `SystemPermissions` polls every 500ms while the permissions window is
    /// up and hops its "granted" verdict to main, where `preStartupPermissionsPassed` is set, so a
    /// main-thread stall longer than one tick queues this function twice. A second run starts a second
    /// input-events thread while the first keeps running (the old RunLoop still retains the old taps'
    /// sources, so both threads get every event), and the gesture state in `TrackpadEvents` is unlocked on
    /// the grounds that one thread reaches it. Two of them segfault in `GestureTracker.prune`.
    static func continueAppLaunchAfterPermissionsAreGranted() {
        guard !didContinueAppLaunch, !StartupRecovery.isRecovering else {
            Logger.warning { "launch continuation asked for twice; ignoring" }
            return
        }
        didContinueAppLaunch = true
        Logger.info { "System permissions are granted; continuing launch" }
        BackgroundWork.start()
        NSScreen.updatePreferred()
        Appearance.update()
        TilesPanel.updateMaxPossibleThumbnailSize()
        TilesPanel.updateMaxPossibleAppIconSize()
        // Discovery starts as soon as Accessibility is granted, so windows found while the permissions window
        // still waited on Screen Recording fetched their app icon at size zero, and got none
        Set(Windows.list.map { $0.application }).forEach { $0.fetchAppIcon() }
        Menubar.initialize()
        MainMenu.create()
        _ = TilesPanel()
        _ = PreviewPanel()
        Spaces.refresh()
        Screens.refresh()
        ScreensEvents.observe()
        SystemAppearanceEvents.observe()
        SystemScrollerStyleEvents.observe()
        InputSourceEvents.observe()
        ScreenLockEvents.observe()
        SleepWakeEvents.observe()
        Applications.initialDiscovery()
        // The one initial window inventory; later ones ride events + switcher shows. It belongs here, not in
        // the WindowServer tap: the tap is installed before the permission gate, and this needs `Spaces.refresh`
        // to have run (the sweep bails on an empty Space list). Deferred a beat so it doesn't compete with the
        // rest of launch.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            // The seed is NOT fired on the next line any more. This refresh is asynchronous: measured
            // 2026-08-25, its windows land ~280ms later, so a seed here ranked an empty model and the
            // first-summon call was left doing the whole job, after that summon had already drawn.
            // `Windows.reseedZOrderDuringStartup` re-makes the guess as the windows actually arrive.
            Applications.manuallyRefreshAllWindows()
        }
        KeyboardEvents.addEventHandlers()
        guard !StartupRecovery.isRecovering else { return }
        // Evaluate the "ignore shortcuts" exception for whatever app is already frontmost at launch (#5842):
        // no didActivateApplication fires for it, so without this an app blacklisted with ignore=.always keeps
        // AltTab's shortcut registered after an auto-update relaunch until the user switches away and back.
        if let frontmostPid = Applications.frontmostPid, let frontmostApp = Applications.findOrCreate(frontmostPid) {
            checkIfShortcutsShouldBeDisabled(frontmostApp.focusedWindow, frontmostApp)
        }
        CursorEvents.observe()
        guard !StartupRecovery.isRecovering else { return }
        TrackpadEvents.observe()
        guard !StartupRecovery.isRecovering else { return }
        // With the other taps, not with `WindowServerEvents`: it needs Accessibility (`tapCreate` returns nil
        // without it) and the input-devices runloop, neither of which exists before this point.
        WindowAttentionEvents.observe()
        // Needs the AX runloop `BackgroundWork.start()` created, so it cannot go with the launch-time setup.
        AxObserverRegistry.shared.startRecoveryTicks()
        PreferencesEvents.initialize()
        #if DEBUG
        BenchmarkRunner.startIfNeeded()
        #endif
        if pendingShowSettingsWindow {
            pendingShowSettingsWindow = false
            showSettingsWindow()
        }
        #if DEBUG
        if !QAMenu.suppressed {
            QAMenu.shared = QAMenu()
            QAMenu.shared?.orderFront(nil)
            if QAMenu.openSettingsOnLaunch { App.showSettingsWindow() }
            if QAMenu.graphEnabled { DebugMenu.setEnabled(true) }
        }
        #endif
        SearchDiscoveryHint.shared.initialize()
        UsageStats.prune()
        #if DEBUG
        if QaLifecycle.enabled { QaLifecycle.finishedLaunching = true; QaLifecycle.launchCount += 1 }
        #endif
        StartupRecovery.becameReady()
        Logger.info { "Finished launching AltTab" }
    }
}

extension App {
    fileprivate(set) static var didStart = false

    /// Called by the host once, when the AltTab tool is turned on.
    static func start() {
        guard !didStart else { return }
        didStart = true
        _ = activity
        AltTabResources.registerFonts()
        Logger.initialize()
        MainThreadStall.observe()
        Logger.info { "Launching AltTab \(App.appVersion)" }
        BackgroundWork.preStart()
        AltTabHost.prepareSettingsOnFirstStart()
        Preferences.initialize()
        WindowServerEvents.observe()
        AXUIElement.setGlobalTimeout()
        LicenseManager.shared.initialize()
        SystemPermissions.ensurePermissionsAreGranted()
    }

    /// Turned off in the host: shortcuts go quiet and macOS gets ⌘⇥ back. The model keeps running, so
    /// turning it back on is instant.
    static var isSuspended = false

    static func setSuspended(_ suspended: Bool) {
        guard isSuspended != suspended else { return }
        isSuspended = suspended
        guard didStart else { return }
        if suspended { hideUi() }
        KeyboardEvents.toggleGlobalShortcuts(suspended)
        ControlsTab.toggleNativeCommandTabIfNeeded()
    }

    /// Called by the host when it quits: native ⌘⇥ is a persisted symbolic hotkey, so it must come back.
    static func stop() {
        guard didStart else { return }
        isTerminating = true
        setNativeCommandTabEnabled(true)
        UsageStats.flushNow()
        makeSureAllCapturesAreFinished()
    }
}

func makeSureAllCapturesAreFinished() {
    ActiveWindowCaptures.beginTermination()
    let timeout = 5.0
    let startTime = DispatchTime.now()
    var elapsedTime = 0.0
    while ActiveWindowCaptures.value() > 0 && elapsedTime <= timeout {
        Thread.sleep(forTimeInterval: 0.1)
        elapsedTime = Double(DispatchTime.now().uptimeNanoseconds - startTime.uptimeNanoseconds) / 1_000_000_000
    }
}

enum RefreshCausedBy {
    case refreshOnlyThumbnailsAfterShowUi
    case refreshUiAfterExternalEvent
}
