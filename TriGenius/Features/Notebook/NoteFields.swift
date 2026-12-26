import SwiftUI

// MARK: - Note fields
//
// The notebook's in-place editing. A field commits on return, on losing the focus and on
// leaving the page, and only what the athlete really changed.

struct NoteField: View {
    let prompt: String
    let text: String?
    /// Whether the field takes one new entry after the other instead of showing one.
    var adds = false
    /// Offers a swipe to delete.
    var delete: (() -> Void)?
    /// The trimmed text, nil when the athlete emptied the field.
    let commit: (String?) -> Void

    @State private var draft: String
    /// The stored text the draft started from.
    @State private var base: String
    @FocusState private var isFocused: Bool
    @Environment(\.scenePhase) private var scenePhase

    init(_ prompt: String, text: String?, adds: Bool = false, delete: (() -> Void)? = nil, commit: @escaping (String?) -> Void) {
        self.prompt = prompt
        self.text = text
        self.adds = adds
        self.delete = delete
        self.commit = commit
        _draft = State(initialValue: text ?? "")
        _base = State(initialValue: text ?? "")
    }

    var body: some View {
        // A growing field keeps its text when a focused one is emptied for the next entry.
        TextField(prompt, text: $draft, axis: adds ? .horizontal : .vertical)
            .focused($isFocused)
            .submitLabel(adds ? .next : .done)
            .onSubmit(finish)
            .onChange(of: draft) { old, new in returnKey(old, new) }
            .onChange(of: isFocused) { if !isFocused { save() } }
            .onChange(of: scenePhase) {
                // Control Center or a call makes the app inactive in the middle of typing, and
                // saving ends an entry being added.
                if scenePhase == .background || (scenePhase == .inactive && !adds) { save() }
            }
            .onChange(of: text) {
                // The coach or another device changed it: a draft in progress stays.
                if draft == base { draft = text ?? "" }
                base = text ?? ""
            }
            .onDisappear(perform: save)
            .swipeActions(allowsFullSwipe: true) {
                if let delete {
                    Button("Delete", systemImage: "trash", role: .destructive) {
                        draft = base
                        withAnimation { delete() }
                    }
                }
            }
    }

    /// On iOS the return key of a growing text field types a line break; here it ends the entry.
    private func returnKey(_ old: String, _ new: String) {
        guard new.filter(\.isNewline).count > old.filter(\.isNewline).count else { return }
        if new.last?.isNewline == true {
            draft = String(new.dropLast())
        } else if new.count == old.count + 1 {
            draft = old
        } else {
            return
        }
        // The text view still writes its line break back in this update.
        Task { finish() }
    }

    private func finish() {
        let goesOn = adds && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        save()
        isFocused = goesOn
    }

    private func save() {
        guard draft != base else { return }
        let entry = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if adds { draft = "" } else { base = entry; draft = entry }
        if !(adds && entry.isEmpty) { commit(entry.isEmpty ? nil : entry) }
    }
}

/// A list of notes, each edited where it stands, and a field for the next one.
struct NoteList: View {
    let entries: [String]
    let add: String
    /// Replaces an entry, adds one (first nil) or removes one (second nil).
    let change: (String?, String?) -> Void

    var body: some View {
        ForEach(entries.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }, id: \.self) { entry in
            NoteField(add, text: entry, delete: { change(entry, nil) }) { change(entry, $0) }
        }
        NoteField(add, text: nil, adds: true) { new in withAnimation { change(nil, new) } }
    }
}

/// A picker over fixed values for a field the coach fills with free text: what it wrote
/// beyond them stays on offer until the athlete picks something else.
struct StoredChoicePicker: View {
    let title: String
    let none: String
    let options: [String]
    let stored: String?
    /// The option a stored text means, if any.
    let known: (String) -> String?
    let choose: (String?) -> Void

    private var current: String? { stored.map { known($0) ?? $0 } }

    var body: some View {
        Picker(title, selection: Binding(get: { current }, set: { if $0 != current { choose($0) } })) {
            Text(none).tag(String?.none)
            ForEach(options + [current].compactMap { $0 }.filter { !options.contains($0) }, id: \.self) {
                Text($0.prefix(1).uppercased() + $0.dropFirst()).tag(Optional($0))
            }
        }
    }
}
