import SwiftUI

/// What an update brought, once, as a sheet over the dashboard.
struct WhatsNewView: View {
    let news: WhatsNew.News
    let onClose: () -> Void

    var body: some View {
        let releases = news.releases
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    Text("What's New").font(.largeTitle.bold())
                    if releases.count == 1, let release = releases.first { version(release) }
                }
                .padding(.bottom, Theme.Spacing.s)
                ForEach(releases) { release in
                    if releases.count > 1 { version(release) }
                    ForEach(release.features, id: \.title, content: row)
                }
            }
            .frame(maxWidth: 460, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, Theme.Spacing.xl)
            .padding(.top, Theme.Spacing.xl + Theme.Spacing.l)
            .padding(.bottom, Theme.Spacing.l)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaBar(edge: .bottom) {
            Button(action: onClose) {
                Text("Continue").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .frame(maxWidth: 460)
            .padding(.horizontal, Theme.Spacing.xl)
            .padding(.vertical, Theme.Spacing.m)
        }
        #if os(macOS)
        .frame(width: 520, height: 640)
        #endif
    }

    private func version(_ release: WhatsNew.Release) -> some View {
        Text("Version \(release.version)").font(.subheadline).foregroundStyle(.secondary)
    }

    private func row(_ feature: WhatsNew.Release.Feature) -> some View {
        HStack(alignment: .top, spacing: Theme.Spacing.l) {
            Image(systemName: feature.icon)
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(feature.title).font(.headline)
                Text(feature.text).font(.subheadline).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
