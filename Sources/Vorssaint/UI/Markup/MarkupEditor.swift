// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

/// A window for drawing on one picture. Done hands the marked-up PNG to the
/// caller (a screenshot overwrites its file; the scratchpad links a new one),
/// Copy puts it on the clipboard. Closing with changes asks first.
final class MarkupEditorController: NSObject, NSWindowDelegate {
    private static var open: [MarkupEditorController] = []

    private let document: MarkupDocument
    private let canvas: MarkupCanvasView
    private let onDone: (Data) -> Void
    private var window: NSWindow?
    private var keyMonitor: Any?
    private var finished = false

    /// Opens `url` for markup; nil when it isn't a picture.
    @discardableResult
    static func open(_ url: URL, title: String? = nil, onDone: @escaping (Data) -> Void) -> Bool {
        guard let document = MarkupDocument(url: url) else { return false }
        let controller = MarkupEditorController(document: document, onDone: onDone)
        open.append(controller)
        controller.show(title: title ?? url.lastPathComponent)
        return true
    }

    private init(document: MarkupDocument, onDone: @escaping (Data) -> Void) {
        self.document = document
        self.canvas = MarkupCanvasView(document: document)
        self.onDone = onDone
        super.init()
    }

    private func show(title: String) {
        let view = MarkupEditorView(document: document, canvas: canvas,
                                    onCopy: { [weak self] in self?.copyPicture() },
                                    onDone: { [weak self] in self?.done() })
        let host = NSHostingController(rootView: view)
        host.sizingOptions = []
        let window = NSWindow(contentViewController: host)
        window.title = title
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = false
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]

        // The picture at its own size when it fits, else 85% of the screen.
        let visible = NSScreen.pointerVisibleFrame
        let picture = CGSize(width: document.pixelSize.width / document.unit,
                             height: document.pixelSize.height / document.unit)
        let chrome = CGSize(width: 48, height: MarkupEditorView.barHeight + 40)
        let width = min(max(picture.width + chrome.width, 620), visible.width * 0.85)
        let height = min(max(picture.height + chrome.height, 420), visible.height * 0.85)
        window.setContentSize(CGSize(width: width.rounded(), height: height.rounded()))
        window.contentMinSize = CGSize(width: 620, height: 360)
        window.setFrameOrigin(NSPoint(x: visible.midX - window.frame.width / 2,
                                      y: visible.midY - window.frame.height / 2))
        self.window = window
        installKeyMonitor()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(canvas)
    }

    // MARK: - Actions

    private func copyPicture() {
        canvas.commitText()
        guard let png = document.renderedPNG() else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
    }

    private func done() {
        canvas.commitText()
        if document.hasChanges, let png = document.renderedPNG() {
            onDone(png)
        }
        finished = true
        window?.close()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        canvas.commitText()
        guard !finished, document.hasChanges else { return true }
        let alert = NSAlert()
        alert.messageText = "Save your markup?"
        alert.informativeText = "Your drawing is lost if you don't save it."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Don't Save")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: sender) { [weak self] response in
            guard let self else { return }
            switch response {
            case .alertFirstButtonReturn: self.done()
            case .alertSecondButtonReturn:
                self.finished = true
                sender.close()
            default: break
            }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        Self.open.removeAll { $0 === self }
    }

    // MARK: - Keys

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = self.window, event.window === window else { return event }
            return self.handle(event) ? nil : event
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        if canvas.isEditingText { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if flags == .command {
            switch key {
            case "z": document.undo(); return true
            case "c": copyPicture(); return true
            case "s": done(); return true
            case "w": window?.performClose(nil); return true
            default: return false
            }
        }
        if flags == [.command, .shift], key == "z" { document.redo(); return true }
        guard flags.subtracting([.shift, .numericPad, .function]).isEmpty else { return false }
        switch event.keyCode {
        case 36, 76: done(); return true // Return, Enter
        case 53: window?.performClose(nil); return true // Esc
        default: break
        }
        if let tool = MarkupTool.allCases.first(where: { $0.key == key }) {
            document.tool = tool
            return true
        }
        if let digit = Int(key), (1...MarkupColor.all.count).contains(digit) {
            document.color = MarkupColor.all[digit - 1]
            return true
        }
        return false
    }
}

struct MarkupEditorView: View {
    static let barHeight: CGFloat = 52

    @ObservedObject var document: MarkupDocument
    let canvas: MarkupCanvasView
    let onCopy: () -> Void
    let onDone: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            bar
                .frame(height: Self.barHeight)
            MarkupCanvas(view: canvas)
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
                .padding(.top, 8)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .ignoresSafeArea()
    }

    private var bar: some View {
        HStack(spacing: 8) {
            // Room for the traffic lights.
            Spacer().frame(width: 70)
            Spacer(minLength: 0)
            capsule {
                ForEach(MarkupTool.allCases) { tool in
                    iconButton(tool.symbol, help: "\(tool.title) (\(tool.key.uppercased()))",
                               selected: document.tool == tool) { document.tool = tool }
                }
            }
            capsule {
                Menu {
                    ForEach(Array(MarkupColor.all.enumerated()), id: \.element.id) { index, item in
                        Button {
                            document.color = item
                        } label: {
                            Label {
                                Text("\(item.id)  \(index + 1)")
                            } icon: {
                                Image(nsImage: Self.swatch(item.color))
                            }
                        }
                    }
                } label: {
                    Circle()
                        .fill(Color(nsColor: document.color.color))
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 1))
                        .frame(width: 16, height: 16)
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(PanelHoverButtonStyle(cornerRadius: 6))
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Colour")
                Menu {
                    Picker("Line", selection: $document.width) {
                        ForEach(MarkupWidth.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Image(systemName: "lineweight")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(PanelHoverButtonStyle(cornerRadius: 6))
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Line width")
            }
            capsule {
                iconButton("arrow.uturn.backward", help: "Undo (⌘Z)", selected: false) { document.undo() }
                    .disabled(!document.canUndo)
                iconButton("arrow.uturn.forward", help: "Redo (⇧⌘Z)", selected: false) { document.redo() }
                    .disabled(!document.canRedo)
            }
            Spacer(minLength: 0)
            Button("Copy", action: onCopy)
                .help("Copy the picture (⌘C)")
            Button("Done", action: onDone)
                .buttonStyle(.borderedProminent)
                .help("Save (Return)")
        }
        .controlSize(.large)
        .padding(.horizontal, 12)
    }

    @ViewBuilder
    private func capsule<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let row = HStack(spacing: 2) { content() }.padding(4)
        if #available(macOS 26.0, *) {
            row.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        } else {
            row.background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(.regularMaterial))
        }
    }

    private func iconButton(_ symbol: String, help: String, selected: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.primary)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(selected ? Color.primary.opacity(0.13) : Color.clear))
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(PanelHoverButtonStyle(cornerRadius: 6))
        .help(help)
    }

    private static func swatch(_ color: NSColor) -> NSImage {
        let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5)).fill()
            NSColor.secondaryLabelColor.setStroke()
            NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5)).stroke()
            return true
        }
        return image
    }
}
