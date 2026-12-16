import AppKit
import ScreenCaptureKit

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
        try checkWindowCapture(displays)
        try checkQuality()
        checkClicksAndAudio()
        print("Display checks passed for displays, regions, overlays, zoom, windows, quality, clicks and microphone levels.")
    }

    private static func checkWindowCapture(_ displays: [CaptureDisplay]) throws {
        let owner: pid_t = 999999
        let left = CGRect(x: -700, y: 800, width: 900, height: 400)
        func candidate(frame: CGRect, pid: pid_t = 999999, visible: Bool = true, layer: Int = 0) -> CaptureWindow? {
            CaptureWindow(id: 4, processID: pid, appName: "Notes", title: "  My notes  ",
                          layer: layer, isOnScreen: visible, quartzFrame: frame, displays: displays)
        }
        guard let window = candidate(frame: left) else { preconditionFailure("Visible window missing") }
        precondition(window.displayID == displays[1].id && window.frame.minY == 240)
        precondition(window.menuLabel == "Notes — My notes")
        precondition(candidate(frame: left, pid: ProcessInfo.processInfo.processIdentifier) == nil)
        precondition(candidate(frame: left, visible: false) == nil)
        precondition(candidate(frame: left, layer: 5) == nil)
        precondition(candidate(frame: left.offsetBy(dx: -5000, dy: 0)) == nil)
        precondition(!window.matches(id: 4, processID: 7) && !window.matches(id: 5, processID: owner))

        let above = CGRect(x: 600, y: -1200, width: 600, height: 600)
        precondition(candidate(frame: above)?.displayID == displays[2].id)
        var data: [String: Any] = [
            kCGWindowNumber as String: NSNumber(value: window.id),
            kCGWindowOwnerPID as String: NSNumber(value: owner),
            kCGWindowIsOnscreen as String: true,
            kCGWindowBounds as String: above.dictionaryRepresentation
        ]
        let height = displays[0].frame.height
        guard let moved = window.visibleFrame(data, primaryHeight: height) else { preconditionFailure("Moved window missing") }
        precondition(moved == candidate(frame: above)?.frame)
        let zoom = CaptureWindow.zoomRect(frame: moved, output: CGSize(width: 900, height: 400))
        precondition(zoom == CGRect(x: 225, y: 2040, width: 1350, height: 600))
        data[kCGWindowOwnerPID as String] = 7
        precondition(window.visibleFrame(data, primaryHeight: height) == nil)
        data[kCGWindowOwnerPID as String] = owner
        data[kCGWindowIsOnscreen as String] = nil
        precondition(window.visibleFrame(data, primaryHeight: height) == nil)
        precondition(window.visibleFrame([:], primaryHeight: height) == nil)

        var options = RecordingOptions(window: window)
        try options.validateCaptureSource()
        for format in CaptureFormat.allCases {
            options.format = format
            options.captureRegion = format == .screenOnly ? left : nil
            do {
                try options.validateCaptureSource()
                preconditionFailure("Window recording accepted a crop or a camera overlay")
            } catch RecordingError.invalidWindowMode {}
        }
    }

    private static func checkQuality() throws {
        let presets: [(RecordingQuality, Int, Int)] = [
            (.automatic, 4096, 2304), (.hd720, 1280, 720), (.hd1080, 1920, 1080), (.uhd4K, 3840, 2160)
        ]
        for (quality, width, height) in presets {
            let portrait = try RecordingGeometry.outputSize(displaySize: CGSize(width: 2160, height: 3840),
                                                             scale: 2, region: nil, quality: quality)
            precondition(portrait == (height, width))
            let small = try RecordingGeometry.outputSize(displaySize: CGSize(width: 1440, height: 900), scale: 1,
                                                         region: CGRect(x: 10, y: 10, width: 640, height: 480), quality: quality)
            precondition(small == (640, 480))
        }
        let ultrawide = try RecordingGeometry.outputSize(displaySize: CGSize(width: 5120, height: 1440),
                                                         scale: 1, region: nil, quality: .hd1080)
        precondition(ultrawide == (1920, 540))
    }

    private static func checkClicksAndAudio() {
        let config = SCStreamConfiguration()
        for format in CaptureFormat.allCases + [.screenOnly] {
            config.setCursor(format: format, highlightClicks: true)
            precondition(config.showsCursor == (format != .cameraOnly))
            precondition(config.showMouseClicks == config.showsCursor)
        }
        config.setCursor(format: .screenOnly, highlightClicks: false)
        precondition(!config.showMouseClicks && config.showsCursor)

        var meter = MicrophoneLevelAccumulator()
        func level(_ amplitude: Float, count: Int = 7680) -> Float? {
            Array(repeating: amplitude, count: count).withUnsafeBufferPointer { meter.measure($0) }
        }
        precondition(level(0) == 0)
        precondition(level(0.1, count: 3840) == nil)
        precondition(abs((level(-0.1, count: 3840) ?? 0) - 2 / 3) < 0.001)
        precondition(level(1.2) == 1)
        precondition(level(.nan) == 0)

        var signal = MicrophoneSignal(now: 1)
        signal.update(0.01, now: 8)
        precondition(!signal.silent)
        signal.update(now: 9)
        precondition(signal.silent && signal.level == 0)
        signal.update(0.7, now: 10)
        precondition(!signal.silent && signal.level == 0.7)
        signal.update(now: 10.5)
        precondition(!signal.silent && signal.level == 0)
        signal.update(now: 18)
        precondition(signal.silent) // microphone stopped delivering samples
        let meterUI = MicrophoneMeter()
        meterUI.start()
        meterUI.receive(0.9)
        precondition(meterUI.signal?.level == 0.9)
        meterUI.stop()
        meterUI.receive(0.8)
        precondition(meterUI.signal == nil)
        meterUI.start()
        precondition(meterUI.signal?.silent == false && meterUI.signal?.level == 0)
        meterUI.stop()
    }
}
