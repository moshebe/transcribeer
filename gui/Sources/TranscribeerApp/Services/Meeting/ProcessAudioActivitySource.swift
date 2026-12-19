import CoreAudio
import Foundation

// MARK: - Process Audio Activity

/// Audio use of one process, as Core Audio reports it.
struct ProcessAudioActivity: Sendable, Equatable {
    let bundleID: String
    let isRunningInput: Bool
    let isRunningOutput: Bool
}

/// Audio use of one app, merged over all its processes (main app and helpers).
///
/// Used for apps that run all day and host calls only some of the time
/// (`MeetingAppEntry.audioProcessPrefix`):
/// - A call records the microphone and plays the other side, so it starts
///   only from `.inputAndOutput`.
/// - A voice or video clip records the microphone but plays nothing
///   (`.inputOnly`), so it never starts a meeting.
/// - A muted call keeps playing the other side (`.outputOnly`), so any audio
///   use keeps a meeting alive; only `.idle` ends it.
enum AppAudioActivity: Sendable, Equatable {
    case idle
    case inputOnly
    case outputOnly
    case inputAndOutput

    var startsCall: Bool { self == .inputAndOutput }
    var sustainsCall: Bool { self != .idle }

    /// Merge the activity of every process whose bundle ID is `prefix` or
    /// starts with `prefix + "."`. The dot keeps `com.example.app` from
    /// matching an unrelated `com.example.application`.
    static func of(prefix: String, in processes: [ProcessAudioActivity]) -> Self {
        let owned = processes.filter { $0.bundleID == prefix || $0.bundleID.hasPrefix(prefix + ".") }
        let input = owned.contains(where: \.isRunningInput)
        let output = owned.contains(where: \.isRunningOutput)
        return switch (input, output) {
        case (true, true): .inputAndOutput
        case (true, false): .inputOnly
        case (false, true): .outputOnly
        case (false, false): .idle
        }
    }
}

// MARK: - Source Protocol

/// Reads which processes use audio input and output right now.
protocol ProcessAudioActivitySource: Sendable {
    /// `nil` when the state could not be read. Callers must treat that as
    /// unknown, never as "no process uses audio".
    func snapshot() async -> [ProcessAudioActivity]?
}

// MARK: - Core Audio Source

/// Reads `kAudioHardwarePropertyProcessObjectList` and the per-process
/// `kAudioProcessPropertyIsRunningInput` / `IsRunningOutput` flags.
/// Reads state only; it needs no TCC permission and captures no audio.
struct CoreAudioProcessActivitySource: ProcessAudioActivitySource {
    /// The process list can change between reads, so a failed read is tried again.
    private static let readAttempts = 3

    func snapshot() async -> [ProcessAudioActivity]? {
        await Task.detached(priority: .utility) {
            for _ in 0..<Self.readAttempts {
                if let snapshot = Self.readSnapshot() { return snapshot }
            }
            return nil
        }.value
    }

    private static func readSnapshot() -> [ProcessAudioActivity]? {
        guard let objectIDs = processObjectIDs() else { return nil }
        var result: [ProcessAudioActivity] = []
        for objectID in objectIDs {
            // A process that quit after the list read has no bundle ID; it uses no audio.
            guard let bundleID = bundleID(of: objectID), !bundleID.isEmpty else { continue }
            guard let input = flag(kAudioProcessPropertyIsRunningInput, of: objectID),
                  let output = flag(kAudioProcessPropertyIsRunningOutput, of: objectID)
            else { return nil }
            result.append(ProcessAudioActivity(
                bundleID: bundleID,
                isRunningInput: input != 0,
                isRunningOutput: output != 0,
            ))
        }
        return result
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain,
        )
    }

    private static func processObjectIDs() -> [AudioObjectID]? {
        var addr = address(kAudioHardwarePropertyProcessObjectList)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == kAudioHardwareNoError else {
            return nil
        }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == kAudioHardwareNoError else {
            return nil
        }
        // The list may have shrunk between the size read and the data read.
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func bundleID(of objectID: AudioObjectID) -> String? {
        var addr = address(kAudioProcessPropertyBundleID)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, &value)
        guard status == kAudioHardwareNoError, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    /// The raw flag (non-zero means running), or `nil` when it could not be read.
    private static func flag(_ selector: AudioObjectPropertySelector, of objectID: AudioObjectID) -> UInt32? {
        var addr = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, &value)
        return status == kAudioHardwareNoError ? value : nil
    }
}
