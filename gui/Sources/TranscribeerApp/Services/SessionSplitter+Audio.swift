import AVFoundation
import CaptureCore
import Foundation
import TranscribeerCore

/// The audio part of a split: where each file is cut, the `timing.json` of
/// the second half, and the cuts themselves.
///
/// A cut never encodes again when it can be avoided: an M4A or WAV file is
/// cut by `AVAssetExportPresetPassthrough` (whole AAC packets, no new
/// encoding), a PCM CAF file by copying its samples.
extension SessionSplitter {
    // MARK: - Plan

    /// One audio file of a session and the part each half keeps, in seconds
    /// of that file. `nil`: that half gets nothing of the file.
    struct AudioCut: Equatable {
        let name: String
        let first: Range<Double>?
        let second: Range<Double>?
    }

    /// What a split does with the audio files of a session.
    struct AudioPlan: Equatable {
        /// `audio.m4a` (or `audio.wav`) first, then the source recordings.
        let cuts: [AudioCut]
        /// `timing.json` of the second half; `nil` when the session has none.
        let secondTiming: TimingMetadata?
    }

    /// A part shorter than this is dropped: a source that ends or starts at
    /// the split.
    static let minPartSeconds = 0.05

    /// Where to cut a source recording that starts `offset` seconds into the
    /// meeting. `fileRate` is file seconds per meeting second (the system
    /// audio's drift, `sysFileRate`).
    static func sourceCut(
        name: String,
        fileSeconds: Double,
        splitTime: TimeInterval,
        offset: Double,
        fileRate: Double = 1,
    ) -> AudioCut {
        let cut = (splitTime - offset) * fileRate
        let firstEnd = min(cut, fileSeconds)
        let secondStart = max(0, cut)
        return AudioCut(
            name: name,
            first: firstEnd >= minPartSeconds ? 0..<firstEnd : nil,
            second: fileSeconds - secondStart >= minPartSeconds ? secondStart..<fileSeconds : nil,
        )
    }

    /// `timing.json` of the second half: each source starts at the split, or
    /// later when it started later. A source with no audio after the split
    /// keeps a start too, so the other one stays in its place.
    static func secondHalfTiming(_ timing: TimingMetadata, splitTime: TimeInterval) -> TimingMetadata {
        let offsets = DualSourceTranscriber.streamOffsets(.init(
            micStartEpoch: timing.micStartEpoch,
            sysStartEpoch: timing.sysStartEpoch,
        ))
        var result = timing
        result.micStartEpoch = timing.micStartEpoch.map { $0 + max(0, splitTime - offsets.mic) }
        result.sysStartEpoch = timing.sysStartEpoch.map { $0 + max(0, splitTime - offsets.sys) }
        return result
    }

    /// File seconds of the system audio per meeting second. The mixer reads
    /// the system audio at its measured rate when it is more than 1 kHz away
    /// from the declared one (`AudioMixer.effectiveRetagRate`); the cut does
    /// the same.
    static func sysFileRate(_ timing: TimingMetadata?) -> Double {
        guard let timing,
              timing.sysDeclaredSampleRate > 0,
              timing.sysEffectiveSampleRate > 0,
              abs(timing.sysDeclaredSampleRate - timing.sysEffectiveSampleRate) > 1000
        else { return 1 }
        return timing.sysEffectiveSampleRate / timing.sysDeclaredSampleRate
    }

    /// The cuts of every audio file in `session`. Source recordings that
    /// belong to a longer meeting (`SourceAudioFiles.outliveMixedAudio`, a
    /// split by an older version) are not cut: they stay in the first half,
    /// and transcription keeps ignoring them.
    static func audioPlan(session: URL, mixed: URL, duration: Double, splitTime: TimeInterval) throws -> AudioPlan {
        var cuts = [AudioCut(name: mixed.lastPathComponent, first: 0..<splitTime, second: splitTime..<duration)]
        guard !SourceAudioFiles.outliveMixedAudio(in: session) else {
            return AudioPlan(cuts: cuts, secondTiming: nil)
        }
        let timingURL = session.appendingPathComponent("timing.json")
        let timing: TimingMetadata?
        do {
            timing = FileManager.default.fileExists(atPath: timingURL.path)
                ? try TimingMetadata.read(from: timingURL) : nil
        } catch {
            throw SplitError.cutFailed(file: "timing.json", reason: "it can't be read")
        }
        let offsets = DualSourceTranscriber.streamOffsets(.init(
            micStartEpoch: timing?.micStartEpoch,
            sysStartEpoch: timing?.sysStartEpoch,
        ))
        for source in SourceAudioFiles.Source.allCases {
            let urls = [
                SourceAudioFiles.rawURL(in: session, source: source),
                SourceAudioFiles.compressedURL(in: session, source: source),
            ]
            for url in urls where FileManager.default.fileExists(atPath: url.path) {
                guard let seconds = SourceAudioFiles.durationSeconds(url) else {
                    throw SplitError.cutFailed(file: url.lastPathComponent, reason: "it can't be read")
                }
                cuts.append(sourceCut(
                    name: url.lastPathComponent,
                    fileSeconds: seconds,
                    splitTime: splitTime,
                    offset: source == .mic ? offsets.mic : offsets.sys,
                    fileRate: source == .mic ? 1 : sysFileRate(timing),
                ))
            }
        }
        return AudioPlan(cuts: cuts, secondTiming: timing.map { secondHalfTiming($0, splitTime: splitTime) })
    }

