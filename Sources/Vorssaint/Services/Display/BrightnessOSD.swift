// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

/// A brief overlay for brightness and monitor speaker presses, on the displays
/// the system shows nothing on. The disabled feature owns no window, observer
/// or timer.
enum BrightnessOSD {
    private static var panel: NSPanel?
    private static var host: NSHostingController<BrightnessOSDView>?
    private static var dismissWork: DispatchWorkItem?
    private static var generation = 0

    /// Volume presses skip the island's brightness face, which is for brightness only.
    static func show(displayID: CGDirectDisplayID, level: Double,
                     kind: BrightnessOSDView.Kind = .brightness) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async {
                show(displayID: displayID, level: level, kind: kind)
            }
            return
        }
        if kind == .brightness, NotchSupport.routes(.brightness), NotchService.shared.showBrightness(level) {
            return
        }
        // The built-in panel keeps the system's own indicator; the overlay
        // is for the displays the system shows nothing on.
        guard CGDisplayIsBuiltin(displayID) == 0 else { return }
        // A display mirroring another has no screen of its own; the overlay
        // goes on the screen the mirror set shares, in hardware or software.
        let sharedScreenID = CGDisplayPrimaryDisplay(displayID)
        let mirroredID = CGDisplayMirrorsDisplay(displayID)
        guard let screen = NSScreen.screens.first(where: {
            let number = ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            return number == displayID || number == sharedScreenID || number == mirroredID
        }) else { return }

        // One hosting controller for the panel's lifetime: a slider drag
        // shows dozens of updates a second, and rebuilding the SwiftUI host
        // for each would burn CPU for no visual difference.
        let panel = ensurePanel()
        let view = BrightnessOSDView(level: level, displayName: screen.localizedName, kind: kind)
        let host: NSHostingController<BrightnessOSDView>
        if let existing = Self.host {
            existing.rootView = view
            host = existing
        } else {
            host = NSHostingController(rootView: view)
            Self.host = host
            panel.contentViewController = host
        }
        host.view.layoutSubtreeIfNeeded()
        let size = host.view.fittingSize
        // Under the menu bar, centred, as the system places its own
        // indicator over a full-screen app.
        let visible = screen.visibleFrame
        panel.setFrame(NSRect(x: visible.midX - size.width / 2,
                              y: visible.maxY - size.height - BrightnessOSDView.menuBarGap,
                              width: size.width, height: size.height),
                       display: true)

        generation += 1
        if !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.10
                panel.animator().alphaValue = 1
            }
        } else {
            // A dismiss fade may be mid-flight; replacing the animation on
            // the same key is the only way to stop it from dragging the
            // fresh show back to zero.
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                panel.animator().alphaValue = 1
            }
            panel.orderFrontRegardless()
        }

        dismissWork?.cancel()
        let work = DispatchWorkItem { dismiss() }
        dismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    /// Releases the window entirely; the disabled feature owns no panel.
    static func teardown() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { teardown() }
            return
        }
        dismissWork?.cancel()
        dismissWork = nil
        panel?.orderOut(nil)
        panel = nil
        host = nil
    }

    static func dismiss() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { dismiss() }
            return
        }
        dismissWork?.cancel()
        dismissWork = nil
        guard let panel, panel.isVisible else { return }
        let dismissedGeneration = generation
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.20
            panel.animator().alphaValue = 0
        }, completionHandler: {
            guard generation == dismissedGeneration else { return }
            panel.orderOut(nil)
        })
    }

    private static func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let panel = OverlayPanel(contentRect: .zero,
                                 styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.sharingType = .none
        panel.collectionBehavior = [
            .canJoinAllSpaces, .fullScreenAuxiliary, .canJoinAllApplications,
            .transient, .ignoresCycle,
        ]
        self.panel = panel
        return panel
    }
}

/// Kept separate from the transient panel so the mandatory UI preview can
/// host and inspect the exact shipped surface. Drawn after the macOS 26
/// indicator: the display's name over a level bar between two suns,
/// or two speakers for a monitor's volume.
struct BrightnessOSDView: View {
    enum Kind: Equatable {
        case brightness
        case volume
        case mutedVolume
    }

    let level: Double
    let displayName: String
    var kind: Kind = .brightness

    static let menuBarGap: CGFloat = 12

    private var percentage: Int {
        BrightnessSupport.wholePercent(level)
    }

    private var lowSymbol: String {
        switch kind {
        case .brightness: "sun.min.fill"
        case .volume: "speaker.fill"
        case .mutedVolume: "speaker.slash.fill"
        }
    }

    private var highSymbol: String {
        kind == .brightness ? "sun.max.fill" : "speaker.wave.3.fill"
    }
    var body: some View {
        VStack(spacing: 0) {
            Text(displayName)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 16)

            HStack(spacing: 9) {
                Image(systemName: lowSymbol)
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 14)
                BrightnessOSDTrack(brightness: level)
                Image(systemName: highSymbol)
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 18)
            }
            .frame(height: 18)
            .padding(.top, 8)

            Spacer(minLength: 0)
        }
        .padding(.top, 13)
        .padding(.horizontal, 20)
        .frame(width: 332, height: 70)
        .modifier(BrightnessOSDBackground(cornerRadius: 22))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(displayName)
        .accessibilityValue(kind == .mutedVolume
            ? FeatureStrings.brightness(L10n.shared.language).mutedVolumeDescription(percent: percentage)
            : "\(percentage)%")
    }
}

/// The level bar with the system's seventeen step dots under it.
private struct BrightnessOSDTrack: View {
    let brightness: Double
    @Environment(\.colorScheme) private var colorScheme

    private static let height: CGFloat = 4.5
    private static let dots = 17
    private static let dotInset: CGFloat = 5

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let midY = proxy.size.height / 2
            ZStack(alignment: .topLeading) {
                Capsule()
                    .fill(Color.primary.opacity(0.16))
                    .frame(width: width, height: Self.height)
                    .offset(y: midY - Self.height / 2)
                // Glass dims the adaptive primary color; the system's fill
                // stays solid.
                Capsule()
                    .fill(colorScheme == .dark ? Color.white : Color.black)
                    .frame(width: BrightnessSupport.brightnessFillWidth(brightness, trackWidth: width,
                                                                        minimum: Self.height),
                           height: Self.height)
                    .offset(y: midY - Self.height / 2)
                ForEach(0..<Self.dots, id: \.self) { index in
                    let span = width - Self.dotInset * 2
                    Circle()
                        .fill(Color.primary.opacity(0.22))
                        .frame(width: 2, height: 2)
                        .offset(x: Self.dotInset + span * CGFloat(index) / CGFloat(Self.dots - 1) - 1,
                                y: midY + 5.5)
                }
            }
        }
    }
}

/// Liquid Glass where the system draws its own indicator in glass, the
/// regular material before macOS 26. Both follow the system appearance.
private struct BrightnessOSDBackground: ViewModifier {
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
        }
    }
}
