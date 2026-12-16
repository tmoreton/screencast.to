import AppKit
import AVFoundation
import SwiftUI

/// A short-lived receipt for a saved recording. Sharing uses the same upload
/// and clipboard state as the menu, even when the preview closes mid-upload.
@MainActor
final class RecordingPreviewController {
    private var panel: NSPanel?

    func show(recording url: URL, on screen: NSScreen?, state: AppState) {
        hide()
        guard let visible = (screen ?? NSScreen.main)?.visibleFrame else { return }
        let preview = RecordingPreview(url: url, state: state) { [weak self] in self?.hide() }
        let host = NSHostingView(rootView: preview)
        let size = host.fittingSize
        let frame = NSRect(x: visible.maxX - size.width - 16, y: visible.minY + 16,
                           width: size.width, height: size.height)
        let window = NonactivatingPanel(
            contentRect: RecordingOverlayLayout.clamped(frame, to: visible),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        window.hidesOnDeactivate = false
        window.allowsToolTipsWhenApplicationIsInactive = true
        window.level = .floating
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.sharingType = .none
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.contentView = host
        panel = window
        window.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }
}

private struct RecordingPreview: View {
    let url: URL
    weak var state: AppState?
    let dismiss: () -> Void
    @State private var thumbnail: NSImage?
    @State private var hovering = false

    var body: some View {
        let keepOpen = hovering || state?.isUploading(url) == true
        HStack(spacing: 12) {
            Button { state?.playRecording(url) } label: {
                ZStack {
                    Color.black
                    if let thumbnail {
                        Image(nsImage: thumbnail).resizable().scaledToFit()
                    }
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(.white)
                        .shadow(radius: 4)
                }
                .frame(width: 122, height: 76)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Play \(url.lastPathComponent)")
            .help("Play recording")

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Recording saved").font(.headline)
                    Spacer()
                    Button(action: dismiss) {
                        Image(systemName: "xmark").frame(width: 20, height: 20)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss preview")
                    .help("Dismiss preview")
                }
                Group {
                    if let confirmation = state?.copyConfirmation, confirmation.recording == url {
                        Label("\(confirmation.message) to clipboard", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else if state?.isUploading(url) == true {
                        Text("Link will copy automatically")
                    } else {
                        Text(url.lastPathComponent)
                            .truncationMode(.middle)
                            .help(url.path)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                HStack {
                    if UploadConfig.isUploadConfigured {
                        sharing
                        Spacer(minLength: 4)
                    }
                    Button { state?.revealInFinder(url) } label: {
                        if UploadConfig.isUploadConfigured {
                            Image(systemName: "folder")
                        } else {
                            Label("Show in Finder", systemImage: "folder")
                        }
                    }
                    .accessibilityLabel("Show recording in Finder")
                    .help("Show in Finder")
                }
                .controlSize(.small)
                .frame(height: 26)
            }
        }
        .padding(12)
        .frame(width: 364)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .onHover { hovering = $0 }
        .task(id: keepOpen) {
            guard !keepOpen else { return }
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { dismiss() }
        }
        .task(id: url) {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 320, height: 200)
            if let frame = try? await generator.image(at: .zero), !Task.isCancelled {
                thumbnail = NSImage(cgImage: frame.image, size: .zero)
            }
        }
    }

    @ViewBuilder
    private var sharing: some View {
        switch state?.uploadState(for: url) ?? .idle {
        case .idle:
            Button { state?.uploadRecording(url) } label: {
                Label("Upload & Copy Link", systemImage: "icloud.and.arrow.up")
            }
            .buttonStyle(.borderedProminent)
            .help("Upload this recording and copy a temporary link to the clipboard")
        case .uploading(let progress):
            ProgressView(value: progress).progressViewStyle(.circular)
            Text("Uploading \(Int(progress * 100))%").monospacedDigit()
        case .done(let link, _):
            Button { state?.copyLink(link, for: url) } label: {
                Label("Copy Link", systemImage: "link")
            }
            .help("Copy temporary link to clipboard")
        case .failed(let message):
            Button { state?.uploadRecording(url) } label: {
                Label("Retry Upload", systemImage: "exclamationmark.icloud")
            }
            .help("Upload failed. \(message)")
        }
    }
}
