import SwiftUI

// MARK: - Hard limits

struct LimitRow: View {
    let limit: HardLimit

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.m) {
            Image(systemName: limit.sport.icon).foregroundStyle(limit.sport.color).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                switch limit.entry {
                case .limitation(let limitation):
                    Text(limitation.item)
                    if let reason = limitation.reason { detail(reason) }
                case .injury(let injury):
                    Text(injury.injury)
                    detail(injury.impact)
                }
            }
        }
    }

    private func detail(_ text: String) -> some View {
        Text(text).font(.subheadline).foregroundStyle(.secondary)
    }
}

/// A hard limit being written; `original` is the stored one it replaces.
struct LimitDraft: Identifiable {
    enum Kind: CaseIterable { case limitation, injury }

    let id = UUID()
    let original: HardLimit?
    var sport: SportFamily
    var kind = Kind.limitation
    var text = ""
    var detail = ""

    init(sport: SportFamily) {
        original = nil
        self.sport = sport
    }

    init(_ limit: HardLimit) {
        original = limit
        sport = limit.sport
        switch limit.entry {
        case .limitation(let l): (text, detail) = (l.item, l.reason ?? "")
        case .injury(let i): (kind, text, detail) = (.injury, i.injury, i.impact)
        }
    }

    /// The limit as it would be stored; nil while something it needs is missing.
    var limit: HardLimit? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, kind == .limitation || !detail.isEmpty else { return nil }
        return HardLimit(sport: sport, entry: kind == .injury
            ? .injury(InjuryImpact(injury: text, impact: detail))
            : .limitation(Limitation(item: text, reason: detail.isEmpty ? nil : detail)))
    }
}

struct LimitEditorSheet: View {
    @ObservedObject var memory: CoachMemory
    @State var draft: LimitDraft
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Kind", selection: $draft.kind) {
                        Text("Limit").tag(LimitDraft.Kind.limitation)
                        Text("Injury").tag(LimitDraft.Kind.injury)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                Section {
                    Picker("Sport", selection: $draft.sport) {
                        ForEach(SportFamily.selectable) { Label($0.displayName, systemImage: $0.icon).tag($0) }
                    }
                }
                Section(draft.kind == .injury ? "What is hurt?" : "What must your coach never plan?") {
                    TextField(draft.kind == .injury ? "e.g. Left Achilles tendon" : "e.g. Swimming in open water",
                              text: $draft.text, axis: .vertical)
                }
                Section(draft.kind == .injury ? "What does it rule out right now?" : "Why? (optional)") {
                    TextField(draft.kind == .injury ? "e.g. No hills, no intervals" : "e.g. No safe place nearby",
                              text: $draft.detail, axis: .vertical)
                }
                if let original = draft.original {
                    Button(draft.original?.entry.injury == nil ? "Delete Limit" : "Healed, Delete Injury", role: .destructive) {
                        memory.replaceLimit(original, with: nil)
                        dismiss()
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(draft.original == nil ? "New Hard Limit" : "Hard Limit")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", systemImage: "checkmark") {
                        memory.replaceLimit(draft.original, with: draft.limit)
                        dismiss()
                    }
                    .disabled(draft.limit == nil)
                }
            }
        }
    }
}
