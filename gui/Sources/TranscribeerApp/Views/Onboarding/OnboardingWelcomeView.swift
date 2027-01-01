import SwiftUI

/// First step: what the app does, and where the data goes.
struct OnboardingWelcomeView: View {
    private struct Point: Identifiable {
        let icon: String
        let title: String
        let detail: String
        var id: String { title }
    }

    private let points = [
        Point(
            icon: "waveform",
            title: "Records your meetings",
            detail: "Your voice from the microphone, the others from your Mac's sound. No bot joins the call."
        ),
        Point(
            icon: "text.alignleft",
            title: "Writes the transcript on this Mac",
            detail: "Free, and the audio does not leave your Mac. English and Hebrew."
        ),
        Point(
            icon: "sparkles",
            title: "Writes a short summary",
            detail: "With a service you choose in step 5, or not at all."
        ),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(points) { point in
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: point.icon)
                        .font(.title2)
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 30)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(point.title).fontWeight(.semibold)
                        Text(point.detail)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(16)
                .accessibilityElement(children: .combine)
                if point.id != points.last?.id {
                    Divider().padding(.leading, 60)
                }
            }
        }
        .pageCard()
    }
}
