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
    @StateObject private var garage = GarageList()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // An `onAppear` attached to a view that renders nothing is never called, so the reload hangs
            // off something that always exists. Without this the list stays empty forever.
            Color.clear.frame(height: 0).onAppear { garage.reload() }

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

/// Reports have a tab of their own, reachable whether or not anything is connected: looking at what a car
/// said last week should not require plugging into it again.
struct ReportsTab: View {
    @StateObject private var garage = GarageList()

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.chassis.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Color.clear.frame(height: 0).onAppear { garage.reload() }

                        if garage.vehicles.isEmpty {
                            Text("REPORTS_EMPTY")
                                .font(.system(size: 13, design: .monospaced))
                                .foregroundStyle(Theme.muted)
                                .padding(.top, 8)
                        } else {
                            ForEach(garage.vehicles) { v in
                                NavigationLink {
                                    VehicleDetailView(vehicle: v)
                                } label: {
                                    VehicleRow(vehicle: v,
                                               subtitle: Subtitles.stored(garage.summaries[v.id]),
                                               showsChevron: true)
                                }
                                .buttonStyle(.plain)
                                if v.id != garage.vehicles.last?.id {
                                    Rectangle().fill(Theme.hairline).frame(height: 1)
                                }
                            }
                        }
                    }
                    .padding(20)
                }
            }
            .navigationTitle(Text("Reports"))
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// The report itself. Plain monospace rather than styled markdown on purpose: what is shared is exactly
/// what is on screen, and it stays readable wherever it is pasted.
struct ReportView: View {
    let vehicle: VehicleRecord
    @State private var text = ""
    @State private var failure: String?

    var body: some View {
        ZStack {
            Theme.chassis.ignoresSafeArea()
            ScrollView {
                if let failure {
                    FailureBlock(message: failure).padding(20)
                } else {
                    Text(text)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Theme.ink)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(20)
                }
            }
        }
        .navigationTitle(vehicle.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if !text.isEmpty {
                    ShareLink(item: text) { Image(systemName: "square.and.arrow.up") }
                }
            }
        }
        .task { load() }
    }

    private func load() {
        do {
            try Database.shared.open()
            guard let input = try ReportBuilder.build(vehicleID: vehicle.id) else {
                failure = String(localized: "REPORT_MISSING")
                return
            }
            text = Report.markdown(input)
        } catch {
            failure = error.localizedDescription
        }
    }
}


/// The one sentence under a vehicle's name. Each list says what its date means, because a bare timestamp
/// under a car could be the last connection, the last reading, or when a report was written.
enum Subtitles {
    static func lastConnected(_ v: VehicleRecord) -> String {
        guard let at = v.lastConnectedAt else { return String(localized: "never connected") }
        return String(format: String(localized: "LAST_CONNECTED"), stamp(at))
    }

    static func stored(_ s: VehicleSummary?) -> String {
        guard let s, s.sessions > 0 else { return String(localized: "NOTHING_STORED") }
        var parts = [String(format: String(localized: "N_SESSIONS"), s.sessions),
                     String(format: String(localized: "N_SIGNALS"), s.signals)]
        if s.faults > 0 { parts.append(String(format: String(localized: "N_FAULTS"), s.faults)) }
        if let at = s.lastSampleAt {
            parts.append(String(format: String(localized: "LAST_READ"), stamp(at)))
        }
        return parts.joined(separator: " · ")
    }

    private static func stamp(_ t: Double) -> String {
        let f = DateFormatter()
        f.dateFormat = "d MMM HH:mm"
        return f.string(from: Date(timeIntervalSince1970: t))
    }
}
