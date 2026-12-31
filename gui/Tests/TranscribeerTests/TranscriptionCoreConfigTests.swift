import Testing
@testable import TranscribeerApp

@MainActor
struct TranscriptionCoreConfigTests {
    @Test(arguments: [true, false])
    func copiesDiarizeMicMultiuser(enabled: Bool) {
        var config = AppConfig()
        config.audio.diarizeMicMultiuser = enabled
        let core = TranscriptionService.coreConfig(from: config, model: "m", repo: nil)
        #expect(core.audio.diarizeMicMultiuser == enabled)
    }

    @Test func copiesModelLabelsAndDiarization() {
        var config = AppConfig()
        config.language = "he"
        config.numSpeakers = 3
        config.audio.selfLabel = "Me"
        config.audio.otherLabel = "Them"
        let core = TranscriptionService.coreConfig(from: config, model: "tiny", repo: "owner/repo")
        #expect(core.language == "he")
        #expect(core.whisperModel == "tiny")
        #expect(core.whisperModelRepo == "owner/repo")
        #expect(core.diarization == config.diarization)
        #expect(core.numSpeakers == 3)
        #expect(core.audio.selfLabel == "Me")
        #expect(core.audio.otherLabel == "Them")
    }

    @Test func emptyRepoWhenNil() {
        let core = TranscriptionService.coreConfig(from: AppConfig(), model: "m", repo: nil)
        #expect(core.whisperModelRepo.isEmpty)
    }
}
