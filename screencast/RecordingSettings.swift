import AVFoundation
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Observation

@MainActor
protocol HotkeyRegistering: AnyObject {
    func register(
        keyCode: UInt32, modifiers: UInt32, onPressed: @escaping () -> Void,
        onReleased: (() -> Void)?
    ) -> UInt32?
    func unregister(_ id: UInt32)
}

extension GlobalHotkey: HotkeyRegistering {}

struct RecordingShortcut: Equatable, Codable {
    // Avoid the Command-Shift shortcuts used by zoom, format and the prompter.
    enum Modifiers: String, Codable, CaseIterable {
        case controlOption, controlShift, controlCommand, optionCommand, controlOptionCommand, off

        var title: String {
            switch self {
            case .controlOption: return "⌃⌥"
            case .controlShift: return "⌃⇧"
            case .controlCommand: return "⌃⌘"
            case .optionCommand: return "⌥⌘"
            case .controlOptionCommand: return "⌃⌥⌘"
            case .off: return "Off"
            }
        }

        var mask: UInt32 {
            switch self {
            case .controlOption: return UInt32(controlKey | optionKey)
            case .controlShift: return UInt32(controlKey | shiftKey)
            case .controlCommand: return UInt32(controlKey | cmdKey)
            case .optionCommand: return UInt32(optionKey | cmdKey)
            case .controlOptionCommand: return UInt32(controlKey | optionKey | cmdKey)
            case .off: return 0
            }
        }
    }

    static let keyCodes = [
        "A": kVK_ANSI_A, "B": kVK_ANSI_B, "C": kVK_ANSI_C, "D": kVK_ANSI_D,
        "E": kVK_ANSI_E, "F": kVK_ANSI_F, "G": kVK_ANSI_G, "H": kVK_ANSI_H,
        "I": kVK_ANSI_I, "J": kVK_ANSI_J, "K": kVK_ANSI_K, "L": kVK_ANSI_L,
        "M": kVK_ANSI_M, "N": kVK_ANSI_N, "O": kVK_ANSI_O, "P": kVK_ANSI_P,
        "Q": kVK_ANSI_Q, "R": kVK_ANSI_R, "S": kVK_ANSI_S, "T": kVK_ANSI_T,
        "U": kVK_ANSI_U, "V": kVK_ANSI_V, "W": kVK_ANSI_W, "X": kVK_ANSI_X,
        "Y": kVK_ANSI_Y, "Z": kVK_ANSI_Z
    ]

    var modifiers: Modifiers = .controlOption
    var key: String
    var label: String? { modifiers == .off ? nil : modifiers.title + key }
}

@MainActor
@Observable
final class RecordingSettings {
    enum Action: String, CaseIterable {
        case record, pause

        var title: String { self == .record ? "Start / stop" : "Pause / resume" }
        var defaultsKey: String { "recording.shortcut." + rawValue }
        var defaultShortcut: RecordingShortcut { RecordingShortcut(key: self == .record ? "R" : "P") }
    }

    static let countdownChoices = [0, 3, 5]
    var countdownSeconds: Int {
        didSet {
            if !Self.countdownChoices.contains(countdownSeconds) { countdownSeconds = 3 }
            defaults.set(countdownSeconds, forKey: "recording.countdownSeconds")
        }
    }
    var showPreview: Bool {
        didSet { defaults.set(showPreview, forKey: "recording.showPreview") }
    }
    var isExpanded = false

    private let defaults: UserDefaults
    private let hotkey: HotkeyRegistering
    private var shortcuts: [Action: RecordingShortcut] = [:]
    private var callbacks: [Action: () -> Void] = [:]
    private var registrations: [Action: UInt32] = [:]
    private var recordingActive = false
    private var errors: [Action: String] = [:]

    init(defaults: UserDefaults = .standard, hotkey: HotkeyRegistering? = nil) {
        self.defaults = defaults
        self.hotkey = hotkey ?? GlobalHotkey()
        let seconds = defaults.object(forKey: "recording.countdownSeconds") as? Int ?? 3
        countdownSeconds = Self.countdownChoices.contains(seconds) ? seconds : 3
        showPreview = defaults.object(forKey: "recording.showPreview") as? Bool ?? true
        for action in Action.allCases {
            if let data = defaults.data(forKey: action.defaultsKey),
               let saved = try? PropertyListDecoder().decode(RecordingShortcut.self, from: data),
               RecordingShortcut.keyCodes[saved.key] != nil {
                shortcuts[action] = saved
            }
        }
        if shortcut(for: .record) == shortcut(for: .pause), shortcut(for: .record).label != nil {
            shortcuts[.pause] = RecordingShortcut(modifiers: .off, key: "P")
            errors[.pause] = "Choose a different shortcut for pause and resume."
        }
    }

    // MARK: - Last used inputs

    private struct SavedOptions: Codable {
        let requiresCaptureChoice: Bool
        let format: String
        let cameraDeviceID: String?
        let microphoneID: String?
        let usesDefaultMicrophone: Bool
        let systemAudio: Bool
        let quality: String
        let highlightClicks: Bool
    }

