import AppKit
import Foundation
import Testing
@testable import TranscribeerApp

/// The Prompts page must never lose typed text: not on a fast profile
/// switch, a page change, a window close or an app quit.
@MainActor
struct PromptProfileEditorTests {
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("prompt-editor-\(UUID().uuidString)")

    /// A long delay, so only an explicit save can write the file in a test.
    private func makeEditor() throws -> PromptProfileEditor {
        try PromptProfileManager.save(name: "standup", content: "Standup text", in: directory)
        try PromptProfileManager.save(name: "review", content: "Review text", in: directory)
        let editor = PromptProfileEditor(directory: directory, saveDelay: .seconds(60), usesTrash: false)
        editor.reload()
        return editor
    }

    private func onDisk(_ name: String) -> String? {
        PromptProfileManager.readContent(name: name, in: directory)
    }

    @Test("A profile switch right after typing saves the text")
    func switchSavesPendingText() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let editor = try makeEditor()
        editor.select("standup")
        editor.edit("Standup text, edited")
        #expect(editor.saveState == .pending)
        #expect(onDisk("standup") == "Standup text")

        editor.select("review")
        #expect(onDisk("standup") == "Standup text, edited")
        #expect(editor.text == "Review text")
        #expect(editor.saveState == .saved)

        editor.select("standup")
        #expect(editor.text == "Standup text, edited")
    }

    @Test("When the save fails, a switch does not replace the unsaved text")
    func failedSaveKeepsText() throws {
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
            try? FileManager.default.removeItem(at: directory)
        }
        let editor = try makeEditor()
        editor.select("standup")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        editor.edit("Only in the editor")
        editor.select("review")
        #expect(editor.selection == "standup")
        #expect(editor.text == "Only in the editor")
        #expect(editor.errorMessage != nil)

        editor.reload(select: "review")
        #expect(editor.text == "Only in the editor")

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
        editor.select("review")
        #expect(onDisk("standup") == "Only in the editor")
        #expect(editor.text == "Review text")
    }

    @Test("Flush saves the text, as on a page change or a window close")
    func flushSavesPendingText() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let editor = try makeEditor()
        editor.select("review")
        editor.edit("Review text with more")
        editor.flush()
        #expect(onDisk("review") == "Review text with more")
        #expect(editor.saveState == .saved)
    }

    @Test("App quit saves the text")
    func quitSavesPendingText() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let editor = try makeEditor()
        editor.select("review")
        editor.edit("Typed just before quit")
        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)
        #expect(onDisk("review") == "Typed just before quit")
    }

    @Test("Typing saves by itself after a pause")
    func debouncedSave() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try PromptProfileManager.save(name: "standup", content: "Standup text", in: directory)
        let editor = PromptProfileEditor(directory: directory, saveDelay: .milliseconds(20), usesTrash: false)
        editor.reload(select: "standup")
        editor.edit("Saved after a pause")
        for _ in 0..<6_000 where editor.saveState != .saved {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(onDisk("standup") == "Saved after a pause")
    }

    @Test("Showing default does not write it; an edit makes the user's own default")
    func defaultOverride() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let editor = try makeEditor()
        #expect(editor.isDefaultSelected)
        #expect(editor.text == SummarizationService.defaultPrompt)
        editor.flush()
        #expect(!PromptProfileManager.hasDefaultOverride(in: directory))
        #expect(editor.showsBuiltInDefault)

        editor.edit("My default")
        editor.select("review")
        #expect(onDisk("default") == "My default")
        editor.select("default")
        #expect(editor.hasDefaultOverride)
        #expect(editor.canReset)
    }

    @Test("Reset brings back the built-in default")
    func resetDefault() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let editor = try makeEditor()
        editor.edit("My default")
        editor.flush()
        let loads = editor.loadCount
        try editor.deleteOrReset()
        #expect(!PromptProfileManager.hasDefaultOverride(in: directory))
        #expect(editor.text == SummarizationService.defaultPrompt)
        #expect(editor.selection == PromptProfileManager.defaultName)
        // A new document: the text view drops the undo history of the old text.
        #expect(editor.loadCount > loads)
    }

    @Test("Delete removes the profile and selects default")
    func deleteProfile() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let editor = try makeEditor()
        editor.select("review")
        editor.edit("Unsaved edit")
        try editor.deleteOrReset()
        #expect(onDisk("review") == nil)
        #expect(!editor.profiles.contains("review"))
        #expect(editor.selection == PromptProfileManager.defaultName)
    }

    @Test("Rename keeps the text, including an unsaved edit")
    func renameProfile() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let editor = try makeEditor()
        editor.select("review")
        editor.edit("Review text, changed")
        try editor.rename(to: "  design review ")
        #expect(editor.selection == "design review")
        #expect(onDisk("design review") == "Review text, changed")
        #expect(onDisk("review") == nil)
        #expect(throws: PromptProfileManager.ProfileError.self) { try editor.rename(to: "standup") }
        #expect(onDisk("standup") == "Standup text")
    }

    @Test("Duplicate copies the current text under a free name")
    func duplicateProfile() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let editor = try makeEditor()
        editor.select("standup")
        editor.edit("Standup, not saved yet")
        #expect(try editor.duplicate() == "standup copy")
        #expect(try editor.duplicate() == "standup copy copy")
        editor.select("standup")
        #expect(try editor.duplicate() == "standup copy 2")
        #expect(onDisk("standup copy 2") == "Standup, not saved yet")
        #expect(onDisk("standup") == "Standup, not saved yet")
    }

    @Test("default cannot be renamed")
    func defaultCannotBeRenamed() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let editor = try makeEditor()
        #expect(throws: PromptProfileManager.ProfileError.self) { try editor.rename(to: "main") }
    }

    @Test("A new profile is created and selected")
    func createProfile() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let editor = try makeEditor()
        try editor.create(name: "retro", content: "Retro text")
        #expect(editor.selection == "retro")
        #expect(editor.text == "Retro text")
        #expect(editor.profiles == ["default", "retro", "review", "standup"])
    }
}
