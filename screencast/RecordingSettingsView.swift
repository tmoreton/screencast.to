import SwiftUI

struct RecordingSettingsView<Teleprompter: View>: View {
    @Bindable var settings: RecordingSettings
    @Binding var options: RecordingOptions
    @ViewBuilder let teleprompter: () -> Teleprompter

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                settings.isExpanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "gearshape")
                        .foregroundStyle(.secondary)
                        .frame(width: 14)
                    Text("Recording settings")
                        .fontWeight(.medium)
                    Spacer()
                    if settings.shortcutNotice != nil {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .accessibilityLabel("Shortcut unavailable")
                    }
                    Image(systemName: settings.isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(settings.isExpanded ? "Expanded" : "Collapsed")

            if settings.isExpanded {
                HStack {
                    Text("Video quality")
                    Spacer()
                    Picker("Video quality", selection: $options.quality) {
                        ForEach(RecordingQuality.allCases, id: \.self) { quality in
                            Text(quality.menuLabel).tag(quality)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 144, alignment: .trailing)
                    .help("Limit the recording resolution. Smaller sources keep their original size.")
                }

                HStack {
                    Text("Countdown")
                    Spacer()
                    Picker("Countdown", selection: $settings.countdownSeconds) {
                        ForEach(RecordingSettings.countdownChoices, id: \.self) { seconds in
                            Text(seconds == 0 ? "Off" : "\(seconds)s").tag(seconds)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 144, alignment: .trailing)
                }

                switchRow("Highlight mouse clicks", isOn: $options.highlightClicks)
                    .help("Show a circle around clicks in the recording, except in Camera only.")
                switchRow("Preview after recording", isOn: $settings.showPreview)
                    .help("Show a thumbnail and quick actions when the recording is saved.")

                teleprompter()

                Divider()
                ForEach(RecordingSettings.Action.allCases, id: \.self) { action in
                    shortcutRow(action)
                }
                if let notice = settings.shortcutNotice {
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.system(size: 12))
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func switchRow(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
        }
    }

    private func shortcutRow(_ action: RecordingSettings.Action) -> some View {
        let selection = Binding(
            get: { settings.shortcut(for: action) },
            set: { settings.setShortcut($0, for: action) }
        )
        return HStack(spacing: 6) {
            Image(systemName: "keyboard")
                .foregroundStyle(.secondary)
                .frame(width: 14)
            Text(action.title)
            Spacer()
            Picker("\(action.title) modifiers", selection: selection.modifiers) {
                ForEach(RecordingShortcut.Modifiers.allCases, id: \.self) { modifiers in
                    Text(modifiers.title).tag(modifiers)
                }
            }
            .frame(width: 84)
            .help("⌃ Control, ⌥ Option, ⇧ Shift, ⌘ Command")
            Picker("\(action.title) key", selection: selection.key) {
                ForEach(RecordingShortcut.keyCodes.keys.sorted(), id: \.self) { key in
                    Text(key).tag(key)
                }
            }
            .frame(width: 54)
            .disabled(selection.wrappedValue.modifiers == .off)
        }
        .labelsHidden()
    }
}
