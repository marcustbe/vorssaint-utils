// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import SwiftUI

/// Shared look & feel: brand colors, card styling and the brand mark.
enum Theme {
    /// Near-black background behind the brand mark. Neutral greys into black, no
    /// colour cast, with just a hint of depth so the badge does not read as flat.
    static let spaceGradient = LinearGradient(
        colors: [Color(white: 0.10),
                 Color(white: 0.04),
                 Color.black],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

enum PanelMetricColor {
    static func green(for scheme: ColorScheme) -> Color {
        scheme == .light ? Color(red: 0.00, green: 0.44, blue: 0.18) : .green
    }

    static func cyan(for scheme: ColorScheme) -> Color {
        scheme == .light ? Color(red: 0.00, green: 0.43, blue: 0.54) : .cyan
    }

    static func mint(for scheme: ColorScheme) -> Color {
        scheme == .light ? Color(red: 0.00, green: 0.44, blue: 0.40) : .mint
    }

    static func yellow(for scheme: ColorScheme) -> Color {
        scheme == .light ? Color(red: 0.56, green: 0.36, blue: 0.00) : .yellow
    }

    static func red(for scheme: ColorScheme) -> Color {
        scheme == .light ? Color(red: 0.68, green: 0.08, blue: 0.10) : .red
    }

    static func orange(for scheme: ColorScheme) -> Color {
        scheme == .light ? Color(red: 0.68, green: 0.30, blue: 0.00) : .orange
    }

    static func pink(for scheme: ColorScheme) -> Color {
        scheme == .light ? Color(red: 0.68, green: 0.06, blue: 0.34) : .pink
    }
}

private struct NotchPresentationKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var notchPresentation: Bool {
        get { self[NotchPresentationKey.self] }
        set { self[NotchPresentationKey.self] = newValue }
    }
}

enum PanelSurface {
    /// Whether the menu popover hosts the panel across its whole balloon, so the
    /// panel's own surface can reach the arrow (#1030). Only macOS 26 lays the
    /// content out that way. On macOS 15, `hasFullSizeContent` publishes the
    /// full-size safe area but leaves the view at its content size in the frame's
    /// lower-left corner: the popover grows by that safe area, the panel sits off
    /// center, and a band of system material shows along the top and right edges.
    static var popoverHostsFullSizeContent: Bool {
        if #available(macOS 26.0, *) { return true }
        return false
    }

    /// The tint laid over the panel's glass itself (part of the material, not a
    /// fill on it), so text keeps its contrast over a busy wallpaper.
    static func baseFill(for scheme: ColorScheme) -> Color {
        scheme == .light ? Color.white.opacity(0.68) : Color.black.opacity(0.42)
    }

    /// The menu panel's own tint. Darker than `baseFill` in dark mode, so a
    /// bright wallpaper stays a hint of colour and the controls read clearly.
    static func panelFill(for scheme: ColorScheme) -> Color {
        scheme == .light ? baseFill(for: scheme) : Color.black.opacity(0.64)
    }

    /// Icons that carry the accent in light mode. Blue on the dark glass has too
    /// little contrast, so the panel's go white there, as in Control Center.
    static func accentIcon(for scheme: ColorScheme, island: Bool = false) -> Color {
        scheme == .dark && !island ? .primary : .accentColor
    }

    /// Cards are washes on the glass, not plates on it, so they cast no drop.
    static func cardShadow(for scheme: ColorScheme) -> Color {
        Color.clear
    }

    static func raisedShadow(for scheme: ColorScheme) -> Color {
        scheme == .light ? Color.black.opacity(0.14) : Color.black.opacity(0.38)
    }

    /// The lit edge of a glass surface: bright where the light comes from,
    /// gone by the bottom. Without it a translucent panel reads as paper.
    static func rimHighlight(for scheme: ColorScheme) -> LinearGradient {
        LinearGradient(colors: [Color.white.opacity(scheme == .light ? 0.95 : 0.30),
                                Color.white.opacity(scheme == .light ? 0.12 : 0.04)],
                       startPoint: .top,
                       endPoint: .bottom)
    }
}

func sectionTitle(_ text: String) -> some View {
    Text(text)
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(.primary)
}

extension View {
    /// The rounded card background used by every panel section. A card
    /// holding a list of rows is not padded: each row brings its own insets,
    /// so hover highlights and separators can reach the card's edges.
    func panelCard(interactive: Bool = true, padded: Bool = true,
                   cornerRadius: CGFloat = 10, selected: Bool = false) -> some View {
        modifier(PanelCardModifier(interactive: interactive, padded: padded,
                                   cornerRadius: cornerRadius, selected: selected))
    }

