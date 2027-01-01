import AVFoundation
import Foundation
import os

private let logger = Logger(subsystem: "com.transcribeer", category: "DualAudioRecorder")

/// Coordinates mic + system audio capture into two CAF sidecars.
///
/// Call `start()` to begin both streams, then `stop()` to finalize files and
/// receive timing metadata.  The mixed `audio.m4a` is produced separately by
/// `AudioMixer`.
public final class DualAudioRecorder: @unchecked Sendable {
    private let sessionDir: URL
    private let micCapture = MicCapture()
    private let sysCapture = SystemAudioCapture()

    private let stateLock: OSAllocatedUnfairLock<State>

    private struct State {
        var mic: SourceTrackWriter
        var sys: SourceTrackWriter
        /// Set once the early `timing.json` (see `takeEarlyTiming`) was handed out.
        var earlyTimingTaken = false
    }

    private var micTask: Task<Void, Never>?
    private var sysTask: Task<Void, Never>?

    /// Resolved device IDs from UIDs (nil = system default).
    public var inputDeviceID: AudioDeviceID?
    public var outputDeviceID: AudioDeviceID?
    public var echoCancellation: Bool = false

    /// Signal activity of each stream, for the live silent-audio warning.
    public let micActivity: SignalActivityMonitor
    public let sysActivity: SignalActivityMonitor
    /// Failed file writes of both streams, for the stop on a lost drive.
    public let writeHealth: WriteHealthMonitor

    public init(
        sessionDir: URL,
        micActivity: SignalActivityMonitor = SignalActivityMonitor(),
        sysActivity: SignalActivityMonitor = SignalActivityMonitor(),
        writeHealth: WriteHealthMonitor = WriteHealthMonitor()
    ) {
        self.sessionDir = sessionDir
        self.micActivity = micActivity
        self.sysActivity = sysActivity
        self.writeHealth = writeHealth
        stateLock = OSAllocatedUnfairLock(uncheckedState: State(
            mic: SourceTrackWriter(
                url: sessionDir.appendingPathComponent("audio.mic.caf"),
                health: writeHealth,
                source: WriteHealthMonitor.micSource
            ),
            sys: SourceTrackWriter(
                url: sessionDir.appendingPathComponent("audio.sys.caf"),
                health: writeHealth,
                source: WriteHealthMonitor.systemSource
            )
        ))
    }

    // MARK: - Public API

    /// Thrown by `start()` when the microphone tap cannot be installed.
    public struct MicCaptureError: LocalizedError {
        public let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    /// Start both capture streams and begin writing to CAF sidecars.
    ///
    /// Throws `MicCaptureError` when the microphone tap fails immediately
    /// (e.g. format mismatch due to a VPIO/Bluetooth SCO context).  The error
    /// message is user-facing and safe to display directly in an alert.
    public func start() async throws {
        let sysStreams = try await sysCapture.bufferStream(outputDeviceID: outputDeviceID)
        let micStream = micCapture.bufferStream(
            deviceID: inputDeviceID,
            echoCancellation: echoCancellation
        )

        // `bufferStream` sets `captureError` synchronously and finishes the
        // stream before returning when the tap format is invalid.  Yield once
        // so the AsyncStream machinery can flush the finish signal, then check.
        await Task.yield()
        if let err = micCapture.captureError {
            logger.error("Mic tap failed at start: \(err, privacy: .public)")
            throw MicCaptureError(err)
        }

        micActivity.arm()
        sysActivity.arm()

        micTask = Task { [self] in
            for await captured in micStream {
                micActivity.observe(captured.buffer, generation: captured.generation)
                writeMic(captured.buffer, generation: captured.generation)
            }
        }

        sysTask = Task { [self] in
            for await captured in sysStreams.systemAudio {
                sysActivity.observe(captured.buffer, generation: captured.generation)
                writeSys(captured.buffer, generation: captured.generation)
            }
        }
    }

    /// Stop captures, close files, and return timing metadata.
    public func stop() async -> TimingMetadata {
        micActivity.disarm()
        sysActivity.disarm()
        writeHealth.disarm()
        micCapture.finishStream()
        sysCapture.finishStream()

        await micTask?.value
        await sysTask?.value

        micCapture.stop()
        await sysCapture.stop()

        return stateLock.withLock { state in
            state.mic.close()
            state.sys.close()

            var meta = TimingMetadata()
            meta.micStartEpoch = state.mic.anchor?.timeIntervalSince1970
            meta.sysStartEpoch = state.sys.anchor?.timeIntervalSince1970
            meta.sysDeclaredSampleRate = state.sys.fileSampleRate
            meta.sysEffectiveSampleRate = Self.effectiveSampleRate(of: state.sys)
            return meta
        }
    }

    // MARK: - Internal (exposed for testing)

    /// Append a mic PCM buffer. Public under the `Testing` SPI so
    /// integration tests in the gui package can drive the pipeline without
    /// needing Core Audio hardware; normal capture uses the async stream
    /// path started by `start()`.
    @_spi(Testing)
    public func writeMic(_ buffer: AVAudioPCMBuffer, at date: Date = Date(), generation: Int = 0) {
        let early = stateLock.withLock { state in
            state.mic.write(buffer, at: date, generation: generation)
            return Self.takeEarlyTiming(&state)
        }
        if let early { writeEarlyTiming(early) }
    }

    /// Append a sys PCM buffer. See `writeMic` for the SPI rationale.
    @_spi(Testing)
    public func writeSys(_ buffer: AVAudioPCMBuffer, at date: Date = Date(), generation: Int = 0) {
        let early = stateLock.withLock { state in
            state.sys.write(buffer, at: date, generation: generation)
            return Self.takeEarlyTiming(&state)
        }
        if let early { writeEarlyTiming(early) }
    }

    // MARK: - Early timing

    /// The timing known as soon as both sources have their first buffer:
    /// both start anchors and the declared sys rate. The effective rate
    /// needs the end of the recording, so it stays 0 here. Returned once.
    private static func takeEarlyTiming(_ state: inout State) -> TimingMetadata? {
        guard !state.earlyTimingTaken,
              let micAnchor = state.mic.anchor,
              let sysAnchor = state.sys.anchor
        else { return nil }
        state.earlyTimingTaken = true
        return TimingMetadata(
            micStartEpoch: micAnchor.timeIntervalSince1970,
            sysStartEpoch: sysAnchor.timeIntervalSince1970,
            sysDeclaredSampleRate: state.sys.fileSampleRate
        )
    }

    /// Write `timing.json` early, so a crash before `stop()` still leaves the
    /// start offset and declared rate for recovery. The caller of `stop()`
    /// overwrites it with the full values. Called outside the state lock.
    private func writeEarlyTiming(_ timing: TimingMetadata) {
        do {
            try timing.write(to: sessionDir.appendingPathComponent("timing.json"))
        } catch {
            logger.error("early timing write failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The rate the device actually delivered, measured over captured audio
    /// only: rebuild gaps and their (capped) padding are excluded, so a long
    /// outage can't skew the drift correction for the whole track. Returns 0
    /// (trust the declared rate) when under a second was captured.
    static func effectiveSampleRate(of track: SourceTrackWriter) -> Double {
        guard let endDate = track.lastWriteDate, let anchor = track.anchor else { return 0 }
        let capturedSeconds = endDate.timeIntervalSince(anchor) - track.gapSeconds
        let capturedFrames = track.framesWritten - track.paddedFrames
        guard capturedSeconds >= 1, capturedFrames > 0 else { return 0 }
        return Double(capturedFrames) / capturedSeconds
    }
}
