import SwiftUI
import TranscribeerSessions

/// People page: the people of all meetings. First the entries that may be
/// one person, each with a question; then everyone, to rename, join or
/// separate. Each change is saved at once and counts for every meeting.
struct PeopleSettingsView: View {
    let sessionsDir: String
    let directory: PeopleDirectory

    @State private var book: PeopleBook
    /// Bumped when people or meetings changed: the page reads them again.
    @State private var changes = 0
    @State private var search = ""
    @State private var renaming: PeopleBook.Person?
    @State private var newName = ""
    @State private var saveFailed = false

    init(sessionsDir: String, directory: PeopleDirectory = .shared) {
        self.sessionsDir = sessionsDir
        self.directory = directory
        _book = State(initialValue: directory.book)
    }

    private var shown: [PeopleBook.Person] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let people = Self.byName(book.people)
        guard !query.isEmpty else { return people }
        return people.filter { person in
            ([person.label] + person.keys.map(book.spelling)).contains { $0.localizedStandardContains(query) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !book.suggestions.isEmpty { suggestions }
            TextField("Search people", text: $search)
                .textFieldStyle(.roundedBorder)
            list
            if saveFailed {
                Text("The change could not be saved.").foregroundStyle(.red)
            }
        }
        .padding(.horizontal, SettingsLayout.formInset)
        .padding(.bottom, 20)
        .frame(maxWidth: SettingsLayout.columnWidth)
        .frame(maxWidth: .infinity)
        .task(id: changes) { await reload() }
        .onReceive(NotificationCenter.default.publisher(for: PeopleDirectory.didChangeNotification)) { _ in
            book = directory.book
            changes += 1
        }
        .alert("Rename Person", isPresented: Binding(
            get: { renaming != nil },
            set: { if !$0 { renaming = nil } },
        )) {
            TextField("Name", text: $newName)
            Button("Rename") {
                let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                if let renaming, !name.isEmpty { change { $0.rename(renaming.id, to: name) } }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        } message: {
            Text("The new name is used in every meeting with this person, and in the next summaries.")
        }
    }

    // MARK: - Same person?

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Same person?")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(book.suggestions) { suggestion in
                        row(suggestion)
                        if suggestion.id != book.suggestions.last?.id { Divider() }
                    }
                }
            }
            .frame(maxHeight: 150)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .pageCard()
    }

    private func row(_ suggestion: PeopleBook.Suggestion) -> some View {
        HStack(spacing: 10) {
            PersonText(person: suggestion.source, detail: PeopleText.shortDetail(suggestion.source))
            Image(systemName: "arrow.left.arrow.right")
                .foregroundStyle(.secondary)
                .accessibilityLabel("and")
            PersonText(person: suggestion.target, detail: PeopleText.shortDetail(suggestion.target))
            Button("Different") { change { $0.markDifferent(suggestion.source.id, suggestion.target.id) } }
                .help("Keep them apart, and do not ask again")
            Button("Same Person") { change { $0.join(suggestion.source, into: suggestion.target) } }
                .help("Join them as \(suggestion.target.name)")
        }
        .controlSize(.small)
    }

    // MARK: - Everyone

    private var list: some View {
        List {
            ForEach(shown) { person in
                HStack {
                    PersonText(person: person, detail: PeopleText.detail(person, book: book))
                    menu(person)
                }
                .padding(.vertical, 2)
            }
            if shown.isEmpty {
                Text(book.people.isEmpty
                    ? "No people yet. They come from your calendar and from Zoom."
                    : "No one matches.")
                    .foregroundStyle(.secondary)
            }
        }
        .listStyle(.bordered(alternatesRowBackgrounds: true))
    }

    private func menu(_ person: PeopleBook.Person) -> some View {
        Menu {
            Button("Rename…") {
                newName = person.name
                renaming = person
            }
            Menu("Same Person As") {
                ForEach(shownForJoin(person)) { other in
                    Button(other.label) { change { $0.join(person, into: other) } }
                }
            }
            if person.keys.count > 1 {
                Divider()
                ForEach(person.keys.dropFirst(), id: \.self) { key in
                    Button("Separate \(book.spelling(ofKey: key))") { change { $0.separate(key, from: person) } }
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Actions for \(person.label)")
    }

    private func shownForJoin(_ person: PeopleBook.Person) -> [PeopleBook.Person] {
        Self.byName(book.people.filter { $0.id != person.id })
    }

    private static func byName(_ people: [PeopleBook.Person]) -> [PeopleBook.Person] {
        people.sorted { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }
    }

    private func reload() async {
        let (directory, folder) = (directory, sessionsDir)
        await Task.detached(priority: .userInitiated) { directory.load(sessionsDir: folder) }.value
        if !Task.isCancelled { book = directory.book }
    }

    private func change(_ edit: (inout PeopleChoices) -> Void) {
        saveFailed = !directory.change(edit)
    }
}

/// A person's name, the other entries joined with it, and the number of meetings.
private struct PersonText: View {
    let person: PeopleBook.Person
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            DirectionalText(person.name).lineLimit(1)
            Text(detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(detail)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Strings of the people views, kept apart so tests can check them.
enum PeopleText {
    static func meetings(_ count: Int) -> String {
        count == 1 ? "1 meeting" : "\(count) meetings"
    }

    /// The email, which tells two people with one name apart; else the meetings.
    static func shortDetail(_ person: PeopleBook.Person) -> String {
        person.emails.first ?? meetings(person.meetings)
    }

    /// "dana@example.com, Dana · 3 meetings".
    static func detail(_ person: PeopleBook.Person, book: PeopleBook) -> String {
        let entries = person.keys.map(book.spelling).filter { $0 != person.name }
        return [entries.joined(separator: ", "), meetings(person.meetings)]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}
