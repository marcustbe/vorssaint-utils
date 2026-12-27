import Cocoa

/// Orders windows the way Stage Manager draws them: the stage in the middle first, then the strip of
/// recent apps from top to bottom, display by display starting with the one you are on.
///
/// Stage Manager draws a strip thumbnail by moving the app's real window, so the window list reports a
/// strip window at its thumbnail's frame. Each thumbnail sits under a WindowManager-owned "Gesture Blocking
/// Overlay" window with exactly the same frame (measured on macOS 26/27), which tells strip windows apart
/// from small windows that merely sit near the left edge. Reading owners and frames needs no Screen Recording.
enum StageManagerOrder {
    struct ListedWindow: Equatable {
        let wid: CGWindowID
        let pid: pid_t
        let isWindowManager: Bool
        let frame: CGRect
    }

    static var isEnabled: Bool {
        UserDefaults(suiteName: "com.apple.WindowManager")?.bool(forKey: "GloballyEnabled") ?? false
    }

    /// Rank by window id; windows Stage Manager doesn't show (minimized, hidden, other Spaces, strip overflow) are absent.
    static func ranks() -> [CGWindowID: Int] {
        let displays = NSScreen.screens.map { $0.frame.toCgCoordinates() }
        return ranks(listed: onScreenWindows(), displays: displays)
    }

    /// Pure kernel. `listed` is front to back; `displays` are in CoreGraphics (top-left origin) coordinates.
    static func ranks(listed: [ListedWindow], displays: [CGRect]) -> [CGWindowID: Int] {
        let slotFrames = Set(listed.filter { $0.isWindowManager && isSlotSized($0.frame) }.map { HashableRect($0.frame) })
        let appWindows = listed.filter { !$0.isWindowManager }
        guard let front = appWindows.first(where: { !slotFrames.contains(HashableRect($0.frame)) }) else { return [:] }
        let displayOrder = ordered(displays, startingWith: displayIndex(front.frame, displays))
        var result = [CGWindowID: Int]()
        for display in displayOrder {
            let onDisplay = appWindows.filter { displayIndex($0.frame, displays) == display }
            let stage = onDisplay.filter { !slotFrames.contains(HashableRect($0.frame)) }
            let strip = onDisplay.filter { slotFrames.contains(HashableRect($0.frame)) }
            // Stable sort keeps z-order inside one slot (an app's grouped windows).
            let stripTopFirst = strip.enumerated().sorted {
                $0.element.frame.minY != $1.element.frame.minY ? $0.element.frame.minY < $1.element.frame.minY : $0.offset < $1.offset
            }.map { $0.element }
            for window in stage + stripTopFirst where result[window.wid] == nil {
                result[window.wid] = result.count
            }
        }
        return result
    }

    private static func onScreenWindows() -> [ListedWindow] {
        let ownPid = ProcessInfo.processInfo.processIdentifier
        let windowManagerPid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.WindowManager").first?.processIdentifier
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return info.compactMap { entry in
            guard (entry[kCGWindowLayer as String] as? Int) == 0,
                  let number = entry[kCGWindowNumber as String] as? Int,
                  let pid = entry[kCGWindowOwnerPID as String] as? pid_t, pid != ownPid,
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: boundsDict),
                  frame.width > 1, frame.height > 1 else { return nil }
            let isWindowManager = pid == windowManagerPid || (entry[kCGWindowOwnerName as String] as? String) == "WindowManager"
            return ListedWindow(wid: CGWindowID(number), pid: pid, isWindowManager: isWindowManager, frame: frame)
        }
    }

    /// Strip thumbnails are under ~160pt (a narrow window's is ~75pt wide); WindowManager's stage overlays are
    /// display-sized. Its 66×82 app-icon badges pass too, but never share a frame with an app window.
    private static func isSlotSized(_ frame: CGRect) -> Bool {
        frame.width < 400 && frame.height < 400
    }

    private static func displayIndex(_ frame: CGRect, _ displays: [CGRect]) -> Int {
        let center = CGPoint(x: frame.midX, y: frame.midY)
        if let i = displays.firstIndex(where: { $0.contains(center) }) { return i }
        return displays.indices.max { displays[$0].intersection(frame).area < displays[$1].intersection(frame).area } ?? 0
    }

    private static func ordered(_ displays: [CGRect], startingWith first: Int) -> [Int] {
        guard !displays.isEmpty else { return [0] }
        return [first] + displays.indices.filter { $0 != first }
    }

    private struct HashableRect: Hashable {
        let x: Int, y: Int, w: Int, h: Int
        init(_ r: CGRect) { x = Int(r.minX.rounded()); y = Int(r.minY.rounded()); w = Int(r.width.rounded()); h = Int(r.height.rounded()) }
    }
}

private extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }

    /// AppKit screen frames have a bottom-left origin on the primary display; CGWindow bounds use top-left.
    func toCgCoordinates() -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: minX, y: primaryHeight - maxY, width: width, height: height)
    }
}
