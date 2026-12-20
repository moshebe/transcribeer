import Foundation
import TranscribeerCore
import TranscribeerSessions

/// How well a transcript matches a fixture's expected text.
///
/// `overallWER` compares all words in time order, so it also catches a wrong
/// mic/system offset. `speakerWER` compares only the words each label got,
/// so a line credited to the wrong speaker counts as an error for both.
struct FixtureScore {
    let overallWER: Double
    let speakerWER: [String: Double]
    /// Labels in the transcript that the fixture does not expect.
    let unexpectedSpeakers: [String]
    let limit: Double

    var passed: Bool {
        unexpectedSpeakers.isEmpty
            && overallWER <= limit
            && speakerWER.values.allSatisfy { $0 <= limit }
    }

    init(expected: [SpeechFixture.Turn], transcript: [TranscriptLine], limit: Double) {
        self.limit = limit
        overallWER = WordErrorRate.compute(
            reference: expected.map(\.text).joined(separator: " "),
            hypothesis: transcript.map(\.text).joined(separator: " "),
        )
        let expectedSpeakers = Set(expected.map(\.speaker))
        var perSpeaker: [String: Double] = [:]
        for speaker in expectedSpeakers {
            perSpeaker[speaker] = WordErrorRate.compute(
                reference: expected.filter { $0.speaker == speaker }.map(\.text).joined(separator: " "),
                hypothesis: transcript.filter { $0.speaker == speaker }.map(\.text).joined(separator: " "),
            )
        }
        speakerWER = perSpeaker
        unexpectedSpeakers = Set(transcript.map(\.speaker)).subtracting(expectedSpeakers).sorted()
    }
}
