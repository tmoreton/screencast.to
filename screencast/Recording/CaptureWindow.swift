import AppKit
import ScreenCaptureKit

extension CaptureWindow {
    @MainActor
    static func available() async throws -> [CaptureWindow] {
        guard CGPreflightScreenCaptureAccess() else { throw RecordingError.screenAccessRequired }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        try Task.checkCancellation()
        let displays = CaptureDisplay.connected
        return content.windows.compactMap { CaptureWindow($0, displays: displays) }
            .sorted { $0.menuLabel.localizedStandardCompare($1.menuLabel) == .orderedAscending }
    }

    @MainActor
    init?(_ window: SCWindow, displays: [CaptureDisplay]) {
        guard let owner = window.owningApplication else { return nil }
        self.init(id: window.windowID, processID: owner.processID, appName: owner.applicationName,
                  title: window.title, layer: window.windowLayer, isOnScreen: window.isOnScreen,
                  quartzFrame: window.frame, displays: displays)
    }

    /// Choose the display containing most of the window. Quartz coordinates
    /// share the top-left origin of the primary display, even on other screens.
    @MainActor
    init?(id: CGWindowID, processID: pid_t, appName: String, title: String?,
          layer: Int, isOnScreen: Bool, quartzFrame: CGRect, displays: [CaptureDisplay]) {
        guard id != kCGNullWindowID, processID != ProcessInfo.processInfo.processIdentifier,
              !appName.isEmpty, layer == 0, isOnScreen, let primary = displays.first,
              !quartzFrame.isInfinite, quartzFrame.width >= 2, quartzFrame.height >= 2 else { return nil }
        let frame = CaptureDisplay.globalRect(region: quartzFrame, in: primary.frame)
        guard let display = Self.display(for: frame, in: displays) else { return nil }
        self.init(id: id, processID: processID,
                  title: title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                  appName: appName, displayID: display.id, frame: frame)
    }

    static func display(for frame: CGRect, in displays: [CaptureDisplay]) -> CaptureDisplay? {
        func area(_ display: CaptureDisplay) -> CGFloat {
            let overlap = frame.intersection(display.frame)
            return overlap.width * overlap.height
        }
        guard let best = displays.max(by: { area($0) < area($1) }), area(best) > 0 else { return nil }
        return best
    }

    /// A title can change (e.g. switching tabs). Never substitute another
    /// window from the same application or a reused ID from another process.
    nonisolated func matches(id: CGWindowID, processID: pid_t?) -> Bool {
        self.id == id && self.processID == processID
    }

    /// Get only the selected window's geometry, without capturing pixels or
    /// enumerating applications on every move. Off-screen includes minimized.
    nonisolated func currentFrame() -> CGRect? {
        guard let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]])?.first else {
            return nil
        }
        return visibleFrame(info, primaryHeight: CGDisplayBounds(CGMainDisplayID()).height)
    }

    nonisolated func visibleFrame(_ info: [String: Any], primaryHeight: CGFloat) -> CGRect? {
        guard let number = info[kCGWindowNumber as String] as? CGWindowID,
              matches(id: number, processID: info[kCGWindowOwnerPID as String] as? pid_t),
              info[kCGWindowIsOnscreen as String] as? Bool == true,
              let bounds = info[kCGWindowBounds as String] as? [String: Any],
              let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary), !rect.isEmpty else { return nil }
        return CGRect(x: rect.minX, y: primaryHeight - rect.maxY,
                      width: rect.width, height: rect.height)
    }

    /// The movie retains its initial dimensions. Include any letterboxing
    /// from a later resize when mapping pointer coordinates into the movie.
    nonisolated static func zoomRect(frame: CGRect, output: CGSize) -> CGRect {
        let scale = max(frame.width / output.width, frame.height / output.height)
        let width = output.width * scale, height = output.height * scale
        return CGRect(x: frame.midX - width / 2, y: frame.midY - height / 2, width: width, height: height)
    }
}
