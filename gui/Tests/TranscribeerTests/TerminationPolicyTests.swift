import AppKit
import CoreServices
import Foundation
import Testing
@testable import TranscribeerApp

struct TerminationPolicyTests {
    /// What `reply` did, from its closures.
    private struct Calls: Equatable {
        var readRecording = false
        var asked = false
        var aborted = false
        var stopped = false
    }

    private static func run(
        _ reason: TerminationPolicy.QuitReason,
        _ phase: TerminationPolicy.Phase,
        recording: Bool = true,
        answer: Bool = true,
    ) -> (NSApplication.TerminateReply, Calls) {
        var calls = Calls()
        let reply = TerminationPolicy.reply(reason: reason, phase: phase, effects: .init(
            isRecording: { calls.readRecording = true; return recording },
            askUser: { calls.asked = true; return answer },
            abortAlert: { calls.aborted = true },
            startStop: { calls.stopped = true },
        ))
        return (reply, calls)
    }

    @Test("Idle: only a recording blocks the quit, and only a user quit asks")
    func idle() {
        #expect(Self.run(.user, .idle, recording: false) == (.terminateNow, Calls(readRecording: true)))
        #expect(Self.run(.logout, .idle, recording: false) == (.terminateNow, Calls(readRecording: true)))
        #expect(Self.run(.user, .idle, answer: true)
            == (.terminateLater, Calls(readRecording: true, asked: true, stopped: true)))
        #expect(Self.run(.user, .idle, answer: false)
            == (.terminateCancel, Calls(readRecording: true, asked: true)))
        for reason in [TerminationPolicy.QuitReason.logout, .restart, .shutdown] {
            #expect(Self.run(reason, .idle) == (.terminateLater, Calls(readRecording: true, stopped: true)))
        }
    }

    /// Finding 6a: a system quit during the stop wait is never cancelled.
    @Test("Stopping: a second user quit is ignored, a system quit waits for the running stop")
    func stopping() {
        #expect(Self.run(.user, .stopping) == (.terminateCancel, Calls()))
        for reason in [TerminationPolicy.QuitReason.logout, .restart, .shutdown] {
            #expect(Self.run(reason, .stopping) == (.terminateLater, Calls()))
        }
    }

    /// Finding 6b: a system quit while the alert is open closes the alert.
    @Test("Alert open: a user quit is ignored, a system quit closes the alert")
    func askingUser() {
        #expect(Self.run(.user, .askingUser) == (.terminateCancel, Calls()))
        for reason in [TerminationPolicy.QuitReason.logout, .restart, .shutdown] {
            #expect(Self.run(reason, .askingUser) == (.terminateLater, Calls(aborted: true)))
        }
    }

    /// Finding 6b, whole flow: Cmd-Q opens the alert, logout arrives inside
    /// the modal loop, closes the alert, and the first request stops once.
    @Test("Logout while the alert is open stops without an answer and is not cancelled")
    func logoutDuringAlert() {
        var phase = TerminationPolicy.Phase.idle
        var alertClosedBySystem = false
        var nestedReply: NSApplication.TerminateReply?
        var stops = 0

        func request(_ reason: TerminationPolicy.QuitReason) -> NSApplication.TerminateReply {
            TerminationPolicy.reply(reason: reason, phase: phase, effects: .init(
                isRecording: { true },
                askUser: {
                    phase = .askingUser
                    defer { phase = .idle }
                    // Inside the modal loop: the logout's quit request.
                    nestedReply = request(.logout)
                    return alertClosedBySystem
                },
                abortAlert: { alertClosedBySystem = true },
                startStop: {
                    phase = .stopping
                    stops += 1
                },
            ))
        }

        #expect(request(.user) == .terminateLater)
        #expect(nestedReply == .terminateLater)
        #expect(stops == 1)
        #expect(phase == .stopping)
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
