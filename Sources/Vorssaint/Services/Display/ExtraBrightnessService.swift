// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Metal
import QuartzCore

/// Pushes the built-in XDR display past its regular maximum brightness by
/// using the panel's HDR headroom for everything on screen.
///
/// Mechanism: a one-pixel window keeps presenting extended range content,
/// which is what makes macOS engage the panel's headroom, and the display's
/// gamma table is scaled above 1.0 so every pixel the window server outputs
/// lands in the extended range the panel reserves for HDR: whites get
/// brighter, blacks stay black, contrast is preserved. The factor starts as
/// a small boost and ramps up as the reported headroom rises.
///
/// The gamma table applies after the window server has composited the whole
/// picture, so nothing on screen can interrupt it. The boost used to be a
/// screen-sized "multiply" overlay window instead, and that blend dropped
/// out for as long as a Liquid Glass panel such as AltTab's switcher was up
/// (the headroom and overlay stayed live throughout, measured 2026-11-14).
///
/// macOS controls the panel: thermal or power pressure can shrink the
/// headroom at any time and the poll adapts. Quartz puts the system gamma
/// table back when the process exits (verified 2026-11-19), so no display
/// state can outlive a crash. No windows, timers or observers exist while
/// the feature is off.
final class ExtraBrightnessService: ObservableObject {
    static let shared = ExtraBrightnessService()

    /// A built-in display with EDR headroom exists (feature can work here).
    @Published private(set) var supported = false
    /// The boost is currently visible on the panel.
    @Published private(set) var boosting = false

    /// A one-pixel corner window of plain extended range content: it is what
    /// makes macOS engage the panel's headroom (verified on this hardware).
    /// Its layer keeps re-presenting on every poll tick: macOS only sustains
    /// the headroom while extended range content keeps being presented, and
    /// revokes it about a second after the last present (the boost visibly
    /// dropped out on XDR hardware when only the first frame was shown).
    private var triggerWindow: NSWindow?
    private var triggerLayer: CAMetalLayer?
    /// A Space of the trigger's own (the island's helper), so it belongs to
    /// no desktop and Mission Control never counts it (#3292). Rebuilt with
    /// the window, which must join before it first shows. Nil when the
    /// symbols are missing: the window then stays on every desktop.
    private var overlaySpace: NotchOverlaySpace?
    private var metalDevice: MTLDevice?
    private var commandQueue: MTLCommandQueue?
    private var pollTimer: Timer?
    private var screenObserver: NSObjectProtocol?
    private var workspaceObservers: [NSObjectProtocol] = []
    /// While the screens sleep the compositor stops recycling drawables and
    /// nextDrawable would stall the main thread, so presents pause and a
    /// fresh render happens on wake.
    private var screensAsleep = false
    /// The factor currently on screen, moved one smoothing step per tick
    /// toward the instantaneous target (see the ramp constants in
    /// ExtraBrightnessSupport): the grant wobbles while HDR video plays and
    /// rendering it raw flashed the whole screen in visible steps.
    private var renderedFactor = 1.0
    /// Consecutive poll ticks that read no engaged headroom.
    private var disengagedTicks = 0
    /// The display's own gamma table, read before the boost first applies and
    /// again whenever something else (a colour profile change, a display
    /// reconfiguration) replaces the live table. Nil while no boost is on.
    private var gammaBaseline: ExtraBrightnessSupport.GammaTable?
    /// The table this service last wrote, to tell its own boost apart from a
    /// table macOS or another app put there since.
    private var appliedGamma: ExtraBrightnessSupport.GammaTable?
    /// The display the trigger was built for. Fullscreen video makes the
    /// same panel re-announce itself (refresh rate and EDR mode changes);
    /// those must reuse the live windows, not rebuild them.
    private var overlayDisplayID: UInt32?

    private init() {}

