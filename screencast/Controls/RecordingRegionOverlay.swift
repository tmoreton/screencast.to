import AppKit
import QuartzCore

@MainActor
final class RecordingRegionOverlay {
    private var window: NSPanel?

    /// `rect` is in display points, top-left origin (same convention as
    /// `SCStreamConfiguration.sourceRect`). When `recording` is true the
    /// surround is dimmed and a recording badge is shown; otherwise it's a calm
    /// outline marking the selected area.
    func show(rect: CGRect, recording: Bool, on screen: NSScreen) {
        hide()

        // Use global coordinates for the panel and local coordinates for its content.
        let panel = NSPanel(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.setFrame(screen.frame, display: false)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.sharingType = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        let bounds = NSRect(origin: .zero, size: screen.frame.size)
        let view = RegionOutlineView(frame: bounds)
        let appkitRect = CaptureDisplay.globalRect(region: rect, in: bounds)
        let visible = screen.visibleFrame.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
        view.configure(rect: appkitRect, visible: visible, recording: recording)
        panel.contentView = view

        self.window = panel
        panel.orderFrontRegardless()
    }

    func setPaused(_ paused: Bool) {
        (window?.contentView as? RegionOutlineView)?.setPaused(paused)
    }

    func hide() {
        window?.orderOut(nil)
        window = nil
    }
}

private final class RegionOutlineView: NSView {
    /// Dims everything outside the recorded region so the captured area is
    /// obvious at a glance.
    private let dimLayer = CAShapeLayer()
    private let outerHalo = CAShapeLayer()
    private let border = CAShapeLayer()
    private let badge = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true

        dimLayer.fillColor = NSColor.black.withAlphaComponent(0.45).cgColor
        dimLayer.fillRule = .evenOdd
        layer?.addSublayer(dimLayer)

        // Soft white halo behind the line so it's visible on any background.
        outerHalo.strokeColor = NSColor.white.withAlphaComponent(0.35).cgColor
        outerHalo.fillColor = nil
        outerHalo.lineWidth = 4
        layer?.addSublayer(outerHalo)

        border.fillColor = nil
        border.lineWidth = 2
        layer?.addSublayer(border)

        badge.drawsBackground = true
        badge.backgroundColor = NSColor.black.withAlphaComponent(0.7)
        badge.isBezeled = false
        badge.isEditable = false
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 5
        badge.layer?.masksToBounds = true
        badge.alignment = .center
        addSubview(badge)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(rect: NSRect, visible: NSRect, recording: Bool) {
        let outline = rect.insetBy(dx: -1, dy: -1)
        let path = CGPath(rect: outline, transform: nil)
        border.path = path
        outerHalo.path = path

        if recording {
            // Even-odd path of (whole screen) + (region) fills only the surround.
            let mask = CGMutablePath()
            mask.addRect(bounds)
            mask.addRect(rect)
            dimLayer.path = mask
            setPaused(false)
        } else {
            // Idle: just an outline marking the selected area, no dimming.
            dimLayer.path = nil
            border.strokeColor = NSColor.systemBlue.cgColor
            border.removeAnimation(forKey: "pulse")
            badge.attributedStringValue = Self.badgeText("Recording area", color: .systemBlue)
        }

        badge.sizeToFit()
        let bw = badge.frame.width + 14
        let bh = badge.frame.height + 6
        var by = rect.maxY + 6
        if by + bh > visible.maxY {
            let below = rect.minY - bh - 6
            by = below >= visible.minY ? below : rect.maxY - bh - 6
        }
        let frame = NSRect(x: rect.minX, y: by, width: bw, height: bh)
        badge.frame = RecordingOverlayLayout.clamped(frame, to: visible)
    }

    func setPaused(_ paused: Bool) {
        let color: NSColor = paused ? .systemOrange : .systemRed
        border.strokeColor = color.cgColor
        border.removeAnimation(forKey: "pulse")
        if !paused && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { addPulse() }
        badge.attributedStringValue = Self.badgeText(paused ? "Paused" : "Recording", color: color)
    }

    private func addPulse() {
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1.0
        pulse.toValue = 0.45
        pulse.duration = 1.1
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        border.add(pulse, forKey: "pulse")
    }

    private static func badgeText(_ text: String, color: NSColor) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let dot = NSAttributedString(string: "● ", attributes: [
            .foregroundColor: color,
            .font: NSFont.systemFont(ofSize: 11, weight: .bold)
        ])
        let label = NSAttributedString(string: text, attributes: [
            .foregroundColor: NSColor.white,
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold)
        ])
        result.append(dot)
        result.append(label)
        return result
    }
}
