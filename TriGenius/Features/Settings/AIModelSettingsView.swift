import SwiftUI

/// Which model answers as the coach. On-device Apple Intelligence is the private
/// default; OpenRouter (cloud) is gated behind explicit consent because it sends
/// training + health data to a third party.
struct AIModelSettingsView: View {
    @ObservedObject var settings: AppSettings
    let onBackendChanged: () -> Void

    @State private var showAPIKey = false
    @State private var showCloudConsent = false

    var body: some View {
        List {
            Section {
                Picker("Provider", selection: provider) {
                    ForEach(BackendType.allCases) { backend in
                        Text(backend.displayName).tag(backend)
                    }
                }
                .pickerStyle(.segmented)

                switch settings.selectedBackend {
                case .openRouter:
                    openRouterSection
                case .appleIntelligence:
                    appleIntelligenceSection
                case .lmStudio:
                    lmStudioSection
                }
            } footer: {
                Text("Apple Intelligence runs on your device — no training or health data leaves it. OpenRouter is a cloud service you connect with your own API key; using it sends your workout data to OpenRouter and the model you pick.")
            }
        }
        .navigationTitle("AI Model")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .cloudConsentSheet(isPresented: $showCloudConsent, settings: settings, onBackendChanged: onBackendChanged)
    }

    /// The cloud provider is selected only once the athlete has consented to it.
    private var provider: Binding<BackendType> {
        Binding {
            settings.selectedBackend
        } set: { new in
            if new == .openRouter, !settings.cloudAIConsent {
                showCloudConsent = true
            } else {
                settings.selectedBackend = new
                onBackendChanged()
            }
        }
    }

    // MARK: - OpenRouter section

    private var openRouterSection: some View {
        Group {
            HStack {
                if showAPIKey {
                    TextField("API key", text: $settings.openRouterAPIKey)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .disableAutocorrection(true)
                        .onChange(of: settings.openRouterAPIKey) { onBackendChanged() }
                } else {
                    SecureField("API key", text: $settings.openRouterAPIKey)
                        .onChange(of: settings.openRouterAPIKey) { onBackendChanged() }
                }
                Button {
                    showAPIKey.toggle()
                } label: {
                    Image(systemName: showAPIKey ? "eye.slash" : "eye")
                        .foregroundStyle(.secondary)
                }
            }

            modelPicker("Model", selection: $settings.openRouterModel,
                        offered: AppSettings.availableOpenRouterModels.map(\.model))
            .onChange(of: settings.openRouterModel) { onBackendChanged() }

            modelPicker("Plan model", selection: $settings.openRouterPlanModel,
                        offered: AppSettings.availableOpenRouterModels.map(\.model))
            .onChange(of: settings.openRouterPlanModel) { onBackendChanged() }
            Text(settings.openRouterPlanModel == settings.openRouterModel
                 ? "Same as the chat's model, so plan mode and the long-term coach are off. Pick a stronger model here to use them."
                 : "Answers while Plan is switched on in the chat, for season and block planning. Without it, your coach may ask this model one short question about season build-up, a plateau or a comeback after a break. A stronger model costs more.")
                .font(.caption)
                .foregroundStyle(.secondary)

            modelPicker("Summary model", selection: $settings.openRouterSummaryModel,
                        offered: AppSettings.availableSummaryModels.map(\.model))

            Toggle("Web search", isOn: $settings.openRouterWebSearch)
                .onChange(of: settings.openRouterWebSearch) { onBackendChanged() }
            if settings.openRouterWebSearch {
                Text("The coach can look things up on the live web when a question needs current information (billed per search by OpenRouter; queries also reach the search provider). Replies that used the web show a globe.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if settings.needsCloudConsent {
                Label("Not in use: OpenRouter needs your consent to cloud AI", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.Palette.warning)
                    .font(.caption)
                Button("Review Consent…") { showCloudConsent = true }
            } else if settings.openRouterAPIKey.isEmpty {
                Label("API key required for OpenRouter", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.Palette.warning)
                    .font(.caption)
            } else {
                Label("OpenRouter configured", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Theme.Palette.success)
                    .font(.caption)
            }

            // Cloud-sharing consent state + a way to revoke it (revoking falls the
            // coach back to on-device Apple Intelligence).
            if settings.cloudAIConsent {
                Button(role: .destructive) {
                    settings.cloudAIConsent = false
                    settings.selectedBackend = .appleIntelligence
                    onBackendChanged()
                } label: {
                    Label("Revoke cloud data sharing", systemImage: "hand.raised")
                }
                .font(.caption)
            }
        }
    }

    /// A stored model the list no longer has stays selected and says so; the athlete picks the new one.
    @ViewBuilder
    private func modelPicker(_ title: String, selection: Binding<String>, offered: [String]) -> some View {
        let isOffered = offered.contains(selection.wrappedValue)
        Picker(title, selection: selection) {
            ForEach(isOffered ? offered : [selection.wrappedValue] + offered, id: \.self) { Text($0).tag($0) }
        }
        if !isOffered {
            Label("No longer offered. Pick another model.", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.Palette.warning)
                .font(.caption)
        }
    }

    // MARK: - Apple Intelligence section

    private var appleIntelligenceSection: some View {
        Group {
            modelStatusRow("On-device", status: AppleModelAvailability.onDeviceStatus())

            // TODO: Force Private Cloud Compute to unavailable until Apple unlocks it
            // for this developer account; restore `AppleModelAvailability.cloudStatus()` then.
            let cloud = AppleModelAvailability.Status(isAvailable: false, detail: "Not yet enabled for this account")
            modelStatusRow("Private Cloud Compute", status: cloud)

            Toggle("Use Private Cloud Compute", isOn: $settings.useAppleCloudCompute)
                .disabled(!cloud.isAvailable)
                .onChange(of: settings.useAppleCloudCompute) { onBackendChanged() }
        }
    }

    private func modelStatusRow(_ name: String, status: AppleModelAvailability.Status) -> some View {
        Label {
            Text("\(name)\(status.detail.map { " — \($0)" } ?? "")")
        } icon: {
            Image(systemName: status.isAvailable ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(status.isAvailable ? .green : .red)
        }
        .font(.caption)
    }

    // MARK: - LM Studio section

    private var lmStudioSection: some View {
        Group {
            TextField("Server URL", text: $settings.lmStudioBaseURL)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif
                .disableAutocorrection(true)
                .onChange(of: settings.lmStudioBaseURL) { onBackendChanged() }

            TextField("Model id", text: $settings.lmStudioModel)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .disableAutocorrection(true)
                .onChange(of: settings.lmStudioModel) { onBackendChanged() }

            if settings.lmStudioBaseURL.isEmpty {
                Label("Server URL required for LM Studio", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.Palette.warning)
                    .font(.caption)
            } else {
                Label("Start LM Studio's local server, then pick the loaded model id.", systemImage: "desktopcomputer")
                    .foregroundStyle(.secondary)
                    .font(.caption)
            }
        }
    }
}
