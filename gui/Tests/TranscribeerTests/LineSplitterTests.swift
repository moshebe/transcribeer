import Foundation
import Testing
@testable import TranscribeerApp

struct LineSplitterTests {
    @Test("Lines come out whole when the chunks cut them anywhere")
    func chunks() {
        let splitter = LineSplitter()
        #expect(splitter.append(Data("{\"a\":1}\n{\"b".utf8)) == ["{\"a\":1}"])
        #expect(splitter.append(Data("\":2}\r\n\n".utf8)) == ["{\"b\":2}"])
        #expect(splitter.append(Data("last".utf8)).isEmpty)
        #expect(splitter.append(Data()) == ["last"])
        #expect(splitter.append(Data()).isEmpty)
    }

    @Test("A character cut between two chunks is not damaged")
    func splitCharacter() {
        let bytes = Array("שלום\n".utf8)
        let splitter = LineSplitter()
        #expect(splitter.append(Data(bytes[..<3])).isEmpty)
        #expect(splitter.append(Data(bytes[3...])) == ["שלום"])
    }
}
