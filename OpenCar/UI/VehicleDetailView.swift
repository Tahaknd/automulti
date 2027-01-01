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
        ScreenScroll {
            VStack(alignment: .leading, spacing: Theme.section) {
                identity
                // Most questions about a drive come after it, with the adapter long unplugged.
                NavigationLink { AIMechanicView(stored: vehicle) } label: { Label("AI_ASK_CAR", systemImage: "sparkles") }
                    .buttonStyle(SecondaryButton())
                    .inset()
                if let d = detail {
                    lastReadings(d)
                    faults(d)
                    sessions(d)
                }
                NavigationLink {
                    ReportView(vehicle: vehicle)
                } label: {
                    Text("All sessions")
                        .font(.text(.subheadline, .semibold))
                        .foregroundStyle(Theme.ink)
                        .frame(maxWidth: .infinity, minHeight: Theme.tapTarget)
                        .overlay(
                            RoundedRectangle(cornerRadius: Theme.controlRadius)
                                .stroke(Theme.rule, lineWidth: 1))
                }
                .inset()
            }
            .padding(.vertical, 24)
        }
        .background(Theme.base)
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
        VStack(alignment: .leading, spacing: Theme.row) {
            SectionHeader(title: "vehicle")
            Panel {
                VStack(spacing: 0) {
                    if let vin = vehicle.vin {
                        DataRow(label: "vin", value: vin, tone: Theme.verified,
                                note: String(localized: "read from the vehicle"))
                    } else {
                        DataRow(label: "vin", value: "—", tone: Theme.inkTertiary,
                                note: String(localized: "VIN_NOT_GIVEN"))
                    }
                    if !vehicle.manufacturer.isEmpty {
                        Hairline()
                        DataRow(label: "built by", value: vehicle.manufacturer, source: "WMI")
                    }
                    if let fuel = vehicle.fuelType {
                        Hairline()
                        DataRow(label: "fuel type",
                                value: String(localized: String.LocalizationValue(fuel)),
                                source: "01 51")
                    }
                    if let std = vehicle.obdStandard {
                        Hairline()
                        DataRow(label: "obd standard", value: VehicleID.obdStandardName(std), source: "01 1C")
                    }
                    ForEach(detail?.ecus ?? [], id: \.address) { e in
                        Hairline()
                        DataRow(label: "ECU \(e.address)", value: e.name ?? "—")
                    }
                }
            }
            // The model is absent on purpose: OBD does not carry it.
            if vehicle.nickname == nil {
                Text("MODEL_NOT_IN_OBD")
                    .font(.text(.footnote))
                    .foregroundStyle(Theme.inkTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .inset()
            }
        }
    }

    private func lastReadings(_ d: VehicleDetail) -> some View {
        VStack(alignment: .leading, spacing: Theme.row) {
            SectionHeader(title: "last readings", count: d.lastReadings.count)
            if d.lastReadings.isEmpty {
                Text("NO_READINGS_YET")
                    .font(.text(.subheadline))
                    .foregroundStyle(Theme.inkSecondary)
                    .inset()
            } else {
                Text(String(format: String(localized: "READ_AT"), when(d.lastReadings[0].at)))
                    .font(.text(.footnote))
                    .foregroundStyle(Theme.inkTertiary)
                    .inset()
                Panel(inset: false) {
                    VStack(spacing: 0) {
                        ForEach(d.lastReadings, id: \.key) { r in
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(LocalizedStringKey(r.name))
                                        .font(.text(.subheadline))
                                        .foregroundStyle(Theme.ink)
                                        .lineLimit(2)
                                    Text(r.identifier ?? "—").provenance()
                                }
                                Spacer(minLength: 8)
                                Readout(text: number(r.value), unit: r.unit)
                            }
                            .padding(.horizontal, Theme.page)
                            .padding(.vertical, 11)
                            .accessibilityElement(children: .combine)
                            if r.key != d.lastReadings.last?.key { Hairline() }
                        }
                    }
                }
            }
        }
    }

    private func faults(_ d: VehicleDetail) -> some View {
        VStack(alignment: .leading, spacing: Theme.row) {
            SectionHeader(title: "fault codes", count: d.faults.count)
            if d.faults.isEmpty {
                Text("NO_FAULTS_YET")
                    .font(.text(.subheadline))
                    .foregroundStyle(Theme.inkSecondary)
                    .inset()
            } else {
                Panel(inset: false) {
                    VStack(spacing: 0) {
                        ForEach(Array(d.faults.enumerated()), id: \.offset) { n, f in
                            HStack(spacing: 12) {
                                StatusLED(color: isActive(f) ? Theme.alert : Theme.inkTertiary,
                                          lit: isActive(f))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(f.code)
                                        .font(.data(.title3, .medium))
                                        .foregroundStyle(Theme.ink)
                                    DTCMeaning(code: f.code)
                                }
                                Spacer(minLength: 8)
                                VStack(alignment: .trailing, spacing: 3) {
                                    Text(state(f))
                                        .font(.text(.subheadline, .medium))
                                        .foregroundStyle(isActive(f) ? Theme.alert : Theme.inkSecondary)
                                    Text(when(f.readAt)).provenance()
                                }
                            }
                            .padding(.horizontal, Theme.page)
                            .padding(.vertical, 12)
                            .accessibilityElement(children: .combine)
                            if n != d.faults.count - 1 { Hairline() }
                        }
                    }
                }
            }
        }
    }

    private func sessions(_ d: VehicleDetail) -> some View {
        VStack(alignment: .leading, spacing: Theme.row) {
            SectionHeader(title: "sessions", count: d.sessions.count)
            Panel(inset: false) {
                VStack(spacing: 0) {
                    ForEach(Array(d.sessions.enumerated()), id: \.offset) { n, s in
                        HStack {
                            Text(when(s.startedAt))
                                .font(.data(.subheadline))
                                .foregroundStyle(Theme.ink)
                            Spacer(minLength: 8)
                            Text(String(format: String(localized: "N_SAMPLES"), s.sampleCount))
                                .font(.text(.footnote))
                                .foregroundStyle(Theme.inkTertiary)
                        }
                        .padding(.horizontal, Theme.page)
                        .padding(.vertical, 12)
                        .accessibilityElement(children: .combine)
                        if n != d.sessions.count - 1 { Hairline() }
                    }
                }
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

    /// Two decimals at most, and none that are only zeros.
    ///
    /// The old rule padded every fractional value to exactly two places, so a scale that ends at 63.5
    /// printed as "63.50" and a fuel rate of 1.5 g/s as "1.50" — precision neither the vehicle nor the
    /// arithmetic ever claimed.
    private func number(_ v: Double) -> String {
        if abs(v) >= 100 || abs(v - v.rounded()) < 0.005 { return String(format: "%.0f", v) }
        var s = String(format: "%.2f", v)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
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
