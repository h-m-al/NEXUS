import Accelerate
import AVFAudio
import Foundation
import Observation

// The tap receives real hardware samples. Keep a single scalar; never retain buffers,
// write a recording, connect an output node, or transmit audio.
nonisolated final class RoomPeak: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Float = 0

    func clear() {
        lock.lock()
        current = 0
        lock.unlock()
    }

    func level() -> Double {
        lock.lock()
        defer { lock.unlock() }
        return Double(current)
    }

    func tap() -> AVAudioNodeTapBlock {
        { [weak self] buffer, _ in
            guard let self, let first = buffer.floatChannelData?.pointee, buffer.frameLength > 0 else { return }
            var rms: Float = 0
            vDSP_rmsqv(first, 1, &rms, vDSP_Length(buffer.frameLength))
            // A UI read must never stall the audio render thread.
            if self.lock.try() {
                self.current = max(0, min(1, (20 * log10(max(rms, 0.001)) + 60) / 60))
                self.lock.unlock()
            }
        }
    }
}

@MainActor
@Observable
final class RoomInputMonitor {
    private static var hardwareOwner: UUID?
    private let id = UUID()
    private var engine: AVAudioEngine?
    let peak = RoomPeak()
    private var attempt: UUID?
    private var installedTap = false
    private var previous: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?
    private(set) var running = false
    private(set) var requesting = false
    private(set) var message: String?

    func start() async {
        guard !Task.isCancelled, !running, !requesting else { return }
        let token = UUID()
        attempt = token
        requesting = true
        message = nil
        let allowed = await AVAudioApplication.requestRecordPermission()
        guard attempt == token else { return }
        attempt = nil
        requesting = false
        guard !Task.isCancelled else { return }
        guard allowed else {
            message = "Microphone access is off. You can stay in this room. Allow microphone access in iOS Settings to test input."
            return
        }
        guard Self.hardwareOwner == nil else {
            message = "Another NEXUS window is checking the microphone."
            return
        }
        Self.hardwareOwner = id
        let audio = AVAudioSession.sharedInstance()
        previous = (audio.category, audio.mode, audio.categoryOptions)
        do {
            try audio.setCategory(.record, mode: .measurement)
            try audio.setActive(true)
            let engine = AVAudioEngine()
            self.engine = engine
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.channelCount > 0, format.sampleRate > 0 else {
                throw CocoaError(.featureUnsupported)
            }
            input.installTap(onBus: 0, bufferSize: 1024, format: format, block: peak.tap())
            installedTap = true
            engine.prepare()
            try engine.start()
            running = true
        } catch {
            stop()
            message = "This microphone could not start. Check the input route, then try again."
        }
    }

    func clearFeedback() { message = nil }

    func mediaServicesDidReset() {
        // The media server invalidated its audio objects. A subsequent check creates a fresh engine.
        engine = nil
        installedTap = false
        previous = nil
        if Self.hardwareOwner == id { Self.hardwareOwner = nil }
        stop()
    }

    func stop() {
        attempt = nil
        requesting = false
        if installedTap {
            engine?.inputNode.removeTap(onBus: 0)
            installedTap = false
        }
        if let engine, engine.isRunning { engine.stop() }
        engine = nil
        running = false
        peak.clear()
        if Self.hardwareOwner == id {
            let session = AVAudioSession.sharedInstance()
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            if let previous { try? session.setCategory(previous.0, mode: previous.1, options: previous.2) }
            previous = nil
            Self.hardwareOwner = nil
        }
    }
}
