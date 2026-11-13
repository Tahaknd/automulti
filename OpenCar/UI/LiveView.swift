import SwiftUI

/// The instrument face. Everything on it was reported by the vehicle in this session; nothing is inferred.
struct LiveView: View {
    @EnvironmentObject var session: VehicleSession
    @State private var now = Date()

    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            Theme.chassis.ignoresSafeArea()
            VStack(spacing: 0) {
                statusBar
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if let primary = session.readings.first(where: { $0.key == "rpm" }) {
                            PrimaryReadout(reading: primary)
                        }
                        TerminalBlock(label: "readings", accessory: "\(session.readings.count)")
                        if session.readings.isEmpty {
                            Text("Waiting for the first answer from the vehicle…")
                                .font(.system(size: 13, design: .monospaced))
                                .foregroundStyle(Theme.muted)
                        } else {
                            readingRows
                        }
                        if !session.marks.isEmpty { marksSection }
                        identitySection
                    }
                    .padding(20)
                    .padding(.bottom, 120)
                }
            }
            VStack {
                Spacer()
                markButton
            }
        }
        .onReceive(tick) { now = $0 }
    }

    private var statusBar: some View {
        HStack(spacing: 12) {
            StatusLED(color: Theme.verified)
            VStack(alignment: .leading, spacing: 2) {
                Text("live · vehicle data").silkscreen()
                Text(session.identity["protocol"] ?? "connected")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
            }
            Spacer()
            Text(elapsedText)
                .font(.system(size: 13, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(Theme.muted)
            Button {
                session.disconnect()
            } label: {
                Text("stop")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .tracking(1)
                    .textCase(.uppercase)
                    .foregroundStyle(Theme.alert)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .overlay(RoundedRectangle(cornerRadius: Theme.radius).stroke(Theme.alert.opacity(0.5), lineWidth: 1))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Theme.panel)
        .overlay(Rectangle().fill(Theme.hairline).frame(height: 1), alignment: .bottom)
    }

    private var elapsedText: String {
        let s = Int(session.elapsed)
        return String(format: "%02d:%02d", s / 60, s % 60)
    }

    private var readingRows: some View {
        VStack(spacing: 0) {
            ForEach(session.readings) { r in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(LocalizedStringKey(r.name))
                            .font(.system(size: 13, design: .monospaced))
                            .foregroundStyle(Theme.ink)
                            .lineLimit(1)
                        Text("\(Signals.byKey[r.key]?.identifier ?? "—") · ecu \(r.ecu)").silkscreen()
                    }
                    Spacer()
                    Readout(text: r.display, size: 19)
                    Text(r.unit)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.muted)
                        .frame(width: 42, alignment: .leading)
                }
                .padding(.vertical, 11)
                if r.id != session.readings.last?.id {
                    Rectangle().fill(Theme.hairline).frame(height: 1)
                }
            }
        }
    }

    private var marksSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            TerminalBlock(label: "marks", accessory: "\(session.marks.count)")
            ForEach(session.marks.reversed()) { m in
                HStack(spacing: 12) {
                    StatusLED(color: Theme.alert)
                    Text("+\(String(format: "%.1f", m.elapsed)) s")
                        .font(.system(size: 13, design: .monospaced))
                        .monospacedDigit()
                    Text(m.snapshot["rpm"].map { "rpm \($0)" } ?? "")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Theme.muted)
                    Spacer()
                }
                .padding(.vertical, 6)
            }
        }
    }

    private var identitySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            TerminalBlock(label: "vehicle")
            if let vin = session.vin {
                Field(label: "vin", value: vin, tone: Theme.verified, note: String(localized: "read from the vehicle"))
            } else {
                Field(label: "vin", value: "—", tone: Theme.muted, note: session.vinNote)
            }
            // Everything below came from the vehicle's own answers, not from a model database.
            if let f = session.vehicleFacts.fuelType {
                Field(label: "fuel type", value: String(localized: String.LocalizationValue(f.label)),
                      tone: Theme.verified, note: "01 51")
            }
            if let std = session.vehicleFacts.obdStandard {
                Field(label: "obd standard", value: std, tone: Theme.ink, note: "01 1C")
            }
            if !session.vehicleFacts.oxygenSensors.isEmpty {
                Field(label: "oxygen sensors",
                      value: session.vehicleFacts.oxygenSensors.joined(separator: "  "),
                      tone: Theme.ink, note: "01 13 / 01 1D")
            }
            if let facts = session.vehicleFacts.vinFacts {
                Field(label: "built by",
                      value: [facts.manufacturer, facts.region].compactMap { $0 }.joined(separator: ", "),
                      tone: Theme.ink,
                      note: "wmi \(facts.wmi)")
                if let y = facts.modelYearCandidates.first {
                    Field(label: "model year", value: "\(y)", tone: Theme.muted,
                          note: String(localized: "MODEL_YEAR_NOTE"))
                }
            }
            if let cal = session.vehicleFacts.calibrationID {
                Field(label: "ecu calibration", value: cal, tone: Theme.ink, note: "09 04")
            }
            Field(label: "mode 01 pids reported", value: "\(session.supportedPids.count)", tone: Theme.ink)
            if !session.supportedMids.isEmpty {
                Field(label: "mode 06 monitors", value: "\(session.supportedMids.count)", tone: Theme.ink)
            }
            ForEach(session.ecuNames.sorted(by: { $0.key < $1.key }), id: \.key) { header, name in
                Field(label: "ecu \(header)", value: name, tone: Theme.ink)
            }
            ForEach(["transport", "elm_version", "stn_version", "voltage_v"], id: \.self) { k in
                if let v = session.identity[k] {
                    Field(label: k.replacingOccurrences(of: "_", with: " "), value: v, tone: Theme.muted)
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
                colors: [Theme.chassis.opacity(0), Theme.chassis],
                startPoint: .top, endPoint: .bottom)
                .frame(height: 32)
            Button {
                session.mark()
                UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
            } label: {
                VStack(spacing: 2) {
                    Text("MARK")
                        .font(.system(size: 26, weight: .bold, design: .monospaced))
                        .tracking(4)
                    Text("press when you feel it").silkscreen()
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
                .background(Theme.alert.opacity(0.16))
                .background(Theme.panel)
                .overlay(RoundedRectangle(cornerRadius: Theme.markRadius).stroke(Theme.alert, lineWidth: 1.5))
                .clipShape(RoundedRectangle(cornerRadius: Theme.markRadius))
                .foregroundStyle(Theme.alert)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 20)
            .padding(.bottom, 10)
            .background(Theme.chassis)
        }
    }
}

struct Field: View {
    let label: String
    let value: String
    var tone: Color = Theme.ink
    var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(LocalizedStringKey(label)).silkscreen()
                Spacer()
                Text(value)
                    .font(.system(size: 13, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(tone)
                    .multilineTextAlignment(.trailing)
            }
            if let note {
                Text(note)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct PrimaryReadout: View {
    let reading: Reading

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(LocalizedStringKey(reading.name)).silkscreen()
            HStack(alignment: .lastTextBaseline, spacing: 8) {
                Readout(text: reading.display, size: 56)
                Text(reading.unit)
                    .font(.system(size: 15, design: .monospaced))
                    .foregroundStyle(Theme.muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Theme.panel)
        .clipShape(RoundedRectangle(cornerRadius: Theme.radius))
    }
}
