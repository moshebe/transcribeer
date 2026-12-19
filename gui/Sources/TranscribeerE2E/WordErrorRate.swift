import Foundation

/// Word error rate: (substitutions + deletions + insertions) / reference words.
///
/// Deterministic on purpose. Both texts are normalized the same way, then
/// compared with a word-level Levenshtein distance. No LLM judge, no fuzzy
/// matching, so a WER number means the same thing on every machine.
enum WordErrorRate {
    /// WER of `hypothesis` against `reference`. An empty reference gives 0
    /// for an empty hypothesis and 1 otherwise, so the result stays finite.
    static func compute(reference: String, hypothesis: String) -> Double {
        let ref = words(reference)
        let hyp = words(hypothesis)
        guard !ref.isEmpty else { return hyp.isEmpty ? 0 : 1 }
        return Double(editDistance(ref, hyp)) / Double(ref.count)
    }

    /// Lowercase words with punctuation and symbols removed.
    ///
    /// Punctuation becomes a word break, so "יושב-ראש" and "יושב ראש" give the
    /// same words. Combining marks (Hebrew niqqud, accents) are dropped.
    static func words(_ text: String) -> [String] {
        var cleaned = String.UnicodeScalarView()
        for scalar in text.lowercased().unicodeScalars {
            switch scalar.properties.generalCategory {
            case .nonspacingMark, .spacingMark, .enclosingMark:
                continue
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                 .decimalNumber, .letterNumber, .otherNumber:
                cleaned.append(scalar)
            default:
                cleaned.append(" ")
            }
        }
        return String(cleaned).split(separator: " ").map(String.init)
    }

    /// Word-level Levenshtein distance with unit costs.
    static func editDistance(_ ref: [String], _ hyp: [String]) -> Int {
        guard !hyp.isEmpty else { return ref.count }
        var previous = Array(0...hyp.count)
        var current = [Int](repeating: 0, count: hyp.count + 1)
        for (i, refWord) in ref.enumerated() {
            current[0] = i + 1
            for (j, hypWord) in hyp.enumerated() {
                let substitution = previous[j] + (refWord == hypWord ? 0 : 1)
                current[j + 1] = min(substitution, previous[j + 1] + 1, current[j] + 1)
            }
            swap(&previous, &current)
        }
        return previous[hyp.count]
    }
}
