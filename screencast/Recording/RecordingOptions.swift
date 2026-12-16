import Foundation
import CoreGraphics

struct RecordingOptions: Sendable {
    /// The same screen is used for capture, region coordinates, and all overlays.
    var displayID: CGDirectDisplayID = CGMainDisplayID()

    /// A window and a display region are mutually exclusive.
    var window: CaptureWindow?
    var quality: RecordingQuality = .automatic
    var highlightClicks: Bool = false

    /// Only the camera panel is included from our own app.
    var cameraWindowID: CGWindowID?

    /// What the recording shows. Switchable live while recording.
    var format: CaptureFormat = .screenOnly

    /// `uniqueID` of the camera device. `nil` = system default.
    var cameraDeviceID: String? = nil

    /// Microphone selection: off, system default, or a specific device.
    var microphone: MicrophoneSelection = .off

    /// Capture system audio across the Mac.
    var systemAudio: Bool = true

    /// Rectangle to capture, in **points**, top-left origin, relative to the selected display.
    /// `nil` = entire display or selected window.
    var captureRegion: CGRect? = nil

    /// Aspect ratio the current region was selected with (for display only).
    var captureAspect: CaptureAspect = .free
}

/// A transient selection. Re-resolve the ID and owning process when capture starts.
struct CaptureWindow: Identifiable, Equatable, Sendable {
    let id: CGWindowID
    let processID: pid_t
    let title: String
    let appName: String
    let displayID: CGDirectDisplayID
    let frame: CGRect // global AppKit points

    var menuLabel: String {
        if title.isEmpty { return "\(appName) — \(Int(frame.width)) × \(Int(frame.height))" }
        return title == appName ? appName : "\(appName) — \(title)"
    }
}

/// Maximum frame dimensions. Preserve the source aspect ratio and never
/// enlarge smaller sources just to meet a preset.
enum RecordingQuality: String, CaseIterable, Sendable {
    case automatic, hd720, hd1080, uhd4K

    var menuLabel: String {
        switch self {
        case .automatic: return "Automatic"
        case .hd720: return "720p"
        case .hd1080: return "1080p"
        case .uhd4K: return "4K"
        }
    }

    var limit: (long: CGFloat, short: CGFloat) {
        switch self {
        case .automatic: return (4096, 2304)
        case .hd720: return (1280, 720)
        case .hd1080: return (1920, 1080)
        case .uhd4K: return (3840, 2160)
        }
    }
}

/// Aspect-ratio constraint for region selection so recordings fit common
/// destinations without letterboxing.
enum CaptureAspect: String, CaseIterable, Sendable {
    case free
    case youtube   // 16:9 landscape
    case shorts    // 9:16 portrait

    /// width / height, or `nil` for unconstrained.
    var ratio: CGFloat? {
        switch self {
        case .free: return nil
        case .youtube: return 16.0 / 9.0
        case .shorts: return 9.0 / 16.0
        }
    }

    var menuLabel: String {
        switch self {
        case .free: return "Freeform"
        case .youtube: return "16:9 — YouTube"
        case .shorts: return "9:16 — Shorts / Reels"
        }
    }

    /// Short tag shown next to a selected region.
    var badge: String {
        switch self {
        case .free: return ""
        case .youtube: return "16:9"
        case .shorts: return "9:16"
        }
    }
}

/// The filming formats, cycled live while recording.
enum CaptureFormat: String, CaseIterable, Sendable {
    case screenOnly        // screen, no camera
    case screenAndCamera   // screen + camera bubble (bottom-right)
    case presenter         // screen + background-free presenter at the bottom
    case cameraOnly        // camera fills the frame

    var usesCamera: Bool { self != .screenOnly }

    var next: CaptureFormat {
        switch self {
        case .screenOnly: return .screenAndCamera
        case .screenAndCamera: return .presenter
        case .presenter: return .cameraOnly
        case .cameraOnly: return .screenOnly
        }
    }

    var menuLabel: String {
        switch self {
        case .screenOnly: return "Screen only"
        case .screenAndCamera: return "Screen + Camera"
        case .presenter: return "Presenter"
        case .cameraOnly: return "Camera only"
        }
    }

    /// SF Symbol shown on the pill's format button.
    var symbol: String {
        switch self {
        case .screenOnly: return "display"
        case .screenAndCamera: return "rectangle.inset.bottomright.filled"
        case .presenter: return "person.fill"
        case .cameraOnly: return "person.crop.square.fill"
        }
    }
}

enum MicrophoneSelection: Hashable, Sendable {
    case off
    case systemDefault
    case device(String)  // uniqueID

    var isOn: Bool {
        if case .off = self { return false }
        return true
    }

    var deviceID: String? {
        if case .device(let id) = self { return id }
        return nil
    }
}
