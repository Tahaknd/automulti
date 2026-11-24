import SwiftUI

/// One vehicle, everything known about it in one place: what it said it is, the last value each signal
/// reported, the fault codes it has held, and the sessions behind all of that. The report is a document
/// made from this; this screen is the thing itself.
struct VehicleDetailView: View {
    @State var vehicle: VehicleRecord
    @State private var detail: VehicleDetail?
    @State private var renaming = false
    @State private var draftName = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                identity
                if let d = detail {
                    lastReadings(d)
                    faults(d)
                    sessions(d)
                }
                NavigationLink {
                    ReportView(vehicle: vehicle)
                } label: {
                    Text("All sessions")
                        .font(.system(size: 14, weight: .medium, design: .monospaced))
                        .tracking(1)
                        .textCase(.uppercase)
                        .foregroundStyle(Theme.ink)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Theme.raised)
                        .overlay(RoundedRectangle(cornerRadius: Theme.radius).stroke(Theme.hairline, lineWidth: 1))
                        .clipShape(RoundedRectangle(cornerRadius: Theme.radius))
                }
            }
            .padding(20)
        }
        .background(Theme.chassis)
        .navigationTitle(vehicle.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                // An icon, not the word: "Yeniden adlandır" is wide enough in Turkish to crowd the
                // vehicle's name out of the title.
                Button {
                    draftName = vehicle.nickname ?? ""
                    renaming = true
                } label: {
                    Image(systemName: "pencil")
                }
                .accessibilityLabel(Text("Rename"))
            }
        }
        .alert("Rename", isPresented: $renaming) {
            TextField("RENAME_PLACEHOLDER", text: $draftName)
            Button("Cancel", role: .cancel) {}
            Button("Save") { save() }
        } message: {
            Text("RENAME_NOTE")
        }
        .task { load() }
    }

    // MARK: - Sections

    private var identity: some View {
        VStack(alignment: .leading, spacing: 10) {
            TerminalBlock(label: "vehicle")
            if let vin = vehicle.vin {
                Field(label: "vin", value: vin, tone: Theme.verified,
                      note: String(localized: "read from the vehicle"))
            } else {
                Field(label: "vin", value: "—", tone: Theme.muted,
                      note: String(localized: "VIN_NOT_GIVEN"))
            }
            if !vehicle.manufacturer.isEmpty {
                Field(label: "built by", value: vehicle.manufacturer, tone: Theme.ink, note: "wmi")
            }
            if let fuel = vehicle.fuelType {
                Field(label: "fuel type",
                      value: String(localized: String.LocalizationValue(fuel)),
                      tone: Theme.ink, note: "01 51")
            }
            if let std = vehicle.obdStandard {
                Field(label: "obd standard", value: std, tone: Theme.ink, note: "01 1C")
            }
            // The model is absent on purpose: OBD does not carry it.
            if vehicle.nickname == nil {
                Text("MODEL_NOT_IN_OBD")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(detail?.ecus ?? [], id: \.address) { e in
                Field(label: "ecu \(e.address)", value: e.name ?? "—", tone: Theme.ink)
            }
        }
    }

    private func lastReadings(_ d: VehicleDetail) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            TerminalBlock(label: "last readings", accessory: "\(d.lastReadings.count)")
            if d.lastReadings.isEmpty {
                Text("NO_READINGS_YET").font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Theme.muted)
            } else {
                Text(String(format: String(localized: "READ_AT"), when(d.lastReadings[0].at)))
                    .silkscreen()
                VStack(spacing: 0) {
                    ForEach(d.lastReadings, id: \.key) { r in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(LocalizedStringKey(r.name))
                                    .font(.system(size: 13, design: .monospaced))
                                    .foregroundStyle(Theme.ink)
                                    .lineLimit(1)
                                Text(r.identifier ?? "—").silkscreen()
                            }
                            Spacer()
                            Readout(text: number(r.value), size: 17)
                            Text(r.unit)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Theme.muted)
                                .frame(width: 40, alignment: .leading)
                        }
                        .padding(.vertical, 9)
                        if r.key != d.lastReadings.last?.key {
                            Rectangle().fill(Theme.hairline).frame(height: 1)
                        }
                    }
                }
            }
        }
    }

    private func faults(_ d: VehicleDetail) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            TerminalBlock(label: "fault codes", accessory: "\(d.faults.count)")
            if d.faults.isEmpty {
                Text("NO_FAULTS_YET").font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Theme.muted)
            } else {
                ForEach(Array(d.faults.enumerated()), id: \.offset) { _, f in
                    HStack(spacing: 12) {
                        StatusLED(color: isActive(f) ? Theme.alert : Theme.muted, lit: isActive(f))
                        Text(f.code)
                            .font(.system(size: 16, weight: .medium, design: .monospaced))
                            .foregroundStyle(Theme.ink)
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(state(f))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(isActive(f) ? Theme.alert : Theme.muted)
                            Text(when(f.readAt)).silkscreen()
                        }
                    }
                    .padding(.vertical, 7)
                }
            }
        }
    }

    private func sessions(_ d: VehicleDetail) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            TerminalBlock(label: "sessions", accessory: "\(d.sessions.count)")
            ForEach(Array(d.sessions.enumerated()), id: \.offset) { _, s in
                HStack {
                    Text(when(s.startedAt))
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Theme.ink)
                    Spacer()
                    Text("\(s.sampleCount)").silkscreen()
                }
                .padding(.vertical, 5)
            }
        }
    }

    // MARK: - Helpers

    private func isActive(_ f: ReportInput.Fault) -> Bool {
        if let b = f.statusByte { return DTCStatus(raw: b).isActive }
        return false
    }

    private func state(_ f: ReportInput.Fault) -> String {
        if let b = f.statusByte {
            return String(localized: String.LocalizationValue(DTCStatus(raw: b).summaryKey))
        }
        return String(localized: String.LocalizationValue(f.kind))
    }

    private func number(_ v: Double) -> String {
        abs(v) >= 100 || v == v.rounded() ? String(format: "%.0f", v) : String(format: "%.2f", v)
    }

    private func when(_ t: Double) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: Date(timeIntervalSince1970: t))
    }

    private func load() {
        try? Database.shared.open()
        detail = try? ReportBuilder.detail(vehicleID: vehicle.id)
    }

    private func save() {
        try? Garage.rename(vehicle.id, to: draftName.trimmingCharacters(in: .whitespaces))
        if let fresh = ((try? Garage.get(vehicle.id)) ?? nil) { vehicle = fresh }
    }
}