    func syncWithPreferences() {
        refreshSupported()
        let enabled = AppFeature.extraBrightness.isAvailable
            && UserDefaults.standard.bool(forKey: DefaultsKey.extraBrightnessEnabled)
        if enabled, supported {
            start()
        } else if enabled {
            installObserver()
            stop(preservingObservers: true)
        } else {
            stop()
        }
    }

    /// Re-applies a level change immediately instead of waiting for the poll.
    /// The slider is user feedback, so it bypasses the smoothing ramp.
    func levelDidChange() {
        guard pollTimer != nil else { return }
        renderIfNeeded(immediate: true)
    }

    // MARK: - Detection

    /// The Mac's model identifier (for example Mac16,1), the primary signal
    /// for a real XDR panel: names and headroom values from NSScreen proved
    /// unreliable across machines and macOS versions.
    private static let modelIdentifier: String? = {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }()

    /// Which sustainable boost curve this panel generation takes.
    private static let panelReference = ExtraBrightnessSupport.panelReference(model: modelIdentifier)

    private static func builtInXDRScreen() -> NSScreen? {
        NSScreen.screens.first { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            else { return false }
            return CGDisplayIsBuiltin(number.uint32Value) != 0
                && ExtraBrightnessSupport.isSupportedPanel(
                    model: modelIdentifier,
                    localizedName: screen.localizedName,
                    potentialEDR: Double(screen.maximumPotentialExtendedDynamicRangeColorComponentValue))
        }
    }

    /// The screen the boost was built for. Which panel qualifies moves only
    /// with the display topology, and `didChangeScreenParametersNotification`
    /// already tracks that into `overlayDisplayID`, so the poll looks the
    /// display up instead of re-deriving it with `builtInXDRScreen()` four
    /// times a second. Both walk `NSScreen.screens` reading
    /// `deviceDescription`; what this drops is the per-screen
    /// `CGDisplayIsBuiltin` call and, on the built-in panel, `localizedName`
    /// and `maximumPotentialExtendedDynamicRangeColorComponentValue` through
    /// `isSupportedPanel` — a small saving on the main thread, and an answer
    /// that could not have changed since the last screen-change notification.
    private var overlayScreen: NSScreen? {
        guard let overlayDisplayID else { return nil }
        return NSScreen.screens.first { Self.displayID(of: $0) == overlayDisplayID }
    }

    private func refreshSupported() {
        let now = Self.builtInXDRScreen() != nil
        if supported != now { supported = now }
    }

    // MARK: - Lifecycle

    private func start() {
        guard pollTimer == nil else { return }
        guard let screen = Self.builtInXDRScreen() else { return }
        showOverlay(on: screen)
        installObserver()
        // Four presents a second: the headroom grant follows recent extended
        // range presents and macOS revokes it about a second after they stop,
        // so this heartbeat keeps a comfortable margin while costing nothing.
        // The common modes keep it beating while one of the app's menus,
        // sliders or alerts tracks the mouse; the default mode alone pauses
        // there, long enough for the grant to lapse.
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.renderIfNeeded()
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
        renderIfNeeded()
    }

    func stop() {
        stop(preservingObservers: false)
    }

    private func stop(preservingObservers: Bool) {
        guard pollTimer != nil || triggerWindow != nil || screenObserver != nil else { return }
        pollTimer?.invalidate()
        pollTimer = nil
        if !preservingObservers { removeObserver() }
        restoreGamma()
        gammaBaseline = nil
        overlayDisplayID = nil
        triggerWindow?.orderOut(nil)
        triggerWindow = nil
        triggerLayer = nil
        overlaySpace?.close()
        overlaySpace = nil
        commandQueue = nil
        metalDevice = nil
        renderedFactor = 1.0
        disengagedTicks = 0
        if boosting { boosting = false }
    }

