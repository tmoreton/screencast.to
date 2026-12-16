import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var recordingState: AppState?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let recordingState, recordingState.isBusy else { return .terminateNow }
        Task { @MainActor in
            await recordingState.finishRecordingBeforeQuitting()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        recordingState?.refreshDisplays()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            OnboardingManager.shared.showIfNeeded()
        }
    }
}
