import Testing
@testable import TranscribeerApp

/// The idle timer of `TranscriptionService` never unloads the model while a
/// local transcription runs: a cloud job that ends can arm it at that time.
@MainActor
struct IdleUnloadTests {
    @Test("While a local transcription runs, the timer starts again and does not unload")
    func localRunKeepsModel() async {
        let service = TranscriptionService()
        service.modelState = .loaded
        service.loadedModelName = "test-model"
        service.localTranscriptions = 1

        await service.idleTimerFired(minutes: 5)

        #expect(service.modelState == .loaded)
        #expect(service.loadedModelName == "test-model")
        #expect(service.idleUnloadTimer != nil, "the countdown starts again")
        service.disarmIdleTimer()
    }

    @Test("With no local transcription, the timer unloads the model")
    func idleUnloads() async {
        let service = TranscriptionService()
        service.modelState = .loaded
        service.loadedModelName = "test-model"

        await service.idleTimerFired(minutes: 5)

        #expect(service.modelState == .unloaded)
        #expect(service.loadedModelName == nil)
        #expect(service.idleUnloadTimer == nil)
    }
}
