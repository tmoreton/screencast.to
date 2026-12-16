import AVFoundation
import Foundation
import Observation

/// Both sources normalize -60...0 dBFS to 0...1. Count time without buffers
/// as silence too, so an unplugged or stalled microphone is visible.
struct MicrophoneSignal {
    private(set) var level: Double = 0
    private(set) var silent = false
    private var lastSample: TimeInterval
    private var lastSound: TimeInterval

    init(now: TimeInterval) {
        lastSample = now
        lastSound = now
    }

    mutating func update(_ value: Double? = nil, now: TimeInterval) {
        if let value {
            lastSample = now
            level = value.isFinite ? min(1, max(0, value)) : 0
            if level > 0.2 { lastSound = now } // -48 dBFS
        } else if now - lastSample > 0.35 {
            level = 0
        }
        silent = now - lastSound >= 8
    }
}

@MainActor
@Observable
final class MicrophoneMeter {
    private(set) var signal: MicrophoneSignal?
    private(set) var testing = false
    var onUpdate: ((Double?, Bool) -> Void)?
    private var task: Task<Void, Never>?
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func receive(_ level: Double? = nil) {
        guard signal != nil else { return }
        signal?.update(level, now: now)
        onUpdate?(signal?.level, signal?.silent == true)
    }

    func start() {
        stop()
        signal = MicrophoneSignal(now: now)
        receive()
        task = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                self?.receive()
            }
        }
    }

    /// Only open the input on an explicit test. No audio is stored or played.
    func test(_ selection: MicrophoneSelection, onFailure: @escaping () -> Void) {
        guard selection.isOn else { return }
        stop()
        testing = true
        task = Task { [weak self] in
            let allowed = await AVCaptureDevice.requestAccess(for: .audio)
            guard !Task.isCancelled, let self else { return }
            let probe = MicrophoneProbe()
            defer { probe.stop() }
            guard allowed, await probe.start(deviceID: selection.deviceID) else {
                if !Task.isCancelled { self.stop(); onFailure() }
                return
            }
            guard !Task.isCancelled else { return }
            self.signal = MicrophoneSignal(now: self.now)
            for _ in 0..<120 {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                let level = await probe.read()
                guard !Task.isCancelled else { return }
                self.receive(level)
            }
            self.stop()
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        signal = nil
        testing = false
        onUpdate?(nil, false)
    }
}

/// Serialize blocking AVFoundation work off the main thread. The session and
/// channel are accessed only from this queue, including during cancellation.
private nonisolated final class MicrophoneProbe: @unchecked Sendable {
    private let queue = DispatchQueue(label: "screencast.microphone-test")
    private let session = AVCaptureSession()
    private let output = AVCaptureAudioDataOutput()

    func start(deviceID: String?) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                let device = deviceID.map { AVCaptureDevice(uniqueID: $0) } ?? AVCaptureDevice.default(for: .audio)
                guard let device, let input = try? AVCaptureDeviceInput(device: device),
                      session.canAddInput(input) else { continuation.resume(returning: false); return }
                session.addInput(input)
                guard session.canAddOutput(output) else { continuation.resume(returning: false); return }
                session.addOutput(output)
                session.startRunning()
                continuation.resume(returning: session.isRunning && output.connection(with: .audio) != nil)
            }
        }
    }

    func read() async -> Double {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                let power = output.connection(with: .audio)?.audioChannels.map(\.averagePowerLevel).max() ?? -60
                continuation.resume(returning: (Double(power) + 60) / 60)
            }
        }
    }

    func stop() {
        queue.async { [self] in session.stopRunning() }
    }
}
