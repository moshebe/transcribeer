import Darwin
import Foundation

/// One session folder as tools outside the app see it.
///
/// `id` is the folder name. It is stable while the folder is not renamed:
/// renaming a meeting in the app changes `meta.json`, not the folder.
public struct SessionRecord: Equatable, Sendable {
    /// A calendar invitee from `meta.json`'s `calendar_event`.
    public struct Attendee: Equatable, Sendable {
        public let name: String?
        public let email: String?
        public let status: String?
    }

    public let id: String
    public let folder: URL
    public let title: String
    public let isUntitled: Bool
    /// `startedAt` from `meta.json`, or the folder's creation date for
    /// imported and older sessions. The app sorts history by the same date.
    public let start: Date
    public let end: Date?
    public let language: String?
    public let notes: String
    public let description: String?
    public let hasTranscript: Bool
    public let hasSummary: Bool
    public let participants: [SessionParticipant]
    public let calendarTitle: String?
    public let calendarOrganizer: String?
    /// `organizer_name`: the organizer's name, when the calendar gave one.
    public let calendarOrganizerName: String?
    public let calendarAttendees: [Attendee]
    public let calendarStart: Date?
    public let calendarEnd: Date?
    public let calendarLocation: String?
    /// The cleaned event description. The app removes join links, phone
    /// numbers, passcodes and emails before it saves it.
    public let calendarAgenda: String?
    /// The invited people with the user's edits (`SessionPeople`).
    public let invited: [SessionPeople.Person]
    /// `tags`, `tag_sources` and `removed_tags` from `meta.json`.
    public let tags: SessionTags
    /// The people as the meeting names them, for `PeopleBook`.
    public let people: [PersonRef]
    /// `transcription_meta.audio_seconds`: a duration that needs no audio file.
    let transcribedAudioSeconds: Double?
    /// Names the user gave to the speaker labels (`speaker_names`).
    public var speakerNames = SpeakerNames()

    /// Names of the people in the meeting: participants seen during the
    /// recording, else the calendar invitees with the user's edits (name, else email).
    public var participantNames: [String] {
        if !participants.isEmpty { return participants.map(\.name) }
        return invited.compactMap { $0.nameWithoutEmail ?? $0.email }
    }
}

/// Read-only access to a sessions folder.
///
/// Every lookup by id checks that the id names a folder directly inside
/// `root`, after symlinks are resolved, and every file read checks that the
/// file is inside its session folder. A caller can't read outside `root`.
public struct SessionStore: Sendable {
    public enum LookupError: LocalizedError, Equatable {
        case invalidID(String)
        case notFound(String)

        public var errorDescription: String? {
            switch self {
            case let .invalidID(id): "\"\(id)\" is not a valid meeting id. Use an id from list_meetings."
            case let .notFound(id): "No meeting with id \"\(id)\". Use an id from list_meetings."
            }
        }
    }

    /// Largest file the store reads into memory (meta.json, transcript,
    /// summary, description). Bigger ones read as missing. Audio is not read
    /// into memory, so the cap doesn't apply to it.
    static let maxFileBytes = 32 * 1_024 * 1_024

    /// The sessions folder with symlinks resolved, as given when it doesn't
    /// exist (yet).
    public let root: URL

    public init(root: URL) {
        self.root = Self.canonical(root) ?? root.standardizedFileURL
    }

    // MARK: - Listing

