import AppKit

@main
@MainActor
struct DisplayChecks {
    static func main() throws {
        let main = CaptureDisplay(id: 42, name: "Studio", frame: CGRect(x: 0, y: 0, width: 2560, height: 1440), scale: 2)
        let left = CaptureDisplay(id: 17, name: "Studio", frame: CGRect(x: -1920, y: -240, width: 1920, height: 1080), scale: 1)
        let above = CaptureDisplay(id: 93, name: "Portrait", frame: CGRect(x: 400, y: 1440, width: 1080, height: 1920), scale: 2)
        let displays = [main, left, above]
        precondition(left.label(in: [main, left]) == "Studio (Left)")
        precondition(main.label(in: [main, left]) == "Studio (Main)")
        precondition(Set(displays.map { $0.label(in: displays) }).count == displays.count)
        precondition(left.change(in: [above, main, left]) == .unchanged)
        precondition(left.change(in: [main, above]) == .disconnected)
        precondition(left.change(in: [CaptureDisplay(id: left.id, name: left.name, frame: left.frame, scale: 2)]) == .resized)
        let moved = CaptureDisplay(id: left.id, name: left.name, frame: left.frame.offsetBy(dx: 0, dy: 60), scale: 1)
        precondition(left.change(in: [moved]) == .moved)

        let region = CGRect(x: 100, y: 40, width: 800, height: 450)
        let global = CaptureDisplay.globalRect(region: region, in: left.frame)
        precondition(global == CGRect(x: -1820, y: 350, width: 800, height: 450))
        precondition(CaptureDisplay.globalRect(region: region, in: above.frame).minY == 2870)
        precondition(CaptureDisplay.globalRect(region: nil, in: above.frame) == above.frame)

        let bounds = CGRect(origin: .zero, size: left.frame.size)
        for aspect in CaptureAspect.allCases {
            for end in [CGPoint(x: -100, y: -100), CGPoint(x: 2500, y: 1200),
                        CGPoint(x: -300, y: 2000), CGPoint(x: 3200, y: -50)] {
                let rect = RegionSelector.selectionRect(from: CGPoint(x: 960, y: 540), to: end,
                                                        in: bounds, aspectRatio: aspect.ratio)
                precondition(bounds.contains(rect))
                if let ratio = aspect.ratio { precondition(abs(rect.width / rect.height - ratio) < 0.001) }
            }
        }

        let panel = RecordingOverlayLayout.panelFrame(size: CGSize(width: 480, height: 200), in: left.frame,
                                                      topInset: 24, previous: above.frame)
        precondition(left.frame.contains(panel) && panel.midX == left.frame.midX)
        let tiny = CGRect(x: -100, y: 20, width: 70, height: 32)
        let bubble = RecordingOverlayLayout.bubbleFrame(diameter: 320, in: tiny, inset: 24, center: .zero)
        precondition(tiny.contains(bubble) && bubble.width == 32 && bubble.height == 32)

        let zoom = ZoomState()
        zoom.setCaptureRect(global)
        zoom.setCursor(CGPoint(x: global.midX, y: global.midY))
        zoom.zoom(to: 2, at: 1)
        let center = zoom.sample(pixelWidth: 1600, pixelHeight: 900, at: 2)
        precondition(center?.center == CGPoint(x: 800, y: 450))
        zoom.setCursor(CGPoint(x: 2400, y: 900))
        let edge = zoom.sample(pixelWidth: 1600, pixelHeight: 900, at: 5)
        precondition(edge?.center == CGPoint(x: 1200, y: 675))

        for display in displays {
            let pixels = try RecordingGeometry.outputSize(displaySize: display.frame.size, scale: display.scale, region: region)
            precondition(pixels.width == Int(region.width * display.scale))
            let full = try RecordingGeometry.outputSize(displaySize: display.frame.size, scale: display.scale, region: nil)
            precondition(full.width % 2 == 0 && full.height % 2 == 0)
            precondition(max(full.width, full.height) <= 4096 && min(full.width, full.height) <= 2304)
            precondition(abs(CGFloat(full.width) / CGFloat(full.height) - display.frame.width / display.frame.height) < 0.001)
        }
        let wide = try RecordingGeometry.outputSize(displaySize: CGSize(width: 5120, height: 1440), scale: 1, region: nil)
        precondition(wide == (4096, 1152))
        let odd = try RecordingGeometry.outputSize(displaySize: left.frame.size, scale: 1,
                                                   region: CGRect(x: 10, y: 20, width: 501, height: 401))
        precondition(odd == (502, 402))
        for invalid in [global, .zero, CGRect(x: 30, y: 30, width: -12, height: 15),
                        CGRect(x: 1900, y: 0, width: 25, height: 50)] {
            do {
                _ = try RecordingGeometry.outputSize(displaySize: left.frame.size, scale: 1, region: invalid)
                preconditionFailure("Invalid local crop accepted")
            } catch RecordingError.invalidRegion {}
        }
        print("Display checks passed for duplicate names, topology changes, regions, overlays, zoom and output sizes.")
    }
}
