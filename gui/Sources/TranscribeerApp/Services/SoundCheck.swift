import CaptureCore
import CoreAudio
import Foundation
import os

private let logger = Logger(subsystem: "com.transcribeer", category: "sound-check")

/// Live levels of the microphone and the meeting audio, for a sound test.
/// Nothing is written to disk. Tests and pictures use a fake.
@MainActor
protocol SoundLevelSource: AnyObject {
    /// 0…1.
    var micLevel: Float { get }
    /// 0…1.
    var meetingLevel: Float { get }
    var isRunning: Bool { get }
    /// `true` once the source was loud enough to count as working.
    var micHeard: Bool { get }
    var meetingHeard: Bool { get }
    /// Why a source gives no level, for the user.
    var micProblem: String? { get }
    var meetingProblem: String? { get }

    func start(audio: AppConfig.AudioSettings) async
    func stop() async
}

/// A level above this counts as "heard": speech or a video, not room noise.
enum SoundLevelThreshold {
    static let heard: Float = 0.08
}

/// Runs `MicCapture` and `SystemAudioCapture` without a recorder and reads
/// their levels 15 times a second.
@Observable @MainActor
final class SoundCheck: SoundLevelSource {
    private(set) var micLevel: Float = 0
    private(set) var meetingLevel: Float = 0
    private(set) var isRunning = false
    private(set) var micHeard = false
    private(set) var meetingHeard = false
    private(set) var micProblem: String?
    private(set) var meetingProblem: String?

    @ObservationIgnored private let permissions: any OnboardingPermissionSource
    @ObservationIgnored private var mic: MicCapture?
    @ObservationIgnored private var system: SystemAudioCapture?
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []

    init(permissions: any OnboardingPermissionSource) {
        self.permissions = permissions
    }

    func start(audio: AppConfig.AudioSettings) async {
        guard !isRunning else { return }
        isRunning = true
        micProblem = nil
        meetingProblem = nil
        startMic(audio: audio)
        await startSystemAudio(audio: audio)
        tasks.append(Task { [weak self] in
            while !Task.isCancelled {
                self?.readLevels()
                try? await Task.sleep(for: .milliseconds(66))
            }
        })
    }

    func stop() async {
        tasks.forEach { $0.cancel() }
        tasks = []
        mic?.finishStream()
        mic?.stop()
        mic = nil
        if let system {
            system.finishStream()
            await system.stop()
        }
        system = nil
        micLevel = 0
        meetingLevel = 0
        isRunning = false
    }

    // MARK: - Private

    private func startMic(audio: AppConfig.AudioSettings) {
        guard permissions.status(for: .microphone) != .denied else {
            micProblem = "The microphone is not allowed. Go back one step to turn it on."
            return
        }
        let capture = MicCapture()
        let device = audio.inputDeviceUID.isEmpty ? nil : MicCapture.inputDeviceID(forUID: audio.inputDeviceUID)
        let stream = capture.bufferStream(deviceID: device)
        if let error = capture.captureError {
            logger.error("mic test failed: \(error, privacy: .private)")
            micProblem = "The microphone did not start. Check it in Settings > Audio."
            return
        }
        mic = capture
        tasks.append(Task.detached { for await _ in stream {} })
    }

    private func startSystemAudio(audio: AppConfig.AudioSettings) async {
        guard permissions.status(for: .systemAudio) != .denied else {
            meetingProblem = "Meeting audio is not allowed. Go back one step to turn it on."
            return
        }
        let capture = SystemAudioCapture()
        let device = audio.outputDeviceUID.isEmpty
            ? nil
            : SystemAudioCapture.outputDeviceID(forUID: audio.outputDeviceUID)
        do {
            let streams = try await capture.bufferStream(outputDeviceID: device)
            system = capture
            let buffers = streams.systemAudio
            tasks.append(Task.detached { for await _ in buffers {} })
        } catch {
            logger.error("system audio test failed: \(error.localizedDescription, privacy: .private)")
            meetingProblem = "Meeting audio did not start. Check that it is allowed in the step before."
        }
    }

    private func readLevels() {
        if let mic {
            micLevel = mic.audioLevel
            micHeard = micHeard || micLevel >= SoundLevelThreshold.heard
        }
        if let system {
            meetingLevel = system.audioLevel
            meetingHeard = meetingHeard || meetingLevel >= SoundLevelThreshold.heard
        }
    }
}
