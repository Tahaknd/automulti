import SwiftUI

/// The vehicles this phone has met, on the connect screen. Nobody added them: each one appeared because a
/// car answered, so this list is a record of what was actually connected to.
struct GarageSection: View {
    @State private var vehicles: [VehicleRecord] = (try? Garage.all()) ?? []
    @State private var openReport: VehicleRecord?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // An `onAppear` attached to a view that renders nothing is never called, so the reload hangs
            // off something that always exists. Without this the list stays empty forever.
            Color.clear.frame(height: 0).onAppear { reload() }

            if !vehicles.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    TerminalBlock(label: "vehicles", accessory: "\(vehicles.count)")
                        .padding(.bottom, 10)
                    ForEach(vehicles) { v in
                        Button { openReport = v } label: {
                            HStack(spacing: 12) {
                                StatusLED(color: v.vin != nil ? Theme.verified : Theme.muted,
                                          lit: v.vin != nil)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(v.title)
                                        .font(.system(size: 15, weight: .medium, design: .monospaced))
                                        .foregroundStyle(Theme.ink)
                                        .lineLimit(1)
                                    Text(seen(v)).silkscreen()
                                }
                                Spacer()
                                Image(systemName: "doc.plaintext")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.muted)
                            }
                            .padding(.vertical, 11)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if v.id != vehicles.last?.id {
                            Rectangle().fill(Theme.hairline).frame(height: 1)
                        }
                    }
                }
            }
        }
        .sheet(item: $openReport) { v in ReportView(vehicle: v) }
    }

    private func seen(_ v: VehicleRecord) -> String {
        guard let at = v.lastConnectedAt else { return String(localized: "never connected") }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: Date(timeIntervalSince1970: at))
    }

    private func reload() {
        try? Database.shared.open()
        vehicles = (try? Garage.all()) ?? []
    }
}

/// The report itself. Rendered as plain monospace rather than styled markdown on purpose: what is shared is
/// exactly what is on screen, and it stays readable wherever it is pasted.
struct ReportView: View {
    let vehicle: VehicleRecord
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var failure: String?

    var body: some View {
        NavigationStack {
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
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    if !text.isEmpty {
                        ShareLink(item: text) { Image(systemName: "square.and.arrow.up") }
                    }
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
