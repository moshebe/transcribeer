import CoreServices
import Foundation
import Testing
@testable import TranscribeerApp

struct TerminationPolicyTests {
    private static let states: [AppState] = [
        .idle,
        .recording(startTime: Date(timeIntervalSince1970: 0)),
        .awaitingPostRecordingChoice,
        .transcribing,
        .awaitingLongRecordingConfirmation,
        .summarizing,
        .done(sessionPath: "/tmp/session"),
        .error("boom"),
    ]

    @Test(
        "Only a recording blocks the quit; only a user quit asks",
        arguments: states,
        TerminationPolicy.QuitReason.allCases,
    )
    func decide(state: AppState, reason: TerminationPolicy.QuitReason) {
        let expected: TerminationPolicy.Decision = switch (state.isRecording, reason) {
        case (false, _): .now
        case (true, .user): .askUser
        case (true, _): .stopSilently
        }
        #expect(TerminationPolicy.decide(isRecording: state.isRecording, quitReason: reason) == expected)
    }

    @Test("Quit reason from the AppleEvent code", arguments: [
        (nil, TerminationPolicy.QuitReason.user),
        (OSType(kAELogOut), .logout),
        (OSType(kAEReallyLogOut), .logout),
        (OSType(kAEShowRestartDialog), .restart),
        (OSType(kAERestart), .restart),
        (OSType(kAEShowShutdownDialog), .shutdown),
        (OSType(kAEShutDown), .shutdown),
        (OSType(0x7465_7374), .user),
    ] as [(OSType?, TerminationPolicy.QuitReason)])
    func quitReason(code: OSType?, expected: TerminationPolicy.QuitReason) {
        #expect(TerminationPolicy.quitReason(fromAppleEventCode: code) == expected)
    }
}
