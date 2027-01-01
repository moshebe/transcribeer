import SwiftUI

/// A horizontal level meter of 20 segments: green for speech, orange for
/// loud and red for too loud. Built to be used again by the recording page.
struct AudioLevelMeter: View {
    /// 0…1.
    let level: Float
    let label: String

    static let segments = 20

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<Self.segments, id: \.self) { index in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(index < litSegments ? Self.color(segment: index) : Color.secondary.opacity(0.18))
            }
        }
        .frame(height: 10)
        .animation(.linear(duration: 0.08), value: litSegments)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(Self.accessibilityValue(level))
    }

    private var litSegments: Int { Self.litSegments(level) }

    /// How many segments a level lights. A quiet but real sound lights at
    /// least one, so the user sees that something arrives.
    static func litSegments(_ level: Float) -> Int {
        let clamped = min(max(level, 0), 1)
        guard clamped > 0.01 else { return 0 }
        return max(1, Int((clamped * Float(segments)).rounded()))
    }

    static func accessibilityValue(_ level: Float) -> String {
        switch level {
        case ..<0.02: "Silent"
        case ..<SoundLevelThreshold.heard: "Quiet"
        case ..<0.85: "Good"
        default: "Very loud"
        }
    }

    private static func color(segment: Int) -> Color {
        switch segment {
        case ..<14: .green
        case ..<18: .orange
        default: .red
        }
    }
}
