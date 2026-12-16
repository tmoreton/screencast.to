import AppKit
import Carbon.HIToolbox

/// Global Carbon shortcuts use a single application event handler. Keep the
/// callbacks and registrations on the main actor, even when there are separate
/// owners for permanent shortcuts and recording-only controls.
@MainActor
final class GlobalHotkey {
    private struct Handlers {
        let pressed: () -> Void
        let released: (() -> Void)?
        var isDown = false
    }

    private static var handlers: [UInt32: Handlers] = [:]
    private static var handlerInstalled = false
    private static var nextID: UInt32 = 1
    private nonisolated static let signature: OSType = 0x53435354 // SCST

    private var refs: [UInt32: EventHotKeyRef] = [:]

    isolated deinit {
        for id in refs.keys { unregister(id) }
    }

    /// Return nil if another application or command already owns the shortcut.
    @discardableResult
    func register(
        keyCode: UInt32,
        modifiers: UInt32,
        onPressed: @escaping () -> Void,
        onReleased: (() -> Void)? = nil
    ) -> UInt32? {
        guard Self.installHandlerIfNeeded() else { return nil }
        let id = Self.nextID
        Self.nextID += 1
        var ref: EventHotKeyRef?
        let hotID = EventHotKeyID(signature: Self.signature, id: id)
        let status = RegisterEventHotKey(keyCode, modifiers, hotID, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return nil }
        refs[id] = ref
        Self.handlers[id] = Handlers(pressed: onPressed, released: onReleased)
        return id
    }

    func unregister(_ id: UInt32) {
        guard let ref = refs.removeValue(forKey: id) else { return }
        UnregisterEventHotKey(ref)
        Self.handlers[id] = nil
    }

    private static func installHandlerIfNeeded() -> Bool {
        guard !handlerInstalled else { return true }
        let specs = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        ]
        let status = specs.withUnsafeBufferPointer { buffer in
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
                guard let event else { return OSStatus(eventNotHandledErr) }
                var hkID = EventHotKeyID()
                let err = GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                    nil, MemoryLayout<EventHotKeyID>.size, nil, &hkID
                )
                guard err == noErr, hkID.signature == GlobalHotkey.signature else {
                    return OSStatus(eventNotHandledErr)
                }
                let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
                let id = hkID.id
                DispatchQueue.main.async {
                    // Ignore key repeat. Holding Start must never stop a new recording.
                    guard let handlers = GlobalHotkey.handlers[id], handlers.isDown != pressed else { return }
                    GlobalHotkey.handlers[id]?.isDown = pressed
                    if pressed { handlers.pressed() } else { handlers.released?() }
                }
                return noErr
            }, buffer.count, buffer.baseAddress, nil, nil)
        }
        handlerInstalled = status == noErr
        return handlerInstalled
    }
}
