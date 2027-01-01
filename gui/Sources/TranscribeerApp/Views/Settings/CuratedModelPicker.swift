import SwiftUI
import TranscribeerCore

// MARK: - CuratedModelPicker

/// A Picker that presents a hardcoded curated list for a specific language,
/// plus a "Custom…" option that reveals a freeform text field.
///
/// `downloader` is non-nil for Hebrew entries so we can show an install badge.
struct CuratedModelPicker: View {
    let label: String
    let language: String
    @Binding var selection: String
    /// Passed in for Hebrew entries to check `isInstalled`; nil for English.
    var downloader: HebrewModelDownloader?

    @State private var isCustom: Bool = false

    private static let customSentinel = "__custom__"

    private var curatedEntries: [CuratedModelEntry] {
        ModelCatalogService.curatedEntries(language: language)
    }

    private var pickerSelection: Binding<String> {
        Binding(
            get: {
                let isKnown = curatedEntries.contains(where: { $0.id == selection })
                return isKnown ? selection : Self.customSentinel
            },
            set: { newValue in
                if newValue == Self.customSentinel {
                    isCustom = true
                } else {
                    isCustom = false
                    selection = newValue
                }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker(label, selection: pickerSelection) {
                ForEach(curatedEntries) { entry in
                    CuratedModelRow(entry: entry, downloader: downloader).tag(entry.id)
                }
                Divider()
                Text("Custom…").tag(Self.customSentinel)
            }
            .pickerStyle(.menu)
            .onAppear {
                let isKnown = curatedEntries.contains(where: { $0.id == selection })
                isCustom = !isKnown && !selection.isEmpty
            }

            if isCustom {
                TextField("Model ID (e.g. owner/my-model)", text: $selection)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption.monospaced())
            }
        }
    }
}

// MARK: - CuratedModelRow

/// A picker row for a curated model showing display name, size, and install status.
private struct CuratedModelRow: View {
    let entry: CuratedModelEntry
    var downloader: HebrewModelDownloader?

    private var manifestEntry: ModelManifestEntry? {
        ModelManifest.all.first(where: { $0.id == entry.id })
    }

    private var isInstalled: Bool {
        guard let dl = downloader, let manifest = manifestEntry else { return false }
        return dl.isInstalled(manifest)
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(entry.displayName)
            Text(String(format: "%.1f GB", entry.sizeGB))
                .modifier(SettingsBadgeStyle(tint: .secondary))
            if entry.isRecommended {
                Text("recommended").modifier(SettingsBadgeStyle(tint: .accentColor))
            }
            if isInstalled {
                Text("installed").modifier(SettingsBadgeStyle(tint: .green))
            }
        }
    }
}
