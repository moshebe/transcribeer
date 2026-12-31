import Foundation
import Testing
@testable import TranscribeerApp

struct SessionDetailLogicTests {
    // MARK: - Progress row

    @Test("Progress row shows only for the session that is being transcribed",
          arguments: [
              (true, true, false, true),
              (true, false, true, true),
              (true, false, false, false),
              (false, true, false, false),
              (false, false, true, false),
              (false, true, true, false),
          ])
    func progressRow(thisSession: Bool, hasProgress: Bool, modelBusy: Bool, expected: Bool) {
        let shows = SessionDetailLogic.showsProgressRow(
            isTranscribingThisSession: thisSession,
            hasProgress: hasProgress,
            isModelBusy: modelBusy,
        )
        #expect(shows == expected)
    }
}
