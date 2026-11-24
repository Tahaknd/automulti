import SwiftUI

/// The instrument face. Everything on it was reported by the vehicle in this session; nothing is inferred.
struct LiveView: View {
    @EnvironmentObject var session: VehicleSession
    @State private var now = Date()

    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            statusBar
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.section) {
                    if let primary = session.readings.first(where: { $0.key == "rpm" }) {
                        PrimaryReadout(reading: primary)
                    }
                    SectionHeader(title: "readings", count: session.readings.count)
                        .padding(.bottom, -Theme.section + Theme.row)
                    if session.readings.isEmpty {
                        Text("Waiting for the first answer from the vehicle…")
                            .font(.text(.subheadline))
                            .foregroundStyle(Theme.inkSecondary)
                    } else {
                        readingRows
                    }
                    if !session.marks.isEmpty { marksSection }
                    identitySection
                }
                .padding(.horizontal, Theme.page)
                .padding(.vertical, 24)
            }
        }
        .background(Theme.base)
        // An inset, not a sibling. Two sibling views in a body make a tuple, which TabView counted as a
        // second tab — and a floating overlay would have needed the scroll content padded by hand to
        // stop the last reading hiding under the control. The inset reserves its own space.
        .safeAreaInset(edge: .bottom, spacing: 0) { markButton }
        .onReceive(tick) { now = $0 }
    }

    private var statusBar: some View {
        HStack(spacing: 12) {
            StatusLED(color: Theme.verified)
            VStack(alignment: .leading, spacing: 2) {
                Text("live · vehicle data")
                    .font(.text(.subheadline, .medium))
                    .foregroundStyle(Theme.ink)
                Text(session.identity["protocol"] ?? "connected")
                    .provenance()
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(elapsedText)
                .font(.data(.callout))
                .monospacedDigit()
                .foregroundStyle(Theme.inkSecondary)
            Button {
                session.disconnect()
            } label: {
                Text("stop")
                    .font(.text(.subheadline, .semibold))
                    .foregroundStyle(Theme.alert)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 36)
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
                            .stroke(Theme.alert.opacity(0.55), lineWidth: 1))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(Theme.surface)
        .overlay(Rectangle().fill(Theme.hairline).frame(height: 1), alignment: .bottom)
    }

    private var elapsedText: String {
        let s = Int(session.elapsed)
        return String(format: "%02d:%02d", s / 60, s % 60)
    }

    private var readingRows: some View {
        Card(padding: 0) {
            VStack(spacing: 0) {
                ForEach(session.readings) { r in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(LocalizedStringKey(r.name))
                                .font(.text(.subheadline))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(2)
                            Text("\(Signals.byKey[r.key]?.identifier ?? "—") · ECU \(r.ecu)")
                                .provenance()
                        }
                        Spacer(minLength: 8)
                        Readout(text: r.display, unit: r.unit)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .accessibilityElement(children: .combine)
                    if r.id != session.readings.last?.id { Hairline() }
                }
            }
        }
    }

    private var marksSection: some View {
        VStack(alignment: .leading, spacing: Theme.row) {
            SectionHeader(title: "marks", count: session.marks.count)
            Card(padding: 0) {
                VStack(spacing: 0) {
                    ForEach(Array(session.marks.reversed().enumerated()), id: \.element.id) { n, m in
                        HStack(spacing: 12) {
                            StatusLED(color: Theme.alert)
                            Text("+\(String(format: "%.1f", m.elapsed)) s")
                                .font(.data(.subheadline, .medium))
                                .monospacedDigit()
                                .foregroundStyle(Theme.ink)
                            Text(m.snapshot["rpm"].map { "rpm \($0)" } ?? "")
                                .font(.data(.subheadline))
                                .foregroundStyle(Theme.inkSecondary)
                            Spacer(minLength: 8)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)
                        if n != session.marks.count - 1 { Hairline() }
                    }
                }
            }
        }
    }

    private var identitySection: some View {
        VStack(alignment: .leading, spacing: Theme.row) {
            SectionHeader(title: "vehicle")
            Card {
              VStack(spacing: 0) {
            if let vin = session.vin {
                DataRow(label: "vin", value: vin, tone: Theme.verified, note: String(localized: "read from the vehicle"))
            } else {
                DataRow(label: "vin", value: "—", tone: Theme.inkTertiary, note: session.vinNote)
            }
            // Everything below came from the vehicle's own answers, not from a model database.
            if let f = session.vehicleFacts.fuelType {
                DataRow(label: "fuel type", value: String(localized: String.LocalizationValue(f.label)),
                      tone: Theme.verified, source: "01 51")
            }
            if let std = session.vehicleFacts.obdStandard {
                DataRow(label: "obd standard", value: std, tone: Theme.ink, source: "01 1C")
            }
            if !session.vehicleFacts.oxygenSensors.isEmpty {
                DataRow(label: "oxygen sensors",
                      value: session.vehicleFacts.oxygenSensors.joined(separator: "  "),
                      tone: Theme.ink, source: "01 13 / 01 1D")
            }
            if let facts = session.vehicleFacts.vinFacts {
                DataRow(label: "built by",
                      value: [facts.manufacturer, facts.region].compactMap { $0 }.joined(separator: ", "),
                      tone: Theme.ink,
                      source: "WMI \(facts.wmi)")
                if let y = facts.modelYearCandidates.first {
                    DataRow(label: "model year", value: "\(y)", tone: Theme.inkSecondary,
                          note: String(localized: "MODEL_YEAR_NOTE"))
                }
            }
            if let cal = session.vehicleFacts.calibrationID {
                DataRow(label: "ecu calibration", value: cal, tone: Theme.ink, source: "09 04")
            }
            DataRow(label: "mode 01 pids reported", value: "\(session.supportedPids.count)", tone: Theme.ink)
            if !session.supportedMids.isEmpty {
                DataRow(label: "mode 06 monitors", value: "\(session.supportedMids.count)", tone: Theme.ink)
            }
            ForEach(session.ecuNames.sorted(by: { $0.key < $1.key }), id: \.key) { header, name in
                DataRow(label: "ECU \(header)", value: name, tone: Theme.ink)
            }
            ForEach(["transport", "elm_version", "stn_version", "voltage_v"], id: \.self) { k in
                if let v = session.identity[k] {
                    DataRow(label: k.replacingOccurrences(of: "_", with: " "), value: v,
                            tone: Theme.inkSecondary)
                }
            }
              }
            }
        }
    }

    /// The signature moment: you feel the shake, you press. Findable without looking, and the only red
    /// block on the screen.
    private var markButton: some View {
        VStack(spacing: 0) {
            // The readings must not appear to run through the control: fade them out, then sit on solid chassis.
            LinearGradient(
                colors: [Theme.base.opacity(0), Theme.base],
                startPoint: .top, endPoint: .bottom)
                .frame(height: 32)
            Button {
                session.mark()
                UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
            } label: {
                VStack(spacing: 3) {
                    Text("MARK")
                        .font(.text(.title, .bold))
                        .tracking(3)
                    Text("press when you feel it")
                        .font(.text(.footnote))
                        .foregroundStyle(Theme.alert.opacity(0.85))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 19)
                .background(Theme.alert.opacity(0.16))
                .background(Theme.surface)
                .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                        .stroke(Theme.alert, lineWidth: 1.5))
                .foregroundStyle(Theme.alert)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 20)
            .padding(.bottom, 10)
            .background(Theme.base)
        }
    }
}

struct PrimaryReadout: View {
    let reading: Reading

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(LocalizedStringKey(reading.name))
                .font(.text(.subheadline))
                .foregroundStyle(Theme.inkSecondary)
            Readout(text: reading.display, unit: reading.unit, prominent: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .stroke(Theme.signal.opacity(0.25), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}
