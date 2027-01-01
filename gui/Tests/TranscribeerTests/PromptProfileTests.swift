import Foundation
import Testing
@testable import TranscribeerApp

struct PromptProfileTests {
    @Test("Presets have non-empty content and unique ids")
    func presetsWellFormed() {
        let presets = PromptProfileManager.presets
        #expect(!presets.isEmpty)
        #expect(Set(presets.map(\.id)).count == presets.count)
        for preset in presets {
            #expect(!preset.title.isEmpty)
            #expect(!preset.content.isEmpty)
            #expect(preset.id != PromptProfileManager.defaultName)
        }
    }

    @Test("New-profile validation flags 'default' as reserved")
    func validationFlagsDefaultName() {
        // The new-profile sheet uses validationError to gate the Create button,
        // so 'default' must still be rejected there even though save() now
        // accepts it (to persist an override of the built-in prompt).
        #expect(PromptProfileManager.validationError(for: "default") != nil)
    }

    @Test("Rejects empty / whitespace name")
    func rejectsEmptyName() {
        #expect(throws: PromptProfileManager.ProfileError.self) {
            try PromptProfileManager.save(name: "  ", content: "x")
        }
    }

    @Test("Rejects path-unsafe characters")
    func rejectsPathUnsafeChars() {
        for bad in ["a/b", "x:y", "foo*", "../etc"] {
            #expect(throws: PromptProfileManager.ProfileError.self) {
                try PromptProfileManager.save(name: bad, content: "x")
            }
        }
    }

    @Test("Default profile is always first in the list")
    func defaultIsFirst() {
        let list = PromptProfileManager.listProfiles()
        #expect(list.first == PromptProfileManager.defaultName)
    }
}

// MARK: - Default profile

struct DefaultPromptProfileTests {
    @Test("A run with no profile uses the edited default prompt")
    func noProfileUsesDefaultOverride() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prompts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(SummarizationService.loadPromptProfile(nil, in: dir) == nil)

        try PromptProfileManager.save(name: PromptProfileManager.defaultName, content: "Edited", in: dir)
        #expect(SummarizationService.loadPromptProfile(nil, in: dir) == "Edited")
        #expect(SummarizationService.loadPromptProfile("default", in: dir) == "Edited")
    }
}
