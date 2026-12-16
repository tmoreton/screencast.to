import SwiftUI

/// Query only while choosing a window. Keep window titles out of saved settings.
struct WindowChooser: View {
    let state: AppState
    let height: CGFloat
    @State private var windows: [CaptureWindow] = []
    @State private var search = ""
    @State private var refreshID = 0
    @State private var loading = true
    @State private var hovered: CaptureWindow.ID?
    @State private var duplicateLabels: Set<String> = []
    @State private var error: String?

    private var results: [CaptureWindow] {
        windows.filter { search.isEmpty || $0.menuLabel.localizedStandardContains(search) }
    }

    private func location(_ window: CaptureWindow) -> String? {
        guard let display = state.displays.first(where: { $0.id == window.displayID }) else { return nil }
        let label = display.label(in: state.displays)
        if duplicateLabels.contains(window.menuLabel) {
            let x = Int(window.frame.minX - display.frame.minX)
            let y = Int(display.frame.maxY - window.frame.maxY)
            return "\(label) · \(Int(window.frame.width)) × \(Int(window.frame.height)) at \(x), \(y)"
        }
        return state.displays.count > 1 ? label : nil
    }

    // Limit the list on small displays and keep its height stable while filtering.
    private var listHeight: CGFloat {
        let desired = windows.reduce(CGFloat(0)) { $0 + (location($1) == nil ? 34 : 52) }
        return min(height, max(88, desired))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Choose a window").font(.headline)
                Spacer()
                Button { refreshID += 1 } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("Refresh windows")
                .disabled(loading)
                Button("Cancel") { state.finishChoosingWindow() }
                    .keyboardShortcut(.cancelAction)
            }
            TextField("Search apps and windows", text: $search)
            Group {
                if loading {
                    ProgressView("Finding windows…").controlSize(.small)
                } else if let error {
                    Text(error)
                } else if results.isEmpty {
                    Text(search.isEmpty ? "Open or restore a window, then refresh." : "No matching windows")
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(results) { window in
                                Button { state.finishChoosingWindow(window) } label: {
                                    HStack {
                                        Image(systemName: "macwindow")
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(window.menuLabel).lineLimit(1).truncationMode(.middle)
                                            if let location = location(window) {
                                                Text(location).font(.caption).foregroundStyle(.secondary)
                                            }
                                        }
                                        Spacer(minLength: 4)
                                        if state.options.window?.id == window.id {
                                            Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                        }
                                    }
                                    .padding(.vertical, 7)
                                    .padding(.horizontal, 4)
                                    .background(hovered == window.id ? Color.accentColor.opacity(0.12) : .clear,
                                                in: RoundedRectangle(cornerRadius: 6))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .onHover { hovering in hovered = hovering ? window.id : nil }
                                .help(window.menuLabel)
                                Divider()
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: listHeight)
            Text("Window capture excludes the desktop and camera overlay.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .task(id: refreshID) {
            loading = true
            error = nil
            do {
                let available = try await CaptureWindow.available()
                try Task.checkCancellation()
                windows = available
                duplicateLabels = Set(Dictionary(grouping: available, by: \.menuLabel)
                    .filter { $0.value.count > 1 }.keys)
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
            loading = false
        }
    }
}
