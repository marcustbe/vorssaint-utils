// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import SwiftUI

/// Raycast's emoji grid: a large bare search field with the SF Symbols
/// switch and skin tone menu beside it, eight big emoji (or symbols) a row
/// under section headings, and a footer naming the selection with its actions.
struct EmojiPickerView: View {
    static let size = CGSize(width: 640, height: 476)
    static let cornerRadius: CGFloat = 26
    private static let gridPadding: CGFloat = 12
    private static let spacing: CGFloat = 6
    private static var cellSize: CGFloat {
        let columns = CGFloat(EmojiPickerSupport.columns)
        return ((size.width - gridPadding * 2 - spacing * (columns - 1)) / columns).rounded(.down)
    }

    @ObservedObject private var picker = EmojiPickerService.shared
    @ObservedObject private var l10n = L10n.shared
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var searchFocused: Bool

    private var text: EmojiPickerStrings { FeatureStrings.emojiPicker(l10n.language) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().padding(.horizontal, 14)
            grid
            Divider().padding(.horizontal, 14)
            footer
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background { HUDBackdrop(cornerRadius: Self.cornerRadius, contrast: .high) }
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .onChange(of: picker.focusSerial) { _, _ in searchFocused = true }
        .onAppear { searchFocused = true }
    }

    // MARK: - Header

