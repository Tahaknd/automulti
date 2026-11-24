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
                    if let failure { FailureBlock(message: failure) }
                    dataSection
                    canDo
                    cannotDo
                    privacy
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 13, leading: 20, bottom: 13, trailing: 20))
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Theme.chassis)
            .navigationTitle(Text("Profile"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Theme.chassis, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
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
        VStack(alignment: .leading, spacing: 4) {
            Text("AUTOMULTI")
                .font(.system(size: 22, weight: .semibold, design: .monospaced))
                .tracking(3)
            Text("vehicle readings, not diagnoses").silkscreen()
            Text(versionLine).silkscreen()
        }
    }

    private var dataSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            TerminalBlock(label: "your data")
            if let s = stats {
                Field(label: "vehicles", value: "\(s.vehicles)", tone: Theme.ink)
                Field(label: "REPORT_SESSIONS", value: "\(s.sessions)", tone: Theme.ink)
                Field(label: "READING_COUNT", value: "\(s.samples)", tone: Theme.ink)
                Field(label: "fault codes", value: "\(s.faults)", tone: Theme.ink)
                if let o = s.oldest {
                    Field(label: "since", value: stamp(o), tone: Theme.muted)
                }
                Field(label: "on this phone", value: size(s.bytes), tone: Theme.muted,
                      note: String(localized: "STORED_LOCALLY"))
            }

            if let url = exportURL {
                ShareLink(item: url) {
                    Text("Export everything")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PanelButton())
            }

            Button("DELETE_ALL") { confirmingDelete = true }
                .buttonStyle(DestructiveButton())
                .disabled((stats?.vehicles ?? 0) == 0)
        }
    }

    private var canDo: some View {
        VStack(alignment: .leading, spacing: 10) {
            TerminalBlock(label: "what this app does")
            ForEach(["CAP_1", "CAP_2", "CAP_3"], id: \.self) { bullet($0, Theme.verified) }
        }
    }

    private var cannotDo: some View {
        VStack(alignment: .leading, spacing: 10) {
            TerminalBlock(label: "what it cannot do")
            ForEach(["CANT_1", "CANT_2", "CANT_3"], id: \.self) { bullet($0, Theme.muted) }
        }
    }

    private var privacy: some View {
        VStack(alignment: .leading, spacing: 10) {
            TerminalBlock(label: "privacy")
            Text("PRIVACY_BODY")
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func bullet(_ key: String, _ tone: Color) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Rectangle().fill(tone).frame(width: 5, height: 5).padding(.top, 5)
            Text(LocalizedStringKey(key))
                .font(.system(size: 12, design: .monospaced))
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

/// Red, outlined, never filled: a destructive action should look like a decision rather than a default.
struct DestructiveButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium, design: .monospaced))
            .tracking(1)
            .textCase(.uppercase)
            .foregroundStyle(Theme.alert)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(configuration.isPressed ? Theme.alert.opacity(0.18) : Color.clear)
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).stroke(Theme.alert.opacity(0.6), lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: Theme.radius))
    }
}
