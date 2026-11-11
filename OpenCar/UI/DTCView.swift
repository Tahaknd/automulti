import SwiftUI

/// Fault codes exactly as the ECUs reported them. No code is translated into a cause here: a P0301 means the
/// ECU counted misfires on cylinder 1, not that a coil is bad, and this app does not pretend otherwise.
struct DTCView: View {
    @EnvironmentObject var session: VehicleSession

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

                    if let err = session.dtcError { FailureBlock(message: err) }

                    if session.dtcs.isEmpty {
                        Text("Mode 03 (stored), 07 (pending) and 0A (permanent) are read on request, not "
                             + "continuously — each read costs bus time.")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(Theme.muted)
                    }

                    ForEach(DTCKind.allCases) { kind in
                        if let codes = session.dtcs[kind.rawValue] {
                            VStack(alignment: .leading, spacing: 10) {
                                TerminalBlock(label: kind.title, accessory: "\(codes.count)")
                                if codes.isEmpty {
                                    Text("none reported")
                                        .font(.system(size: 13, design: .monospaced))
                                        .foregroundStyle(Theme.muted)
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
                .padding(20)
            }
        }
    }
}
