import AppKit
import SwiftUI

/// A text file shipped inside the app (the license, the notices, the release notes), so About works offline.
enum BundledText {
    static func load(_ name: String, bundle: Bundle = .main) -> String? {
        let url = bundle.url(forResource: name, withExtension: nil) ?? bundle.url(forResource: name, withExtension: "txt")
        guard let url, let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// One row of About: an accent symbol, a title, an optional grey detail, and where it goes.
struct AboutRow: Identifiable {
    enum Destination {
        /// A page in the browser (↗).
        case link(URL)
        /// Bundled text shown inside the app (›).
        case page(title: String, text: String)
    }

    let title: String
    let symbol: String
    var detail: String?
    let destination: Destination

    var id: String { title }

    var link: URL? {
        if case .link(let url) = destination { url } else { nil }
    }

    var page: (title: String, text: String)? {
        if case .page(let title, let text) = destination { (title, text) } else { nil }
    }
}

struct AboutSection: Identifiable {
    let title: String
    let rows: [AboutRow]

    var id: String { title }
}

/// What About shows (global rule §11). No Rate row: the Mac app is not in a store. A row whose bundled text is
/// missing is left out rather than shown dead.
enum AboutContent {
    /// The version number only, read from the bundle; never the build number.
    static var versionLabel: String { "Version \(AppInfo.version)" }

    static func sections(bundle: Bundle = .main) -> [AboutSection] {
        var project = [
            AboutRow(title: "Official website", symbol: "globe", destination: .link(AppInfo.website)),
            AboutRow(title: "Source code", symbol: "chevron.left.forwardslash.chevron.right",
                     destination: .link(AppInfo.repository)),
        ]
        if let notes = BundledText.load("WhatsNew", bundle: bundle) {
            project.append(AboutRow(title: "What's new", symbol: "sparkles",
                                    destination: .page(title: "What's New in \(AppInfo.version)", text: notes)))
        }
        var legal = [AboutRow(title: "Privacy policy", symbol: "hand.raised", destination: .link(AppInfo.privacy))]
        if let license = BundledText.load("LICENSE", bundle: bundle) {
            legal.append(AboutRow(title: "Software license", symbol: "doc.text", detail: "MIT",
                                  destination: .page(title: "Software License", text: license)))
        }
        if let notices = BundledText.load("ThirdPartyNotices", bundle: bundle) {
            legal.append(AboutRow(title: "Third-party licenses", symbol: "doc.on.doc",
                                  destination: .page(title: "Third-Party Licenses", text: notices)))
        }
        return [
            AboutSection(title: "Support", rows: [
                AboutRow(title: "Help and documentation", symbol: "book", destination: .link(AppInfo.help)),
                AboutRow(title: "Send feedback", symbol: "bubble.left.and.text.bubble.right",
                         destination: .link(AppInfo.feedback)),
            ]),
            AboutSection(title: "Project", rows: project),
            AboutSection(title: "Legal", rows: legal),
        ]
    }

    /// Puts the version number (X.Y.Z only) on `pasteboard`.
    static func copyVersion(to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        pasteboard.setString(AppInfo.version, forType: .string)
    }
}

/// About PDFoundry (PDFoundry › About PDFoundry): one window, brought back to the front when asked again.
final class AboutWindowController: NSWindowController, NSWindowDelegate {
    static let shared = AboutWindowController()

    init() {
        let host = NSHostingController(rootView: AboutView())
        host.sizingOptions = []
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 680),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: true)
        window.title = "About \(AppInfo.name)"
        window.contentViewController = host
        window.setContentSize(CGSize(width: 600, height: 680))
        window.contentMinSize = CGSize(width: 600, height: 420)
        window.contentMaxSize = CGSize(width: 600, height: 2000)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("About")
        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show() {
        guard let window else { return }
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
    }
}

// MARK: Views

/// About PDFoundry, in the layout every app of the developer shares: the brand panel, then Support, Project and
/// Legal, then the copyright line.
struct AboutView: View {
    @State private var page: AboutPage?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                BrandPanel()
                    .padding(.bottom, 24)
                ForEach(AboutContent.sections()) { section in
                    Text(section.title)
                        .font(.headline)
                        .padding(.horizontal, 4)
                        .padding(.bottom, 8)
                        .accessibilityAddTraits(.isHeader)
                    VStack(spacing: 0) {
                        ForEach(Array(section.rows.enumerated()), id: \.element.id) { index, row in
                            if index > 0 { Divider().padding(.leading, 46) }
                            AboutRowView(row: row) { page = $0 }
                        }
                    }
                    .background(.background.secondary, in: .rect(cornerRadius: 10))
                    .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.separator.opacity(0.6)) }
                    .padding(.bottom, 22)
                }
                Text("© 2026 Fahed Alhammadi")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 4)
            }
            .padding(24)
        }
        .frame(minWidth: 560, maxWidth: 640)
        .background(.background)
        .sheet(item: $page) { page in
            TextPage(page: page)
        }
    }
}

