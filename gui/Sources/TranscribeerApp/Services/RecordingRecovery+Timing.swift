import AVFoundation
import CaptureCore
import Foundation
import os
import TranscribeerCore

private let logger = Logger(subsystem: "com.transcribeer", category: "RecordingRecovery")

// MARK: - Effective sys rate after a crash

/// A crash leaves no measured effective sys rate (`DualAudioRecorder.stop`
/// computes it at the end). Recovery estimates it the same way: frames
/// written ÷ seconds between the first buffer (the anchor in `timing.json`)
/// and the last write (the CAF modification time).
extension RecordingRecovery {
    /// One CAF as recovery sees it.
    struct TrackSpan: Equatable {
        let frames: Int64
        let declaredRate: Double
        let start: Date
        let end: Date

        var measuredRate: Double? {
            let seconds = end.timeIntervalSince(start)
            guard seconds > 0, frames > 0 else { return nil }
            return Double(frames) / seconds
        }
    }

    enum RateEstimate: Equatable {
        case rate(Double)
        case skipped(String)
    }

    /// Shortest recording the estimate is made for. A short span makes a
    /// small timing error a large rate error.
    static let minEstimateSeconds: TimeInterval = 60

    /// Largest relative error accepted when matching a measured rate to a
    /// known rate.
    static let rateTolerance = 0.01

    /// Device rates the process tap delivers.
    static let standardRates: [Double] = [
        8_000, 11_025, 16_000, 22_050, 24_000, 32_000, 44_100, 48_000, 88_200, 96_000,
    ]

    /// Pure estimate of the rate the sys device really delivered.
    ///
    /// Safe only when the wall-clock span is reliable. The mic is
    /// sample-accurate, so its measured rate must match its declared rate
    /// within `rateTolerance`. A long gap that the writer did not fill (it
    /// caps padding at 30 s) or a bad modification time fails that check.
    /// The sys measurement must then be within `rateTolerance` of a standard
    /// rate, and that rate is returned.
    static func estimateSysEffectiveRate(mic: TrackSpan?, sys: TrackSpan?) -> RateEstimate {
        guard let mic, let sys else { return .skipped("needs both sources") }
        guard sys.end.timeIntervalSince(sys.start) >= minEstimateSeconds,
              mic.end.timeIntervalSince(mic.start) >= minEstimateSeconds
        else { return .skipped("recording shorter than \(Int(minEstimateSeconds)) s") }
        guard let micRate = mic.measuredRate, mic.declaredRate > 0,
              abs(micRate - mic.declaredRate) / mic.declaredRate <= rateTolerance
        else { return .skipped("mic clock check failed; the wall-clock span is not reliable") }
        guard let sysRate = sys.measuredRate,
              let match = standardRates.min(by: { abs($0 - sysRate) < abs($1 - sysRate) }),
              abs(sysRate - match) / match <= rateTolerance
        else { return .skipped("sys rate matches no standard rate") }
        return .rate(match)
    }

    /// `timing` with `sysEffectiveSampleRate` filled from the CAFs when it is
    /// 0 and the estimate is safe. Otherwise `timing` as it is (the mixer then
    /// trusts the declared rate), and the reason is logged.
    static func withEstimatedSysRate(_ timing: TimingMetadata, sessionDir: URL) -> TimingMetadata {
        guard timing.sysEffectiveSampleRate <= 0 else { return timing }
        let session = sessionDir.lastPathComponent
        guard let micStart = timing.micStartEpoch, let sysStart = timing.sysStartEpoch else {
            logger.info("session=\(session, privacy: .public) no start anchors; sys drift correction off")
            return timing
        }
        let estimate = estimateSysEffectiveRate(
            mic: trackSpan(sessionDir.appendingPathComponent("audio.mic.caf"), start: micStart),
            sys: trackSpan(sessionDir.appendingPathComponent("audio.sys.caf"), start: sysStart),
        )
        switch estimate {
        case let .rate(rate):
            logger.info("session=\(session, privacy: .public) estimated sys rate=\(rate, privacy: .public)")
            var filled = timing
            filled.sysEffectiveSampleRate = rate
            return filled
        case let .skipped(reason):
            logger.info(
                "session=\(session, privacy: .public) sys rate kept at default: \(reason, privacy: .public)"
            )
            return timing
        }
    }

    private static func trackSpan(_ url: URL, start: TimeInterval) -> TrackSpan? {
        guard let file = try? AVAudioFile(forReading: url),
              let end = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        else { return nil }
        return TrackSpan(
            frames: file.length,
            declaredRate: file.fileFormat.sampleRate,
            start: Date(timeIntervalSince1970: start),
            end: end,
        )
    }
}
