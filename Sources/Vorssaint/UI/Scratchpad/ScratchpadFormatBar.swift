// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

/// The formatting row, written once for both pads. The floating pad and the
/// island draw their controls differently and nothing else about the row
/// differs, so the appearance is a parameter and the row itself is shared:
/// a mark added here shows up in both, labelled and ordered the same way.
struct ScratchpadFormatBar: View {
    enum Style {
        /// A window, on the system's own material.
        case pad
        /// The island, white on dark chrome.
        case island

        var buttonSize: CGFloat { self == .pad ? 26 : 28 }
        var cornerRadius: CGFloat { self == .pad ? 6 : 9 }
        var isDark: Bool { self == .island }
    }

    let style: Style
    /// The island edits through its own text view; the floating pad lets the
    /// service find the one belonging to its panel.
    var editor: NSTextView?

    @ObservedObject private var service = ScratchpadService.shared
    @ObservedObject private var l10n = L10n.shared

    private var text: ScratchpadFeatureStrings { FeatureStrings.scratchpad(l10n.language) }
    private var tint: Color { style.isDark ? .white.opacity(0.55) : .secondary }

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 4) {
                ForEach(ScratchpadMark.islandRow, id: \.self) { markButton($0) }
            }
        }
        .scrollIndicators(.hidden)
    }

    private func markButton(_ mark: ScratchpadMark) -> some View {
        Button { service.apply(mark, through: editor) } label: {
            Group {
                // A letter where one says the thing better than any glyph: every
                // symbol for a heading reads as font size instead.
                if let glyph = mark.glyph {
                    Text(verbatim: glyph).font(.system(size: 13, weight: .semibold))
                } else {
                    Image(systemName: mark.symbol).font(.system(size: 12, weight: .medium))
                }
            }
            .foregroundStyle(tint)
            .frame(width: style.buttonSize, height: style.buttonSize)
            .contentShape(RoundedRectangle(cornerRadius: style.cornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(text.label(for: mark))
        .accessibilityLabel(text.label(for: mark))
    }
}

/// The floating pad's formats, laid out after Raycast's: one glass capsule
/// with headings and text styles behind menus, link and inline code, then
/// code block and quote, then lists behind a menu. SF Symbols throughout.
struct ScratchpadFormatCapsule: View {
    @ObservedObject private var service = ScratchpadService.shared
    @ObservedObject private var l10n = L10n.shared

    private var text: ScratchpadFeatureStrings { FeatureStrings.scratchpad(l10n.language) }

    var body: some View {
        HStack(spacing: 0) {
            menu(symbol: "textformat.size", label: text.markHeading, marks: [.heading1, .heading2, .heading3])
            menu(symbol: "character.cursor.ibeam", label: text.markTextStyle,
                 marks: [.bold, .italic, .strikethrough])
            button(.link)
            button(.code)
            separator
            button(.codeBlock)
            button(.quote)
            separator
            menu(symbol: "list.bullet", label: text.markList, marks: [.bullet, .numbered, .task])
        }
        .padding(.horizontal, 6)
        .frame(height: 32)
        .fixedSize()
        .modifier(ScratchpadRoundButtonBackground(shape: Capsule(), interactive: false))
    }

    private var separator: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.15))
            .frame(width: 1, height: 16)
            .padding(.horizontal, 4)
    }

    private func button(_ mark: ScratchpadMark) -> some View {
        Button { service.apply(mark) } label: {
            Image(systemName: mark.symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(text.label(for: mark))
        .accessibilityLabel(text.label(for: mark))
    }

    private func menu(symbol: String, label: String, marks: [ScratchpadMark]) -> some View {
        Menu {
            ForEach(marks, id: \.self) { mark in
                if mark == .task {
                    // Shows the pad's own Shift-Command-L next to it; the pad's
                    // key monitor is what answers the key.
                    Button { service.apply(mark) } label: {
                        Label(text.label(for: mark), systemImage: mark.symbol)
                    }
                    .keyboardShortcut("l", modifiers: [.command, .shift])
                } else {
                    Button { service.apply(mark) } label: {
                        Label(text.label(for: mark), systemImage: mark.symbol)
                    }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 13, weight: .medium))
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .foregroundStyle(.secondary)
            .frame(height: 28)
            .padding(.horizontal, 5)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(label)
        .accessibilityLabel(label)
    }
}
