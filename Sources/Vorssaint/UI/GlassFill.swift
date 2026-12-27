// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

/// A neutral fill, line or surface on glass. Never a flat grey: a grey laid
/// over glass covers the wallpaper's colour with mud (Marcus, 2026-12-20: "you
/// can never just put a gray background on a glassmorphic background. It has
/// to be blend mode"). Light mode adds black with plus-darker, dark mode white
/// with plus-lighter, so a fill darkens or lightens whatever shows through and
/// keeps its colour. Light mode has no white plates at all: cards, hovers and
/// selections are black washes, like Ghost's glass sidebar.
///
/// Draw every neutral fill with `glassFill`, `glassBackground`, `glassBorder`,
/// `glassStroke` or `GlassDivider`; the `panel-glass` test suite fails on a
/// plain grey, black or white fill in the menu panel's sources.
struct GlassFill {
    /// Strength in light mode: black added with plus-darker, or white added
    /// with plus-lighter when the fill `lifts`.
    var light: Double
    /// Strength in dark mode: white added with plus-lighter.
    var dark: Double
    /// Lighter than the glass in light mode too (cards, raised controls).
    var lifts = false
    /// Drawn as is with normal blending: accent tints and the island's black,
    /// which are colours in their own right, not greys.
    var color: Color? = nil

    /// The strength a `Color.primary.opacity(x)` fill used to have.
    static func primary(_ opacity: Double) -> GlassFill { GlassFill(light: opacity, dark: opacity) }
    /// A colour drawn as is (accent tints, the island's black).
    static func color(_ color: Color) -> GlassFill { GlassFill(light: 0, dark: 0, color: color) }
    /// The accent at a strength, for selected rows and drop targets.
    static func accent(_ opacity: Double) -> GlassFill { .color(Color.accentColor.opacity(opacity)) }

    static let clear = GlassFill(light: 0, dark: 0)
    // Light mode copies Ghost's glass sidebar (Marcus, 2026-12-20: "a dark
    // background on anything that is selected or on hover. Just do the same
    // thing"): only black washes on the glass, never a white or grey plate.
    // Ghost: hover 5%, selected/pressed 8% (`index.css` --sidebar-row-*).
    /// The faint resting ground of chips, fields, wells and tracks.
    static let well = GlassFill(light: 0.03, dark: 0.045)
    /// A control at rest (segmented controls, steppers, pills).
    static let control = GlassFill(light: 0.04, dark: 0.085)
    /// A borderless control under the pointer.
    static let hover = GlassFill(light: 0.05, dark: 0.10)
    /// A selected row or chosen item that isn't accent-tinted.
    static let selected = GlassFill(light: 0.08, dark: 0.13)
    /// A control held down.
    static let pressed = GlassFill(light: 0.11, dark: 0.24)
    /// A group's card, the tab tray and the footer buttons: a faint dark wash
    /// in light mode like Ghost's sidebar rows (a white or grey plate on the
    /// glass read as grey), white plus-lighter in dark.
    static let card = GlassFill(light: 0.035, dark: 0.10)
    /// A control that sits on a surface rather than in it (radial menu chips,
    /// the mixer's percent field).
    static let raised = GlassFill(light: 0.06, dark: 0.14)

    /// Lines: outlines and separators. Raised contrast is asked for by someone
    /// who cannot see a hairline at a tenth of an opacity, so those answer to
    /// it. A panel is rebuilt every time it opens, which is when a change to
    /// this setting shows.
    static var line: GlassFill {
        let raised = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        return GlassFill(light: raised ? 0.24 : 0.09, dark: raised ? 0.28 : 0.11)
    }

    static var raisedLine: GlassFill {
        let raised = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        return GlassFill(light: raised ? 0.22 : 0.07, dark: raised ? 0.32 : 0.16)
    }

    /// The same fill at a fraction of its strength.
    func opacity(_ factor: Double) -> GlassFill {
        GlassFill(light: light * factor, dark: dark * factor, lifts: lifts, color: color?.opacity(factor))
    }

    func resolvedColor(for scheme: ColorScheme) -> Color {
        if let color { return color }
        if scheme == .dark { return Color.white.opacity(dark) }
        return lifts ? Color.white.opacity(light) : Color.black.opacity(light)
    }

    func blendMode(for scheme: ColorScheme) -> BlendMode {
        if color != nil { return .normal }
        return scheme == .dark || lifts ? .plusLighter : .plusDarker
    }
}

private struct GlassFillShape<S: Shape>: View {
    let shape: S
    let fill: GlassFill
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        shape.fill(fill.resolvedColor(for: scheme)).blendMode(fill.blendMode(for: scheme))
    }
}

private struct GlassStrokeShape<S: Shape>: View {
    let shape: S
    let fill: GlassFill
    let style: StrokeStyle
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        shape.stroke(fill.resolvedColor(for: scheme), style: style).blendMode(fill.blendMode(for: scheme))
    }
}

private struct GlassBorderShape<S: InsettableShape>: View {
    let shape: S
    let fill: GlassFill
    let style: StrokeStyle
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        shape.strokeBorder(fill.resolvedColor(for: scheme), style: style).blendMode(fill.blendMode(for: scheme))
    }
}

extension Shape {
    /// Fills the shape with a blended glass fill (see `GlassFill`).
    func glassFill(_ fill: GlassFill) -> some View { GlassFillShape(shape: self, fill: fill) }

    func glassStroke(_ fill: GlassFill, lineWidth: CGFloat = 1) -> some View {
        GlassStrokeShape(shape: self, fill: fill, style: StrokeStyle(lineWidth: lineWidth))
    }

    func glassStroke(_ fill: GlassFill, style: StrokeStyle) -> some View {
        GlassStrokeShape(shape: self, fill: fill, style: style)
    }
}

extension InsettableShape {
    /// An outline inside the shape's edge in a blended glass colour.
    func glassBorder(_ fill: GlassFill, lineWidth: CGFloat = 1) -> some View {
        GlassBorderShape(shape: self, fill: fill, style: StrokeStyle(lineWidth: lineWidth))
    }

    func glassBorder(_ fill: GlassFill, style: StrokeStyle) -> some View {
        GlassBorderShape(shape: self, fill: fill, style: style)
    }
}

extension View {
    /// `background(_:in:)` with a blended glass fill.
    func glassBackground<S: Shape>(_ fill: GlassFill, in shape: S) -> some View {
        background(shape.glassFill(fill))
    }
}

/// A hairline separator on glass, in place of `Divider()` (which draws a flat
/// grey). Horizontal by default; `vertical` between items in a row.
struct GlassDivider: View {
    var vertical = false
    var fill: GlassFill = .line
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let px = 1 / max(displayScale, 1)
        Rectangle()
            .glassFill(fill)
            .frame(width: vertical ? px : nil, height: vertical ? nil : px)
            .frame(maxWidth: vertical ? nil : .infinity, maxHeight: vertical ? .infinity : nil)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
