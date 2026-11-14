import SwiftUI

/// Fault codes exactly as the ECUs reported them. No code is translated into a cause here: a P0301 means the
/// ECU counted misfires on cylinder 1, not that a coil is bad, and this app does not pretend otherwise.
struct DTCView: View {
    @EnvironmentObject var session: VehicleSession

    private func count(_ o: VehicleSession.DTCOutcome) -> String {
        if case .answered(let codes) = o { return "\(codes.count)" }
        return "—"
    }

    var body: some View {
        ZStack {
            Theme.chassis.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("FAULT CODES")
                        .font(.system(size: 18, weight: .semibold, design: .monospaced))
                        .tracking(2)

                    Button(session.readingDtcs ? "Reading…" : "Read codes") { session.readDTCs() }
                        .buttonStyle(PanelButton())
                        .disabled(session.readingDtcs || !session.isLive)

                    Button(session.readingDtcs ? "Reading…" : "Scan every ECU") { session.readUDSFaults() }
                        .buttonStyle(PanelButton())
                        .disabled(session.readingDtcs || !session.isLive)

                    if let err = session.dtcError { FailureBlock(message: err) }

                    if !session.udsFaults.isEmpty || session.udsNote != nil {
                        VStack(alignment: .leading, spacing: 10) {
                            TerminalBlock(label: "every ecu", accessory: "\(session.udsFaults.count)")
                            if let note = session.udsNote {
                                Text(note)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(Theme.muted)
                            }
                            ForEach(session.udsFaults) { f in UDSFaultRow(fault: f) }
                        }
                    }

                    if session.dtcResults.isEmpty {
                        Text("DTC_NOTE")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(Theme.muted)
                    }

                    ForEach(DTCKind.allCases) { kind in
                        if let outcome = session.dtcResults[kind.rawValue] {
                            VStack(alignment: .leading, spacing: 10) {
                                TerminalBlock(label: kind.title, accessory: count(outcome))
                                switch outcome {
                                case .noAnswer:
                                    // Said plainly, because "none reported" would be a claim the vehicle
                                    // never made.
                                    Text("DTC_NO_ANSWER")
                                        .font(.system(size: 13, design: .monospaced))
                                        .foregroundStyle(Theme.muted)
                                        .fixedSize(horizontal: false, vertical: true)
                                case .failed(let why):
                                    Text(why)
                                        .font(.system(size: 13, design: .monospaced))
                                        .foregroundStyle(Theme.alert)
                                        .fixedSize(horizontal: false, vertical: true)
                                case .answered(let codes):
                                if codes.isEmpty {
                                    Text("DTC_ZERO_REPORTED")
                                        .font(.system(size: 13, design: .monospaced))
                                        .foregroundStyle(Theme.verified)
                                        .fixedSize(horizontal: false, vertical: true)
                                } else {
                                    ForEach(codes, id: \.self) { code in
                                        HStack(spacing: 12) {
                                            StatusLED(color: Theme.alert)
                                            Text(code)
                                                .font(.system(size: 20, weight: .medium, design: .monospaced))
                                                .foregroundStyle(Theme.ink)
                                            Spacer()
                                            Text("SAE J2012").silkscreen()
                                        }
                                        .padding(.vertical, 8)
                                    }
                                }
                                }
                            }
                        }
                    }
                }
                .padding(20)
            }
        }
    }
}

/// One fault from ISO 14229 service 0x19. The status byte is shown in full under the summary, so the word
/// "active" can be checked against the bits it came from rather than taken on trust.
struct UDSFaultRow: View {
    let fault: UDSFault

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 12) {
                StatusLED(color: fault.status.isActive ? Theme.alert : Theme.muted,
                          lit: fault.status.isActive)
                Text(fault.code)
                    .font(.system(size: 19, weight: .medium, design: .monospaced))
                    .foregroundStyle(Theme.ink)
                Spacer()
                Text(LocalizedStringKey(fault.status.summaryKey))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(fault.status.isActive ? Theme.alert : Theme.muted)
            }
            Text(LocalizedStringKey(fault.area)).silkscreen()
            Text("ecu \(fault.ecu) · status 0x\(String(format: "%02X", fault.status.raw)) · \(fault.status.setBits.joined(separator: ", "))")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 8)
    }
}
