import SwiftUI
import UniformTypeIdentifiers

// MARK: - Memory Debug View

struct MemoryDebugView: View {
    @ObservedObject var memory: CoachMemory
    @State private var didCopy = false
    @State private var showImporter = false
    @State private var importStatus: String?
    @State private var importFailed = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("File path")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(memory.storageFilePath)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)

                if let importStatus {
                    Label(importStatus, systemImage: importFailed ? "exclamationmark.triangle.fill" : "checkmark.circle")
                        .foregroundStyle(importFailed ? .orange : .green)
                        .font(.caption)
                }

                Divider()

                Text(memory.prettyPrintedJSON)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding()
        }
        .navigationTitle("coach_memory.json")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            Button {
                showImporter = true
            } label: {
                Label("Import", systemImage: "square.and.arrow.down")
            }
            Button {
                Clipboard.copy(memory.prettyPrintedJSON)
                didCopy = true
            } label: {
                Label(didCopy ? "Copied" : "Copy",
                      systemImage: didCopy ? "checkmark" : "doc.on.doc")
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
            handleImport(result)
        }
    }

    /// Replace the whole profile from a picked `coach_memory.json`, then seed any
    /// performance scalars it carries (FTP, CSS, …) into the metric time series —
    /// `UserProfile.toDict()` no longer persists those, so they'd be lost otherwise.
    private func handleImport(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                try memory.importJSON(data)
                let metrics = DataSyncCoordinator.metrics(fromProfile: memory.userProfile, date: Date())
                TrainingDataStore.shared.ingestMetrics(metrics)
                importFailed = false
                importStatus = "Imported \(url.lastPathComponent)."
            } catch {
                importFailed = true
                importStatus = error.localizedDescription
            }
        case .failure(let error):
            importFailed = true
            importStatus = error.localizedDescription
        }
    }
}

// MARK: - Reports Debug View

/// Lists the locally-filed chat reports with Copy (all reports as text) and a
/// Reset that wipes them — mirroring the coach_memory.json storage screen.
struct ReportsDebugView: View {
    @ObservedObject private var store = ReportStore.shared
    @State private var didCopy = false
    @State private var showResetConfirm = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("File path")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(store.storageFilePath)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)

                Divider()

                if store.isEmpty {
                    Text("No reports filed yet. Use the report button in the chat to capture a conversation.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(store.reports.count) report\(store.reports.count == 1 ? "" : "s")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(store.exportText)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding()
        }
        .navigationTitle("Reports")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            Button(role: .destructive) {
                showResetConfirm = true
            } label: {
                Label("Reset", systemImage: "trash")
            }
            .disabled(store.isEmpty)
            Button {
                Clipboard.copy(store.prettyPrintedJSON)
                didCopy = true
            } label: {
                Label(didCopy ? "Copied" : "Copy",
                      systemImage: didCopy ? "checkmark" : "doc.on.doc")
            }
            .disabled(store.isEmpty)
        }
        .alert("Delete all reports?", isPresented: $showResetConfirm) {
            Button("Delete", role: .destructive) { store.deleteAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All locally-filed reports will be permanently deleted.")
        }
    }
}
