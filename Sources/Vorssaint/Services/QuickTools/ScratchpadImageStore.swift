// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import UniformTypeIdentifiers

/// Pictures in the scratchpad. The text stays Markdown: a picture is a line
/// `![name.png](</path/to/name.png>)` pointing at the picture's own file, so
/// nothing is copied and the path is the real one. A pasted picture with no
/// file is written to the app's folder and linked by its full path.
final class ScratchpadImageStore {
    static let shared = ScratchpadImageStore()

    private let cache = NSCache<NSString, NSImage>()

    private var directory: URL? {
        PrivateFileStore.containerURL?.appendingPathComponent("Scratchpad Images", isDirectory: true)
    }

    // MARK: - Reading

    private func fileURL(for location: ScratchpadSupport.ImageLocation) -> URL? {
        switch location {
        case .stored(let name): return directory?.appendingPathComponent(name)
        case .file(let path): return URL(fileURLWithPath: path)
        }
    }

    /// The picture a reference points at, or nil when the file is gone.
    func image(at location: ScratchpadSupport.ImageLocation) -> NSImage? {
        guard let url = fileURL(for: location) else { return nil }
        let key = url.path as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let image = NSImage(contentsOf: url) else { return nil }
        cache.setObject(image, forKey: key)
        return image
    }

    /// For the formatted reading, which sees pictures as URLs.
    func image(for url: URL) -> NSImage? {
        if url.isFileURL { return image(at: .file(url.path)) }
        guard url.scheme == ScratchpadSupport.imageScheme,
              let location = ScratchpadSupport.imageLocation(of: url.absoluteString) else { return nil }
        return image(at: location)
    }

    /// Every picture in `text` the store can draw, by where its Markdown sits.
    func pictures(in text: NSString) -> [PlainTextEditor.Picture] {
        ScratchpadSupport.imageReferences(in: text).compactMap { reference in
            image(at: reference.location).map {
                PlainTextEditor.Picture(range: reference.range, image: $0, title: reference.title,
                                        collapsed: reference.collapsed, toggledMarkdown: reference.toggledMarkdown)
            }
        }
    }

    // MARK: - Markup

    /// Opens the picture in `markdown` for drawing on. Done writes the
    /// marked-up picture as a new file beside the pasted ones and hands back
    /// Markdown linking it, open; the original file is never changed.
    func editPicture(markdown: String, replace: @escaping (String) -> Void) {
        guard let reference = ScratchpadSupport.imageReferences(in: markdown as NSString).first,
              let url = fileURL(for: reference.location) else { return }
        MarkupEditorController.open(url, title: reference.title) { [weak self] png in
            guard let self, let saved = self.write(png, extension: "png") else { return }
            replace(ScratchpadSupport.imageMarkdown(title: reference.title, destination: saved.path, expanded: true))
        }
    }

    // MARK: - Adding

    /// The Markdown for what a paste or a drop carries: picture files first,
    /// then picture data. Text wins over picture data, so a paste from an app
    /// that also offers a picture of its text still pastes the text.
    func importMarkdown(from pasteboard: NSPasteboard) -> String? {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true,
            .urlReadingContentsConformToTypes: [UTType.image.identifier]
        ]
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL], !urls.isEmpty {
            return markdown(forFiles: urls)
        }
        let types = pasteboard.types ?? []
        guard !types.contains(.string) else { return nil }
        for type in [NSPasteboard.PasteboardType.png, .tiff] where types.contains(type) {
            guard let data = pasteboard.data(forType: type) else { continue }
            if let url = type == .png ? write(data, extension: "png") : writePNG(fromImageData: data) {
                return ScratchpadSupport.imageMarkdown(forFile: url.path, title: "Pasted image.png")
            }
        }
        return nil
    }

    /// Links each picture file where it is; nothing is copied.
    func markdown(forFiles urls: [URL]) -> String? {
        let pictures = urls.compactMap { url -> String? in
            let path = url.standardizedFileURL.path
            guard case .file? = ScratchpadSupport.imageLocation(of: path) ?? convertible(url) else { return nil }
            return ScratchpadSupport.imageMarkdown(forFile: path)
        }
        return pictures.isEmpty ? nil : pictures.joined(separator: "\n")
    }

    /// A picture whose extension the pad does not list but which still
    /// opens as one (a .jpe, say) is linked too.
    private func convertible(_ url: URL) -> ScratchpadSupport.ImageLocation? {
        NSImage(contentsOf: url) != nil ? .file(url.path) : nil
    }

    private func writePNG(fromImageData data: Data) -> URL? {
        guard let rep = NSBitmapImageRep(data: data) ?? NSImage(data: data)?.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)),
              let png = rep.representation(using: .png, properties: [:]) else { return nil }
        return write(png, extension: "png")
    }

    private func write(_ data: Data, extension ext: String) -> URL? {
        guard let directory, PrivateFileStore.createDirectory(at: directory) else { return nil }
        let url = directory.appendingPathComponent("\(UUID().uuidString).\(ext)")
        do {
            try data.write(to: url, options: [.atomic])
            return url
        } catch {
            return nil
        }
    }

    // MARK: - Tidying

    /// Deletes the pasted pictures no pad has pointed at for
    /// `ScratchpadRecovery.keepFor` (30 days). A picture's path may already
    /// sit in a message sent elsewhere, and deleted text can be put back
    /// from Recently Deleted, so a file stays well after its text goes.
    /// Only the app's own folder is tidied; a linked file elsewhere is never
    /// touched. When each file was first seen unused is kept in
    /// `Unused.json` beside the pictures.
    func removePictures(notIn texts: [String], now: Date = Date()) {
        guard let directory,
              let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        let folder = directory.standardizedFileURL.path
        var kept = Set<String>()
        for text in texts {
            for reference in ScratchpadSupport.imageReferences(in: text as NSString) {
                switch reference.location {
                case .stored(let name): kept.insert(name)
                case .file(let path):
                    let url = URL(fileURLWithPath: path).standardizedFileURL
                    if url.deletingLastPathComponent().path == folder { kept.insert(url.lastPathComponent) }
                }
            }
        }
        let ledgerURL = directory.appendingPathComponent("Unused.json")
        let released = (try? Data(contentsOf: ledgerURL))
            .flatMap { try? JSONDecoder().decode([String: Date].self, from: $0) } ?? [:]
        let tidy = ScratchpadRecovery.pictureTidy(files: files.filter(ScratchpadSupport.isImageFileName),
                                                  kept: kept, released: released, now: now)
        for file in tidy.delete {
            let url = directory.appendingPathComponent(file)
            try? FileManager.default.removeItem(at: url)
            cache.removeObject(forKey: url.path as NSString)
        }
        guard tidy.released != released else { return }
        if tidy.released.isEmpty {
            try? FileManager.default.removeItem(at: ledgerURL)
        } else if let data = try? JSONEncoder().encode(tidy.released) {
            _ = PrivateFileStore.write(data, to: ledgerURL)
        }
    }
}