    /// A restrained glass base where the popover hosts full-size content.
    /// Inset content uses the popover's native material; see PanelGlassSurface.
    func panelGlassSurface() -> some View {
        background(PanelGlassSurface())
    }
}

private struct PanelCardModifier: ViewModifier {
    var interactive: Bool
    var padded = true
    var cornerRadius: CGFloat = 10
    var selected = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.notchPresentation) private var notchPresentation

    func body(content: Content) -> some View {
        if notchPresentation {
            content.padding(padded ? 12 : 0).modifier(NotchControlSurface(cornerRadius: 18, selected: selected, interactive: interactive))
        } else {
        // The fill alone groups a section; the outline is kept for raised
        // contrast, where a fill this faint is not enough.
        content
            .padding(padded ? 10 : 0)
            .background(PanelCardSurface(cornerRadius: cornerRadius, fill: selected ? .selected : .card))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .glassBorder(contrast == .increased ? .line : .clear, lineWidth: 0.7)
            )
        }
    }
}

/// A card on the panel's glass: the blended card fill with its faint drop in
/// light mode. The drop is its own blurred shape behind the card, so the card
/// itself still blends with the glass.
struct PanelCardSurface: View {
    var cornerRadius: CGFloat
    var fill: GlassFill = .card
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            shape
                .fill(PanelSurface.cardShadow(for: colorScheme))
                .offset(y: 1)
                .blur(radius: 1.5)
            shape.glassFill(fill)
        }
        .allowsHitTesting(false)
    }
}

/// The panel's stand-in for `.bordered`: the system's bordered button draws a
/// flat grey capsule that ignores the glass under it. Same capsule and sizes,
/// filled with a blended glass fill instead.
struct PanelBorderedButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PanelBorderedButtonBody(configuration: configuration)
    }
}

extension ButtonStyle where Self == PanelBorderedButtonStyle {
    static var panelBordered: PanelBorderedButtonStyle { PanelBorderedButtonStyle() }
}

private struct PanelBorderedButtonBody: View {
    let configuration: ButtonStyle.Configuration
    @Environment(\.controlSize) private var controlSize
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        configuration.label
            .font(.system(size: fontSize))
            .lineLimit(1)
            .padding(.horizontal, horizontalPadding)
            .frame(minHeight: minHeight)
            .background(Capsule().glassFill(fill))
            .contentShape(Capsule())
            .opacity(isEnabled ? 1 : 0.45)
            .onHover { hovering = $0 }
    }

    private var fill: GlassFill {
        if isEnabled && configuration.isPressed { return .pressed }
        if isEnabled && hovering { return GlassFill(light: 0.12, dark: 0.16) }
        return GlassFill(light: 0.085, dark: 0.12)
    }

    private var fontSize: CGFloat {
        switch controlSize {
        case .mini: return 9.5
        case .small: return 11
        case .large, .extraLarge: return 14
        default: return 13
        }
    }

    private var horizontalPadding: CGFloat {
        switch controlSize {
        case .mini: return 7
        case .small: return 9
        case .large, .extraLarge: return 14
        default: return 11
        }
    }

    private var minHeight: CGFloat {
        switch controlSize {
        case .mini: return 17
        case .small: return 21
        case .large, .extraLarge: return 30
        default: return 25
        }
    }
}

/// The panel's text field: a blended well with a hairline edge in place of
/// `.roundedBorder`, whose opaque field sits on the glass as a flat slab.
struct PanelTextFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .textFieldStyle(.plain)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).glassFill(GlassFill(light: 0.05, dark: 0.08)))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).glassBorder(.line, lineWidth: 0.7))
    }
}

