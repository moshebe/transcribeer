import Foundation
import Testing
@testable import TranscribeerApp

/// Two sessions on one day with one title must not overwrite each other.
struct MeetingNotesExporterCollisionTests {
    private let fm = FileManager.default

    private func makeSession(_ id: String, in root: URL, title: String, summary: String) throws -> URL {
        let session = root.appendingPathComponent("sessions/\(id)")
        try fm.createDirectory(at: session, withIntermediateDirectories: true)
        try summary.write(to: session.appendingPathComponent("summary.md"), atomically: true, encoding: .utf8)
        try "[00:00 -> 00:05] You: \(summary)".write(
            to: session.appendingPathComponent("transcript.txt"), atomically: true, encoding: .utf8
        )
        try Data("audio \(id)".utf8).write(to: session.appendingPathComponent("audio.m4a"))
        SessionManager.setName(session, title)
        return session
    }

    private func makeRoot() throws -> (root: URL, notes: URL) {
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let notes = root.appendingPathComponent("notes")
        try fm.createDirectory(at: notes, withIntermediateDirectories: true)
        return (root, notes)
    }

    @Test("a second session with the same date and title gets its time in the name")
    func sameTitleSameDay() throws {
        let (root, notes) = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let morning = try makeSession("2026-10-19-0930", in: root, title: "Standup", summary: "morning")
        let evening = try makeSession("2026-10-19-1700", in: root, title: "Standup", summary: "evening")

        try MeetingNotesExporter.export(session: morning, to: notes, includeAudio: true)
        try MeetingNotesExporter.export(session: evening, to: notes, includeAudio: true)

        let names = try fm.contentsOfDirectory(atPath: notes.path).sorted()
        #expect(names == [
            "2026-10-19-standup-1700-audio.m4a",
            "2026-10-19-standup-1700-summary.md",
            "2026-10-19-standup-1700-transcript.md",
            "2026-10-19-standup-audio.m4a",
            "2026-10-19-standup-summary.md",
            "2026-10-19-standup-transcript.md",
        ])
        let first = try String(
            contentsOf: notes.appendingPathComponent("2026-10-19-standup-summary.md"), encoding: .utf8
        )
        #expect(first.hasSuffix("morning"))
        #expect(first.contains("audio: 2026-10-19-standup-audio.m4a\n"))
        #expect(first.contains("transcript: 2026-10-19-standup-transcript.md\n"))
        let second = try String(
            contentsOf: notes.appendingPathComponent("2026-10-19-standup-1700-summary.md"), encoding: .utf8
        )
        #expect(second.hasSuffix("evening"))
        #expect(second.contains("audio: 2026-10-19-standup-1700-audio.m4a\n"))
        #expect(second.contains("transcript: 2026-10-19-standup-1700-transcript.md\n"))
        let audio = try Data(contentsOf: notes.appendingPathComponent("2026-10-19-standup-audio.m4a"))
        #expect(audio == Data("audio 2026-10-19-0930".utf8))
    }

    @Test("each later export of both sessions keeps its first name")
    func namesStayStable() throws {
        let (root, notes) = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let morning = try makeSession("2026-10-19-0930", in: root, title: "Standup", summary: "morning")
        let evening = try makeSession("2026-10-19-1700", in: root, title: "Standup", summary: "evening")
        try MeetingNotesExporter.export(session: morning, to: notes, includeAudio: true)
        try MeetingNotesExporter.export(session: evening, to: notes, includeAudio: true)
        let before = try fm.contentsOfDirectory(atPath: notes.path).sorted()

        try MeetingNotesExporter.export(session: evening, to: notes, includeAudio: true)
        try MeetingNotesExporter.export(session: morning, to: notes, includeAudio: true)
        try MeetingNotesExporter.export(session: evening, to: notes, includeAudio: true)

        #expect(try fm.contentsOfDirectory(atPath: notes.path).sorted() == before)
    }

    @Test("the timed name stays after the other session's notes are gone")
    func timedNameSurvivesRemoval() throws {
        let (root, notes) = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let morning = try makeSession("2026-10-19-0930", in: root, title: "Standup", summary: "morning")
        let evening = try makeSession("2026-10-19-1700", in: root, title: "Standup", summary: "evening")
        try MeetingNotesExporter.export(session: morning, to: notes)
        try MeetingNotesExporter.export(session: evening, to: notes)
        for name in ["2026-10-19-standup-summary.md", "2026-10-19-standup-transcript.md"] {
            try fm.removeItem(at: notes.appendingPathComponent(name))
        }

        let written = try MeetingNotesExporter.export(session: evening, to: notes)

        #expect(written.map(\.lastPathComponent) == [
            "2026-10-19-standup-1700-summary.md",
            "2026-10-19-standup-1700-transcript.md",
        ])
    }

    @Test("a user file without a session key is not overwritten")
    func foreignFileKept() throws {
        let (root, notes) = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let foreign = notes.appendingPathComponent("2026-10-19-standup-summary.md")
        try "my own notes".write(to: foreign, atomically: true, encoding: .utf8)
        let session = try makeSession("2026-10-19-0930", in: root, title: "Standup", summary: "morning")

        try MeetingNotesExporter.export(session: session, to: notes)

        #expect(try String(contentsOf: foreign, encoding: .utf8) == "my own notes")
        #expect(fm.fileExists(atPath: notes.appendingPathComponent("2026-10-19-standup-0930-summary.md").path))
    }

    @Test("After an old overwrite, the next export of the older session writes its own files again")
    func repairsOldOverwrite() throws {
        let (root, notes) = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let morning = try makeSession("2026-10-19-0930", in: root, title: "Standup", summary: "morning")
        let evening = try makeSession("2026-10-19-1700", in: root, title: "Standup", summary: "evening")
        // The folder as the old exporter left it: the evening replaced the
        // morning's files under the shared name.
        try MeetingNotesExporter.export(session: evening, to: notes, includeAudio: true)
        let eveningFiles = try fm.contentsOfDirectory(atPath: notes.path).sorted()

        try MeetingNotesExporter.export(session: morning, to: notes, includeAudio: true)

        let summary = try String(
            contentsOf: notes.appendingPathComponent("2026-10-19-standup-0930-summary.md"), encoding: .utf8
        )
        #expect(summary.hasSuffix("morning"))
        let audio = try Data(contentsOf: notes.appendingPathComponent("2026-10-19-standup-0930-audio.m4a"))
        #expect(audio == Data("audio 2026-10-19-0930".utf8))
        let evening2 = try String(
            contentsOf: notes.appendingPathComponent("2026-10-19-standup-summary.md"), encoding: .utf8
        )
        #expect(evening2.hasSuffix("evening"), "the newer session's files stay")
        #expect(Set(try fm.contentsOfDirectory(atPath: notes.path)).isSuperset(of: eveningFiles))
    }
}
