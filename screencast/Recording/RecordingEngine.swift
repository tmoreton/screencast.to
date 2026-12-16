import Foundation
import AppKit
import ScreenCaptureKit
import AVFoundation
import CoreMedia
import CoreImage
import Accelerate
import Metal
import OSLog

enum RecordingState: Equatable {
    case idle
    case preparing
    case recording
    case paused
    case stopping
    case failed(String)
}

/// Coordinates a single screen recording. Owns the lightweight state machine
/// on the main actor and delegates all capture/encode/mix work to a
/// `RecordingSession` that is confined to a serial sample-handler queue.
@MainActor
@Observable
final class RecordingEngine: NSObject {
    private(set) var state: RecordingState = .idle
    var onInterruption: ((String) -> Void)?
    var onMicrophoneLevel: ((Float) -> Void)?

    private var session: RecordingSession?

    private let log = Logger(subsystem: "to.screencast.app", category: "RecordingEngine")

    func start(options: RecordingOptions, zoomState: ZoomState) async throws {
        switch state {
        case .idle, .failed: break
        default: return
        }
        state = .preparing
        do {
            let session = try await RecordingSession.makeAndStart(options: options, zoomState: zoomState)
            // A stream may stop while startCapture() is still returning. Hand
            // off to the normal stop/save path only after startup succeeded.
            if let failure = session.interruption {
                await session.discard()
                throw failure
            }
            session.onInterruption = { [weak self, weak session] reason in
                guard let self, let session, self.session === session,
                      self.state == .recording || self.state == .paused else { return }
                self.onInterruption?(reason)
            }
            session.onMicrophoneLevel = { [weak self, weak session] level in
                guard let self, let session, self.session === session, self.state == .recording else { return }
                self.onMicrophoneLevel?(level)
            }
            self.session = session
            state = .recording
            log.info("Recording started")
        } catch {
            session = nil
            state = .failed(error.localizedDescription)
            throw error
        }
    }

    /// Switch the stream's window policy without changing its display or crop.
    func updateCapture(format: CaptureFormat, cameraWindowID: CGWindowID?) async throws {
        guard let session, state == .recording || state == .paused else {
            throw RecordingError.notRecording
        }
        try await session.updateCapture(format: format, cameraWindowID: cameraWindowID)
    }

    /// Pause: stop writing samples while keeping the stream alive. The paused
    /// wall-clock gap is removed from the output timeline on resume.
    func pause() {
        guard case .recording = state, let session else { return }
        session.pause()
        state = .paused
        onMicrophoneLevel?(0)
    }

    func resume() {
        guard case .paused = state, let session else { return }
        session.resume()
        state = .recording
    }

    func stop() async throws -> URL {
        guard let session, state == .recording || state == .paused else {
            throw RecordingError.notRecording
        }
        state = .stopping
        onMicrophoneLevel?(0)
        do {
            let url = try await session.finish()
            self.session = nil
            state = .idle
            return url
        } catch {
            self.session = nil
            state = .failed(error.localizedDescription)
            throw error
        }
    }

    func discard() async {
        guard let session, state == .recording || state == .paused else { return }
        state = .stopping
        onMicrophoneLevel?(0)
        await session.discard()
        self.session = nil
        state = .idle
    }
}

// MARK: - RecordingSession

