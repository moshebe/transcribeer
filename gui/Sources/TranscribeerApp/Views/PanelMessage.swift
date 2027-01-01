import SwiftUI

/// What a tab shows when it has no text: what the state is, why, and the
/// buttons that change it.
struct PanelMessage<Actions: View>: View {
    let title: String
    let detail: String
    var isFailure = false
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(spacing: 8) {
            Text(title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(isFailure ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                .accessibilityAddTraits(.isHeader)
            Text(detail)
                .font(.body)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            HStack(spacing: 8) { actions }
                .padding(.top, 8)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 420)
        .padding(PageStyle.gutter)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
