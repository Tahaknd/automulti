import SwiftUI

/// Loads the garage once and keeps it current. Shared by the home screen and the reports tab so the two
/// never disagree about what is stored.
@MainActor
final class GarageList: ObservableObject {
    @Published var vehicles: [VehicleRecord] = []
    @Published var summaries: [String: VehicleSummary] = [:]

    func reload() {
        try? Database.shared.open()
        vehicles = (try? Garage.all()) ?? []
        summaries = (try? ReportBuilder.summaries()) ?? [:]
    }
}

/// The vehicles this phone has met, on the home screen. Nobody added them: each one is here because a car
/// answered, so the list is a record of what was actually connected to. It is informational — reports are
/// a tab of their own.
struct VehicleListSection: View {
    @ObservedObject var garage: GarageList

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !garage.vehicles.isEmpty {
                TerminalBlock(label: "vehicles", accessory: "\(garage.vehicles.count)")
                    .padding(.bottom, 10)
                ForEach(garage.vehicles) { v in
                    NavigationLink { VehicleDetailView(vehicle: v) } label: {
                        VehicleRow(vehicle: v, subtitle: Subtitles.lastConnected(v), showsChevron: true)
                    }
                    .buttonStyle(.plain)
                    if v.id != garage.vehicles.last?.id {
                        Rectangle().fill(Theme.hairline).frame(height: 1)
                    }
                }
            }
        }
    }
}

struct VehicleRow: View {
    let vehicle: VehicleRecord
    /// Said by the list, not by the row: on the home screen this is when it was last connected, in reports
    /// it is what has been stored. A bare date would mean neither.
    let subtitle: String
    var showsChevron = false

    var body: some View {
        HStack(spacing: 12) {
            StatusLED(color: vehicle.vin != nil ? Theme.verified : Theme.muted, lit: vehicle.vin != nil)
            VStack(alignment: .leading, spacing: 3) {
                Text(vehicle.title)
                    .font(.system(size: 15, weight: .medium, design: .monospaced))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Text(subtitle).silkscreen().lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.muted)
            }
        }
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }


}

// MARK: - Reports tab

/// Reports are of visits, not of cars. Plug in on Thursday and again on Sunday and that is two reports,
/// each a record of what was read while connected — which is what gets handed to someone who asks what you
/// measured. The whole history of a car is a different document, and it lives on that car's own screen.
struct ReportsTab: View {
    @State private var items: [ReportListItem] = []

