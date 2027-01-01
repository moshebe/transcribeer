import SwiftUI

/// Fourth step: the two permissions a recording needs. Each row says in one
/// sentence why, before macOS asks. A refused permission never blocks the
/// setup; the row says what will not work and how to turn it on later.
struct OnboardingPermissionsView: View {
    let permissions: any OnboardingPermissionSource

    @State private var asking: PermissionKind?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 0) {
                ForEach(OnboardingPermissionAdvice.kinds, id: \.self) { kind in
                    row(kind)
                    if kind != OnboardingPermissionAdvice.kinds.last {
                        Divider().padding(.leading, 60)
                    }
                }
            }
            .pageCard()
            Text("Transcribeer never records by itself: you start each recording, or turn on auto-record in Settings.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { permissions.startWatching() }
        .onDisappear { permissions.stopWatching() }
    }

    private func row(_ kind: PermissionKind) -> some View {
        let advice = OnboardingPermissionAdvice.advice(for: kind, status: permissions.status(for: kind))
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: PermissionsCatalog.requirement(for: kind)?.icon ?? "questionmark")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 30)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(advice.title).fontWeight(.semibold)
                    Text(advice.reason)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                trailing(kind, advice: advice)
            }
            if let fallback = advice.fallback {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    Text(fallback)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                .padding(.leading, 44)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(16)
    }

    @ViewBuilder
    private func trailing(_ kind: PermissionKind, advice: PermissionAdvice) -> some View {
        if advice.isGranted {
            Label(advice.statusText, systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        } else if asking == kind {
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel("Waiting for macOS")
        } else if let action = advice.actionTitle {
            Button(action) {
                Task {
                    asking = kind
                    await permissions.request(kind)
                    asking = nil
                }
            }
            .accessibilityHint(advice.reason)
        }
    }
}