    private var savedOptions: SavedOptions? {
        guard let data = defaults.data(forKey: "recording.options") else { return nil }
        return try? PropertyListDecoder().decode(SavedOptions.self, from: data)
    }

    func saveOptions(
        _ options: RecordingOptions,
        defaultMicrophoneID: @autoclosure () -> String? = AVCaptureDevice.default(for: .audio)?.uniqueID
    ) {
        // Window capture temporarily forces screen-only. Never save a capture
        // target or replace the user's preferred format with that override.
        let format = options.window == nil ? options.format.rawValue : savedOptions?.format
        let usesDefault = options.microphone == .systemDefault
        let snapshot = SavedOptions(
            requiresCaptureChoice: options.window != nil || options.captureRegion != nil
                || options.displayID != CGMainDisplayID(),
            format: format ?? CaptureFormat.screenOnly.rawValue,
            cameraDeviceID: options.cameraDeviceID,
            microphoneID: usesDefault ? defaultMicrophoneID() : options.microphone.deviceID,
            usesDefaultMicrophone: usesDefault,
            systemAudio: options.systemAudio,
            quality: options.quality.rawValue,
            highlightClicks: options.highlightClicks
        )
        defaults.set(try? PropertyListEncoder().encode(snapshot), forKey: "recording.options")
    }

    func restoreOptions(
        into options: inout RecordingOptions,
        microphoneAuthorized: @autoclosure () -> Bool = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
        defaultMicrophoneID: @autoclosure () -> String? = AVCaptureDevice.default(for: .audio)?.uniqueID,
        microphoneConnected: (String) -> Bool = { id in
            guard let device = AVCaptureDevice(uniqueID: id) else { return false }
            return device.isConnected && device.hasMediaType(.audio)
        }
    ) {
        guard let saved = savedOptions else { return }
        // A global shortcut after relaunch must never broaden a previous
        // window, region or secondary display selection to the main desktop.
        if saved.requiresCaptureChoice { options.displayID = kCGNullDirectDisplay }
        options.format = CaptureFormat(rawValue: saved.format) ?? .screenOnly
        options.cameraDeviceID = saved.cameraDeviceID
        options.systemAudio = saved.systemAudio
        options.quality = RecordingQuality(rawValue: saved.quality) ?? .automatic
        options.highlightClicks = saved.highlightClicks
        options.microphone = .off
        // A newly connected default mic isn't the input the user opted into.
        guard let id = saved.microphoneID, !id.isEmpty, microphoneAuthorized(), microphoneConnected(id) else { return }
        if saved.usesDefaultMicrophone {
            if id == defaultMicrophoneID() { options.microphone = .systemDefault }
        } else {
            options.microphone = .device(id)
        }
    }

    // MARK: - Keyboard shortcuts

    var recordShortcutLabel: String? { registrations[.record] == nil ? nil : shortcut(for: .record).label }
    var pauseShortcutLabel: String? { registrations[.pause] == nil ? nil : shortcut(for: .pause).label }
    var shortcutNotice: String? { errors[.record] ?? errors[.pause] }

    func shortcut(for action: Action) -> RecordingShortcut {
        shortcuts[action] ?? action.defaultShortcut
    }

    func configureShortcuts(record: @escaping () -> Void, pause: @escaping () -> Void) {
        for id in registrations.values { hotkey.unregister(id) }
        registrations.removeAll()
        callbacks = [.record: record, .pause: pause]
        for action in Action.allCases where shortcut(for: action).label != nil {
            setShortcut(shortcut(for: action), for: action)
        }
    }

    func setRecordingActive(_ active: Bool) {
        guard recordingActive != active else { return }
        recordingActive = active
        if active, shortcut(for: .pause).label != nil {
            setShortcut(shortcut(for: .pause), for: .pause)
        } else if let id = registrations.removeValue(forKey: .pause) {
            hotkey.unregister(id)
        }
    }

    func setShortcut(_ candidate: RecordingShortcut, for action: Action) {
        guard let key = RecordingShortcut.keyCodes[candidate.key], let callback = callbacks[action] else { return }
        let previous = shortcut(for: action)
        errors[action] = nil
        if candidate == previous, registrations[action] != nil { return }

        var newID: UInt32?
        if let label = candidate.label {
            let other: Action = action == .record ? .pause : .record
            guard candidate != shortcut(for: other) else {
                errors[action] = "\(label) is already used for \(other.title.lowercased())."
                return
            }
            // Reserve the replacement first so a failed edit keeps the working shortcut.
            guard let id = hotkey.register(keyCode: UInt32(key), modifiers: candidate.modifiers.mask,
                                           onPressed: callback, onReleased: nil) else {
                errors[action] = "\(label) is unavailable. Choose another shortcut."
                return
            }
            if action == .pause && !recordingActive {
                hotkey.unregister(id)
            } else {
                newID = id
            }
        }
        if let id = registrations[action] { hotkey.unregister(id) }
        registrations[action] = newID
        if candidate != previous {
            shortcuts[action] = candidate
            defaults.set(try? PropertyListEncoder().encode(candidate), forKey: action.defaultsKey)
        }
    }
}
