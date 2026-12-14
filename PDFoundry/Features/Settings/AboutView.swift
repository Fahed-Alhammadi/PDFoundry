import SwiftUI
import UIKit

/// About PDFoundry, in the layout every app of the developer shares: the brand panel, then Support, Project and
/// Legal, then the copyright line.
struct AboutView: View {
    private var year: String { Date.now.formatted(.dateTime.year()) }

    var body: some View {
        List {
            Section {
                BrandPanel()
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }

            Section("Support") {
                LinkRow(title: "Help and documentation", symbol: "book", url: AppInfo.help)
                LinkRow(title: "Send feedback", symbol: "bubble.left.and.text.bubble.right", url: AppInfo.feedback)
                if let review = AppInfo.reviewURL {
                    LinkRow(title: "Rate \(AppInfo.name)", symbol: "star", url: review)
                }
            }

            Section("Project") {
                LinkRow(title: "Official website", symbol: "globe", url: AppInfo.website)
                LinkRow(title: "Source code", symbol: "chevron.left.forwardslash.chevron.right", url: AppInfo.repository)
                if let notes = BundledText.load("WhatsNew") {
                    NavigationLink {
                        TextPage(title: "What's New in \(AppInfo.version)", text: notes)
                    } label: {
                        RowLabel(title: "What's new", symbol: "sparkles")
                    }
                }
            }

            Section {
                LinkRow(title: "Privacy policy", symbol: "hand.raised", url: AppInfo.privacy)
                if let license = BundledText.load("LICENSE") {
                    NavigationLink {
                        TextPage(title: "Software License", text: license)
                    } label: {
                        RowLabel(title: "Software license", symbol: "doc.text", detail: "MIT")
                    }
                }
            } header: {
                Text("Legal")
            } footer: {
                Text("© \(year) Fahed Alhammadi")
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)
                    .padding(.top, 20)
            }
        }
        .listStyle(.insetGrouped)
        .frame(maxWidth: 620)
        .frame(maxWidth: .infinity)
        .background(Color(.systemGroupedBackground))
        .navigationTitle("About \(AppInfo.name)")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A text file shipped inside the app (the license, the release notes), so About works offline.
enum BundledText {
    static func load(_ name: String, bundle: Bundle = .main) -> String? {
        let url = bundle.url(forResource: name, withExtension: nil) ?? bundle.url(forResource: name, withExtension: "txt")
        guard let url, let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// The one bold element on About: the app's mark on its dark brand colour.
private struct BrandPanel: View {
    @State private var copied = false

    var body: some View {
        VStack(spacing: 6) {
            Image("BrandLogo")
                .resizable()
                .frame(width: 72, height: 72)
                .clipShape(.rect(cornerRadius: 17))
                .overlay { RoundedRectangle(cornerRadius: 17).strokeBorder(.white.opacity(0.18)) }
                .shadow(color: .black.opacity(0.45), radius: 12, y: 6)
                .padding(.bottom, 4)
                .accessibilityHidden(true)

            Text(AppInfo.name)
                .font(.title.bold())
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)

            Button(action: copyVersion) {
                Text(copied ? "Copied" : "Version \(AppInfo.version)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Brand.emberLight)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(.white.opacity(0.12), in: .capsule)
                    .contentTransition(.opacity)
            }
            .buttonStyle(.plain)
            .frame(minHeight: 44)
            .accessibilityLabel("Version \(AppInfo.version)")
            .accessibilityHint("Copies the version number")

            Text("Developed by Fahed Alhammadi")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center)
        }
        .padding(.vertical, 22)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity)
        .background {
            ZStack {
                LinearGradient(colors: [Brand.graphite, Brand.steel], startPoint: .topLeading, endPoint: .bottomTrailing)
                // Furnace glow from below, with a faint oversized page as the brand motif.
                RadialGradient(colors: [Brand.ember.opacity(0.55), .clear], center: .bottom, startRadius: 0, endRadius: 220)
                Image(systemName: "doc.fill")
                    .font(.system(size: 210))
                    .foregroundStyle(.white.opacity(0.04))
                    .rotationEffect(.degrees(-14))
                    .offset(x: 120, y: 24)
            }
        }
        .clipShape(.rect(cornerRadius: 24))
        .environment(\.colorScheme, .dark)
    }

    private func copyVersion() {
        UIPasteboard.general.string = AppInfo.version
        AccessibilityNotification.Announcement("Version copied").post()
        withAnimation { copied = true }
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            withAnimation { copied = false }
        }
    }
}

/// An accent symbol, a title and an optional grey detail.
private struct RowLabel: View {
    let title: String
    let symbol: String
    var detail: String?

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.body.weight(.medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 26)
                .accessibilityHidden(true)
            Text(title)
                .foregroundStyle(Color.primary)
            Spacer(minLength: 8)
            if let detail {
                Text(detail)
                    .foregroundStyle(Color.secondary)
            }
        }
    }
}

/// A row that opens a page outside the app.
private struct LinkRow: View {
    let title: String
    let symbol: String
    let url: URL

    var body: some View {
        Link(destination: url) {
            HStack {
                RowLabel(title: title, symbol: symbol)
                Image(systemName: "arrow.up.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color(.tertiaryLabel))
                    .accessibilityHidden(true)
            }
        }
        .accessibilityHint("Opens outside the app")
    }
}

/// A screen that shows a bundled text, readable offline.
private struct TextPage: View {
    let title: String
    let text: String

    var body: some View {
        ScrollView {
            Text(text)
                .font(.callout)
                .textSelection(.enabled)
                .frame(maxWidth: 620, alignment: .leading)
                .padding(20)
                .frame(maxWidth: .infinity)
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
