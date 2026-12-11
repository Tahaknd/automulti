import SwiftUI

/// Data sources and licences: whose work the bundled data is, and under which licence.
///
/// Some of it has to be said to be used at all. The manufacturer parameter packs named `obdb_*` are
/// adapted from OBDb under CC-BY-SA-4.0, which asks for the attribution, the licence and a statement of
/// changes wherever the data goes; so they are here, in the app, and not only in a file inside it. The
/// complete notice (every OBDb repository with its commit) is the package's own `brands/NOTICE.md`,
/// which is bundled with the data and can be read from this screen.
struct DataSourcesView: View {
    @State private var index: [BrandIndexEntry] = []

    static let obdb = URL(string: "https://github.com/OBDb")!
    static let ccBySa = URL(string: "https://creativecommons.org/licenses/by-sa/4.0/")!
    static let obdex = URL(string: "https://github.com/foerbsnavi/OBDex")!
    static let cc0 = URL(string: "https://creativecommons.org/publicdomain/zero/1.0/legalcode")!
    static let ddt4all = URL(string: "https://github.com/cedricp/ddt4all")!
    static let gpl3 = URL(string: "https://www.gnu.org/licenses/gpl-3.0.html")!
    static let bitwerk = URL(string: "https://github.com/K1ngOfPugs/Bitwerk")!
    static let udsoncan = URL(string: "https://github.com/pylessard/python-udsoncan")!
    static let vibes = URL(string: "https://github.com/orviwan/vibesODB2")!
    static let obdTools = URL(string: "https://github.com/itsEzz/obd-tools")!
    /// The app's own notices file (licence texts of the MIT sources), outside the data package.
    static let appNotices = "THIRD_PARTY_NOTICES.txt"

    /// A notices file, paragraph by paragraph: the app's own from the bundle, or one of the package's.
    static func paragraphs(_ path: String) -> [String] {
        guard path == appNotices else { return DataPackage.bundled.noticeParagraphs(path) }
        guard let url = Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .newlines) }.filter { !$0.isEmpty }
    }

    private var packs: [BrandIndexEntry] { index.filter { $0.license != nil } }
    private var others: [BrandIndexEntry] { index.filter { $0.license == nil && !$0.isAddressingTable } }

    var body: some View {
        VStack(spacing: 0) {
            ScreenHeader(title: "DATA_SOURCES", detail: DataPackage.bundled.version)
            ScreenScroll {
                LazyVStack(alignment: .leading, spacing: Theme.section) {
                    source(title: "DATA_SOURCES_OBDB_TITLE", body: "DATA_SOURCES_OBDB",
                           links: [("github.com/OBDb", Self.obdb), ("CC-BY-SA-4.0", Self.ccBySa)]) {
                        ForEach(packs) { entry in
                            Text("\(entry.path) · \(entry.parameterCount)").provenance()
                        }
                        NavigationLink { NoticeTextView(path: "brands/NOTICE.md") } label: {
                            Label("DATA_SOURCES_FULL_NOTICE", systemImage: "doc.text")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(SecondaryButton())
                        .padding(.top, 6)
                    }
                    source(title: "DATA_SOURCES_DTC_TITLE", body: "DATA_SOURCES_DTC",
                           links: [("github.com/foerbsnavi/OBDex", Self.obdex), ("CC0 1.0", Self.cc0),
                                   ("Bitwerk VAGKit (MIT)", Self.bitwerk), ("udsoncan (MIT)", Self.udsoncan)]) {
                        NavigationLink { NoticeTextView(path: "dtc/NOTICE.md") } label: {
                            Label("DATA_SOURCES_DTC_NOTICE", systemImage: "doc.text")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(SecondaryButton())
                        .padding(.top, 6)
                    }
                    source(title: "DATA_SOURCES_RENAULT_TITLE", body: "DATA_SOURCES_RENAULT",
                           links: [("github.com/cedricp/ddt4all", Self.ddt4all), ("GPL-3.0", Self.gpl3)]) {
                        EmptyView()
                    }
                    source(title: "DATA_SOURCES_VAG_TITLE", body: "DATA_SOURCES_VAG",
                           links: [("Bitwerk VAGKit (MIT)", Self.bitwerk), ("vibesODB2 (MIT)", Self.vibes),
                                   ("obd-tools (MIT)", Self.obdTools)]) {
                        NavigationLink { NoticeTextView(path: Self.appNotices) } label: {
                            Label("DATA_SOURCES_APP_NOTICES", systemImage: "doc.text")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(SecondaryButton())
                        .padding(.top, 6)
                    }
                    source(title: "DATA_SOURCES_OTHER_TITLE", body: "DATA_SOURCES_OTHER", links: []) {
                        ForEach(others) { entry in
                            Text("\(entry.path) · \(entry.credit)").provenance().fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.vertical, 18)
            }
        }
        .background(Theme.base)
        .task {
            // The index is read off the main actor; on most starts it is already in memory.
            let made = await Task.detached(priority: .utility) { DataPackage.bundled.brandIndex }.value
            index = made
        }
    }

    private func source<Extra: View>(title: String, body: String, links: [(String, URL)],
                                     @ViewBuilder extra: () -> Extra) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: title)
            VStack(alignment: .leading, spacing: 8) {
                Text(LocalizedStringKey(body))
                    .font(.text(.subheadline))
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(links, id: \.1) { link in
                    Link(link.0, destination: link.1)
                        .font(.text(.subheadline))
                        .tint(Theme.signal)
                        .frame(minHeight: 30)
                }
                extra()
            }
            .inset()
        }
    }
}

/// A notice file of the data package, as written. Read from the bundle when the screen opens.
struct NoticeTextView: View {
    let path: String
    @State private var paragraphs: [String] = []

    var body: some View {
        VStack(spacing: 0) {
            ScreenHeader(title: "DATA_SOURCES", detail: path)
            ScreenScroll {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
                        Text(verbatim: paragraph)
                            .font(.data(.caption))
                            .foregroundStyle(Theme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                .inset()
                .padding(.vertical, 18)
            }
        }
        .background(Theme.base)
        .task {
            let path = path
            paragraphs = await Task.detached(priority: .utility) { DataSourcesView.paragraphs(path) }.value
        }
    }
}
