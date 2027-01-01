import AVFoundation
import CaptureObjC
import Testing
@testable import CaptureCore

struct MicTapInstallTests {
    private static func format(_ sampleRate: Double, channels: AVAudioChannelCount = 1) throws -> AVAudioFormat {
        try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: channels,
            interleaved: false
        ))
    }

    private struct Refused: Error {}

    @Test("An exception from installTap comes back as an error, not a crash")
    func exceptionBecomesError() throws {
        let engine = AVAudioEngine()
        let mixer = AVAudioMixerNode()
        engine.attach(mixer)
        let noop: AVAudioNodeTapBlock = { _, _ in }

        let first = installTapCatchingException(on: mixer, bus: 0, bufferSize: 4096, format: nil, block: noop)
        #expect(first == nil)
        // A second tap on one bus makes AVFoundation raise an NSException.
        let second = installTapCatchingException(on: mixer, bus: 0, bufferSize: 4096, format: nil, block: noop)
        let error = try #require(second as NSError?)
        #expect(error.domain == CCTapErrorDomain)
        #expect(!error.localizedDescription.isEmpty)
        mixer.removeTap(onBus: 0)
    }

    @Test("Success on the first try keeps the read format")
    func firstTrySucceeds() throws {
        let format = try Self.format(48_000)
        var attempts: [Double] = []
        let result = MicCapture.installTapWithRetry(
            format: format,
            currentFormat: { format },
            install: { attempts.append($0.sampleRate); return nil }
        )
        #expect(result == .success(format))
        #expect(attempts == [48_000])
    }

    @Test("A changed, usable format is retried once")
    func retriesWithNewFormat() throws {
        let old = try Self.format(48_000)
        let new = try Self.format(24_000)
        var attempts: [Double] = []
        let result = MicCapture.installTapWithRetry(
            format: old,
            currentFormat: { new },
            install: { format in
                attempts.append(format.sampleRate)
                return format == old ? Refused() : nil
            }
        )
        #expect(result == .success(new))
        #expect(attempts == [48_000, 24_000])
    }

    @Test("An unchanged format is not retried")
    func sameFormatFails() throws {
        let format = try Self.format(48_000)
        var attempts = 0
        let result = MicCapture.installTapWithRetry(
            format: format,
            currentFormat: { format },
            install: { _ in attempts += 1; return Refused() }
        )
        guard case .failure(let failure) = result else {
            Issue.record("expected failure")
            return
        }
        #expect(failure.message.hasPrefix("Mic failed"))
        #expect(attempts == 1)
    }

    @Test("A second refusal fails without a third try")
    func retryRefusedFails() throws {
        let old = try Self.format(48_000)
        let new = try Self.format(16_000)
        var attempts = 0
        let result = MicCapture.installTapWithRetry(
            format: old,
            currentFormat: { new },
            install: { _ in attempts += 1; return Refused() }
        )
        guard case .failure = result else {
            Issue.record("expected failure")
            return
        }
        #expect(attempts == 2)
    }
}