    var body: some View {
        NavigationStack {
            // A List, not a ScrollView of a VStack. The rows are a list, so the system container is the
            // honest one: it gives the separators, the disclosure chevron and the VoiceOver semantics,
            // and it lays out correctly against the tab bar where the hand-rolled version did not.
            // The empty state is its own full-height view rather than a row or an overlay. Scrollable
            // content shorter than the screen made the tab bar draw a second time at the bottom of the
            // content instead of the bottom of the window, so the empty case fills the space itself.
            Group {
                if items.isEmpty {
                    Text("REPORTS_EMPTY")
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(Theme.muted)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(items) { item in
                        NavigationLink {
                            ReportView(source: .session(item.id), title: stamp(item.startedAt))
                        } label: {
                            SessionReportRow(item: item)
                        }
                        .listRowBackground(Color.clear)
                        .listRowSeparatorTint(Theme.hairline)
                        .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .background(Theme.chassis)
            .task { reload() }
            .navigationTitle(Text("Reports"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Theme.chassis, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
        }
    }

    private func reload() {
        try? Database.shared.open()
        items = (try? ReportBuilder.reportList()) ?? []
    }

    private func stamp(_ t: Double) -> String {
        let f = DateFormatter()
        f.dateFormat = "d MMM yyyy HH:mm"
        return f.string(from: Date(timeIntervalSince1970: t))
    }
}

/// The date leads, because in a list of reports the one thing that tells them apart is when each was taken.
/// The car is the second line: you usually know which car, you are looking for which visit.
struct SessionReportRow: View {
    let item: ReportListItem

    var body: some View {
        HStack(spacing: 12) {
            StatusLED(color: item.faults > 0 ? Theme.alert : Theme.verified, lit: true)
            VStack(alignment: .leading, spacing: 4) {
                Text(when)
                    .font(.system(size: 15, weight: .medium, design: .monospaced))
                    .foregroundStyle(Theme.ink)
                Text(summary)
                    .silkscreen()
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }

    private var when: String {
        let f = DateFormatter()
        f.dateFormat = "d MMM yyyy HH:mm"
        return f.string(from: Date(timeIntervalSince1970: item.startedAt))
    }

    private var summary: String {
        var parts = [item.vehicleTitle]
        if let end = item.endedAt {
            let s = Int((end - item.startedAt).rounded())
            parts.append(s < 60 ? "\(s) s" : "\(s / 60) min")
        }
        parts.append(String(format: String(localized: "N_SIGNALS"), item.signals))
        if item.faults > 0 {
            parts.append(String(format: String(localized: "N_FAULTS"), item.faults))
        }
        return parts.joined(separator: " · ")
    }
}

/// The report, drawn rather than printed.
///
/// It used to be the markdown text shown as-is, which was honest but cramped: a table of eighteen signals
/// wraps badly at phone width and the reader loses the row. The document is still generated — it is what
/// gets shared, as text or as JSON — but on screen the same data is laid out in the instrument's own
/// language, where a reading is a row and a range is read at a glance.
struct ReportView: View {
    enum Source {
        case session(String)
        case vehicle(VehicleRecord)
    }

    let source: Source
    let title: String
    @State private var input: ReportInput?
    @State private var failure: String?

    init(source: Source, title: String) {
        self.source = source
        self.title = title
    }

    init(vehicle: VehicleRecord) {
        self.source = .vehicle(vehicle)
        self.title = vehicle.title
    }

    var body: some View {
        ScrollView {
            if let failure {
                FailureBlock(message: failure).padding(20)
            } else if let i = input {
                VStack(alignment: .leading, spacing: 24) {
                    heading(i)
                    preamble
                    vehicleSection(i)
                    if !i.sessions.isEmpty { sessionsSection(i) }
                    readingsSection(i)
                    faultsSection(i)
                    limitsSection
                }
                .padding(20)
            }
        }
        .background(Theme.chassis)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if let i = input { shareMenu(i) }
            }
        }
        .task { load() }
    }

    // MARK: - Sharing

    private func shareMenu(_ i: ReportInput) -> some View {
        Menu {
            ShareLink(item: Report.markdown(i)) {
                Label("Share as text", systemImage: "doc.plaintext")
            }
            if let url = jsonFile(i) {
                ShareLink(item: url) { Label("Share as JSON", systemImage: "curlybraces") }
            }
        } label: {
            Image(systemName: "square.and.arrow.up")
        }
    }

    /// Written to a file rather than shared as a string, so it arrives named and typed as JSON instead of
    /// as a wall of text in a message.
    private func jsonFile(_ i: ReportInput) -> URL? {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmm"
        let when: Double
        if case .session(let started) = i.scope { when = started } else { when = i.generatedAt }
        let safe = i.vehicle.title.replacingOccurrences(of: "[^A-Za-z0-9]+", with: "-",
                                                        options: .regularExpression)
        let name = "automulti-\(safe)-\(f.string(from: Date(timeIntervalSince1970: when))).json"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        do {
            try Report.json(i).write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }

    // MARK: - Sections

    private func heading(_ i: ReportInput) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            switch i.scope {
            case .session(let started):
                Text(stamp(started))
                    .font(.system(size: 22, weight: .semibold, design: .monospaced))
                Text("\(i.vehicle.title) · \(String(localized: "REPORT_ONE_SESSION"))").silkscreen()
            case .allSessions:
                Text(i.vehicle.title)
                    .font(.system(size: 22, weight: .semibold, design: .monospaced))
                Text("REPORT_ALL_SESSIONS").silkscreen()
            }
            Text("\(String(localized: "REPORT_GENERATED")) \(stamp(i.generatedAt))").silkscreen()
        }
    }

    private var preamble: some View {
        Text("REPORT_PREAMBLE")
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 12)
            .overlay(Rectangle().fill(Theme.hairline).frame(width: 2), alignment: .leading)
    }

    private func vehicleSection(_ i: ReportInput) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            TerminalBlock(label: "REPORT_VEHICLE")
            if let vin = i.vehicle.vin {
                Field(label: "vin", value: vin, tone: Theme.verified,
                      note: String(localized: "read from the vehicle"))
            }
            if !i.vehicle.manufacturer.isEmpty {
                Field(label: "built by", value: i.vehicle.manufacturer, tone: Theme.ink)
            }
            if let f = i.vehicle.fuelType {
                Field(label: "fuel type", value: String(localized: String.LocalizationValue(f)),
                      tone: Theme.ink, note: "01 51")
            }
            if let std = i.vehicle.obdStandard {
                Field(label: "obd standard", value: std, tone: Theme.ink, note: "01 1C")
            }
            ForEach(i.ecus, id: \.address) { e in
                Field(label: "ecu \(e.address)", value: e.name ?? "—", tone: Theme.ink)
            }
        }
    }

    private func sessionsSection(_ i: ReportInput) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            TerminalBlock(label: "REPORT_SESSIONS", accessory: "\(i.sessions.count)")
            ForEach(Array(i.sessions.enumerated()), id: \.offset) { _, s in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(stamp(s.startedAt))
                            .font(.system(size: 13, design: .monospaced))
                            .foregroundStyle(Theme.ink)
                        Text(s.transport ?? "—").silkscreen().lineLimit(1)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 3) {
                        Text(s.endedAt.map { duration($0 - s.startedAt) }
                             ?? String(localized: "REPORT_UNFINISHED"))
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(s.endedAt == nil ? Theme.muted : Theme.ink)
                        Text(String(format: String(localized: "N_SAMPLES"), s.sampleCount)).silkscreen()
                    }
                }
                .padding(.vertical, 6)
            }
        }
    }

    private func readingsSection(_ i: ReportInput) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            TerminalBlock(
                label: i.scope == .allSessions ? "REPORT_READINGS" : "REPORT_READINGS_SESSION",
                accessory: "\(i.signals.count)")
            if i.signals.isEmpty {
                Text("REPORT_NO_READINGS").font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Theme.muted)
            } else {
                VStack(spacing: 0) {
                    ForEach(i.signals, id: \.key) { s in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(LocalizedStringKey(s.name))
                                    .font(.system(size: 13, design: .monospaced))
                                    .foregroundStyle(Theme.ink)
                                    .lineLimit(1)
                                Text("\(s.identifier ?? "—") · \(String(format: String(localized: "N_SAMPLES"), s.count))")
                                    .silkscreen()
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 3) {
                                Text("\(number(s.min))–\(number(s.max)) \(s.unit)")
                                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                                    .monospacedDigit()
                                    .foregroundStyle(Theme.signal)
                                // Not silkscreen: that style uppercases, and a unit must not be. "kPa"
                                // becomes "KPA" and the lambda symbol becomes a different letter.
                                Text(String(format: String(localized: "MEAN_IS"), "\(number(s.mean)) \(s.unit)"))
                                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                                    .tracking(0.8)
                                    .foregroundStyle(Theme.muted)
                            }
                        }
                        .padding(.vertical, 9)
                        if s.key != i.signals.last?.key {
                            Rectangle().fill(Theme.hairline).frame(height: 1)
                        }
                    }
                }
            }
        }
    }

    private func faultsSection(_ i: ReportInput) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            TerminalBlock(label: "REPORT_FAULTS", accessory: "\(i.faults.count)")
            if i.faults.isEmpty {
                Text("REPORT_NO_FAULTS").font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Theme.muted)
            } else {
                ForEach(Array(i.faults.enumerated()), id: \.offset) { _, f in
                    let active = f.statusByte.map { DTCStatus(raw: $0).isActive } ?? false
                    HStack(spacing: 12) {
                        StatusLED(color: active ? Theme.alert : Theme.muted, lit: active)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(f.code)
                                .font(.system(size: 16, weight: .medium, design: .monospaced))
                                .foregroundStyle(Theme.ink)
                            Text(f.ecu.isEmpty ? f.proto : "ecu \(f.ecu) · \(f.proto)").silkscreen()
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 3) {
                            Text(state(f))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(active ? Theme.alert : Theme.muted)
                            Text(stamp(f.readAt)).silkscreen()
                        }
                    }
                    .padding(.vertical, 7)
                }
            }
        }
    }

    private var limitsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            TerminalBlock(label: "REPORT_LIMITS")
            ForEach(["REPORT_LIMIT_1", "REPORT_LIMIT_2", "REPORT_LIMIT_3", "REPORT_LIMIT_4"], id: \.self) { k in
                HStack(alignment: .top, spacing: 8) {
                    Text("—").foregroundStyle(Theme.muted)
                    Text(LocalizedStringKey(k))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Theme.muted)
            }
        }
    }

    // MARK: - Helpers

    private func state(_ f: ReportInput.Fault) -> String {
        if let b = f.statusByte {
            return String(localized: String.LocalizationValue(DTCStatus(raw: b).summaryKey))
        }
        return String(localized: String.LocalizationValue(f.kind))
    }

    private func number(_ v: Double) -> String {
        abs(v) >= 100 || v == v.rounded() ? String(format: "%.0f", v) : String(format: "%.2f", v)
    }

    private func duration(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        return s < 60 ? "\(s) s" : "\(s / 60) min \(s % 60) s"
    }

    private func stamp(_ t: Double) -> String {
        let f = DateFormatter()
        f.dateFormat = "d MMM yyyy HH:mm"
        return f.string(from: Date(timeIntervalSince1970: t))
    }

    private func load() {
        do {
            try Database.shared.open()
            switch source {
            case .session(let id): input = try ReportBuilder.build(sessionID: id)
            case .vehicle(let v): input = try ReportBuilder.build(vehicleID: v.id)
            }
            if input == nil { failure = String(localized: "REPORT_MISSING") }
        } catch {
            failure = error.localizedDescription
        }
    }
}

/// The one sentence under a vehicle's name on the home screen. A bare timestamp under a car could be the
/// last connection, the last reading or when a report was written, so the list says which.
enum Subtitles {
    static func lastConnected(_ v: VehicleRecord) -> String {
        guard let at = v.lastConnectedAt else { return String(localized: "never connected") }
        let f = DateFormatter()
        f.dateFormat = "d MMM HH:mm"
        return String(format: String(localized: "LAST_CONNECTED"),
                      f.string(from: Date(timeIntervalSince1970: at)))
    }
}
