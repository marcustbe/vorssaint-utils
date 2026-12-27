// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

/// One entry of the menu `/` opens at the start of a line, as in Notion.
struct SlashCommand: Identifiable {
    let id: String
    let title: String
    let symbol: String
    /// Other words it is found by: `h1`, `todo`, `image`.
    let keywords: [String]
    /// Runs with the `/` and what followed it already taken out.
    let run: (NSTextView) -> Void

    /// The commands whose title or keywords start with `query` (or, failing
    /// that, contain it), in their own order.
    static func filter(_ commands: [SlashCommand], by query: String) -> [SlashCommand] {
        let query = query.lowercased().trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return commands }
        let words = { (command: SlashCommand) in
            [command.title.lowercased()] + command.title.lowercased().split(separator: " ").map(String.init) + command.keywords
        }
        let starting = commands.filter { words($0).contains { $0.hasPrefix(query) } }
        if !starting.isEmpty { return starting }
        return commands.filter { words($0).contains { $0.contains(query) } }
    }
}

/// The floating list `/` opens below the caret. It never takes the keyboard:
/// the text view keeps it and steers the list with the arrows, Return and Esc.
final class SlashCommandMenu {
    private final class Model: ObservableObject {
        @Published var commands: [SlashCommand] = []
        @Published var selected = 0
    }

    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private final class Host<Content: View>: NSHostingView<Content> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    private struct ListView: View {
        @ObservedObject var model: Model
        let pick: (Int) -> Void

        var body: some View {
            VStack(spacing: 0) {
                ForEach(Array(model.commands.enumerated()), id: \.element.id) { index, command in
                    let selected = index == model.selected
                    HStack(spacing: 9) {
                        Image(systemName: command.symbol)
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 18)
                            .foregroundStyle(selected ? Color.white : Color.secondary)
                        Text(command.title)
                            .font(.system(size: 13))
                            .foregroundStyle(selected ? Color.white : Color.primary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: SlashCommandMenu.rowHeight)
                    .background(RoundedRectangle(cornerRadius: 5).fill(selected ? Color.accentColor : Color.clear))
                    .contentShape(Rectangle())
                    .onHover { if $0 { model.selected = index } }
                    .onTapGesture { pick(index) }
                }
            }
            .padding(SlashCommandMenu.padding)
        }
    }

    static let rowHeight: CGFloat = 26
    static let padding: CGFloat = 5
    static let width: CGFloat = 210

    var onPick: ((SlashCommand) -> Void)?
    private let model = Model()
    private var panel: Panel?

    var selected: SlashCommand? {
        model.commands.indices.contains(model.selected) ? model.commands[model.selected] : nil
    }

    func move(by step: Int) {
        guard !model.commands.isEmpty else { return }
        model.selected = (model.selected + step + model.commands.count) % model.commands.count
    }

    /// Shows `commands` under `rect` (screen coordinates, the `/`), or above
    /// it where the screen runs out, as a child of `window`.
    func show(_ commands: [SlashCommand], below rect: NSRect, in window: NSWindow) {
        if commands.map(\.id) != model.commands.map(\.id) {
            model.commands = commands
            model.selected = 0
        }
        let panel = self.panel ?? makePanel()
        let size = NSSize(width: Self.width, height: CGFloat(commands.count) * Self.rowHeight + Self.padding * 2)
        var origin = NSPoint(x: rect.minX - Self.padding - 8, y: rect.minY - 6 - size.height)
        if let screen = window.screen?.visibleFrame {
            if origin.y < screen.minY { origin.y = rect.maxY + 6 }
            origin.x = min(max(origin.x, screen.minX + 4), screen.maxX - size.width - 4)
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        if panel.parent !== window {
            panel.parent?.removeChildWindow(panel)
            window.addChildWindow(panel, ordered: .above)
        }
        panel.orderFront(nil)
    }

    func close() {
        guard let panel else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        self.panel = nil
    }

    private func makePanel() -> Panel {
        let panel = Panel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        let backdrop = NSVisualEffectView()
        backdrop.material = .menu
        backdrop.state = .active
        backdrop.blendingMode = .behindWindow
        backdrop.wantsLayer = true
        backdrop.layer?.cornerRadius = 9
        backdrop.layer?.masksToBounds = true
        let host = Host(rootView: ListView(model: model) { [weak self] index in
            guard let self, self.model.commands.indices.contains(index) else { return }
            self.onPick?(self.model.commands[index])
        })
        host.translatesAutoresizingMaskIntoConstraints = false
        backdrop.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor),
            host.topAnchor.constraint(equalTo: backdrop.topAnchor),
            host.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor)
        ])
        panel.contentView = backdrop
        self.panel = panel
        return panel
    }
}