/// Drives the capture streams and an AVAssetWriter for one recording. All sample
/// processing (video append + real-time audio mix + pause retiming) happens on
/// `outputQueue`, a single serial queue, so the mutable mixer state needs no
/// locking. Marked `@unchecked Sendable` on that discipline.
private nonisolated final class RecordingSession: NSObject, @unchecked Sendable {
    let outputURL: URL

    private let outputQueue = DispatchQueue(label: "to.screencast.app.stream-output")
    private let log = Logger(subsystem: "to.screencast.app", category: "RecordingSession")

    @MainActor private var stream: SCStream?
    @MainActor private var systemAudioStream: SCStream?
    @MainActor private var windowMonitor: Task<Void, Never>?
    private let capturingWindow: Bool
    private let highlightClicks: Bool
    private let displayID: CGDirectDisplayID
    @MainActor private let configuration = SCStreamConfiguration()
    @MainActor private var cameraWindowID: CGWindowID?
    @MainActor private var cameraOnly: Bool
    @MainActor private(set) var interruption: RecordingError?
    @MainActor var onInterruption: ((String) -> Void)?
    @MainActor var onMicrophoneLevel: ((Float) -> Void)?
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let pixelAdaptor: AVAssetWriterInputPixelBufferAdaptor
    private let audioInput: AVAssetWriterInput

    // Zoom (live, recording-only). When zoomed, video frames are re-rendered
    // via Core Image; otherwise the raw pixel buffer is appended unchanged.
    private let videoWidth: Int
    private let videoHeight: Int
    private let zoomState: ZoomState?
    private static let ciContext: CIContext = {
        if let device = MTLCreateSystemDefaultDevice() {
            return CIContext(mtlDevice: device)
        }
        return CIContext()
    }()
    private let renderColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    // Timeline state (outputQueue only).
    private var acceptsSamples = true
    private var sessionStartPTS: CMTime = .zero
    private var startedAt: CMTime?
    private var pausedAt: CMTime?
    private var totalPaused: CMTime = .zero
    private var lastVideo: (frame: CVPixelBuffer, end: CMTime)?
    private var lastAudioOutputEndPTS: CMTime?
    private let videoFrameDuration = CMTime(value: 1, timescale: 60)

    // Audio mix state (outputQueue only).
    private let systemAudioEnabled: Bool
    private let micEnabled: Bool
    private let mixFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: true
    )!
    private var systemConverter: AVAudioConverter?
    private var micConverter: AVAudioConverter?
    private var microphoneMeter = MicrophoneLevelAccumulator()
    /// Microphone samples (interleaved float, mix format) waiting to be folded
    /// into the next system-audio buffer. System audio is the master clock.
    private var micQueue: [Float] = []
    private let maxMicQueueFloats = 48_000 * 2 * 2  // ~2s of stereo backlog

    @MainActor
    private init(options: RecordingOptions, width: Int, height: Int, zoomState: ZoomState?) throws {
        self.displayID = options.displayID
        self.capturingWindow = options.window != nil
        self.highlightClicks = options.highlightClicks
        self.cameraWindowID = options.format.usesCamera ? options.cameraWindowID : nil
        self.cameraOnly = options.format == .cameraOnly
        self.systemAudioEnabled = options.systemAudio
        self.micEnabled = options.microphone.isOn
        self.videoWidth = width
        self.videoHeight = height
        self.zoomState = zoomState

        let dir = try RecordingLibrary(directory: RecordingLibrary.workingDirectory()).prepareDirectory()
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd 'at' h.mm.ss a"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let filename = "Screencast \(formatter.string(from: Date()))"
        self.outputURL = dir
            .appendingPathComponent("\(filename)-\(UUID().uuidString)")
            .appendingPathExtension("mov")

        self.writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ]
        self.videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = true
        let pixelAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height
        ]
        self.pixelAdaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput, sourcePixelBufferAttributes: pixelAttrs
        )

        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVNumberOfChannelsKey: 2,
            AVSampleRateKey: 48_000,
            AVEncoderBitRateKey: 128_000
        ]
        self.audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        audioInput.expectsMediaDataInRealTime = true

        super.init()

        guard writer.canAdd(videoInput) else {
            throw RecordingError.writerFailed("Cannot encode the selected display size.")
        }
        writer.add(videoInput)
        if systemAudioEnabled || micEnabled {
            guard writer.canAdd(audioInput) else {
                throw RecordingError.writerFailed("Cannot encode the selected audio.")
            }
            writer.add(audioInput)
        }
    }

    /// Exclude the process, including controls and scripts opened later.
    /// Only the camera is meant to be part of the movie.
    @MainActor
    private static func captureFilter(
        displayID: CGDirectDisplayID, format: CaptureFormat, cameraWindowID: CGWindowID?,
        window: CaptureWindow? = nil
    ) async throws -> (filter: SCContentFilter, display: SCDisplay) {
        let content = try await SCShareableContent.excludingDesktopWindows(window != nil, onScreenWindowsOnly: true)
        try Task.checkCancellation()
        if let window {
            // Resolve again after the countdown. Never substitute a display
            // crop, even if the chosen window disappears or changes screens.
            guard let target = content.windows.first(where: {
                window.matches(id: $0.windowID, processID: $0.owningApplication?.processID)
            }), let current = CaptureWindow(target, displays: CaptureDisplay.connected),
               let display = content.displays.first(where: { $0.displayID == current.displayID }) else {
                throw RecordingError.windowUnavailable
            }
            return (SCContentFilter(desktopIndependentWindow: target), display)
        }
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw RecordingError.noDisplay
        }
        let pid = ProcessInfo.processInfo.processIdentifier
        var included: [SCWindow] = []
        if format.usesCamera {
            guard let cameraWindowID, let camera = content.windows.first(where: {
                $0.windowID == cameraWindowID && $0.owningApplication?.processID == pid
            }) else { throw RecordingError.cameraWindowUnavailable }
            // Even if the camera window moves or disappears, never show the
            // desktop, menu bar or other applications in camera-only mode.
            if format == .cameraOnly {
                return (SCContentFilter(display: display, including: [camera]), display)
            }
            included.append(camera)
        }
        guard let app = content.applications.first(where: { $0.processID == pid }) else {
            throw RecordingError.cannotExcludeControls
        }
        let filter = SCContentFilter(display: display, excludingApplications: [app], exceptingWindows: included)
        return (filter, display)
    }

    @MainActor
    func updateCapture(format: CaptureFormat, cameraWindowID: CGWindowID?) async throws {
        if capturingWindow {
            guard format == .screenOnly else { throw RecordingError.invalidWindowMode }
            return
        }
        let id = format.usesCamera ? cameraWindowID : nil
        guard !format.usesCamera || id != nil else { throw RecordingError.cameraWindowUnavailable }
        let cameraOnly = format == .cameraOnly
        guard self.cameraWindowID != id || self.cameraOnly != cameraOnly else { return }
        let (filter, _) = try await Self.captureFilter(displayID: displayID, format: format, cameraWindowID: id)
        guard let stream else { throw RecordingError.notRecording }
        try await stream.updateContentFilter(filter)
        if self.cameraOnly != cameraOnly {
            try Task.checkCancellation()
            configuration.setCursor(format: format, highlightClicks: highlightClicks)
            try await stream.updateConfiguration(configuration)
        }
        self.cameraWindowID = id
        self.cameraOnly = cameraOnly
    }

    /// Build + start the capture stream and the asset writer.
    @MainActor
    static func makeAndStart(options: RecordingOptions, zoomState: ZoomState?) async throws -> RecordingSession {
        try options.validateCaptureSource()
        let (filter, display) = try await captureFilter(
            displayID: options.displayID, format: options.format, cameraWindowID: options.cameraWindowID,
            window: options.window
        )
        let source = options.window == nil ? CGSize(width: display.width, height: display.height) : filter.contentRect.size
        let (width, height) = try RecordingGeometry.outputSize(
            displaySize: source, scale: CGFloat(filter.pointPixelScale),
            region: options.captureRegion, quality: options.quality
        )

        let session = try RecordingSession(options: options, width: width, height: height, zoomState: zoomState)
        let config = session.configuration
        if let region = options.captureRegion {
            config.sourceRect = region
        }
        config.width = width
        config.height = height
        config.scalesToFit = true
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.setCursor(format: options.format, highlightClicks: options.highlightClicks)
        if options.window != nil {
            config.preservesAspectRatio = true
            config.ignoreShadowsSingleWindow = true
            config.ignoreGlobalClipSingleWindow = true
            config.backgroundColor = CGColor.black
        }
        // Steady cadence so live zoom pans/animates smoothly.
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.captureMicrophone = options.microphone.isOn
        if let micID = options.microphone.deviceID {
            config.microphoneCaptureDeviceID = micID
        }

        let stream = SCStream(filter: filter, configuration: config, delegate: session)
        do {
            try stream.addStreamOutput(session, type: .screen, sampleHandlerQueue: session.outputQueue)
            if options.microphone.isOn {
                try stream.addStreamOutput(session, type: .microphone, sampleHandlerQueue: session.outputQueue)
            }

            guard session.writer.startWriting() else {
                throw RecordingError.writerFailed(session.writer.error?.localizedDescription ?? "startWriting failed")
            }
            if options.systemAudio {
                // ScreenCaptureKit filters audio by application too. Keep
                // system sound independent of camera-only video and live
                // filter changes. Never attach a video output to this stream.
                let audioConfig = SCStreamConfiguration()
                audioConfig.capturesAudio = true
                audioConfig.sampleRate = 48_000
                audioConfig.channelCount = 2
                audioConfig.width = 2
                audioConfig.height = 2
                audioConfig.minimumFrameInterval = CMTime(value: 1, timescale: 1)
                let audioStream = SCStream(
                    filter: SCContentFilter(display: display, excludingWindows: []),
                    configuration: audioConfig, delegate: session
                )
                try audioStream.addStreamOutput(session, type: .audio, sampleHandlerQueue: session.outputQueue)
                session.systemAudioStream = audioStream
                try await audioStream.startCapture()
                try Task.checkCancellation()
                if let failure = session.interruption { throw failure }
            }
            session.stream = stream
            try await stream.startCapture()
            try Task.checkCancellation()
            if let window = options.window { session.track(window) }
            return session
        } catch {
            await session.discard()
            throw error
        }
    }

    /// ScreenCaptureKit can stop delivering frames for a static or hidden
    /// window. Check visibility independently so audio never runs indefinitely.
    @MainActor
    private func track(_ window: CaptureWindow) {
        let output = CGSize(width: videoWidth, height: videoHeight)
        windowMonitor = Task.detached(priority: .utility) { [weak self, zoomState] in
            while self != nil && !Task.isCancelled {
                guard let frame = window.currentFrame() else {
                    self?.reportInterruption(.windowUnavailable)
                    return
                }
                zoomState?.setCaptureRect(CaptureWindow.zoomRect(frame: frame, output: output))
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    func pause() {
        outputQueue.async {
            guard self.pausedAt == nil else { return }
            self.pausedAt = CMClockGetTime(CMClockGetHostTimeClock())
            self.micQueue.removeAll(keepingCapacity: true)
            self.microphoneMeter = MicrophoneLevelAccumulator()
            self.systemConverter?.reset()
            self.micConverter?.reset()
        }
    }

    func resume() {
        outputQueue.async {
            guard let pausedAt = self.pausedAt else { return }
            if self.startedAt != nil {
                self.totalPaused = self.totalPaused + (CMClockGetTime(CMClockGetHostTimeClock()) - pausedAt)
            }
            self.pausedAt = nil
        }
    }

    func finish() async throws -> URL {
        guard let end = await stopCapturing() else {
            let reason = writer.error?.localizedDescription ?? "No video frames were received."
            discardOutput()
            throw RecordingError.writerFailed(reason)
        }
        // ScreenCaptureKit skips static frames. With an audio input,
        // endSession alone can leave the video track shorter than the
        // movie. Repeat the last encoded image, including any live zoom.
        let finalPTS = end - videoFrameDuration
        if let lastVideo, finalPTS >= lastVideo.end,
           writer.status == .writing, videoInput.isReadyForMoreMediaData {
            _ = pixelAdaptor.append(lastVideo.frame, withPresentationTime: finalPTS)
        }
        if writer.status == .writing {
            writer.endSession(atSourceTime: end)
            for input in writer.inputs { input.markAsFinished() }
            await writer.finishWriting()
        }
        if writer.status == .completed {
            return outputURL
        }
        let reason = writer.error?.localizedDescription ?? "finishWriting failed"
        let fileSize = (try? outputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if fileSize == 0 {
            discardOutput()
            throw RecordingError.writerFailed(reason)
        }
        throw RecordingError.writerFailed(reason + " Look in Temporary Recording Files for the unfinished movie.")
    }

    func discard() async {
        _ = await stopCapturing()
        discardOutput()
    }

    @MainActor
    private func stopCapturing() async -> CMTime? {
        windowMonitor?.cancel()
        windowMonitor = nil
        // Fence both streams on their shared queue before asynchronous stop.
        // Measure only unpaused wall time, including a completely static slide.
        let end: CMTime? = await withCheckedContinuation { continuation in
            outputQueue.async {
                self.acceptsSamples = false
                guard let start = self.startedAt, let videoEnd = self.lastVideo?.end else {
                    continuation.resume(returning: nil)
                    return
                }
                let stop = self.pausedAt ?? CMClockGetTime(CMClockGetHostTimeClock())
                let elapsed = stop - start - self.totalPaused
                continuation.resume(returning: max(videoEnd, self.lastAudioOutputEndPTS ?? .zero, elapsed))
            }
        }
        if let stream {
            try? await stream.stopCapture()
            self.stream = nil
        }
        if let systemAudioStream {
            try? await systemAudioStream.stopCapture()
            self.systemAudioStream = nil
        }
        return end
    }

    private func discardOutput() {
        if writer.status == .writing { writer.cancelWriting() }
        do {
            try FileManager.default.removeItem(at: outputURL)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // The writer may already have removed its output.
        } catch {
            log.error("Could not discard recording work file: \(error.localizedDescription, privacy: .public)")
        }
    }
}

// MARK: - Sample handling (outputQueue)

extension RecordingSession: SCStreamOutput, SCStreamDelegate {
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        process(sampleBuffer, type: type)
    }

    private func process(_ sampleBuffer: CMSampleBuffer, type: SCStreamOutputType) {
        guard acceptsSamples, CMSampleBufferDataIsReady(sampleBuffer) else { return }
        if writer.status == .failed {
            acceptsSamples = false
            reportInterruption(.writerFailed(writer.error?.localizedDescription ?? "Encoding stopped."))
            return
        }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard pts.isNumeric, pausedAt == nil else { return }
        if startedAt == nil {
            // The independent audio stream can start first. Avoid recording
            // sound before the first screen image is ready.
            guard type == .screen, CMSampleBufferGetImageBuffer(sampleBuffer) != nil else { return }
            writer.startSession(atSourceTime: .zero)
            sessionStartPTS = pts
            startedAt = CMClockGetTime(CMClockGetHostTimeClock())
        }
        let outPTS = CMTimeSubtract(CMTimeSubtract(pts, sessionStartPTS), totalPaused)
        guard outPTS >= .zero else { return }

        switch type {
        case .screen:
            appendVideo(sampleBuffer, at: clampedOutputPTS(outPTS, after: lastVideo?.end))
        case .audio:
            let audioPTS = clampedOutputPTS(outPTS, after: lastAudioOutputEndPTS)
            if let duration = appendMixedAudio(systemBuffer: sampleBuffer, at: audioPTS) {
                lastAudioOutputEndPTS = CMTimeAdd(audioPTS, duration)
            }
        case .microphone:
            guard let pcm = normalize(sampleBuffer, converter: &micConverter),
                  let data = pcm.floatChannelData?[0] else { return }
            withExtendedLifetime(pcm) {
                let samples = UnsafeBufferPointer(start: data, count: Int(pcm.frameLength) * Int(mixFormat.channelCount))
                if let level = microphoneMeter.measure(samples) {
                    Task { @MainActor [weak self] in self?.onMicrophoneLevel?(level) }
                }
                if systemAudioEnabled {
                    enqueueMic(samples)
                } else {
                    let audioPTS = clampedOutputPTS(outPTS, after: lastAudioOutputEndPTS)
                    if let duration = appendMicrophoneAudio(pcm, at: audioPTS) {
                        lastAudioOutputEndPTS = CMTimeAdd(audioPTS, duration)
                    }
                }
            }
        default:
            break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        log.error("Stream stopped with error: \(error.localizedDescription, privacy: .public)")
        reportInterruption(.interrupted(error.localizedDescription))
    }

    private nonisolated func reportInterruption(_ failure: RecordingError) {
        Task { @MainActor [weak self] in
            guard let self, self.interruption == nil else { return }
            self.interruption = failure
            self.onInterruption?(failure.localizedDescription)
        }
    }

    // MARK: Video

    private func appendVideo(_ sampleBuffer: CMSampleBuffer, at pts: CMTime) {
        // Skip idle / blank frames SCStream emits when the screen is static.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let raw = attachments.first?[.status] as? Int,
           let status = SCFrameStatus(rawValue: raw),
           status != .complete && status != .started {
            return
        }
        guard videoInput.isReadyForMoreMediaData,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let frame: CVPixelBuffer
        if let zoom = zoomState?.sample(pixelWidth: videoWidth, pixelHeight: videoHeight, at: CACurrentMediaTime()),
           let zoomed = renderZoomed(pixelBuffer, factor: zoom.factor, center: zoom.center) {
            frame = zoomed
        } else {
            frame = pixelBuffer
        }
        if pixelAdaptor.append(frame, withPresentationTime: pts) {
            lastVideo = (frame, pts + videoFrameDuration)
        }
    }

    /// Magnify the chosen source point into the center of a fresh pool buffer.
    /// Returns nil on any failure so the caller falls back to the raw frame.
    private func renderZoomed(_ source: CVPixelBuffer, factor: CGFloat, center: CGPoint) -> CVPixelBuffer? {
        guard let pool = pixelAdaptor.pixelBufferPool else { return nil }
        var output: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &output) == kCVReturnSuccess,
              let output else { return nil }

        let bounds = CGRect(x: 0, y: 0, width: videoWidth, height: videoHeight)
        let transform = CGAffineTransform(translationX: bounds.midX, y: bounds.midY)
            .scaledBy(x: factor, y: factor)
            .translatedBy(x: -center.x, y: -center.y)
        let image = CIImage(cvPixelBuffer: source)
            .transformed(by: transform)
            .clampedToExtent()
            .cropped(to: bounds)
        Self.ciContext.render(image, to: output, bounds: bounds, colorSpace: renderColorSpace)
        return output
    }

    // MARK: Audio mix (system audio is the master clock)

    private func appendMixedAudio(systemBuffer: CMSampleBuffer, at pts: CMTime) -> CMTime? {
        guard audioInput.isReadyForMoreMediaData,
              let pcm = normalize(systemBuffer, converter: &systemConverter) else { return nil }

        let frames = Int(pcm.frameLength)
        let floats = frames * Int(mixFormat.channelCount)
        let abl = UnsafeMutableAudioBufferListPointer(pcm.mutableAudioBufferList)
        guard let dst = abl[0].mData?.assumingMemoryBound(to: Float.self) else { return nil }

        if micEnabled, !micQueue.isEmpty {
            let take = min(floats, micQueue.count)
            micQueue.withUnsafeBufferPointer { mic in
                vDSP_vadd(dst, 1, mic.baseAddress!, 1, dst, 1, vDSP_Length(take))
            }
            micQueue.removeFirst(take)
            // Guard against clipping after summing two sources.
            var lo: Float = -1, hi: Float = 1
            vDSP_vclip(dst, 1, &lo, &hi, dst, 1, vDSP_Length(floats))
        }

        guard let out = makeAudioSampleBuffer(from: pcm, at: pts) else { return nil }
        return audioInput.append(out) ? audioDuration(frames: frames) : nil
    }

    private func enqueueMic(_ samples: UnsafeBufferPointer<Float>) {
        micQueue.append(contentsOf: samples)
        if micQueue.count > maxMicQueueFloats {
            micQueue.removeFirst(micQueue.count - maxMicQueueFloats)
        }
    }

    /// With system audio disabled, the microphone owns the audio timeline
    /// instead of waiting in the mixing queue for a system-audio buffer that
    /// will never arrive.
    private func appendMicrophoneAudio(_ pcm: AVAudioPCMBuffer, at pts: CMTime) -> CMTime? {
        guard audioInput.isReadyForMoreMediaData,
              let out = makeAudioSampleBuffer(from: pcm, at: pts) else { return nil }
        let duration = audioDuration(frames: Int(pcm.frameLength))
        return audioInput.append(out) ? duration : nil
    }

    // MARK: Audio helpers

    /// Convert an incoming audio CMSampleBuffer to the canonical mix format
    /// (48 kHz / stereo / interleaved float), reusing one converter per source
    /// so the resampler keeps continuity across buffers.
    private func normalize(_ sampleBuffer: CMSampleBuffer, converter: inout AVAudioConverter?) -> AVAudioPCMBuffer? {
        guard let source = makePCM(from: sampleBuffer) else { return nil }
        if converter == nil || converter?.inputFormat != source.format {
            converter = AVAudioConverter(from: source.format, to: mixFormat)
        }
        guard let converter else { return nil }

        let ratio = mixFormat.sampleRate / source.format.sampleRate
        let capacity = AVAudioFrameCount(Double(source.frameLength) * ratio) + 1024
        guard let out = AVAudioPCMBuffer(pcmFormat: mixFormat, frameCapacity: capacity) else { return nil }

        var supplied = false
        var convError: NSError?
        let status = converter.convert(to: out, error: &convError) { _, outStatus in
            if supplied {
                outStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return source
        }
        guard status != .error, out.frameLength > 0 else { return nil }
        return out
    }

    private func makePCM(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let fd = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd),
              let format = AVAudioFormat(streamDescription: asbd) else { return nil }
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sampleBuffer))
        guard frames > 0, let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        pcm.frameLength = frames
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer, at: 0, frameCount: Int32(frames), into: pcm.mutableAudioBufferList
        )
        return status == noErr ? pcm : nil
    }

    private func makeAudioSampleBuffer(from pcm: AVAudioPCMBuffer, at pts: CMTime) -> CMSampleBuffer? {
        let frames = CMItemCount(pcm.frameLength)
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(mixFormat.sampleRate)),
            presentationTimeStamp: pts,
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        var status = CMSampleBufferCreate(
            allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false,
            makeDataReadyCallback: nil, refcon: nil,
            formatDescription: pcm.format.formatDescription,
            sampleCount: frames, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sampleBuffer
        )
        guard status == noErr, let sampleBuffer else { return nil }
        status = CMSampleBufferSetDataBufferFromAudioBufferList(
            sampleBuffer, blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault, flags: 0,
            bufferList: pcm.mutableAudioBufferList
        )
        return status == noErr ? sampleBuffer : nil
    }

    private func clampedOutputPTS(_ pts: CMTime, after previousEnd: CMTime?) -> CMTime {
        guard let previousEnd, pts < previousEnd else { return pts }
        return previousEnd
    }

    private func audioDuration(frames: Int) -> CMTime {
        CMTime(value: CMTimeValue(frames), timescale: CMTimeScale(mixFormat.sampleRate))
    }
}

