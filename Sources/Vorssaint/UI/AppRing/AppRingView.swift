// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import SwiftUI

/// The live ring, filled from the service.
struct AppRingView: View {
    @ObservedObject private var service = AppRingService.shared

    var body: some View {
        AppRingDisc(apps: service.apps, highlighted: service.highlighted)
            .frame(width: AppRingSupport.panelSize, height: AppRingSupport.panelSize)
            .opacity(service.isShowing ? 1 : 0)
    }
}

/// The Dock bent into a circle: a Liquid Glass band with the apps on it.
/// The hovered app's whole slice of the band lights up, its icon grows like
/// a magnified Dock icon. Shared by the live ring and the Settings preview.
struct AppRingDisc: View {
    let apps: [AppRingApp]
    let highlighted: Int?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var count: Int { apps.count }
    private var diameter: CGFloat { AppRingSupport.discDiameter(for: count) }
    private var inner: CGFloat { AppRingSupport.innerRadius(for: count) }
    private var outer: CGFloat { AppRingSupport.outerRadius(for: count) }
    private var iconSize: CGFloat { AppRingSupport.iconSize }
    private var dark: Bool { colorScheme == .dark }

    var body: some View {
        ZStack {
            band
            if contrast == .increased {
                AppRingBand(inner: inner, outer: outer)
                    .stroke(Color.primary.opacity(0.6), lineWidth: 1)
            }
            highlight
            separators
            ForEach(Array(apps.enumerated()), id: \.element.id) { index, app in
                slot(app, index: index, isHighlighted: index == highlighted)
            }
        }
        .frame(width: diameter, height: diameter)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: highlighted)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("App Ring")
    }

    // MARK: Band

    @ViewBuilder
    private var band: some View {
        let shape = AppRingBand(inner: inner, outer: outer)
        if reduceTransparency {
            shape.fill(Color(nsColor: .windowBackgroundColor))
                .shadow(color: .black.opacity(0.25), radius: 16, y: 6)
        } else {
#if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                Color.clear
                    .glassEffect(.regular, in: shape)
            } else {
                materialBand
            }
#else
            materialBand
#endif
        }
    }

    private var materialBand: some View {
        let shape = AppRingBand(inner: inner, outer: outer)
        return shape.fill(.regularMaterial)
            .overlay(shape.stroke(Color.white.opacity(dark ? 0.14 : 0.45), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.22), radius: 16, y: 6)
    }

    // MARK: Hover

    /// The hovered app's whole slice, the same area the pointer picks it in.
    @ViewBuilder
    private var highlight: some View {
        if let index = highlighted, apps.indices.contains(index) {
            let slice = AppRingSlice(index: index, count: count, inner: inner + 5, outer: outer - 5, gap: 3)
            ZStack {
                slice.fill(highlightColor)
                // A round stroke of the same colour softens the corners.
                slice.stroke(highlightColor, style: StrokeStyle(lineWidth: 8, lineJoin: .round))
            }
            .compositingGroup()
            .opacity(dark ? 0.24 : 0.11)
        }
    }

    private var highlightColor: Color { dark ? .white : .black }

    /// Faint spokes between neighbours, inside the band. Plain colours:
    /// hierarchical fills wash out on glass.
    private var separators: some View {
        let color = dark ? Color.white.opacity(0.16) : Color.black.opacity(0.1)
        let inner = self.inner + 10, outer = self.outer - 8
        let count = self.count
        return Canvas { context, size in
            guard count > 1 else { return }
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            var path = Path()
            for i in 0..<count {
                let a = AppRingSupport.angle(of: i, count: count) + .pi / CGFloat(count)
                path.move(to: CGPoint(x: c.x + inner * sin(a), y: c.y - inner * cos(a)))
                path.addLine(to: CGPoint(x: c.x + outer * sin(a), y: c.y - outer * cos(a)))
            }
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1, lineCap: .round))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: Apps

    private func slot(_ app: AppRingApp, index: Int, isHighlighted: Bool) -> some View {
        let a = AppRingSupport.angle(of: index, count: count)
        let r = AppRingSupport.radius(for: count)
        // The running dot sits on the band's inner side, like the Dock's under its icons.
        let dotRadius = AppRingSupport.iconBandInnerRadius(for: count) + 6
        return ZStack {
            Image(nsImage: app.icon)
                .resizable()
                .interpolation(.high)
                .frame(width: iconSize, height: iconSize)
                .scaleEffect(isHighlighted ? AppRingSupport.magnification : 1)
                .shadow(color: .black.opacity(isHighlighted ? 0.25 : 0.12), radius: isHighlighted ? 6 : 2, y: 2)
                .offset(x: r * sin(a), y: -r * cos(a))
            Circle()
                .fill(dark ? Color.white.opacity(0.85) : Color.black.opacity(0.6))
                .frame(width: 4, height: 4)
                .offset(x: dotRadius * sin(a), y: -dotRadius * cos(a))
                .opacity(app.isRunning ? 1 : 0)
        }
        .accessibilityElement()
        .accessibilityLabel(app.name)
        .accessibilityAddTraits(isHighlighted ? [.isButton, .isSelected] : .isButton)
    }
}

/// A ring: the area between two circles. The inner circle runs the other
/// way round, so the hole stays open under non-zero filling (glass included).
struct AppRingBand: Shape {
    var inner: CGFloat
    var outer: CGFloat

    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        var path = Path()
        path.addArc(center: c, radius: outer, startAngle: .zero, endAngle: .degrees(360), clockwise: false)
        path.closeSubpath()
        path.move(to: CGPoint(x: c.x + inner, y: c.y))
        path.addArc(center: c, radius: inner, startAngle: .zero, endAngle: .degrees(-360), clockwise: true)
        path.closeSubpath()
        return path
    }
}

/// One app's slice of the band, between the spokes on either side of it.
struct AppRingSlice: Shape {
    var index: Int
    var count: Int
    var inner: CGFloat
    var outer: CGFloat
    /// Space left on each side, in points along the arc.
    var gap: CGFloat

    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let mid = AppRingSupport.angle(of: index, count: count)
        let half = .pi / CGFloat(max(count, 1))
        // Ring angles run clockwise from the top; SwiftUI angles clockwise from 3 o'clock.
        func swiftAngle(_ a: CGFloat) -> Angle { .radians(Double(a - .pi / 2)) }
        var path = Path()
        if count <= 1 {
            return AppRingBand(inner: inner, outer: outer).path(in: rect)
        }
        let outerHalf = half - gap / outer
        let innerHalf = half - gap / inner
        path.addArc(center: c, radius: outer,
                    startAngle: swiftAngle(mid - outerHalf), endAngle: swiftAngle(mid + outerHalf), clockwise: false)
        path.addArc(center: c, radius: inner,
                    startAngle: swiftAngle(mid + innerHalf), endAngle: swiftAngle(mid - innerHalf), clockwise: true)
        path.closeSubpath()
        return path
    }
}