extension TextFieldStyle where Self == PanelTextFieldStyle {
    static var panel: PanelTextFieldStyle { PanelTextFieldStyle() }
}

/// A borderless panel button: nothing behind it at rest, a soft fill under
/// the pointer and a darker one while pressed.
struct PanelHoverButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 7

    func makeBody(configuration: Configuration) -> some View {
        PanelHoverButtonBody(configuration: configuration, cornerRadius: cornerRadius)
    }
}

private struct PanelHoverButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let cornerRadius: CGFloat
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .glassFill(fill)
            )
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .onHover { hovering = $0 }
    }

    private var fill: GlassFill {
        guard isEnabled else { return .clear }
        if configuration.isPressed { return .pressed }
        return hovering ? .hover : .clear
    }
}

private struct PanelGlassSurface: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.notchPresentation) private var notchPresentation
    @Environment(\.notchGlassSurface) private var notchGlassSurface
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @AppStorage(DefaultsKey.liquidGlassEnabled) private var liquidGlassEnabled = false

    var body: some View {
        // AppKit hands the hosted panel a safe area for the popover's border and
        // arrow, so a surface that stopped at the panel would leave the tip in the
        // plain system material. The panel content keeps that inset and never sits
        // under the arrow; only this background bleeds into it. The popover clips
        // it to its own balloon, so the surface is a plain rectangle: rounding would
        // expose the system material at the corners, while stroking would duplicate
        // the outline AppKit already draws. Before macOS 26, inset content uses
        // the native popover material alone: a separate rounded card cannot
        // follow the balloon's corners and leaves a second outline (#2225).
        if notchPresentation {
            Rectangle().fill(notchGlassSurface ? Color.clear : .black)
        } else if PanelSurface.popoverHostsFullSizeContent {
            surface.ignoresSafeArea()
        } else {
            Color.clear
        }
    }

    @ViewBuilder
    private var surface: some View {
#if compiler(>=6.2)
        if #available(macOS 26.0, *), liquidGlassEnabled, !reduceTransparency {
            Rectangle()
                .fill(Color.clear)
                .glassEffect(.regular, in: Rectangle())
                .overlay(
                    Rectangle()
                        .fill(PanelSurface.panelFill(for: colorScheme).opacity(colorScheme == .light ? 0.62 : 0.85))
                )
        } else {
            standardSurface
        }
#else
        standardSurface
#endif
    }

    @ViewBuilder
    private var standardSurface: some View {
        Rectangle()
            .fill(.regularMaterial)
            .overlay(Rectangle().fill(PanelSurface.panelFill(for: colorScheme)))
    }
}

func appDelegate() -> AppDelegate? {
    NSApp.delegate as? AppDelegate
}

/// The official mark (Resources/Brand/logo.png, trimmed at build time),
/// tintable for light or dark surfaces.
struct BrandMark: View {
    var width: CGFloat
    var tint: Color = .white

    private static let mark: NSImage? = {
        guard let url = Bundle.main.url(forResource: "BrandMark", withExtension: "png") else { return nil }
        return NSImage(contentsOf: url)
    }()

    var body: some View {
        if let mark = Self.mark {
            Image(nsImage: mark)
                .renderingMode(.template)
                .interpolation(.high)
                .antialiased(true)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .foregroundStyle(tint)
                .frame(width: width)
        } else {
            Image(systemName: "circle.fill")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .foregroundStyle(tint)
                .frame(width: width * 0.5)
        }
    }
}

struct DiscordMark: View {
    var width: CGFloat

    private static let mark: NSImage? = {
        guard let url = Bundle.main.url(forResource: "discord-symbol",
                                        withExtension: "svg",
                                        subdirectory: "Images") else { return nil }
        return NSImage(contentsOf: url)
    }()

    var body: some View {
        if let mark = Self.mark {
            Image(nsImage: mark)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: width)
        }
    }
}

/// Squircle badge with the mark on the space gradient — the app's face in the
/// About tab and onboarding.
struct BrandBadge: View {
    var size: CGFloat

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(Theme.spaceGradient)
            BrandMark(width: size * 0.8)
        }
        .frame(width: size, height: size)
    }
}