/// Accumulate ~80 ms of normalized stereo input before publishing a level.
/// Measure the microphone before adding any system audio.
nonisolated struct MicrophoneLevelAccumulator {
    private var sumSquares: Float = 0
    private var count = 0

    mutating func measure(_ samples: UnsafeBufferPointer<Float>) -> Float? {
        guard let data = samples.baseAddress, !samples.isEmpty else { return nil }
        var power: Float = 0
        vDSP_svesq(data, 1, &power, vDSP_Length(samples.count))
        sumSquares += power
        count += samples.count
        guard count >= 48_000 * 2 * 80 / 1000 else { return nil }
        let meanSquare = sumSquares / Float(count)
        sumSquares = 0
        count = 0
        // -60 dBFS (silence) to 0 dBFS (full scale).
        guard meanSquare.isFinite, meanSquare > 0 else { return 0 }
        return min(1, max(0, 1 + log10(meanSquare) / 6))
    }
}

extension SCStreamConfiguration {
    func setCursor(format: CaptureFormat, highlightClicks: Bool) {
        showsCursor = format != .cameraOnly
        // ScreenCaptureKit draws click circles independently of cursor visibility.
        showMouseClicks = showsCursor && highlightClicks
    }
}

extension RecordingOptions {
    func validateCaptureSource() throws {
        if window != nil && (format != .screenOnly || captureRegion != nil) {
            throw RecordingError.invalidWindowMode
        }
    }
}

