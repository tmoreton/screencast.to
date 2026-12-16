import AppKit

/// Snapshot geometry. NSScreen objects can change in place during reconfiguration.
struct CaptureDisplay: Identifiable, Equatable {
    let id: CGDirectDisplayID
    let name: String
    let frame: CGRect
    let scale: CGFloat

    static var connected: [CaptureDisplay] {
        NSScreen.screens.compactMap { screen in
            guard let id = screen.captureID else { return nil }
            return CaptureDisplay(id: id, name: screen.localizedName,
                                  frame: screen.frame, scale: screen.backingScaleFactor)
        }
    }

    var screen: NSScreen? { NSScreen.screens.first { $0.captureID == id } }

    func label(in displays: [CaptureDisplay]) -> String {
        // Identical monitors often have the same localized name and resolution.
        guard displays.count > 1, let main = displays.first else { return name }
        if main.id == id { return name + " (Main)" }
        let peers = displays.filter { $0.name == name }
        guard peers.count > 1 else { return name }
        if displays.count == 2 {
            if frame.maxX <= main.frame.minX { return name + " (Left)" }
            if frame.minX >= main.frame.maxX { return name + " (Right)" }
            return name + (frame.minY >= main.frame.maxY ? " (Above)" : " (Below)")
        }
        let ordered = peers.sorted {
            if $0.frame.minX != $1.frame.minX { return $0.frame.minX < $1.frame.minX }
            return $0.frame.maxY > $1.frame.maxY
        }
        return name + " \((ordered.firstIndex(of: self) ?? 0) + 1)"
    }

    /// Convert display-local, top-left points into global, bottom-left AppKit points.
    static func globalRect(region: CGRect?, in frame: CGRect) -> CGRect {
        guard let region else { return frame }
        return CGRect(x: frame.minX + region.minX, y: frame.maxY - region.maxY,
                      width: region.width, height: region.height)
    }

    enum Change { case unchanged, moved, resized, disconnected }

    func change(in displays: [CaptureDisplay]) -> Change {
        guard let next = displays.first(where: { $0.id == id }) else { return .disconnected }
        if next.frame.size != frame.size || next.scale != scale { return .resized }
        return next.frame.origin == frame.origin ? .unchanged : .moved
    }
}

extension NSScreen {
    var captureID: CGDirectDisplayID? {
        let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        return number?.uint32Value
    }
}