    /// All sessions, most recent first.
    public func list() -> [SessionRecord] {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.creationDateKey, .isDirectoryKey],
            options: .skipsHiddenFiles,
        ) else { return [] }
        let found = entries.compactMap { entry -> Folder? in
            guard let folder = try? folder(for: entry.lastPathComponent) else { return nil }
            return Folder(id: entry.lastPathComponent, url: folder, meta: readJSON(SessionFiles.metaFile, in: folder))
        }
        let book = PeopleBook(
            meetings: found.map { PersonRef.all(in: $0.meta) },
            choices: PeopleChoices.load(root: root),
        )
        return found
            .map { record($0, book: book) }
            .sorted { $0.start == $1.start ? $0.id > $1.id : $0.start > $1.start }
    }

    /// The session with folder name `id`. Pass the `book` when you have it:
    /// without one, the people of every session are read for their names.
    public func session(id: String, book: PeopleBook? = nil) throws -> SessionRecord {
        let folder = try folder(for: id)
        let meta = readJSON(SessionFiles.metaFile, in: folder)
        return record(Folder(id: id, url: folder, meta: meta), book: book ?? peopleBook())
    }

    /// Who is who over all sessions, with the user's choices.
    public func peopleBook() -> PeopleBook {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        let meetings = names.filter { !$0.hasPrefix(".") }.compactMap { name in
            (try? folder(for: name)).map { PersonRef.all(in: readJSON(SessionFiles.metaFile, in: $0)) }
        }
        return PeopleBook(meetings: meetings, choices: PeopleChoices.load(root: root))
    }

    private struct Folder {
        let id: String
        let url: URL
        let meta: [String: Any]
    }

    private func record(_ source: Folder, book: PeopleBook) -> SessionRecord {
        let id = source.id
        let folder = source.url
        let meta = source.meta
        let rawName = meta["name"] as? String ?? ""
        let event = meta["calendar_event"] as? [String: Any]
        let transcription = meta["transcription_meta"] as? [String: Any]
        let description = readText(SessionFiles.descriptionFile, in: folder)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return SessionRecord(
            id: id,
            folder: folder,
            title: rawName.isEmpty ? id : rawName,
            isUntitled: rawName.isEmpty,
            start: SessionFiles.parseDate(meta["startedAt"]) ?? SessionFiles.creationDate(of: folder),
            end: SessionFiles.parseDate(meta["endedAt"]),
            language: meta["language"] as? String,
            notes: meta["notes"] as? String ?? "",
            description: description?.isEmpty == false ? description : nil,
            hasTranscript: isFileInside(SessionFiles.transcriptFile, folder),
            hasSummary: isFileInside(SessionFiles.summaryFile, folder),
            participants: SessionFiles.participants(from: meta).map { $0.isMe ? $0 : $0.named(by: book) },
            calendarTitle: event?["title"] as? String,
            calendarOrganizer: event?["organizer"] as? String,
            calendarOrganizerName: Self.certainName(
                Self.nonEmpty(event?["organizer_name"]),
                email: event?["organizer"] as? String,
                in: book,
            ),
            calendarAttendees: Self.attendees(event?["attendees"], book: book),
            calendarStart: SessionFiles.parseDate(event?["start"]),
            calendarEnd: SessionFiles.parseDate(event?["end"]),
            calendarLocation: Self.nonEmpty(event?["location"]),
            calendarAgenda: Self.nonEmpty(event?["agenda"]),
            invited: SessionPeople.people(in: meta, book: book),
            tags: SessionTags(meta: meta),
            people: PersonRef.all(in: meta),
            transcribedAudioSeconds: (transcription?["audio_seconds"] as? NSNumber)?.doubleValue,
            speakerNames: SpeakerNames(meta: meta),
        )
    }

    // MARK: - Artifacts

    /// `transcript.txt` with the speaker names applied.
    public func transcript(of record: SessionRecord) -> String? {
        readText(SessionFiles.transcriptFile, in: record.folder).map(record.speakerNames.apply(to:))
    }

    public func summary(of record: SessionRecord) -> String? {
        readText(SessionFiles.summaryFile, in: record.folder)
    }

    /// The outline of `record` and whether it matches the transcript, or
    /// `nil` when there is no readable `outline.json` (missing, too large,
    /// damaged, or a newer version).
    public func outline(of record: SessionRecord) -> SessionOutline.Loaded? {
        guard let file = fileInside(SessionOutline.fileName, record.folder, maxBytes: Self.maxFileBytes),
              let data = try? Data(contentsOf: file),
              let outline = SessionOutline(data: data)
        else { return nil }
        let transcript = fileInside(SessionFiles.transcriptFile, record.folder, maxBytes: Self.maxFileBytes)
            .flatMap { try? Data(contentsOf: $0) }
        return SessionOutline.Loaded(outline: outline, status: outline.status(transcript: transcript))
    }

    /// `fresh`, `stale` or `missing` for `record`.
    public func outlineStatus(of record: SessionRecord) -> SessionOutline.Status {
        outline(of: record)?.status ?? .missing
    }

    /// Length of the recording in seconds: the audio file, else the
    /// recording window, else the audio length the transcriber saw.
    /// Every value is checked with `SessionFiles.validSeconds`, so a damaged
    /// `meta.json` gives no duration rather than a value that traps on `Int`.
    public func durationSeconds(of record: SessionRecord) -> Double? {
        if let name = SessionFiles.audioURL(in: record.folder)?.lastPathComponent,
           let audio = fileInside(name, record.folder),
           let seconds = SessionFiles.audioDurationSeconds(of: audio) {
            return seconds
        }
        if let end = record.end, end > record.start,
           let window = SessionFiles.validSeconds(end.timeIntervalSince(record.start)) {
            return window
        }
        return SessionFiles.validSeconds(record.transcribedAudioSeconds)
    }

    // MARK: - Path checks

    /// A folder name: not empty, one path component, not hidden.
    public static func isValidID(_ id: String) -> Bool {
        !id.isEmpty
            && id.utf8.count <= 255
            && !id.hasPrefix(".")
            && !id.contains("/")
            && !id.contains("\0")
    }

    func folder(for id: String) throws -> URL {
        guard Self.isValidID(id) else { throw LookupError.invalidID(id) }
        guard let folder = Self.canonical(root.appendingPathComponent(id)),
              folder.deletingLastPathComponent().path == root.path,
              (try? folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        else { throw LookupError.notFound(id) }
        return folder
    }

    /// The real path of `name` when it is a regular file directly inside
    /// `folder` after symlinks are resolved. With `maxBytes`, a bigger file
    /// counts as missing: pass it for files read into memory only.
    private func fileInside(_ name: String, _ folder: URL, maxBytes: Int? = nil) -> URL? {
        guard let file = Self.canonical(folder.appendingPathComponent(name)),
              file.deletingLastPathComponent().path == folder.path,
              let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true
        else { return nil }
        if let maxBytes, (values.fileSize ?? 0) > maxBytes { return nil }
        return file
    }

    private func isFileInside(_ name: String, _ folder: URL) -> Bool {
        fileInside(name, folder) != nil
    }

    private func readText(_ name: String, in folder: URL) -> String? {
        guard let file = fileInside(name, folder, maxBytes: Self.maxFileBytes) else { return nil }
        return try? String(contentsOf: file, encoding: .utf8)
    }

    private func readJSON(_ name: String, in folder: URL) -> [String: Any] {
        guard let file = fileInside(name, folder, maxBytes: Self.maxFileBytes),
              let data = try? Data(contentsOf: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return json
    }

    /// `realpath(3)`: absolute, symlinks resolved, `nil` when the path
    /// doesn't exist.
    static func canonical(_ url: URL) -> URL? {
        guard let resolved = realpath(url.path, nil) else { return nil }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved))
    }

    private static func nonEmpty(_ raw: Any?) -> String? {
        guard let text = raw as? String, !text.isEmpty else { return nil }
        return text
    }

    /// The person's name from `book`, and no name when there is only an email.
    /// A name made from the email counts from two words on.
    private static func certainName(_ name: String?, email: String?, in book: PeopleBook) -> String? {
        guard let known = book.name(of: PersonRef(name: name, email: email)) else { return nil }
        return known.isGuess && !known.text.contains(" ") ? nil : known.text
    }

    private static func attendees(_ raw: Any?, book: PeopleBook) -> [SessionRecord.Attendee] {
        guard let array = raw as? [[String: Any]] else { return [] }
        return array.map { attendee in
            let email = attendee["email"] as? String
            return SessionRecord.Attendee(
                name: certainName(attendee["name"] as? String, email: email, in: book),
                email: email,
                status: attendee["status"] as? String,
            )
        }
    }
}