enum RecordingGeometry {
    /// The source rectangle stays in display-local points. Size the output
    /// separately, keeping H.264 frames even and within a 4K encoding budget
    /// for Retina, rotated, and ultrawide displays.
    static func outputSize(
        displaySize: CGSize, scale: CGFloat, region: CGRect?, quality: RecordingQuality = .automatic
    ) throws -> (width: Int, height: Int) {
        let bounds = CGRect(origin: .zero, size: displaySize)
        guard displaySize.width > 0, displaySize.height > 0,
              displaySize.width.isFinite, displaySize.height.isFinite,
              scale.isFinite, scale > 0 else { throw RecordingError.noDisplay }
        let source = region ?? bounds
        guard source.size.width > 0, source.size.height > 0, bounds.contains(source) else {
            throw RecordingError.invalidRegion
        }
        let longEdge = max(source.width, source.height)
        let shortEdge = min(source.width, source.height)
        let factor = min(scale, quality.limit.long / longEdge, quality.limit.short / shortEdge)
        func evenPixels(_ points: CGFloat) -> Int {
            max(2, Int((points * factor / 2).rounded()) * 2)
        }
        return (evenPixels(source.width), evenPixels(source.height))
    }
}

enum RecordingError: LocalizedError {
    case noDisplay
    case screenAccessRequired
    case windowUnavailable
    case invalidWindowMode
    case invalidRegion
    case cannotExcludeControls
    case cameraWindowUnavailable
    case interrupted(String)
    case notRecording
    case writerFailed(String)

    var errorDescription: String? {
        switch self {
        case .noDisplay: return "The selected display is unavailable. Choose a connected display."
        case .screenAccessRequired: return "Allow Screen Recording in System Settings to list windows."
        case .windowUnavailable: return "The selected window is hidden or closed. Show it again or choose a different window."
        case .invalidWindowMode: return "Choose Screen only and clear the selected area to record a window."
        case .invalidRegion: return "The recording area no longer fits the display. Select an area again."
        case .cannotExcludeControls: return "Couldn’t hide the controls from the recording. Try again."
        case .cameraWindowUnavailable: return "Couldn’t capture the camera preview. Try again."
        case .interrupted(let detail): return "Recording stopped unexpectedly. \(detail)"
        case .notRecording: return "Not currently recording."
        case .writerFailed(let detail): return "Recording writer failed: \(detail)"
        }
    }
}