    // MARK: - Disk space

    /// Free space for important data on the volume of `url`.
    static func volumeFreeSpace(_ url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    /// Both halves together are about as large as the files they come from;
    /// the old files stay until the split is saved.
    static func checkFreeSpace(_ plan: AudioPlan, in session: URL, freeSpace: (URL) -> Int64?) throws {
        let margin: Int64 = 20 * 1_024 * 1_024
        let needed = plan.cuts.reduce(margin) { total, cut in
            total + Int64(SourceAudioFiles.byteCount(session.appendingPathComponent(cut.name)))
        }
        guard let available = freeSpace(session) else { return }
        guard available >= needed else {
            throw SplitError.notEnoughSpace(needed: needed, available: available)
        }
    }

    // MARK: - Cut

    /// Write `range` of `source` to `output` and check its length.
    static func cut(_ source: URL, _ range: Range<Double>, to output: URL) async throws {
        let name = source.lastPathComponent
        do {
            if source.pathExtension.lowercased() == "caf" {
                try copySamples(source, range, to: output)
            } else {
                try await exportPassthrough(source, range, to: output)
            }
        } catch let error as SplitError {
            throw error
        } catch {
            throw SplitError.cutFailed(file: name, reason: error.localizedDescription)
        }
        let want = range.upperBound - range.lowerBound
        guard let got = SourceAudioFiles.durationSeconds(output) else {
            throw SplitError.cutFailed(file: name, reason: "the cut part can't be read")
        }
        // Passthrough ends on a whole AAC packet (1024 samples).
        guard abs(got - want) <= 0.3 else {
            throw SplitError.cutFailed(
                file: name,
                reason: "the cut part is \(String(format: "%.1f", got)) s, not \(String(format: "%.1f", want)) s",
            )
        }
    }

    /// Copy the samples of `range` from a PCM CAF file, in its own format.
    private static func copySamples(_ source: URL, _ range: Range<Double>, to output: URL) throws {
        let input = try AVAudioFile(forReading: source)
        let rate = input.fileFormat.sampleRate
        let start = min(input.length, AVAudioFramePosition((range.lowerBound * rate).rounded()))
        let end = min(input.length, AVAudioFramePosition((range.upperBound * rate).rounded()))
        let format = input.processingFormat
        let file = try AVAudioFile(
            forWriting: output,
            settings: input.fileFormat.settings,
            commonFormat: format.commonFormat,
            interleaved: format.isInterleaved,
        )
        let chunk = AVAudioFrameCount(max(1, Int(rate)))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else {
            throw SplitError.cutFailed(file: source.lastPathComponent, reason: "no memory for the cut")
        }
        input.framePosition = start
        while input.framePosition < end {
            let frames = AVAudioFrameCount(min(Int64(chunk), end - input.framePosition))
            try input.read(into: buffer, frameCount: frames)
            guard buffer.frameLength > 0 else { break }
            try file.write(from: buffer)
        }
    }

    private static func exportPassthrough(_ source: URL, _ range: Range<Double>, to output: URL) async throws {
        let asset = AVURLAsset(url: source)
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw SplitError.cutFailed(file: source.lastPathComponent, reason: "the export could not start")
        }
        // A 1 ms timescale: the user never picks a split point finer than that.
        export.timeRange = CMTimeRange(
            start: CMTime(seconds: max(0, range.lowerBound), preferredTimescale: 1000),
            end: CMTime(seconds: range.upperBound, preferredTimescale: 1000),
        )
        try await export.export(to: output, as: audioFileType(for: source))
    }

    static func audioFileType(for url: URL) -> AVFileType {
        switch url.pathExtension.lowercased() {
        case "wav": .wav
        case "caf": .caf
        default: .m4a
        }
    }

    static func assetDurationSeconds(_ url: URL) async throws -> TimeInterval {
        let duration = try await AVURLAsset(url: url).load(.duration)
        return CMTimeGetSeconds(duration)
    }
}
