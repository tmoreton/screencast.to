import SwiftUI
import AVFoundation
import AppKit

struct MenuBarView: View {
    @Bindable var state: AppState
    @ObservedObject var updateManager: UpdateManager
    @State private var showingSharingUnavailable = false
    @State private var showingAllRecordings = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()

            primary
                .padding(12)
            Divider()

            // Keep Start/Stop and the footer reachable on short displays, even
            // with a long error, the script editor and all recent files visible.
            ViewThatFits(in: .vertical) {
                content.fixedSize(horizontal: false, vertical: true)
                ScrollView { content }
                    .frame(height: contentLimit)
            }
            .frame(maxHeight: contentLimit)
            .fixedSize(horizontal: false, vertical: true)

            Divider()
            footer
        }
        .frame(width: 344)
        .background(.background)
        .background(MenuWindowReader(state: state))
        .alert("Cloud sharing unavailable", isPresented: $showingSharingUnavailable) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("Cloud sharing isn't enabled in this version. Your recording is saved on your Mac. Use the folder button to find and share the file.")
        }
        .onAppear {
            state.refreshDisplays()
            state.refreshOptionalInputAvailability()
            state.refreshRecordings()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            state.refreshOptionalInputAvailability()
        }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasConnectedNotification)) { _ in
            state.refreshOptionalInputAvailability()
        }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification)) { _ in
            state.refreshOptionalInputAvailability()
        }
        .onChange(of: state.options.cameraDeviceID) {
            state.refreshOptionalInputAvailability()
        }
        .onChange(of: state.options.microphone) {
            state.refreshOptionalInputAvailability()
        }
    }

    private var contentLimit: CGFloat {
        let shortest = NSScreen.screens.map { $0.visibleFrame.height }.min() ?? 720
        return max(150, min(560, shortest - 210))
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            if state.lastError != nil { errorBanner }
            if !state.captureInputIssues.isEmpty { captureInputBanner }

            if state.isBusy {
                if let display = state.selectedDisplay, state.isActive || state.isStarting {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(display.label(in: state.displays), systemImage: "display")
                            .fontWeight(.medium)
                        Text("\(state.currentFormat.menuLabel) · \(areaSummary) · \(audioSummary)")
                            .foregroundStyle(.secondary)
                    }
                    .font(.system(size: 12))
                    .padding(12)
                }
            } else {
                captureSection
                Divider()
                teleprompterSection
                if !state.recordings.isEmpty {
                    Divider()
                    recordingsList
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSApp.applicationIconImage ?? NSImage(named: "AppIcon") ?? NSImage())
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 18, height: 18)
            Text("Screencast")
                .font(.system(size: 13, weight: .semibold))
            Spacer()
            statusText
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            if updateManager.isEnabled {
                Button(action: updateManager.checkForUpdates) {
                    Image(systemName: "arrow.clockwise.circle")
                }
                .buttonStyle(.borderless)
                .disabled(!updateManager.canCheckForUpdates)
                .accessibilityLabel("Check for Updates")
                .help("Check for Updates…")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var statusText: some View {
        switch state.phase {
        case .idle:
            if state.selectedDisplay == nil { Text("Choose a display") }
            else if state.needsScreenAccess { Text("Setup required") }
            else { Text("Ready") }
        case .starting(let remaining):
            if let remaining {
                Text("Starting in \(remaining)…")
            } else {
                Text("Starting…")
            }
        case .recording: Text("Recording")
        case .paused: Text("Paused")
        case .saving: Text("Saving…")
        case .cancelling: Text("Cancelling…")
        }
    }

    // MARK: - Error banner

    private var errorBanner: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(state.lastError ?? "")
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer()
            Button { state.dismissError() } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Dismiss")
            .help("Dismiss")
        }
        .padding(10)
        .background(Color.gray.opacity(0.2))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var captureInputBanner: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 5) {
                Text("Check recording inputs")
                    .font(.system(size: 12, weight: .semibold))
                ForEach(state.captureInputIssues, id: \.self) { issue in
                    Text(inputIssueMessage(issue))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 10) {
                    if state.captureInputIssues.contains(where: cameraIssueHasSettings) {
                        Button("Camera Settings") { state.openCameraPrivacySettings() }
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                    if state.captureInputIssues.contains(where: microphoneIssueHasSettings) {
                        Button("Microphone Settings") { state.openMicrophonePrivacySettings() }
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                }
            }
            Spacer()
            Button { state.dismissCaptureInputIssues() } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Dismiss")
            .help("Dismiss")
        }
        .padding(10)
        .background(Color.orange.opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - Primary

    @ViewBuilder
    private var primary: some View {
        switch state.phase {
        case .starting(let remaining):
            VStack(spacing: 8) {
                Button(action: { state.toggleRecording() }) {
                    HStack(spacing: 6) {
                        Image(systemName: "xmark.circle.fill")
                        Text("Cancel Recording")
                            .fontWeight(.semibold)
                        Spacer()
                        if let remaining {
                            Text("00:\(String(format: "%02d", remaining))")
                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.75))
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
            }
        case .saving, .cancelling:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(state.phase == .saving ? "Saving recording…" : "Cancelling…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        default:
            VStack(spacing: 8) {
                Button(action: { state.toggleRecording() }) {
                    HStack(spacing: 6) {
                        Image(systemName: state.isActive ? "stop.circle.fill" : "record.circle")
                        Text(state.isActive ? "Stop Recording" :
                             (state.needsScreenAccess ? "Set Up Screen Recording…" : "Start Recording"))
                            .fontWeight(.semibold)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!state.isActive && state.selectedDisplay == nil)
                .tint(state.isActive ? .red : .accentColor)

                if state.isActive {
                    Button(action: { state.togglePauseResume() }) {
                        HStack(spacing: 6) {
                            Image(systemName: state.isPaused ? "play.fill" : "pause.fill")
                            Text(state.isPaused ? "Resume" : "Pause")
                                .fontWeight(.medium)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    // MARK: - Capture

    private var captureSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            if state.displays.count > 1 || state.selectedDisplay == nil {
                displayRow
            }
            areaRow
            formatRow
            if state.options.format.usesCamera {
                devicePicker(
                    label: "Camera",
                    systemImage: "video",
                    devices: state.devices.cameras,
                    selection: $state.options.cameraDeviceID,
                    enabled: state.canSelectCamera
                )
            }
            if !state.captureInputIssues.contains(where: \.isCameraIssue) { cameraAvailabilityHelp }
            audioMenu
            if !state.captureInputIssues.contains(where: \.isMicrophoneIssue) { microphoneAvailabilityHelp }
        }
        .controlSize(.small)
        .padding(12)
    }

    private var displayRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "display")
                    .foregroundStyle(.secondary)
                    .frame(width: 14)
                Text("Display")
                    .font(.system(size: 12))
                Spacer()
                Picker("Display", selection: Binding(
                    get: { state.options.displayID },
                    set: { state.selectDisplay($0) }
                )) {
                    if state.selectedDisplay == nil {
                        Text("Choose display…").tag(state.options.displayID).disabled(true)
                    }
                    ForEach(state.displays) { display in
                        Text(display.label(in: state.displays)).tag(display.id)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: 206, alignment: .trailing)
                .help("Choose a display to record in full. Changing displays clears the current region.")
            }
            if state.selectedDisplay == nil {
                Text("Your display setup changed. Choose a display or select a new area.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var areaSummary: String {
        guard let r = state.options.captureRegion else { return "Full display" }
        let badge = state.options.captureAspect.badge
        return "\(Int(r.width)) × \(Int(r.height)) pt" + (badge.isEmpty ? "" : " · \(badge)")
    }

    private var areaRow: some View {
        HStack(spacing: 6) {
            Image(systemName: "crop")
                .foregroundStyle(.secondary)
                .frame(width: 14)
            Text("Area")
                .font(.system(size: 12))
            Spacer()
            Menu {
                Button("Full display") { state.clearRegion() }
                    .disabled(state.options.captureRegion == nil)
                Divider()
                Section("Select a region") {
                    ForEach(CaptureAspect.allCases, id: \.self) { aspect in
                        Button(aspect.menuLabel) { state.selectRegion(aspect: aspect) }
                    }
                }
            } label: {
                Text(areaSummary)
            }
            .frame(maxWidth: 206, alignment: .trailing)
            .accessibilityLabel("Recording area")
            .accessibilityValue(areaSummary)
            .help("Record the full display or drag to select an area on any display.")
        }
    }

    private var formatRow: some View {
        HStack(spacing: 6) {
            Image(systemName: "rectangle.on.rectangle")
                .foregroundStyle(.secondary)
                .frame(width: 14)
            Text("Format")
                .font(.system(size: 12))
            Spacer()
            Picker("Format", selection: $state.options.format) {
                Text("Screen only").tag(CaptureFormat.screenOnly)
                Text("Screen + Camera")
                    .tag(CaptureFormat.screenAndCamera)
                    .disabled(!state.canSelectCamera)
                Text("Presenter")
                    .tag(CaptureFormat.presenter)
                    .disabled(!state.canSelectCamera)
                Text("Camera only")
                    .tag(CaptureFormat.cameraOnly)
                    .disabled(!state.canSelectCamera)
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(maxWidth: 206, alignment: .trailing)
        }
        .frame(maxWidth: .infinity)
    }

    private var audioMenu: some View {
        HStack(spacing: 6) {
            Image(systemName: state.options.microphone.isOn || state.options.systemAudio ? "waveform" : "speaker.slash")
                .foregroundStyle(.secondary)
                .frame(width: 14)
            Text("Audio")
                .font(.system(size: 12))
            Spacer()
            Menu {
                Toggle("System audio", isOn: $state.options.systemAudio)
                    .help("Record audio playing on your Mac, separately from the microphone.")
                Divider()
                Picker("Microphone", selection: $state.options.microphone) {
                    Text("None").tag(MicrophoneSelection.off)
                    Text("System default")
                        .tag(MicrophoneSelection.systemDefault)
                        .disabled(!state.canSelectMicrophone)
                    if let id = state.options.microphone.deviceID,
                       !state.devices.microphones.contains(where: { $0.uniqueID == id }) {
                        Text("Disconnected").tag(MicrophoneSelection.device(id)).disabled(true)
                    }
                    if !state.devices.microphones.isEmpty { Divider() }
                    ForEach(state.devices.microphones, id: \.uniqueID) { device in
                        Text(device.localizedName)
                            .tag(MicrophoneSelection.device(device.uniqueID))
                            .disabled(!state.canSelectMicrophone)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Text(audioSummary)
                    .font(.system(size: 12))
                    .lineLimit(1)
            }
            .frame(maxWidth: 206, alignment: .trailing)
            .accessibilityLabel("Audio sources")
            .accessibilityValue(audioSummary)
            .help("Choose microphone and system audio for the recording.")
        }
    }

    private var audioSummary: String {
        switch (state.options.microphone.isOn, state.options.systemAudio) {
        case (true, true): return "Microphone + System"
        case (true, false): return "Microphone only"
        case (false, true): return "System audio"
        case (false, false): return "Off"
        }
    }

    @ViewBuilder
    private var cameraAvailabilityHelp: some View {
        switch state.cameraInputAvailability {
        case .denied:
            inputAvailabilityHelp(
                "Camera access is off. Screen-only recording is still available.",
                settingsAction: state.openCameraPrivacySettings
            )
        case .restricted:
            inputAvailabilityHelp("Camera access is restricted by this Mac's policy.")
        case .unavailable:
            if state.options.format.usesCamera {
                inputAvailabilityHelp("Camera disconnected. Choose another camera or Screen only.")
            }
        case .available, .requestable:
            EmptyView()
        }
    }

    @ViewBuilder
    private var microphoneAvailabilityHelp: some View {
        switch state.microphoneInputAvailability {
        case .denied:
            inputAvailabilityHelp(
                "Microphone access is off. Recording can continue without your voice.",
                settingsAction: state.openMicrophonePrivacySettings
            )
        case .restricted:
            inputAvailabilityHelp("Microphone access is restricted by this Mac's policy.")
        case .unavailable:
            if state.options.microphone.isOn {
                inputAvailabilityHelp("Microphone disconnected. Choose another microphone or None.")
            }
        case .available, .requestable:
            EmptyView()
        }
    }

    private func inputAvailabilityHelp(
        _ message: String,
        settingsAction: (() -> Void)? = nil
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 2)
            if let settingsAction {
                Button("Settings", action: settingsAction)
                    .buttonStyle(.link)
            }
        }
        .font(.system(size: 10))
        .padding(.leading, 20)
    }

    private func devicePicker(
        label: String,
        systemImage: String,
        devices: [AVCaptureDevice],
        selection: Binding<String?>,
        enabled: Bool
    ) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .foregroundStyle(.secondary)
                .frame(width: 14)
            Text(label)
                .font(.system(size: 12))
            Spacer()
            Picker(label, selection: selection) {
                Text("System default").tag(String?.none)
                if let id = selection.wrappedValue, !devices.contains(where: { $0.uniqueID == id }) {
                    Text("Disconnected").tag(Optional(id)).disabled(true)
                }
                if !devices.isEmpty { Divider() }
                ForEach(devices, id: \.uniqueID) { device in
                    Text(device.localizedName).tag(Optional(device.uniqueID))
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(maxWidth: 206, alignment: .trailing)
        }
        .opacity(enabled ? 1.0 : 0.45)
        .disabled(!enabled)
    }

    private func inputIssueMessage(_ issue: CaptureInputIssue) -> String {
        switch issue {
        case .cameraPermissionRequired:
            return "To allow camera access, stop recording and start again with a camera format."
        case .cameraDenied:
            return "Camera access is off. You can still record the screen."
        case .cameraRestricted:
            return "Camera access is restricted on this Mac."
        case .cameraUnavailable:
            return "The selected camera was unavailable."
        case .microphonePermissionRequired:
            return "Microphone access must be granted when starting a new recording."
        case .microphoneDenied:
            return "Microphone access is off. Your voice won’t be recorded."
        case .microphoneRestricted:
            return "Microphone access is restricted, so voice capture was disabled."
        case .microphoneUnavailable:
            return "The selected microphone was unavailable."
        }
    }

    private func cameraIssueHasSettings(_ issue: CaptureInputIssue) -> Bool {
        issue == .cameraDenied
    }

    private func microphoneIssueHasSettings(_ issue: CaptureInputIssue) -> Bool {
        issue == .microphoneDenied
    }

    // MARK: - Teleprompter

    private var teleprompterSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "text.alignleft")
                    .foregroundStyle(.secondary)
                    .frame(width: 14)
                Text("Teleprompter")
                    .font(.system(size: 12))
                Spacer()
                Toggle("Teleprompter", isOn: $state.teleprompterEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            if state.teleprompterEnabled {
                TextEditor(text: $state.teleprompterScript)
                    .accessibilityLabel("Teleprompter script")
                    .font(.system(size: 12, design: .monospaced))
                    .autocorrectionDisabled(true)
                    .frame(height: 88)
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.secondary.opacity(0.3))
                    )
                HStack(spacing: 6) {
                    Text(state.hasScript ? "Hidden from recording · ⌘⇧Space to scroll" : "Enter a script to use while recording.")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(state.isPreviewVisible ? "Hide" : "Preview") { state.toggleTeleprompterPreview() }
                        .controlSize(.small)
                        .disabled(!state.hasScript || state.selectedDisplay == nil)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    // MARK: - Recordings

    private var recordingsList: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Recent recordings")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                if state.recordings.count > 3 {
                    Button(showingAllRecordings ? "Show fewer" : "Show all (\(state.recordings.count))") {
                        showingAllRecordings.toggle()
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
                }
            }
            ForEach(state.recordings.prefix(showingAllRecordings ? state.recordings.count : 3), id: \.self) { url in
                recordingRow(url: url)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func recordingRow(url: URL) -> some View {
        HStack(spacing: 8) {
            Button { state.playRecording(url) } label: {
                Image(systemName: "play.circle.fill")
                    .foregroundStyle(Color.accentColor)
            }
            .accessibilityLabel("Play \(url.lastPathComponent)")
            .help("Play")
            .buttonStyle(.borderless)
            VStack(alignment: .leading, spacing: 1) {
                Text(url.deletingPathExtension().lastPathComponent)
                    .font(.system(size: 11))
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 4) {
                    Text(fileSizeString(url: url))
                    Text("·")
                    Text(relativeDate(modificationDate(url)))
                }
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            }
            Spacer()
            uploadControl(for: url)
                .buttonStyle(.borderless)
                .frame(width: 20)
            Button { state.revealInFinder(url) } label: {
                Image(systemName: "folder")
            }
            .accessibilityLabel("Reveal \(url.lastPathComponent) in Finder")
            .help("Reveal in Finder")
            .buttonStyle(.borderless)
            Button { state.deleteRecording(url) } label: {
                Image(systemName: "trash")
            }
            .disabled(state.isUploading(url))
            .accessibilityLabel("Move \(url.lastPathComponent) to Trash")
            .help(state.isUploading(url) ? "Wait for the upload to finish" : "Move to Trash")
            .buttonStyle(.borderless)
        }
    }

    @ViewBuilder
    private func uploadControl(for url: URL) -> some View {
        switch state.uploadState(for: url) {
        case .idle:
            if UploadConfig.isUploadConfigured {
                Button { state.uploadRecording(url) } label: {
                    Image(systemName: "icloud.and.arrow.up")
                }
                .accessibilityLabel("Upload recording")
                .help("Upload & copy a temporary link")
            } else {
                Button { showingSharingUnavailable = true } label: {
                    Image(systemName: "icloud.slash")
                        .foregroundStyle(.secondary)
                }
                .accessibilityLabel("Cloud sharing unavailable")
                .help("Cloud sharing isn't enabled in this version. Click for details.")
            }
        case .uploading(let progress):
            ProgressView(value: progress)
                .progressViewStyle(.circular)
                .controlSize(.small)
                .frame(width: 16, height: 16)
                .accessibilityLabel("Uploading recording")
                .help("Uploading \(Int(progress * 100))%")
        case .done(let link, let at):
            Button { state.copyLink(link) } label: {
                Image(systemName: "checkmark.icloud")
                    .foregroundStyle(.green)
            }
            .accessibilityLabel("Copy temporary link")
            .help("Copy link · hidden here in \(rememberedLinkText(at))")
            .contextMenu {
                Button("Copy Temporary Link") { state.copyLink(link) }
                Button("Copy Issue Note") { state.copyIssueNote(for: url, link: link, sharedAt: at) }
            }
        case .failed(let message):
            Button { state.uploadRecording(url) } label: {
                Image(systemName: "exclamationmark.icloud")
                    .foregroundStyle(.orange)
            }
            .accessibilityLabel("Retry sharing")
            .help("Upload failed. \(message)")
        }
    }

    private func rememberedLinkText(_ at: Date) -> String {
        let remaining = AppState.rememberedLinkLifetime - Date().timeIntervalSince(at)
        guard remaining > 0 else { return "0m" }
        let hours = Int(remaining / 3600)
        if hours > 0 { return "\(hours)h" }
        return "\(max(1, Int(remaining / 60)))m"
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 8) {
            Button { state.openRecordingsFolder() } label: {
                Label("Recordings", systemImage: "folder")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Show Recordings in Finder · Movies/Screencast")
            if !state.isBusy, !state.additionalRecordingStorage.isEmpty {
                Menu {
                    ForEach(state.additionalRecordingStorage) { storage in
                        let size = ByteCountFormatter.string(fromByteCount: storage.bytes, countStyle: .file)
                        Button("\(storage.folder.name) (\(size))") {
                            state.openRecordingStorageFolder(storage.folder.directory)
                        }
                    }
                } label: {
                    Label("Storage", systemImage: "internaldrive")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Show other recording folders in Finder")
            }
            Spacer()
            if let url = ProductLinks.privacyURL {
                Link("Privacy", destination: url)
                    .font(.system(size: 12))
            }
            if let url = ProductLinks.supportURL {
                Link("Support", destination: url)
                    .font(.system(size: 12))
            }
            Button { state.quit() } label: {
                Text("⌘Q")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .keyboardShortcut("q", modifiers: [.command])
            .accessibilityLabel("Quit Screencast")
            .help("Quit Screencast")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - Formatters

    private func fileSizeString(url: URL) -> String {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    private func modificationDate(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
    }

    private func relativeDate(_ date: Date) -> String {
        if abs(date.timeIntervalSinceNow) < 60 { return "Just now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}

// Track this specific popover, even if a picker or the script editor has focus.
// Ordering out the key window by class name can also hide setup or status items.
private struct MenuWindowReader: NSViewRepresentable {
    let state: AppState

    func makeNSView(context: Context) -> Reader {
        let reader = Reader()
        reader.state = state
        return reader
    }

    func updateNSView(_ view: Reader, context: Context) {}

    final class Reader: NSView {
        weak var state: AppState?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { state?.menuWindow = window }
        }
    }
}