    private func installObserver() {
        guard screenObserver == nil else { return }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main) { [weak self] _ in
            self?.handleScreenChange()
        }
        let workspace = NSWorkspace.shared.notificationCenter
        workspaceObservers = [
            workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification,
                                  object: nil, queue: .main) { [weak self] _ in
                self?.screensAsleep = true
            },
            workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification,
                                  object: nil, queue: .main) { [weak self] _ in
                self?.screensAsleep = false
                self?.renderIfNeeded()
            },
            workspace.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                  object: nil, queue: .main) { [weak self] _ in
                self?.handleActiveSpaceChange()
            },
        ]
    }

    private func removeObserver() {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        let workspace = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers { workspace.removeObserver(observer) }
        workspaceObservers = []
        screensAsleep = false
    }

    /// The windows sit in their own Space (or, without it, on every Space), so
    /// a desktop or fullscreen change normally needs nothing beyond a fresh
    /// present. Rebuilding stays as the fallback for what can still move the
    /// ground under it: a different built-in display, or AppKit reporting
    /// that a desktop-resident window is not there. AppKit never reports
    /// windows of the own Space as on the active Space, so that check would
    /// rebuild, and blink the boost, on every switch.
    private func handleActiveSpaceChange() {
        guard pollTimer != nil else { return }
        guard let screen = Self.builtInXDRScreen() else {
            handleScreenChange()
            return
        }
        if let triggerWindow,
           ExtraBrightnessSupport.canReuseSpaceWindows(
               sameDisplay: overlayDisplayID == Self.displayID(of: screen),
               inOwnSpace: overlaySpace != nil,
               overlayOnActiveSpace: true,
               triggerOnActiveSpace: triggerWindow.isOnActiveSpace) {
            renderIfNeeded()
            return
        }
        showOverlay(on: screen)
        renderIfNeeded()
    }

    private func handleScreenChange() {
        refreshSupported()
        let enabled = AppFeature.extraBrightness.isAvailable
            && UserDefaults.standard.bool(forKey: DefaultsKey.extraBrightnessEnabled)
        guard enabled else {
            stop()
            return
        }
        guard let screen = Self.builtInXDRScreen() else {
            // Built-in display gone (clamshell): release everything; the
            // preference stays on and a later screen change brings it back.
            stop(preservingObservers: true)
            return
        }
        guard pollTimer != nil else {
            start()
            return
        }
        // The same panel re-announces itself in storms: an EDR headroom ramp
        // alone fires this notification over a hundred times in two seconds
        // (measured), and HDR video starting or going fullscreen ramps the
        // headroom every time. Rebuilding the overlay for each one blinked
        // the boost off and on; with the panel and frame unchanged nothing
        // happens here at all and the poll keeps its own pace.
        if triggerWindow != nil, overlayDisplayID == Self.displayID(of: screen) {
            let frame = Self.triggerFrame(on: screen)
            if triggerWindow?.frame != frame {
                triggerWindow?.setFrame(frame, display: false)
                renderIfNeeded()
            }
        } else {
            restoreGamma()
            gammaBaseline = nil
            showOverlay(on: screen)
            renderIfNeeded()
        }
    }

    private static func displayID(of screen: NSScreen) -> UInt32? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private static func triggerFrame(on screen: NSScreen) -> NSRect {
        NSRect(x: screen.frame.maxX - 1, y: screen.frame.minY, width: 1, height: 1)
    }

    /// Neither window list option works for finding the blocked sheet
    /// directly: `.optionOnScreenOnly` never lists it, because failing to
    /// reach the screen while this overlay is up is the bug itself, and
    /// `.optionAll` carries dozens of stale windows AMSUIPaymentViewService
    /// leaves registered from earlier purchase attempts long after they are
    /// dismissed (confirmed live: over 60 on a machine used for nothing but
    /// this repro), so owner name alone over-matches indefinitely.
    ///
    /// SecurityAgent owns the Touch ID / password panel for admin prompts
    /// and is a real running application for as long as its panel is up, so
    /// it can be checked directly. The Mac App Store's purchase sheet has no
    /// equally clean signal, so this falls back to the one thing already
    /// confirmed to fix that case: the Store itself being frontmost.
    private static func systemAuthorizationUIIsActive() -> Bool {
        if !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.SecurityAgent").isEmpty {
            return true
        }
        return NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.AppStore"
    }

    /// The windows belong to every Space and sit out Exposé. Bound to a single
    /// Space it travelled with that Space: swiping to another desktop slid the
    /// overlay off screen for the whole animation, taking the boost with it
    /// until the transition ended and a rebuild brought it back (measured).
    /// Resident everywhere there is no handoff at all, and the presents that
    /// hold the panel's headroom never pause. `.canJoinAllApplications` keeps
    /// the boost from dropping as video enters or leaves full screen; removing
    /// it was tried against the purchase-sheet bug below and did not help, so
    /// it stays.
    private static let overlayCollectionBehavior: NSWindow.CollectionBehavior = [
        .ignoresCycle, .fullScreenAuxiliary, .canJoinAllApplications,
        .canJoinAllSpaces, .stationary,
    ]

    /// Desktop and window-overview transitions composite above ordinary
    /// screen-saver windows, so the multiplier and its headroom trigger stay
    /// at the display-shield level to remain in the final picture.
    private static let overlayWindowLevel = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))

    // MARK: - Overlay

    private func showOverlay(on screen: NSScreen) {
        triggerWindow?.orderOut(nil)
        overlaySpace?.close()
        overlaySpace = NotchOverlaySpace()

        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { return }
        overlayDisplayID = Self.displayID(of: screen)
        metalDevice = device
        commandQueue = queue
        showTrigger(on: screen, device: device, queue: queue)
    }

    /// The one-pixel plain extended range window that makes macOS engage the
    /// panel's headroom. It sits in the
    /// bottom right corner of the screen and is kept dim, so at most it reads
    /// as a faint dot there while the boost is on.
    private func showTrigger(on screen: NSScreen, device: MTLDevice, queue: MTLCommandQueue) {
        triggerWindow?.orderOut(nil)
        triggerWindow = nil
        triggerLayer = nil

        let window = NSWindow(contentRect: Self.triggerFrame(on: screen), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.level = Self.overlayWindowLevel
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.sharingType = .none
        window.collectionBehavior = Self.overlayCollectionBehavior

        let layer = CAMetalLayer()
        layer.device = device
        layer.pixelFormat = .rgba16Float
        layer.wantsExtendedDynamicRangeContent = true
        layer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
        layer.drawableSize = CGSize(width: 1, height: 1)
        layer.frame = CGRect(x: 0, y: 0, width: 1, height: 1)

        let view = NSView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
        view.wantsLayer = true
        view.layer = layer
        window.contentView = view
        triggerWindow = window
        triggerLayer = layer
        presentTrigger(waitUntilScheduled: true)
        overlaySpace?.add(window)
        window.orderFrontRegardless()
    }

    /// One clear pass of the extended range pixel. Called on every poll tick
    /// while the boost is on: the headroom grant follows recent presents, so
    /// a single frame engages it only to lose it a moment later.
    private func presentTrigger(waitUntilScheduled: Bool = false) {
        guard let layer = triggerLayer,
              let queue = commandQueue,
              let drawable = layer.nextDrawable(),
              let commands = queue.makeCommandBuffer() else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        // Comfortably in extended range so the headroom engages, but dim
        // enough that the single pixel stays unobtrusive.
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 1.8, green: 1.8, blue: 1.8, alpha: 1.0)
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.endEncoding()
        commands.present(drawable)
        commands.commit()
        if waitUntilScheduled { commands.waitUntilScheduled() }
    }

    /// Sets the gamma boost for the current level and headroom, every poll
    /// tick. The trigger keeps presenting for as long as the boost is on:
    /// macOS grants the panel's headroom in response to presented extended
    /// range content and revokes it moments after presents stop, which
    /// visibly dropped the boost after a second on XDR hardware. The tick
    /// also reads the live gamma table back, so a table macOS replaced (wake,
    /// colour profile change) gets the boost again within a quarter second.
    /// The rendered factor
    /// moves one smoothing step per tick (with a grace window over transient
    /// dropouts), so a grant wobbling under HDR video reads as a gentle
    /// drift instead of stepped flashes; `immediate` (the level slider)
    /// snaps straight to the target.
    private func renderIfNeeded(immediate: Bool = false) {
        guard !screensAsleep else { return }
        guard let screen = overlayScreen, let displayID = overlayDisplayID,
              triggerWindow != nil else { return }
        // SecurityAgent's Touch ID / password panel and the Mac App Store's
        // PassKit purchase-authorization sheet (used even for free "Get"
        // installs) both stayed permanently hidden behind this overlay while
        // it was up, regardless of window level or collection behavior.
        // `systemAuthorizationUIIsActive()` covers exactly two signals:
        // SecurityAgent running, or the App Store being frontmost. Nothing
        // needs the boost while either is true, so stepping out of the way
        // costs nothing. It does NOT cover a purchase sheet opened from a
        // third-party app's own in-app purchase flow — that would not make
        // the App Store frontmost, and neither signal here is confirmed to
        // catch it; that path is still untested and may still be affected.
        guard !Self.systemAuthorizationUIIsActive() else {
            triggerWindow?.orderOut(nil)
            restoreGamma()
            return
        }
        if let triggerWindow, !triggerWindow.isVisible { triggerWindow.orderFrontRegardless() }
        presentTrigger()
        let level = Double(UserDefaults.standard.integer(forKey: DefaultsKey.extraBrightnessLevel)) / 100.0
        let headroom = Double(screen.maximumExtendedDynamicRangeColorComponentValue)
        let potential = Double(screen.maximumPotentialExtendedDynamicRangeColorComponentValue)
        let engaged = headroom > ExtraBrightnessSupport.headroomThreshold
        disengagedTicks = engaged ? 0 : disengagedTicks + 1
        let instantaneous = ExtraBrightnessSupport.renderFactor(level: level, currentEDR: headroom,
                                                                potentialEDR: potential,
                                                                reference: Self.panelReference)
        if immediate {
            renderedFactor = instantaneous
        } else {
            let target = ExtraBrightnessSupport.gracedTarget(instantaneous: instantaneous,
                                                             previous: renderedFactor,
                                                             engaged: engaged,
                                                             disengagedTicks: disengagedTicks)
            renderedFactor = ExtraBrightnessSupport.rampedFactor(previous: renderedFactor,
                                                                 target: target)
        }
        applyGamma(factor: renderedFactor, to: displayID)
    }

    /// Scales the display's own gamma table by `factor`. The baseline is read
    /// while the live table is not this service's (first boost, or after
    /// macOS or another app replaced it), so a scaled copy is never taken for
    /// the real curve. A factor of 1 hands the display its own table back.
    private func applyGamma(factor: Double, to displayID: UInt32) {
        guard factor > 1.001 else {
            restoreGamma()
            gammaBaseline = nil
            return
        }
        let live = ExtraBrightnessSupport.GammaTable.read(displayID)
        if gammaBaseline == nil || (live != nil && !(appliedGamma.map { live!.matches($0) } ?? false)) {
            gammaBaseline = live
            appliedGamma = nil
        }
        guard let baseline = gammaBaseline else {
            if boosting { boosting = false }
            return
        }
        let target = baseline.scaled(by: factor)
        if let appliedGamma, appliedGamma.matches(target, tolerance: 0.0001) {
            if !boosting { boosting = true }
            return
        }
        if target.write(to: displayID) {
            appliedGamma = target
            if !boosting { boosting = true }
        }
    }

    /// Puts the display's own table back, if this service had replaced it.
    private func restoreGamma() {
        if appliedGamma != nil, let baseline = gammaBaseline, let displayID = overlayDisplayID {
            _ = baseline.write(to: displayID)
        }
        appliedGamma = nil
        if boosting { boosting = false }
    }
}
