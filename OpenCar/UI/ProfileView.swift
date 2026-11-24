import SwiftUI

/// The person's own corner of the app: what it has collected about them, how to take it with them, how to
/// get rid of it, and a plain statement of what the app can and cannot do.
///
/// There is no account to sign in to, and that is the point rather than an omission. Nothing leaves the
/// phone, so there is nothing to log in to — which is worth saying on the screen instead of leaving the
/// person to wonder where their data went.
struct ProfileView: View {
    @State private var stats: StorageStats?
    @State private var confirmingDelete = false
    @State private var exportURL: URL?
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            // A List rather than a ScrollView of a VStack: this screen is a list of sections, the system
            // container handles Dynamic Type and the bars correctly, and a hand-rolled ScrollView here
            // painted the last section a second time in the strip below the navigation bar.
            List {
                Group {
                    identity
                    if let failure { Banner(message: failure) }
                    dataSection
                    canDo
                    cannotDo
                    privacy
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 14, leading: Theme.page,
                                          bottom: 14, trailing: Theme.page))
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Theme.base)
            .navigationTitle(Text("Profile"))
            .navigationBarTitleDisplayMode(.large)
            .toolbarBackground(Theme.base, for: .navigationBar)
            .task { reload() }
        }
        .alert("DELETE_TITLE", isPresented: $confirmingDelete) {
            Button("Cancel", role: .cancel) {}
            Button("DELETE_CONFIRM", role: .destructive) { deleteAll() }
        } message: {
            Text("DELETE_BODY")
        }
    }

    // MARK: - Sections

    private var identity: some View {
        VStack(alignment: .leading, spacing: 5) {
            // The product's own name is a name, not a measurement, so it is set in the text face. The
            // mark beside it is the OBD-II connector: what the app reads through, and nothing else.
            HStack(spacing: 12) {
                ConnectorMark()
                VStack(alignment: .leading, spacing: 2) {
                    Text("AUTOMULTI")
                        .font(.text(.title2, .bold))
                        .foregroundStyle(Theme.ink)
                    Text("vehicle readings, not diagnoses")
                        .font(.text(.subheadline))
                        .foregroundStyle(Theme.inkSecondary)
                }
            }
            Text(versionLine)
                .font(.text(.footnote))
                .foregroundStyle(Theme.inkTertiary)
                .padding(.top, 2)
        }
    }

    private var dataSection: some View {
        VStack(alignment: .leading, spacing: Theme.row) {
            SectionHeader(title: "your data")
            if let s = stats {
                Card {
                    VStack(spacing: 0) {
                        DataRow(label: "vehicles", value: "\(s.vehicles)")
                        Hairline()
                        DataRow(label: "REPORT_SESSIONS", value: "\(s.sessions)")
                        Hairline()
                        DataRow(label: "READING_COUNT", value: "\(s.samples)")
                        Hairline()
                        DataRow(label: "fault codes", value: "\(s.faults)")
                        if let o = s.oldest {
                            Hairline()
                            DataRow(label: "since", value: stamp(o), tone: Theme.inkSecondary)
                        }
                        Hairline()
                        DataRow(label: "on this phone", value: size(s.bytes), tone: Theme.inkSecondary,
                                note: String(localized: "STORED_LOCALLY"))
                    }
                }
            }

            if let url = exportURL {
                ShareLink(item: url) {
                    Label("Export everything", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(SecondaryButton())
            }

            Button("DELETE_ALL") { confirmingDelete = true }
                .buttonStyle(DestructiveButton())
                .disabled((stats?.vehicles ?? 0) == 0)
        }
    }

    private var canDo: some View {
        VStack(alignment: .leading, spacing: Theme.row) {
            SectionHeader(title: "what this app does")
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Features.faultCodes ? ["CAP_1", "CAP_2", "CAP_3"] : ["CAP_1", "CAP_2"],
                        id: \.self) {
                    bullet($0, "checkmark", Theme.verified)
                }
            }
        }
    }

    private var cannotDo: some View {
        VStack(alignment: .leading, spacing: Theme.row) {
            SectionHeader(title: "what it cannot do")
            VStack(alignment: .leading, spacing: 12) {
                ForEach(["CANT_1", "CANT_2", "CANT_3"], id: \.self) {
                    bullet($0, "xmark", Theme.inkTertiary)
                }
            }
        }
    }

    private var privacy: some View {
        VStack(alignment: .leading, spacing: Theme.row) {
            SectionHeader(title: "privacy")
            Text("PRIVACY_BODY")
                .font(.text(.subheadline))
                .foregroundStyle(Theme.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// A tick or a cross, not two shades of the same dot: what the app can and cannot do should be
    /// readable without relying on colour.
    private func bullet(_ key: String, _ icon: String, _ tone: Color) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.text(.caption, .bold))
                .foregroundStyle(tone)
                .frame(width: 16, height: 20)
            Text(LocalizedStringKey(key))
                .font(.text(.subheadline))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Helpers

    private var versionLine: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "?"
        let b = info?["CFBundleVersion"] as? String ?? "?"
        return "\(String(localized: "version")) \(v) (\(b))"
    }

    private func size(_ bytes: Int64) -> String {
        let f = ByteCountFormatter()
        f.allowedUnits = [.useKB, .useMB]
        f.countStyle = .file
        return f.string(fromByteCount: bytes)
    }

    private func stamp(_ t: Double) -> String {
        let f = DateFormatter()
        f.dateFormat = "d MMM yyyy"
        return f.string(from: Date(timeIntervalSince1970: t))
    }

    private func reload() {
        do {
            try Database.shared.open()
            stats = try ReportBuilder.stats()
            prepareExport()
        } catch {
            failure = error.localizedDescription
        }
    }

    /// Written ahead of time so the share sheet opens on the first tap rather than after a pause.
    private func prepareExport() {
        guard (stats?.vehicles ?? 0) > 0 else { exportURL = nil; return }
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmm"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("automulti-\(f.string(from: Date())).json")
        exportURL = (try? ReportBuilder.exportEverything().write(to: url, atomically: true, encoding: .utf8))
            .map { url }
    }

    private func deleteAll() {
        do {
            try ReportBuilder.deleteEverything()
            reload()
        } catch {
            failure = error.localizedDescription
        }
    }
}


/// The app's mark, drawn rather than shipped as an image so it scales with the type around it: the
/// OBD-II connector, which is the only thing this app ever looks through.
struct ConnectorMark: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            Path { p in
                p.move(to: CGPoint(x: w * 0.04, y: h * 0.12))
                p.addLine(to: CGPoint(x: w * 0.96, y: h * 0.12))
                p.addLine(to: CGPoint(x: w * 0.84, y: h * 0.88))
                p.addLine(to: CGPoint(x: w * 0.16, y: h * 0.88))
                p.closeSubpath()
            }
            .stroke(Theme.signal, lineWidth: max(1.5, w * 0.075))
            ForEach(0..<2, id: \.self) { row in
                ForEach(0..<4, id: \.self) { col in
                    Rectangle()
                        .fill(Theme.signal)
                        .frame(width: w * 0.08, height: h * 0.1)
                        .position(x: w * (0.265 + Double(col) * 0.157),
                                  y: h * (0.37 + Double(row) * 0.26))
                }
            }
        }
        .frame(width: 34, height: 34)
        .accessibilityHidden(true)
    }
}
