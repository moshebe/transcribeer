import AVFoundation
import CaptureCore
import Foundation
import os

private let logger = Logger(subsystem: "com.transcribeer", category: "CaptureService")

/// Thin façade over `DualAudioRecorder` + `AudioMixer` for the GUI pipeline.
enum CaptureService {
    enum Result {
        case recorded
        case noAudio
        /// The app is quitting: the capture files are closed, but not mixed.
        /// `RecordingRecovery` mixes them at the next launch.
        case interrupted
        case permissionDenied(String)
        case error(String)
    }

    private static let lock = NSLock()
    private static var stopContinuation: CheckedContinuation<Void, Never>?
    /// Set by `stop()` so an early click doesn't get lost between
    /// `recorder.start()` returning and the wait-for-stop task actually
    /// installing the continuation. Reset at the start of every `record()`.
    private static var stopRequested = false
    /// Set by `stopForTermination`. `record()` then closes the files and
    /// skips the mix, which can take minutes for a long recording.
    private static var terminating = false
    /// Resumed once the capture files are closed, for `stopForTermination`.
    private static var filesClosed: OneShotSignal?
    /// What `record()` is doing now, for `stopForTermination`.
    private static var phase: Phase = .idle

    private enum Phase {
        case idle
        case recording
        /// The files are closed and the mix runs. `stoppedAt` is the end of
        /// the capture.
        case mixing(stoppedAt: Date)
    }

    /// What `stopForTermination` found and did.
    enum TerminationStop: Equatable {
        /// No `record()` was running.
        case notRecording
        /// The recording stopped and its files are closed, without a mix.
        case filesClosed
        /// The files were already closed and the mix runs. A quit kills it,
        /// which leaves no `audio.m4a`; launch recovery mixes again.
        case mixing(stoppedAt: Date)
        /// The files did not close within the timeout.
        case timedOut
    }

    // MARK: - Private helpers

    private static func resolveMicDevice(uid: String) -> AudioDeviceID? {
        resolveDevice(uid: uid, kind: .input, lookup: MicCapture.inputDeviceID(forUID:))
    }

    private static func resolveOutputDevice(uid: String) -> AudioDeviceID? {
        resolveDevice(uid: uid, kind: .output, lookup: SystemAudioCapture.outputDeviceID(forUID:))
    }

    private static func resolveDevice(
        uid: String,
        kind: DeviceKind,
        lookup: (String) -> AudioDeviceID?
    ) -> AudioDeviceID? {
        guard !uid.isEmpty else { return nil }
        if let id = lookup(uid) { return id }
        logger.warning("\(kind.rawValue, privacy: .public) device '\(uid, privacy: .public)' not found")
        NotificationManager.notifyError(missingDeviceMessage(kind))
        return nil
    }

    enum DeviceKind: String {
        case input
        case output
    }

    /// User text for a selected device that is not connected. Config keeps
    /// only the device UID, which means nothing to a person, so the text
    /// names the role and says where to change it. The log keeps the UID.
    static func missingDeviceMessage(_ kind: DeviceKind) -> String {
        let device = kind == .input ? "microphone" : "output device"
        return "The selected \(device) is not connected. Recording uses the system default. "
            + "To change it, open Settings → Audio."
    }

    private static let micDeniedMessage =
        "Microphone access denied. Enable Microphone in System Settings > Privacy & Security."

