import Foundation
import AppKit
import AVFoundation
import CoreGraphics
import Observation

enum PermissionStatus: Equatable {
    case notDetermined
    case granted
    case denied
    case restricted
}

@MainActor
@Observable
final class PermissionsModel {
    var screenRecording: PermissionStatus = .notDetermined
    var microphone: PermissionStatus = .notDetermined
    var camera: PermissionStatus = .notDetermined

    /// Subsequent requests must direct the user to System Settings.
    var screenRecordingPrompted: Bool {
        didSet { UserDefaults.standard.set(screenRecordingPrompted, forKey: Self.screenPromptedKey) }
    }
    /// Changes only within this launch so the row can offer a relaunch after
    /// the user has had a chance to enable the app in System Settings.
    var screenRecordingSettingsOpened = false
    private(set) var isRelaunching = false
    var actionError: String?

    private static let screenPromptedKey = "screencast.permissions.screen-recording-prompted"

    init() {
        screenRecordingPrompted = UserDefaults.standard.bool(forKey: Self.screenPromptedKey)
        refresh()
    }

    func refresh() {
        screenRecording = CGPreflightScreenCaptureAccess() ? .granted : .notDetermined
        microphone = mapAVStatus(AVCaptureDevice.authorizationStatus(for: .audio))
        camera = mapAVStatus(AVCaptureDevice.authorizationStatus(for: .video))
    }

    func requestScreenRecording() {
        _ = CGRequestScreenCaptureAccess()
        screenRecordingPrompted = true
        screenRecordingSettingsOpened = false
        refresh()
    }

    func openScreenRecordingSettings() {
        guard openPrivacySettings(pane: "Privacy_ScreenCapture") else { return }
        screenRecordingPrompted = true
        screenRecordingSettingsOpened = true
    }

    /// Some changes to Screen Recording access require a fresh process.
    func relaunchApp() async {
        guard !isRelaunching else { return }
        isRelaunching = true
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        do {
            let app = try await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config)
            guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier, !app.isTerminated else {
                throw CocoaError(.executableLoad)
            }
            NSApp.terminate(nil)
        } catch {
            isRelaunching = false
            actionError = "Screencast couldn’t restart. Quit and reopen it manually to apply the change."
        }
    }

    func requestMicrophone() async {
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        microphone = granted ? .granted : .denied
    }

    func openMicrophoneSettings() {
        openPrivacySettings(pane: "Privacy_Microphone")
    }

    func requestCamera() async {
        let granted = await AVCaptureDevice.requestAccess(for: .video)
        camera = granted ? .granted : .denied
    }

    func openCameraSettings() {
        openPrivacySettings(pane: "Privacy_Camera")
    }

    private func mapAVStatus(_ status: AVAuthorizationStatus) -> PermissionStatus {
        switch status {
        case .authorized: return .granted
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .notDetermined
        @unknown default: return .notDetermined
        }
    }

    @discardableResult
    private func openPrivacySettings(pane: String) -> Bool {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?\(pane)"
        ), NSWorkspace.shared.open(url) else {
            actionError = "Open System Settings and choose Privacy & Security to change access for Screencast."
            return false
        }
        return true
    }
}
