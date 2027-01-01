import SwiftUI

/// The page the main window shows while a recording runs: time, title,
/// live levels, warnings, notes, Stop and Discard.
///
/// It takes plain values, so a test can draw it with fake levels.
/// `RecordingView` feeds it from the pipeline.
struct RecordingPage: View {
    let startedAt: Date
    /// When the user pressed Stop. The page then shows that it saves.
    let stoppedAt: Date?
    @Binding var title: String
    let notes: Binding<String>
    let mic: SourceLevel
    let system: SourceLevel
    let micDevice: String
    /// The meeting app that started the recording, or nil.
    let appName: String?
    let plan: String
    /// False while the window is hidden: the clock then does not tick.
    let isLive: Bool
    let onStop: () -> Void
    let onDiscard: () -> Void
    let onCommitTitle: () -> Void
    let onOpenAudioSettings: () -> Void
    let onOpenPrivacySettings: () -> Void
    let onChangePlan: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var titleFocused: Bool
    @State private var confirmsDiscard = false

    private var isStopping: Bool { stoppedAt != nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .bottom, spacing: 16) {
                        header
                        Spacer(minLength: 16)
                        actions
                    }
                    VStack(alignment: .leading, spacing: 16) {
                        header
                        actions
                    }
                }
                levelsCard
                notesSection
                planLine
            }
            .pageColumn()
            .padding(.top, 48)
            .padding(.bottom, 32)
        }
        .confirmationDialog(
            "Discard this recording?",
            isPresented: $confirmsDiscard,
            titleVisibility: .visible,
        ) {
            Button("Discard Recording", role: .destructive, action: onDiscard)
            Button("Keep Recording", role: .cancel) {}
        } message: {
            Text("The recording stops. Its audio and notes move to the Trash.")
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            stateLabel
            clock
            // Wraps a long title. Return still saves it (`onSubmit`).
            TextField("Untitled meeting", text: $title, axis: .vertical)
                .lineLimit(1...3)
                .textFieldStyle(.plain)
                .font(.title3.weight(.semibold))
                // Same side as the clock, in any script.
                .multilineTextAlignment(.leading)
                .frame(maxWidth: 560, alignment: .leading)
                .focused($titleFocused)
                .onSubmit(onCommitTitle)
                .onChange(of: titleFocused) { _, focused in
                    if !focused { onCommitTitle() }
                }
                .accessibilityLabel("Meeting title")
                .help("Edit the title")
            Text(subtitle)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(minWidth: 240, alignment: .leading)
    }

    @ViewBuilder
    private var stateLabel: some View {
        if isStopping {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Saving the recording…")
            }
            .font(.headline)
            .foregroundStyle(.secondary)
        } else {
            Label {
                Text("Recording")
            } icon: {
                Circle().fill(.red).frame(width: 9, height: 9)
            }
            .font(.headline)
            .foregroundStyle(.red)
        }
    }

    @ViewBuilder
    private var clock: some View {
        if let stoppedAt {
            clockText(stoppedAt.timeIntervalSince(startedAt))
        } else if isLive {
            TimelineView(.periodic(from: startedAt, by: 1)) { context in
                clockText(context.date.timeIntervalSince(startedAt))
            }
        } else {
            clockText(Date().timeIntervalSince(startedAt))
        }
    }

    private func clockText(_ seconds: TimeInterval) -> some View {
        Text(RecordingPageText.elapsed(seconds))
            .font(.system(size: 56, weight: .semibold).monospacedDigit())
            .lineLimit(1)
            .accessibilityLabel("Recording time")
            .accessibilityValue(RecordingPageText.spokenElapsed(seconds))
    }

    private var subtitle: String {
        let start = "Started \(startedAt.formatted(date: .omitted, time: .shortened))"
        guard let appName, !appName.isEmpty else { return start }
        return "\(appName) · \(start)"
    }

    private var actions: some View {
        HStack(spacing: 8) {
            Button("Discard…") { confirmsDiscard = true }
                .controlSize(.large)
                .help("Stop and move this recording to the Trash")
            Button(action: onStop) {
                Label("Stop and Save", systemImage: "stop.fill")
                    .padding(.horizontal, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .controlSize(.large)
            .help("Stop the recording and save it (⌘.)")
        }
        .disabled(isStopping)
        .fixedSize()
    }

    // MARK: - Levels

    private var levelsCard: some View {
        VStack(spacing: 0) {
            LevelRow(source: .microphone, detail: micDevice, level: mic, reduceMotion: reduceMotion)
            Divider()
            LevelRow(source: .system, detail: "Sound from this Mac", level: system, reduceMotion: reduceMotion)
            warning(for: .microphone, status: mic.status, action: micWarningAction)
            warning(for: .system, status: system.status, action: systemWarningAction)
        }
        .clipShape(RoundedRectangle(cornerRadius: PageStyle.cardRadius))
        .pageCard()
    }

    /// Audio that cannot be saved is a disk problem: no setting fixes it,
    /// so that warning has no button.
    private var micWarningAction: (title: String, run: () -> Void)? {
        mic.status == .silent ? ("Open Audio Settings", onOpenAudioSettings) : nil
    }

    private var systemWarningAction: (title: String, run: () -> Void)? {
        system.status == .silent ? ("Open Privacy Settings", onOpenPrivacySettings) : nil
    }

    @ViewBuilder
    private func warning(
        for source: RecordingPageText.Source,
        status: SourceLevelStatus,
        action: (title: String, run: () -> Void)?,
    ) -> some View {
        if let text = RecordingPageText.warning(status, source: source) {
            Divider()
            LevelWarningRow(
                title: text.title,
                detail: text.detail,
                isFailure: status == .notSaved,
                actionTitle: action?.title,
                action: action?.run ?? {},
            )
        }
    }

    // MARK: - Notes

    private var notesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Notes").font(.headline)
                Text("Used in the summary").font(.callout).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            NotesEditor(text: notes)
                .frame(minHeight: 160)
                .background(
                    Color(nsColor: .textBackgroundColor),
                    in: RoundedRectangle(cornerRadius: PageStyle.cardRadius),
                )
                .overlay(RoundedRectangle(cornerRadius: PageStyle.cardRadius).strokeBorder(.separator))
                .overlay(alignment: .topLeading) {
                    if notes.wrappedValue.isEmpty {
                        Text("Write while you listen")
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 21)
                            .padding(.vertical, 12)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityLabel("Notes")
                .accessibilityHint("Saved as you type. Used in the summary.")
        }
    }

    private var planLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(plan).foregroundStyle(.secondary)
            Button("Change", action: onChangePlan)
                .buttonStyle(.link)
                .help("Change what runs after a recording, in Settings")
        }
        .font(.callout)
    }
}

