import Darwin
import Foundation
import TranscribeerSessions

/// What `stat` says about the session folder and about each file a History
/// row is made from. Two equal stamps mean the row would be the same.
struct SessionFolderStamp: Equatable, Sendable {
    struct File: Equatable, Sendable {
        let inode: UInt64
        let size: Int64
        let seconds: Int
        let nanoseconds: Int
    }

    /// The folder first, then one entry per name in `SessionFolders.rowFiles`;
    /// `nil` for a file that is not there.
    let files: [File?]
}

/// Reads the session folders in the sessions folder.
enum SessionFolders {
    /// Files a History row reads (`SessionManager.sessionRow`). The tag rules
    /// read `meta.json` only.
    static let rowFiles = [SessionFiles.metaFile, "transcript.txt", "summary.md", "description.txt"]
        + SessionFiles.audioFiles

    /// Subfolders of `dir`, hidden ones skipped. Empty when `dir` is missing.
    /// Paths start with `dir` as given (no symlink resolved), so they match
    /// the paths the pipeline builds from the same setting.
    static func list(_ dir: URL) -> [URL] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        return names.filter { !$0.hasPrefix(".") }.compactMap { name in
            var info = stat()
            let child = dir.appendingPathComponent(name, isDirectory: true)
            guard stat(child.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
            return child
        }
    }

    /// Stamp of `dir`: a few `stat` calls, no file is opened. `nil` when the
    /// folder is gone.
    ///
    /// A file written in place changes its date and size. A file written
    /// atomically gets a new inode. An added or deleted file changes the
    /// folder date. So a change made by hand is seen too.
    static func stamp(of dir: URL) -> SessionFolderStamp? {
        guard let folder = fileStamp(dir.path) else { return nil }
        let files = rowFiles.map { fileStamp(dir.appendingPathComponent($0).path) }
        return SessionFolderStamp(files: [folder] + files)
    }

    static func fileStamp(_ path: String) -> SessionFolderStamp.File? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return .init(
            inode: UInt64(info.st_ino),
            size: Int64(info.st_size),
            seconds: info.st_mtimespec.tv_sec,
            nanoseconds: info.st_mtimespec.tv_nsec,
        )
    }
}
