import SwiftUI

// MARK: - Model

/// The choice on the summaries step. The sheet owns it, so Continue can
/// write it into the config.
@Observable @MainActor
final class OnboardingSummariesModel {
    var detection: SummaryDetection?
    var choice: SummaryChoice = .none
    var keyProvider: APIKeyProvider = .openai
    var keyText = ""
    /// Providers that already have a key in the Keychain.
    var storedKeys: Set<APIKeyProvider> = []

    var options: [SummaryOption] {
        OnboardingPlan.summaryOptions(for: detection ?? .nothing)
    }

    /// An API key choice needs a key, typed now or stored before.
    var canContinue: Bool {
        guard detection != nil else { return false }
        guard choice == .apiKey else { return true }
        return storedKeys.contains(keyProvider)
            || !keyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func detect(
        services: OnboardingServices,
        config: AppConfig,
        initial: (SummaryDetection) -> SummaryChoice
    ) async {
        guard detection == nil else { return }
        keyProvider = APIKeyProvider(rawValue: config.llmBackend) ?? .openai
        let found = await services.summaries.detect(ollamaHost: config.ollamaHost)
        storedKeys = Set(APIKeyProvider.allCases.filter(services.hasAPIKey))
        detection = found
        choice = initial(found)
    }

    func apply(to config: inout AppConfig, services: OnboardingServices) {
        let key = keyText.trimmingCharacters(in: .whitespacesAndNewlines)
        if choice == .apiKey, !key.isEmpty {
            services.saveAPIKey(keyProvider, key)
            storedKeys.insert(keyProvider)
            keyText = ""
        }
        OnboardingPlan.apply(choice, keyProvider: keyProvider, detection: detection ?? .nothing, to: &config)
    }
}

// MARK: - View

/// Fifth step: who writes the summaries. Each row says where the transcript
/// goes, so a user sees what stays on this Mac and what goes to a company.
struct OnboardingSummariesView: View {
    @Bindable var model: OnboardingSummariesModel
    let services: OnboardingServices
    let config: AppConfig
    let initial: (SummaryDetection) -> SummaryChoice

    var body: some View {
        Group {
            if model.detection == nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Looking for summary services on this Mac…")
                        .foregroundStyle(.secondary)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .pageCard()
            } else {
                options
            }
        }
        .task { await model.detect(services: services, config: config, initial: initial) }
    }

    private var options: some View {
        VStack(spacing: 0) {
            ForEach(model.options) { option in
                optionRow(option)
                if option.choice == .apiKey, model.choice == .apiKey {
                    keyFields.padding([.horizontal, .bottom], 16).padding(.leading, 30)
                }
                if option.id != model.options.last?.id {
                    Divider().padding(.leading, 46)
                }
            }
        }
        .pageCard()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Summary service")
    }

    private func optionRow(_ option: SummaryOption) -> some View {
        let selected = model.choice == option.choice
        return Button {
            model.choice = option.choice
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(option.title).fontWeight(.semibold)
                    Text(option.note)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                PlaceBadge(place: option.place)
            }
            .padding(16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityValue(option.place.label)
    }

    private var keyFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Service", selection: $model.keyProvider) {
                ForEach(APIKeyProvider.allCases) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.segmented)
            .fixedSize()
            SecureField(keyPrompt, text: $model.keyText)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("\(model.keyProvider.displayName) API key")
            Text("The key is kept in the macOS Keychain.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var keyPrompt: String {
        model.storedKeys.contains(model.keyProvider)
            ? "A key is saved. Paste a new one to replace it."
            : "Paste your \(model.keyProvider.displayName) API key"
    }
}