// MARK: - LevelRow

/// One source: name, device, meter and a short status.
private struct LevelRow: View {
    let source: RecordingPageText.Source
    let detail: String
    let level: SourceLevel
    let reduceMotion: Bool

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(source.title).font(.body.weight(.semibold))
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(width: 210, alignment: .leading)
            LevelMeter(fill: level.meter, color: meterColor)
                .animation(reduceMotion ? nil : .linear(duration: 0.1), value: level.meter)
            Text(RecordingPageText.status(level.status, source: source))
                .font(.callout)
                .foregroundStyle(level.status.needsAttention ? statusColor : .secondary)
                .frame(width: 90, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(source.meterLabel)
        .accessibilityValue(RecordingPageText.status(level.status, source: source))
    }

    private var meterColor: Color {
        switch level.status {
        case .good: .green
        case .quiet: .secondary
        case .silent: .orange
        case .notSaved: .red
        }
    }

    private var statusColor: Color {
        level.status == .notSaved ? .red : .orange
    }
}

// MARK: - LevelMeter

/// A flat bar. The fill width follows `fill` (0...1).
private struct LevelMeter: View {
    let fill: Double
    let color: Color

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(color)
                    .frame(width: proxy.size.width * min(max(fill, 0), 1))
            }
        }
        .frame(height: 10)
        .frame(minWidth: 120)
        .environment(\.layoutDirection, .leftToRight)
    }
}

// MARK: - LevelWarningRow

/// A source that is silent or cannot be saved: what is wrong, what to check,
/// and a button that opens the right settings.
private struct LevelWarningRow: View {
    let title: String
    let detail: String
    let isFailure: Bool
    let actionTitle: String?
    let action: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: isFailure ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(isFailure ? .red : .orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.semibold))
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            if let actionTitle {
                Button(actionTitle, action: action)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background((isFailure ? Color.red : Color.orange).opacity(0.12))
    }
}