    private var isEmoji: Bool { picker.mode == .emoji }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: isEmoji ? "face.smiling" : "square.on.circle")
                .font(.system(size: 20))
                .foregroundStyle(.secondary)
                .frame(width: 26)
                .accessibilityHidden(true)
            TextField(isEmoji ? text.searchPlaceholder : text.symbolSearchPlaceholder, text: $picker.query)
                .textFieldStyle(.plain)
                .font(.system(size: 22))
                .focused($searchFocused)
            modeMenu
            if isEmoji { toneMenu } else { fillMenu }
        }
        .padding(.leading, 20)
        .padding(.trailing, 14)
        .frame(height: 60)
    }

    /// Emoji or SF Symbols (Tab switches too). It hugs its label like the old
    /// category menu; the slot to its right stays put, so only its own
    /// leading edge moves.
    private var modeMenu: some View {
        Menu {
            Picker(selection: $picker.mode) {
                Label(text.modeEmoji, systemImage: "face.smiling").tag(EmojiPickerService.Mode.emoji)
                Label(text.modeSymbols, systemImage: "square.on.circle").tag(EmojiPickerService.Mode.symbols)
            } label: { EmptyView() }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 5) {
                modeLabel(isEmoji ? text.modeEmoji : text.modeSymbols,
                          symbol: isEmoji ? "face.smiling" : "square.on.circle")
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .frame(height: 30)
        }
        .menuStyle(.button)
        .buttonStyle(PanelHoverButtonStyle(cornerRadius: 15))
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Tab")
    }

    private func modeLabel(_ title: String, symbol: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
            Text(title)
                .font(.system(size: 13))
        }
    }

    /// Sits where the skin tone menu does in emoji mode, same size.
    private var fillMenu: some View {
        Menu {
            Picker(selection: $picker.symbolFill) {
                Label(text.fillAll, systemImage: "circle.lefthalf.filled").tag(SymbolPickerSupport.Fill.all)
                Label(text.fillOutline, systemImage: "circle").tag(SymbolPickerSupport.Fill.outline)
                Label(text.fillFilled, systemImage: "circle.fill").tag(SymbolPickerSupport.Fill.filled)
            } label: { EmptyView() }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Image(systemName: fillSymbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 30, height: 30)
        }
        .menuStyle(.button)
        .buttonStyle(PanelHoverButtonStyle(cornerRadius: 15))
        .menuIndicator(.hidden)
        .fixedSize()
        .help(text.fill)
        .accessibilityLabel(text.fill)
    }

    private var fillSymbol: String {
        switch picker.symbolFill {
        case .all: return "circle.lefthalf.filled"
        case .outline: return "circle"
        case .filled: return "circle.fill"
        }
    }

    private var toneMenu: some View {
        Menu {
            ForEach(CommandBarEmoji.SkinTone.allCases) { tone in
                Button {
                    picker.skinTone = tone
                } label: {
                    if tone == picker.skinTone {
                        Label(tone.swatch, systemImage: "checkmark")
                    } else {
                        Text(tone.swatch)
                    }
                }
            }
        } label: {
            Text(picker.skinTone.swatch)
                .font(.system(size: 17))
                .frame(width: 30, height: 30)
        }
        .menuStyle(.button)
        .buttonStyle(PanelHoverButtonStyle(cornerRadius: 15))
        .menuIndicator(.hidden)
        .fixedSize()
        .help(text.skinTone)
        .accessibilityLabel(text.skinTone)
    }

    // MARK: - Grid

    /// Both grids stay alive and only the visible one takes the pointer, so
    /// switching modes doesn't rebuild either.
    private var grid: some View {
        ZStack {
            gridView(rows: picker.rows, empty: text.noResults, active: isEmoji) { cellView($0) }
                .opacity(isEmoji ? 1 : 0)
                .allowsHitTesting(isEmoji)
                .accessibilityHidden(!isEmoji)
            gridView(rows: picker.symbolRows, empty: text.noSymbols, active: !isEmoji) { symbolCellView($0) }
                .opacity(isEmoji ? 0 : 1)
                .allowsHitTesting(!isEmoji)
                .accessibilityHidden(isEmoji)
        }
    }

    private func gridView<C, Cell: View>(rows: [EmojiPickerSupport.GridRow<C>], empty: String, active: Bool,
                                         @ViewBuilder cell: @escaping (C) -> Cell) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Self.spacing) {
                    ForEach(rows) { row in
                        if let title = row.title {
                            heading(title, first: row.id == rows.first?.id)
                                .id(row.id)
                        } else {
                            HStack(spacing: Self.spacing) {
                                ForEach(row.cells, id: \.id) { item in
                                    cell(item)
                                }
                            }
                            .id(row.id)
                        }
                    }
                }
                .padding(Self.gridPadding)
            }
            .overlay {
                if rows.isEmpty {
                    Text(empty)
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                }
            }
            .onChange(of: picker.keyboardMoveSerial) { _, _ in
                guard active, let id = picker.selectedID,
                      let row = rows.first(where: { $0.cells.contains { $0.id == id } })
                else { return }
                // The first row brings its heading into view with it.
                let first = rows.first(where: { !$0.cells.isEmpty })?.id == row.id
                proxy.scrollTo(first ? rows.first?.id : row.id)
            }
        }
    }

    private func heading(_ title: String, first: Bool) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.leading, 4)
            .padding(.top, first ? 2 : 10)
            .padding(.bottom, 2)
            .contextMenu {
                if title == text.recentlyUsed {
                    Button(text.clearRecents) { picker.clearRecents() }
                }
            }
    }

    private func cellView(_ cell: EmojiPickerSupport.Cell) -> some View {
        let selected = picker.selectedID == cell.id
        return Text(cell.emoji.rendered(picker.skinTone))
            .font(.system(size: 38))
            .frame(width: Self.cellSize, height: Self.cellSize)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .glassFill(selected ? .pressed : .control.opacity(0.6))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: selected ? 2 : 0)
            )
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                guard case .active = phase else { return }
                let pointer = NSEvent.mouseLocation
                guard pointer != picker.lastHoverPointer else { return }
                picker.lastHoverPointer = pointer
                if picker.selectedID != cell.id { picker.selectedID = cell.id }
            }
            .onTapGesture { picker.paste(cell) }
            .contextMenu { emojiMenu(cell) }
            .help(cell.emoji.displayName)
            .accessibilityElement()
            .accessibilityLabel(cell.emoji.displayName)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: text.copy) { picker.copy(cell) }
    }

    private func symbolCellView(_ cell: SymbolPickerSupport.Cell) -> some View {
        let selected = picker.selectedID == cell.id
        return Image(systemName: cell.symbol.name)
            .font(.system(size: 26))
            .foregroundStyle(.primary)
            .frame(width: Self.cellSize, height: Self.cellSize)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .glassFill(selected ? .pressed : .control.opacity(0.6))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: selected ? 2 : 0)
            )
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                guard case .active = phase else { return }
                let pointer = NSEvent.mouseLocation
                guard pointer != picker.lastHoverPointer else { return }
                picker.lastHoverPointer = pointer
                if picker.selectedID != cell.id { picker.selectedID = cell.id }
            }
            .onTapGesture { picker.paste(cell) }
            .contextMenu { symbolMenu(cell) }
            .help(cell.symbol.name)
            .accessibilityElement()
            .accessibilityLabel(cell.symbol.name)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: text.copySymbol) { picker.copy(cell) }
    }

    // MARK: - Right-click menus

    /// The footer's actions for the clicked cell, keys shown as in the footer.
    @ViewBuilder
    private func emojiMenu(_ cell: EmojiPickerSupport.Cell) -> some View {
        Button(AXIsProcessTrusted() ? text.paste : text.copy) { picker.paste(cell) }
            .keyboardShortcut(.return, modifiers: [])
        Button(text.copy) { picker.copy(cell) }
            .keyboardShortcut("c", modifiers: .command)
    }

    /// Every way out for a symbol, Copy SVG included (it has no room in the
    /// footer).
    @ViewBuilder
    private func symbolMenu(_ cell: SymbolPickerSupport.Cell) -> some View {
        Button(symbolPasteTitle) { picker.paste(cell) }
            .keyboardShortcut(.return, modifiers: [])
        Divider()
        Button(text.copySymbol) { picker.copy(cell) }
            .keyboardShortcut("c", modifiers: .command)
        Button(text.copyName) { picker.copySymbolName(cell) }
            .keyboardShortcut("c", modifiers: [.command, .shift])
        Button(text.copySVG) { picker.copySymbolSVG(cell) }
            .keyboardShortcut("c", modifiers: [.command, .option])
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 8) {
            if isEmoji, let cell = picker.selectedCell {
                Text(cell.emoji.rendered(picker.skinTone))
                    .font(.system(size: 18))
                Text(cell.emoji.displayName)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else if !isEmoji, let cell = picker.selectedSymbol {
                Image(systemName: cell.symbol.name)
                    .font(.system(size: 16))
                    .foregroundStyle(.primary)
                    .frame(minWidth: 22)
                Text(cell.symbol.name)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 12)
            if isEmoji {
                footerAction(title: AXIsProcessTrusted() ? text.paste : text.copy, keys: "↩") {
                    picker.pasteSelection()
                }
                Divider().frame(height: 14)
                footerAction(title: text.copy, keys: "⌘C") { picker.copySelection() }
            } else {
                footerAction(title: symbolPasteTitle, keys: "↩") { picker.pasteSelection() }
                Divider().frame(height: 14)
                footerAction(title: text.copySymbol, keys: "⌘C") { picker.copySelection() }
                Divider().frame(height: 14)
                footerAction(title: text.copyName, keys: "⇧⌘C") { picker.copySymbolName() }
            }
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .frame(height: 44)
    }

    /// Figma takes the symbol as a vector, other apps get its name; without
    /// Accessibility both land on the clipboard.
    private var symbolPasteTitle: String {
        let trusted = AXIsProcessTrusted()
        if picker.pastesVectors { return trusted ? text.pasteVector : text.copySVG }
        return trusted ? text.pasteName : text.copyName
    }

    private func footerAction(title: String, keys: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                Text(keys)
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 5)
                    .frame(minWidth: 20, minHeight: 18)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .glassFill(.control)
                    )
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
        }
        .buttonStyle(PanelHoverButtonStyle(cornerRadius: 8))
        .disabled(!picker.hasSelection)
    }
}
