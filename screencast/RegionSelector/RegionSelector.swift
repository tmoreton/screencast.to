import AppKit

@MainActor
final class RegionSelector {
    struct Selection {
        let displayID: CGDirectDisplayID
        let rect: CGRect
    }

    private var windows: [NSWindow] = []
    private var completion: ((Selection?) -> Void)?
    var isSelecting: Bool { completion != nil }

    /// Each screen gets its own local coordinate space. A drag belongs to the
    /// screen where it began, even if the pointer crosses into another screen.
    func select(aspect: CaptureAspect, completion: @escaping (Selection?) -> Void) {
        cancel()
        self.completion = completion
        for screen in NSScreen.screens {
            guard let id = screen.captureID else { continue }
            let frame = screen.frame
            let win = SelectionWindow(contentRect: frame, styleMask: .borderless,
                                      backing: .buffered, defer: false)
            win.level = .screenSaver
            win.backgroundColor = .clear
            win.isOpaque = false
            win.acceptsMouseMovedEvents = true
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            win.hasShadow = false
            win.setFrame(frame, display: false)

            let view = RegionSelectionView(frame: NSRect(origin: .zero, size: frame.size))
            view.aspectRatio = aspect.ratio
            view.onConfirm = { [weak self] rect in
                let local = CGRect(x: rect.minX, y: frame.height - rect.maxY,
                                   width: rect.width, height: rect.height)
                self?.finish(with: Selection(displayID: id, rect: local))
            }
            view.onCancel = { [weak self] in self?.cancel() }
            win.contentView = view
            win.makeFirstResponder(view)
            windows.append(win)
            win.orderFrontRegardless()
        }
        guard let first = windows.first else { cancel(); return }
        NSApp.activate()
        first.makeKey()
        NSCursor.crosshair.set()
    }

    static func selectionRect(from s: CGPoint, to point: CGPoint,
                              in bounds: CGRect, aspectRatio: CGFloat?) -> CGRect {
        let e = CGPoint(x: min(max(bounds.minX, point.x), bounds.maxX),
                        y: min(max(bounds.minY, point.y), bounds.maxY))
        let dx = e.x - s.x
        let dy = e.y - s.y
        var w = abs(dx)
        var h = abs(dy)
        if let ratio = aspectRatio, w > 0, h > 0 {
            if w / h > ratio {
                w = h * ratio
            } else {
                h = w / ratio
            }
        }
        let x = dx >= 0 ? s.x : s.x - w
        let y = dy >= 0 ? s.y : s.y - h
        return NSRect(x: x, y: y, width: w, height: h)
    }

    func cancel() {
        if completion != nil { finish(with: nil) }
    }

    private func finish(with selection: Selection?) {
        let cb = completion
        completion = nil
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        NSCursor.arrow.set()
        cb?(selection)
    }
}

private final class SelectionWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

private final class RegionSelectionView: NSView {
    var onConfirm: ((CGRect) -> Void)?
    var onCancel: (() -> Void)?
    /// width / height to lock the selection to, or nil for freeform.
    var aspectRatio: CGFloat?

    private var dragStart: NSPoint?
    private var dragEnd: NSPoint?

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { false }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    /// Selection rect for the current drag, honoring `aspectRatio`: the largest
    /// rect of that ratio that fits inside the drag's bounding box, anchored at
    /// the start point and growing toward the cursor.
    private func currentRect() -> NSRect {
        guard let s = dragStart, let e = dragEnd else { return .zero }
        return RegionSelector.selectionRect(from: s, to: e, in: bounds, aspectRatio: aspectRatio)
    }

    override func mouseDown(with event: NSEvent) {
        dragStart = convert(event.locationInWindow, from: nil)
        dragEnd = dragStart
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        dragEnd = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard dragStart != nil, dragEnd != nil else {
            onCancel?()
            return
        }
        dragEnd = convert(event.locationInWindow, from: nil)
        let rect = currentRect()
        if rect.width >= 12 && rect.height >= 12 {
            onConfirm?(rect)
        } else {
            onCancel?()
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {  // ESC
            onCancel?()
        } else {
            super.keyDown(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        // Dim everything.
        NSColor.black.withAlphaComponent(0.32).setFill()
        bounds.fill()

        guard dragStart != nil, dragEnd != nil else {
            drawHint()
            return
        }
        let rect = currentRect()

        // Punch the selection rect transparent.
        NSColor.clear.setFill()
        rect.fill(using: .copy)

        // Border.
        NSColor.systemBlue.setStroke()
        let path = NSBezierPath(rect: rect)
        path.lineWidth = 2
        path.stroke()

        // Size readout above the rect (or below, if near top).
        let label = "\(Int(rect.width)) × \(Int(rect.height)) pt"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let str = NSAttributedString(string: label, attributes: attrs)
        let size = str.size()
        let pad: CGFloat = 6
        var origin = NSPoint(x: rect.midX - (size.width + pad * 2) / 2,
                             y: rect.maxY + 6)
        if origin.y + size.height + pad * 2 > bounds.maxY {
            origin.y = rect.minY - size.height - pad * 2 - 6
        }
        origin.x = min(max(bounds.minX, origin.x), bounds.maxX - size.width - pad * 2)
        origin.y = max(bounds.minY, origin.y)
        let chip = NSRect(x: origin.x, y: origin.y,
                          width: size.width + pad * 2, height: size.height + pad * 2)
        let chipPath = NSBezierPath(roundedRect: chip, xRadius: 6, yRadius: 6)
        NSColor.black.withAlphaComponent(0.7).setFill()
        chipPath.fill()
        str.draw(at: NSPoint(x: chip.minX + pad, y: chip.minY + pad))
    }

    private func drawHint() {
        let label = "Drag to select an area  ·  Esc to cancel"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.85),
        ]
        let str = NSAttributedString(string: label, attributes: attrs)
        let size = str.size()
        let pad: CGFloat = 10
        let chip = NSRect(x: bounds.midX - (size.width + pad * 2) / 2,
                          y: bounds.midY - (size.height + pad * 2) / 2,
                          width: size.width + pad * 2, height: size.height + pad * 2)
        let path = NSBezierPath(roundedRect: chip, xRadius: 10, yRadius: 10)
        NSColor.black.withAlphaComponent(0.55).setFill()
        path.fill()
        str.draw(at: NSPoint(x: chip.minX + pad, y: chip.minY + pad))
    }
}
