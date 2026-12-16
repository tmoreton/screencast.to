import Foundation
import CoreGraphics

/// AppKit points. A display left of or below the primary can have negative origins.
enum RecordingOverlayLayout {
    static func clamped(_ frame: CGRect, to area: CGRect) -> CGRect {
        let width = min(frame.width, area.width)
        let height = min(frame.height, area.height)
        return CGRect(
            x: min(max(frame.minX, area.minX), area.maxX - width),
            y: min(max(frame.minY, area.minY), area.maxY - height),
            width: width, height: height
        )
    }

    /// Reuse the user's position on this display. A restored frame on another
    /// monitor or a monitor that has disappeared starts at the top center.
    static func panelFrame(size: CGSize, in visible: CGRect, topInset: CGFloat,
                           previous: CGRect? = nil) -> CGRect {
        let origin: CGPoint
        if let previous, visible.contains(CGPoint(x: previous.midX, y: previous.midY)) {
            origin = previous.origin
        } else {
            origin = CGPoint(x: visible.midX - size.width / 2, y: visible.maxY - size.height - topInset)
        }
        return clamped(CGRect(origin: origin, size: size), to: visible)
    }

    /// Keep the bubble circular even when a small crop cannot fit its usual size.
    static func bubbleFrame(diameter: CGFloat, in area: CGRect, inset: CGFloat,
                            center: CGPoint? = nil) -> CGRect {
        let side = min(diameter, area.width, area.height)
        let x = center.map { $0.x - side / 2 } ?? area.maxX - side - min(inset, (area.width - side) / 2)
        let y = center.map { $0.y - side / 2 } ?? area.minY + min(inset, (area.height - side) / 2)
        return clamped(CGRect(x: x, y: y, width: side, height: side), to: area)
    }
}
