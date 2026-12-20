import SwiftUI

/// Strip under the session header for the last failed pipeline run. Stays
/// until the user dismisses it or a later run of the same stage succeeds;
/// the transient toast is not enough for a failure the user may miss.
struct SessionFailureBanner: View {
    let failure: SessionFailure
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 2) {
                Text(failure.title)
                    .font(.system(size: 12, weight: .semibold))
                Text(failure.message)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(3)
            }
            Spacer(minLength: 8)
            Button("Dismiss", action: onDismiss)
                .controlSize(.small)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(Color.red.opacity(0.08))
    }
}