/// A bundled text being shown.
struct AboutPage: Identifiable {
    let title: String
    let text: String
    var id: String { title }
}

/// The one bold element on About: the app's own icon on its dark brand colours.
private struct BrandPanel: View {
    @State private var copied = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 6) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 88, height: 88)
                .shadow(color: .black.opacity(0.45), radius: 10, y: 5)
                .accessibilityHidden(true)

            Text(AppInfo.name)
                .font(.largeTitle.bold())
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)

            Button(action: copyVersion) {
                Text(copied ? "Copied" : AboutContent.versionLabel)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Brand.emberLight)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .background(.white.opacity(0.12), in: .capsule)
                    .contentTransition(.opacity)
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .help("Copy the version number")
            .accessibilityLabel(AboutContent.versionLabel)
            .accessibilityHint("Copies the version number")

            Text("Developed by Fahed Alhammadi")
                .font(.callout)
                .foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center)
                .padding(.top, 2)
        }
        .padding(.vertical, 22)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity)
        .background {
            ZStack {
                LinearGradient(colors: [Brand.graphite, Brand.steel], startPoint: .topLeading, endPoint: .bottomTrailing)
                // Furnace glow from below, with a faint oversized page as the brand motif (as on iOS).
                RadialGradient(colors: [Brand.ember.opacity(0.55), .clear], center: .bottom, startRadius: 0, endRadius: 220)
                Image(systemName: "doc.fill")
                    .font(.system(size: 210))
                    .foregroundStyle(.white.opacity(0.04))
                    .rotationEffect(.degrees(-14))
                    .offset(x: 160, y: 24)
                    .accessibilityHidden(true)
            }
        }
        .clipShape(.rect(cornerRadius: 24))
        .environment(\.colorScheme, .dark)
    }

    private func copyVersion() {
        AboutContent.copyVersion()
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: "Version copied", .priority: NSAccessibilityPriorityLevel.high.rawValue])
        withAnimation(reduceMotion ? nil : .default) { copied = true }
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            withAnimation(reduceMotion ? nil : .default) { copied = false }
        }
    }
}

/// An accent symbol, a title, an optional grey detail, then ↗ (opens the browser) or › (a page in the app).
private struct AboutRowView: View {
    let row: AboutRow
    let showPage: (AboutPage) -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button {
            switch row.destination {
            case .link(let url): openURL(url)
            case .page(let title, let text): showPage(AboutPage(title: title, text: text))
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: row.symbol)
                    .font(.body.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 22)
                    .accessibilityHidden(true)
                Text(row.title)
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                if let detail = row.detail {
                    Text(detail)
                        .foregroundStyle(.secondary)
                }
                Image(systemName: row.link == nil ? "chevron.right" : "arrow.up.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 40)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint(row.link == nil ? "Shows it in PDFoundry" : "Opens in your browser")
    }
}

/// A bundled text, readable offline, on a sheet over About.
private struct TextPage: View {
    let page: AboutPage
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(page.title)
                .font(.headline)
            ScrollView {
                Text(page.text)
                    .font(.callout)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(.background.secondary, in: .rect(cornerRadius: 8))
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 540, height: 480)
    }
}
