import Foundation
import Testing

/// User defaults that live in memory only, one store for each instance.
///
/// A suite with a random name leaves a file in `~/Library/Preferences` on
/// each test run, also after `removePersistentDomain(forName:)`. So tests use
/// this class. `NSUserDefaults` reads and writes every type through the three
/// methods below.
final class MemoryDefaults: UserDefaults {
    private let lock = NSLock()
    private var values: [String: Any] = [:]

    /// `UserDefaults()` is the app's own domain; nothing here reads or writes it.
    override init?(suiteName: String?) {
        super.init(suiteName: suiteName)
    }

    /// The initializer fails only for a reserved suite name.
    static func make() throws -> MemoryDefaults {
        try #require(MemoryDefaults(suiteName: "transcribeer-memory-defaults"))
    }

    override func object(forKey defaultName: String) -> Any? {
        lock.withLock { values[defaultName] }
    }

    override func set(_ value: Any?, forKey defaultName: String) {
        willChangeValue(forKey: defaultName)
        lock.withLock { values[defaultName] = value }
        didChangeValue(forKey: defaultName)
    }

    override func removeObject(forKey defaultName: String) {
        set(nil, forKey: defaultName)
    }

    // Typed setters do not go through `set(_: Any?, forKey:)` in all cases.
    override func set(_ value: Bool, forKey defaultName: String) { set(value as Any?, forKey: defaultName) }
    override func set(_ value: Int, forKey defaultName: String) { set(value as Any?, forKey: defaultName) }
    override func set(_ value: Double, forKey defaultName: String) { set(value as Any?, forKey: defaultName) }
    override func set(_ value: Float, forKey defaultName: String) { set(value as Any?, forKey: defaultName) }
    override func set(_ url: URL?, forKey defaultName: String) { set(url as Any?, forKey: defaultName) }
}

struct MemoryDefaultsTests {
    @Test("Each store is empty at the start, keeps every type, and writes no file")
    func keepsValuesInMemory() throws {
        let defaults = try MemoryDefaults.make()
        defaults.set(true, forKey: "flag")
        defaults.set(7, forKey: "count")
        defaults.set("text", forKey: "name")
        defaults.set(["en", "he"], forKey: "list")
        #expect(defaults.bool(forKey: "flag"))
        #expect(defaults.integer(forKey: "count") == 7)
        #expect(defaults.string(forKey: "name") == "text")
        #expect(defaults.stringArray(forKey: "list") == ["en", "he"])
        defaults.removeObject(forKey: "name")
        #expect(defaults.string(forKey: "name") == nil)

        #expect(try MemoryDefaults.make().object(forKey: "flag") == nil)
        let suite = try #require(UserDefaults(suiteName: "transcribeer-memory-defaults"))
        #expect(suite.object(forKey: "flag") == nil, "nothing reaches the real defaults")
    }

    @Test("No test makes a defaults suite with a random name")
    func noRandomSuites() throws {
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let files = try #require(FileManager.default.enumerator(at: tests, includingPropertiesForKeys: nil))
        // In two parts, so this file does not match itself.
        let suite = "UserDefaults(suite" + "Name:"
        for case let file as URL in files where file.pathExtension == "swift" {
            guard file.lastPathComponent != "MemoryDefaults.swift" else { continue }
            let text = try String(contentsOf: file, encoding: .utf8)
            #expect(!text.contains(suite), "\(file.lastPathComponent): use MemoryDefaults.make()")
        }
    }
}