    private static func preflightMic() async -> Result? {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            return granted ? nil : .permissionDenied(micDeniedMessage)
        case .denied, .restricted:
            return .permissionDenied(micDeniedMessage)
        case .authorized:
            return nil
        @unknown default:
            return nil
        }
    }

    /// Record to `sessionDir` (creates `audio.mic.caf`, `audio.sys.caf`,
    /// `timing.json`, and mixed `audio.m4a`).
    static func record(
        to sessionDir: URL,
        duration: Double?,
        audio: AppConfig.AudioSettings,
        micActivity: SignalActivityMonitor = SignalActivityMonitor(),
        sysActivity: SignalActivityMonitor = SignalActivityMonitor(),
        writeHealth: WriteHealthMonitor = WriteHealthMonitor()
    ) async -> Result {
        if let result = await preflightMic() { return result }

        prepareForRecording()

        let recorder = DualAudioRecorder(
            sessionDir: sessionDir,
            micActivity: micActivity,
            sysActivity: sysActivity,
            writeHealth: writeHealth
        )
        recorder.inputDeviceID = resolveMicDevice(uid: audio.inputDeviceUID)
        recorder.outputDeviceID = resolveOutputDevice(uid: audio.outputDeviceUID)
        recorder.echoCancellation = audio.aec

        do {
            try await recorder.start()
        } catch let error as SystemAudioCapture.CaptureError {
            lock.withLock { phase = .idle }
            return .permissionDenied(error.localizedDescription)
        } catch {
            lock.withLock { phase = .idle }
            return .error(error.localizedDescription)
        }
        return await captureUntilStopped(recorder: recorder, sessionDir: sessionDir, duration: duration)
    }

    /// Reset the stop state for a new recording. Call before the recorder
    /// starts, so an early `stop()` is not lost.
    static func prepareForRecording() {
        lock.withLock {
            stopRequested = false
            stopContinuation = nil
            terminating = false
            filesClosed = nil
            phase = .recording
        }
    }

    /// Wait for `stop()` (or `duration`), then `finish`. `recorder` must be
    /// started, or fed buffers by a test. `mix` replaces `AudioMixer.mix`
    /// in tests.
    static func captureUntilStopped(
        recorder: DualAudioRecorder,
        sessionDir: URL,
        duration: Double?,
        mix: RecordingRecovery.MixFunction? = nil
    ) async -> Result {
        let stopTask = Task {
            if let duration {
                // Poll the stop flag so a user click can end a fixed-duration
                // recording early. 100 ms granularity keeps the overhead low
                // and the latency imperceptible.
                let pollNanos: UInt64 = 100_000_000
                let totalNanos = UInt64(duration * 1_000_000_000)
                var elapsed: UInt64 = 0
                while elapsed < totalNanos {
                    if lock.withLock({ stopRequested }) { return }
                    try? await Task.sleep(nanoseconds: pollNanos)
                    elapsed += pollNanos
                }
            } else {
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    // Resume immediately if stop() was already called before
                    // we got here; otherwise install the continuation.
                    let alreadyStopped = lock.withLock { () -> Bool in
                        if stopRequested { return true }
                        stopContinuation = cont
                        return false
                    }
                    if alreadyStopped { cont.resume() }
                }
            }
        }

        await stopTask.value
        return await finish(recorder: recorder, sessionDir: sessionDir, mix: mix)
    }

    /// Stop `recorder`, write `timing.json`, and mix `audio.m4a`, unless the
    /// app is terminating: then return `.interrupted` with the files closed.
    static func finish(
        recorder: DualAudioRecorder,
        sessionDir: URL,
        mix: RecordingRecovery.MixFunction? = nil
    ) async -> Result {
        defer { lock.withLock { phase = .idle } }
        let timing = await recorder.stop()
        let timingResult: Result?
        do {
            try timing.write(to: sessionDir.appendingPathComponent("timing.json"))
            timingResult = nil
        } catch {
            timingResult = .error("Failed to write timing: \(error.localizedDescription)")
        }

        // Checked and set under one lock: `stopForTermination` sees either
        // a recording it can stop without a mix, or a mix that runs.
        let (isTerminating, signal) = lock.withLock { () -> (Bool, OneShotSignal?) in
            if !terminating { phase = .mixing(stoppedAt: Date()) }
            return (terminating, filesClosed)
        }
        signal?.fire()
        if isTerminating {
            logger.info("terminating: capture files closed, mix left for launch recovery")
            return .interrupted
        }
        if let timingResult { return timingResult }
        return mixRecording(sessionDir: sessionDir, timing: timing, mix: mix)
    }

    /// Mix the sidecars to a temporary name, check the length, and rename to
    /// `audio.m4a`. A quit or crash during a long mix leaves no half
    /// `audio.m4a`, so launch recovery finishes the session. `mix` replaces
    /// `AudioMixer.mix` in tests.
    static func mixRecording(
        sessionDir: URL,
        timing: TimingMetadata,
        mix: RecordingRecovery.MixFunction? = nil
    ) -> Result {
        do {
            try RecordingRecovery.mixSidecars(in: sessionDir, timing: timing, mix: mix)
        } catch RecordingRecovery.RecoveryError.noAudio {
            return .noAudio
        } catch {
            return .error("Mix failed: \(error.localizedDescription)")
        }
        return .recorded
    }

    /// Human-readable snapshot of the devices the pipeline will use, for the
    /// session run log. Always includes the current system defaults so a later
    /// reader can tell whether "system default" in config meant what they expect.
    static func describeDevices(audio: AppConfig.AudioSettings) -> [String] {
        let inputs = AudioDevices.availableInputDevices()
        let outputs = AudioDevices.availableOutputDevices()
        return [
            "audio.input=\(selected(uid: audio.inputDeviceUID, in: inputs))"
                + " default=\(name(of: AudioDevices.defaultInputDeviceID(), in: inputs))",
            "audio.output=\(selected(uid: audio.outputDeviceUID, in: outputs))"
                + " default=\(name(of: AudioDevices.defaultOutputDeviceID(), in: outputs))",
            "audio.aec=\(audio.aec)",
        ]
    }

    private typealias DeviceInfo = (id: AudioDeviceID, name: String, uid: String)

    private static func selected(uid: String, in devices: [DeviceInfo]) -> String {
        guard !uid.isEmpty else { return "<system default>" }
        if let match = devices.first(where: { $0.uid == uid }) {
            return "\(match.name) [uid=\(uid)]"
        }
        return "<not found, falling back to system default> [uid=\(uid)]"
    }

    private static func name(of deviceID: AudioDeviceID?, in devices: [DeviceInfo]) -> String {
        guard let deviceID else { return "unknown" }
        return devices.first(where: { $0.id == deviceID })?.name ?? "unknown"
    }

    // MARK: - Termination

    /// Stop the active recording for an app quit: close the capture files and
    /// skip the mix. Returns at once when no recording runs or its mix
    /// already runs (the mix can take minutes; a killed mix leaves no
    /// `audio.m4a`, so launch recovery mixes again). Otherwise waits up to
    /// `timeout` for the files to close. A second call while the first waits
    /// gets its own wait on the same stop.
    static func stopForTermination(timeout: Duration = .seconds(3)) async -> TerminationStop {
        let (signal, current) = lock.withLock { () -> (OneShotSignal, Phase) in
            terminating = true
            let signal = filesClosed ?? OneShotSignal()
            filesClosed = signal
            return (signal, phase)
        }
        switch current {
        case .idle:
            return .notRecording
        case let .mixing(stoppedAt):
            logger.info("terminating during the mix: launch recovery mixes again")
            return .mixing(stoppedAt: stoppedAt)
        case .recording:
            stop()
            return await signal.wait(timeout: timeout) ? .filesClosed : .timedOut
        }
    }

    /// Mark the app as terminating without stopping, so a test can drive
    /// `finish` directly. Pass `false` to reset.
    static func setTerminatingForTesting(_ value: Bool) {
        lock.withLock {
            terminating = value
            if !value { filesClosed = nil }
        }
    }

    /// Signal the active recording to stop.
    static func stop() {
        lock.withLock {
            stopRequested = true
            stopContinuation?.resume()
            stopContinuation = nil
        }
    }
}

// MARK: - OneShotSignal

/// One-time signal (for example: the capture files are closed). `wait`
/// returns `true` when `fire` was called (before or during the wait),
/// `false` on timeout.
final class OneShotSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    private var nextID = 0
    private var waiters: [Int: CheckedContinuation<Bool, Never>] = [:]

    func fire() {
        let pending = lock.withLock { () -> [CheckedContinuation<Bool, Never>] in
            fired = true
            defer { waiters = [:] }
            return Array(waiters.values)
        }
        pending.forEach { $0.resume(returning: true) }
    }

    func wait(timeout: Duration) async -> Bool {
        await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            let id = lock.withLock { () -> Int? in
                if fired { return nil }
                nextID += 1
                waiters[nextID] = cont
                return nextID
            }
            guard let id else {
                cont.resume(returning: true)
                return
            }
            Task {
                try? await Task.sleep(for: timeout)
                let expired = self.lock.withLock { self.waiters.removeValue(forKey: id) }
                expired?.resume(returning: false)
            }
        }
    }
}
