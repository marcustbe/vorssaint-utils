// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

/// Copies a capture as picture data plus its file name. Picture data alone has no
/// name, so Chromium apps call every pasted capture "image.png". The name travels
/// in Chromium's own custom-data type, which a page reads with
/// `clipboardData.getData("application/x-image-filename")` and every other app
/// ignores; a file URL would make some apps paste a path or an attachment instead.
enum CapturePasteboard {
    static let nameType = "application/x-image-filename"
    private static let chromiumCustomData = NSPasteboard.PasteboardType("org.chromium.web-custom-data")

    static func write(png: Data, fileName: String, to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        pasteboard.declareVorssaintSource()
        pasteboard.setData(png, forType: .png)
        pasteboard.setData(customData([(nameType, fileName)]), forType: chromiumCustomData)
    }

    /// Chromium's pickle: payload size, entry count, then each string as a UTF-16
    /// length and its little-endian units, padded to four bytes.
    static func customData(_ entries: [(type: String, value: String)]) -> Data {
        var payload = Data()
        func append(_ value: UInt32) {
            withUnsafeBytes(of: value.littleEndian) { payload.append(contentsOf: $0) }
        }
        func append(_ string: String) {
            let units = Array(string.utf16)
            append(UInt32(units.count))
            for unit in units {
                withUnsafeBytes(of: unit.littleEndian) { payload.append(contentsOf: $0) }
            }
            while payload.count % 4 != 0 { payload.append(0) }
        }
        append(UInt32(entries.count))
        for entry in entries {
            append(entry.type)
            append(entry.value)
        }
        var pickle = withUnsafeBytes(of: UInt32(payload.count).littleEndian) { Data($0) }
        pickle.append(payload)
        return pickle
    }
}
