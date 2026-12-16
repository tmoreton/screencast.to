import SwiftUI

@main
struct ScreencastApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var state: AppState
    @StateObject private var updateManager = UpdateManager()

    init() {
        let state = AppState()
        _state = State(initialValue: state)
        delegate.recordingState = state
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(state: state, updateManager: updateManager)
        } label: {
            if let confirmation = state.copyConfirmation, confirmation.showInMenuBar, !state.isBusy {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                    Text(confirmation.message)
                }
            } else {
                let needsAttention = !state.isBusy && (state.lastError != nil || !state.captureInputIssues.isEmpty)
                let icon = state.isActive || state.isStarting ? "record.circle.fill" : "record.circle"
                Image(systemName: needsAttention ? "exclamationmark.circle" : icon)
                    .foregroundStyle(state.isPaused || state.isStarting || needsAttention ? .orange : (state.isRecording ? .red : .primary))
                    .accessibilityLabel(needsAttention ? "Screencast needs attention" : "Screencast")
            }
        }
        .menuBarExtraStyle(.window)
    }
}
