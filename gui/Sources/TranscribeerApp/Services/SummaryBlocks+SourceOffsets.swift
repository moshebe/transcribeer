import Foundation

extension SummaryBlocks {
    /// The UTF-16 offset in `markdown` where each block starts, so a double
    /// click on a block can open the editor there. A block whose first line
    /// is not found (a list that the split numbered again) gets the offset
    /// of the block before it.
    static func sourceOffsets(of blocks: [Block], in markdown: String) -> [Int] {
        let source = markdown as NSString
        var cursor = 0
        return blocks.map { block in
            let firstLine = block.text.components(separatedBy: "\n").first ?? ""
            let body = firstLine.replacingOccurrences(
                of: #"^\s*(?:[-*+]|\d{1,9}[.)]|#{1,6})?\s*"#, with: "", options: .regularExpression,
            )
            guard !body.isEmpty else { return cursor }
            let searchRange = NSRange(location: cursor, length: source.length - cursor)
            let found = source.range(of: body, range: searchRange)
            guard found.location != NSNotFound else { return cursor }
            cursor = source.lineRange(for: NSRange(location: found.location, length: 0)).location
            return cursor
        }
    }
}
