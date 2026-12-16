import AppKit

/// The standalone recording pill (used when the teleprompter is off). Hosts a
/// `RecordingControlBar` inside a floating capsule excluded from capture.
@MainActor
final class RecordingControlsController: RecordingControlsHost {
    private var window: NSPanel?
    private var bar: RecordingControlBar?

    func showControls(
        on screen: NSScreen,
        onStop: @escaping () -> Void,
        onPauseResume: @escaping () -> Void,
        onCycleFormat: @escaping () -> Void,
        onRestart: @escaping () -> Void,
        onDiscard: @escaping () -> Void
    ) {
        let frame = RecordingOverlayLayout.panelFrame(
            size: RecordingControlBar.contentSize, in: screen.visibleFrame,
            topInset: 16, previous: window?.frame
        )
        if window == nil { buildWindow(frame: frame) }
        window?.setFrame(frame, display: true)
        bar?.onStop = onStop
        bar?.onPauseResume = onPauseResume
        bar?.onCycleFormat = onCycleFormat
        bar?.onRestart = onRestart
        bar?.onDiscard = onDiscard
        bar?.end()
        window?.orderFrontRegardless()
    }

    func hideControls() {
        bar?.end()
        window?.orderOut(nil)
    }

    func beginCountdown(seconds: Int) { bar?.beginCountdown(seconds: seconds) }
    func updateCountdown(seconds: Int) { bar?.updateCountdown(seconds: seconds) }
    func beginRecording() { bar?.begin() }
    func setPaused(_ paused: Bool) { bar?.setPaused(paused) }
    func setFormat(_ format: CaptureFormat) { bar?.setFormat(format) }
    func setFormatEnabled(_ enabled: Bool) { bar?.setFormatEnabled(enabled) }
    func setZoomActive(_ active: Bool) { bar?.setZoomActive(active) }
    func setMicrophone(level: Double?, silent: Bool) { bar?.setMicrophone(level: level, silent: silent) }

    private func buildWindow(frame: NSRect) {
        let size = frame.size
        let panel = NonactivatingPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        // Above the camera-fill window so the controls stay clickable.
        panel.level = RecordingControlBar.windowLevel
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.allowsToolTipsWhenApplicationIsInactive = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.sharingType = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isMovableByWindowBackground = true

        let bg = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        bg.material = .hudWindow
        bg.blendingMode = .behindWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = size.height / 2
        bg.layer?.masksToBounds = true

        let bar = RecordingControlBar(frame: NSRect(origin: .zero, size: size))
        bg.addSubview(bar)

        panel.contentView = bg
        self.window = panel
        self.bar = bar
    }
}

final class NonactivatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
