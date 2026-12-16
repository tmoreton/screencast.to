import Carbon.HIToolbox
import CoreGraphics
import Foundation

@main
@MainActor
struct RecordingSettingsChecks {
    static func main() {
        let name = "settings-checks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        checkPreferences(defaults)
        checkShortcuts(defaults)
        print("Recording settings and shortcut checks passed")
    }

    static func checkPreferences(_ defaults: UserDefaults) {
        let settings = RecordingSettings(defaults: defaults)
        precondition(settings.showPreview && settings.countdownSeconds == 3)
        settings.showPreview = false
        for delay in RecordingSettings.countdownChoices {
            settings.countdownSeconds = delay
            let restored = RecordingSettings(defaults: defaults)
            precondition(!restored.showPreview && restored.countdownSeconds == delay)
        }
        defaults.set(-1, forKey: "recording.countdownSeconds")
        precondition(RecordingSettings(defaults: defaults).countdownSeconds == 3)

        var options = RecordingOptions(displayID: 42)
        options.captureRegion = CGRect(x: 0, y: 0, width: 320, height: 180)
        options.captureAspect = .youtube
        options.cameraWindowID = 7
        options.format = .presenter
        options.cameraDeviceID = "camera"
        options.microphone = .device("microphone")
        options.systemAudio = false
        settings.saveOptions(options)

        func restore(authorized: Bool = true, connected: Bool = true, systemID: String? = "default") -> RecordingOptions {
            var restored = RecordingOptions(displayID: 13)
            RecordingSettings(defaults: defaults).restoreOptions(
                into: &restored, microphoneAuthorized: authorized, defaultMicrophoneID: systemID,
                microphoneConnected: { _ in connected }
            )
            return restored
        }
        let restored = restore()
        precondition(restored.displayID == kCGNullDirectDisplay && restored.captureRegion == nil && restored.captureAspect == .free)
        precondition(restored.cameraWindowID == nil && restored.cameraDeviceID == "camera")
        precondition(restored.microphone == .device("microphone") && !restored.systemAudio)
        precondition(restore(connected: false).microphone == .off)
        precondition(restore(authorized: false).microphone == .off)

        options.window = CaptureWindow(id: 9, processID: 3, title: "Example", appName: "Test", displayID: 42, frame: .zero)
        options.format = .screenOnly
        options.quality = .hd1080
        options.highlightClicks = true
        options.microphone = .systemDefault
        settings.saveOptions(options, defaultMicrophoneID: "default")
        let window = restore()
        precondition(window.displayID == kCGNullDirectDisplay)
        precondition(window.window == nil && window.format == .presenter)
        precondition(window.quality == .hd1080 && window.highlightClicks)
        precondition(window.microphone == .systemDefault)
        precondition(restore(systemID: "another").microphone == .off)
        precondition(restore(systemID: nil).microphone == .off)
        precondition(restore(authorized: false).microphone == .off)

        options.microphone = .off
        settings.saveOptions(options)
        precondition(restore().microphone == .off)
        options.window = nil
        options.captureRegion = nil
        options.displayID = CGMainDisplayID()
        settings.saveOptions(options)
        precondition(restore().displayID == 13)
        options.displayID = kCGNullDirectDisplay
        settings.saveOptions(options)
        precondition(restore().displayID == kCGNullDirectDisplay)
        defaults.set(Data(), forKey: "recording.options")
        precondition(restore().microphone == .off && restore().format == .screenOnly)
    }

    static func checkShortcuts(_ defaults: UserDefaults) {
        let keys = FakeHotkeys()
        let settings = RecordingSettings(defaults: defaults, hotkey: keys)
        var records = 0
        var pauses = 0
        settings.configureShortcuts(record: { records += 1 }, pause: { pauses += 1 })
        precondition(settings.recordShortcutLabel == "⌃⌥R" && settings.pauseShortcutLabel == nil)
        precondition(keys.handlers.count == 1)
        keys.press(kVK_ANSI_R)
        precondition(records == 1 && pauses == 0)
        settings.setRecordingActive(true)
        precondition(settings.pauseShortcutLabel == "⌃⌥P" && keys.handlers.count == 2)
        keys.press(kVK_ANSI_P)
        precondition(pauses == 1)
        settings.setRecordingActive(false)
        precondition(settings.pauseShortcutLabel == nil && keys.handlers.count == 1)

        settings.setShortcut(RecordingShortcut(key: "P"), for: .record)
        precondition(settings.shortcutNotice != nil && settings.recordShortcutLabel == "⌃⌥R")
        keys.blockedKey = UInt32(kVK_ANSI_B)
        settings.setShortcut(RecordingShortcut(key: "B"), for: .record)
        precondition(settings.shortcutNotice != nil && settings.recordShortcutLabel == "⌃⌥R")
        precondition(keys.hasKey(kVK_ANSI_R))

        settings.setShortcut(RecordingShortcut(modifiers: .controlShift, key: "R"), for: .record)
        precondition(settings.recordShortcutLabel == "⌃⇧R" && keys.handlers.count == 1)
        let replacement = RecordingShortcut(modifiers: .controlShift, key: "T")
        settings.setShortcut(replacement, for: .record)
        precondition(settings.recordShortcutLabel == "⌃⇧T" && settings.shortcutNotice == nil)
        precondition(keys.handlers.count == 1 && keys.hasKey(kVK_ANSI_T))
        precondition(RecordingSettings(defaults: defaults).shortcut(for: .record) == replacement)
        keys.blockedKey = UInt32(kVK_ANSI_P)
        settings.setRecordingActive(true)
        precondition(settings.pauseShortcutLabel == nil && settings.shortcutNotice != nil)
        settings.setShortcut(RecordingShortcut(modifiers: .off, key: "P"), for: .pause)
        settings.setShortcut(RecordingShortcut(modifiers: .off, key: "T"), for: .record)
        precondition(keys.handlers.isEmpty && settings.shortcutNotice == nil)
        let disabled = RecordingSettings(defaults: defaults, hotkey: keys)
        disabled.configureShortcuts(record: {}, pause: {})
        disabled.setRecordingActive(true)
        precondition(keys.handlers.isEmpty)
    }
}

@MainActor
private final class FakeHotkeys: HotkeyRegistering {
    var blockedKey: UInt32?
    var handlers: [UInt32: () -> Void] = [:]

    func register(
        keyCode: UInt32, modifiers: UInt32, onPressed: @escaping () -> Void, onReleased: (() -> Void)?
    ) -> UInt32? {
        guard keyCode != blockedKey else { return nil }
        precondition(modifiers != 0 && modifiers != UInt32(shiftKey | cmdKey))
        let id = (modifiers << 8) | keyCode
        guard handlers[id] == nil else { return nil }
        handlers[id] = onPressed
        return id
    }

    func hasKey(_ key: Int) -> Bool { handlers.keys.contains { $0 & 0xff == UInt32(key) } }
    func press(_ key: Int) { handlers.first { $0.key & 0xff == UInt32(key) }?.value() }
    func unregister(_ id: UInt32) { handlers[id] = nil }
}
