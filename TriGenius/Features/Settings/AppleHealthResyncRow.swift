import SwiftUI

// MARK: - Re-sync Section

/// Apple Health's "Re-sync" row: re-reads every workout it can see, recomputing
/// each activity in place.
struct AppleHealthResyncRow: View {
    @State private var isWorking = false
    @State private var statusMessage: String?
    @State private var isError = false

    var body: some View {
        Group {
            Button {
                Task { await runResync() }
            } label: {
                if isWorking {
                    HStack { ProgressView(); Text("Re-syncing…") }
                } else {
                    Label("Re-sync Apple Health", systemImage: "arrow.triangle.2.circlepath")
                }
            }
            .disabled(isWorking)

            if isWorking, let p = DataSyncCoordinator.shared.progress, p.source == .appleHealth, p.total > 0 {
                ProgressView(value: Double(p.done), total: Double(p.total)) {
                    Text("Activity \(p.done) of \(p.total)…")
                }
            }

            if let statusMessage {
                Label(statusMessage, systemImage: isError ? "exclamationmark.triangle.fill" : "checkmark.circle")
                    .foregroundStyle(isError ? .orange : .secondary)
                    .font(.caption)
            }
        }
    }

    private func runResync() async {
        isWorking = true
        statusMessage = nil
        defer { isWorking = false }
        let count = await DataSyncCoordinator.shared.resyncAppleHealth()
        if let count {
            isError = false
            statusMessage = "Re-synced \(count) activities — TSS recomputed."
        } else {
            isError = true
            statusMessage = "Re-sync failed."
        }
    }
}
