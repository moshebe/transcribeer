import Foundation
import SwiftUI

/// A summary or transcript as blocks with styled text, ready to write as HTML,
/// RTF, plain text, Slack text or PDF. Each block knows its own direction, so a
/// Hebrew paragraph and an English one in the same document both read right.
struct ShareDocument: Equatable {
    /// Title, date and people for the top of a PDF. Copy leaves them out.
    var header: Header?
    var blocks: [ShareBlock]

    struct Header: Equatable {
        var title: String
        /// Date and duration, then people. Each one is a line under the title.
        var lines: [String]
    }
}

/// One block of a shared document.
enum ShareBlock: Equatable {
    case heading(level: Int, ShareText)
    case paragraph(ShareText)
    case list(ShareList)
    case table(ShareTable)
    case quote([ShareText])
    case code(String)
    case rule
}

/// Text with inline styles and the direction of its paragraph.
struct ShareText: Equatable {
    var runs: [ShareRun]
    var direction: LayoutDirection

    var plain: String { runs.map(\.text).joined() }
    var isRightToLeft: Bool { direction == .rightToLeft }
}

struct ShareRun: Equatable {
    var text: String
    var style: Style = []
    var link: URL?

    struct Style: OptionSet, Hashable {
        let rawValue: Int
        static let bold = Self(rawValue: 1 << 0)
        static let italic = Self(rawValue: 1 << 1)
        static let code = Self(rawValue: 1 << 2)
        static let strike = Self(rawValue: 1 << 3)
        /// Gray text, for transcript times.
        static let secondary = Self(rawValue: 1 << 4)
        /// A speaker name that is isolated from the words next to it.
        static let isolated = Self(rawValue: 1 << 5)
    }
}

struct ShareList: Equatable {
    var ordered: Bool
    var start: Int
    var items: [ShareListItem]

    /// The side the list sits on: the side of its first item.
    var direction: LayoutDirection { items.first?.text.direction ?? .leftToRight }
}

struct ShareListItem: Equatable {
    enum Check: Equatable { case none, open, done }

    var check: Check = .none
    var text: ShareText
    var children: [ShareList] = []
}

struct ShareTable: Equatable {
    var header: [ShareText]
    var rows: [[ShareText]]

    var direction: LayoutDirection { header.first?.direction ?? .leftToRight }
}

// MARK: - Direction

extension ShareDocument {
    /// Direction marks and isolates that a shared text must not carry: a plain
    /// text target shows some of them as boxes, and search misses words.
    static let invisibleMarks: Set<Character> = [
        "\u{200E}", "\u{200F}", "\u{202A}", "\u{202B}", "\u{202C}", "\u{202D}", "\u{202E}",
        "\u{2066}", "\u{2067}", "\u{2068}", "\u{2069}", "\u{061C}",
    ]

    static func removingMarks(_ text: String) -> String {
        text.contains(where: invisibleMarks.contains) ? String(text.filter { !invisibleMarks.contains($0) }) : text
    }

    /// The same rule as the summary page (`SummaryBlocks`): in a mostly Hebrew
    /// document, a paragraph that starts in Hebrew is right to left even with
    /// many English terms; otherwise the script with more letters wins.
    static func direction(of text: String, rightToLeftDocument: Bool) -> LayoutDirection {
        if rightToLeftDocument, TextDirection.startsRightToLeft(text) { return .rightToLeft }
        return TextDirection.paragraphDirection(text)
    }
}
