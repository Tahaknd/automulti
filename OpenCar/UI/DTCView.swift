import SwiftUI

/// Fault codes exactly as the ECUs reported them. No code is translated into a cause here: a P0301 means the
/// ECU counted misfires on cylinder 1, not that a coil is bad, and this app does not pretend otherwise.
/// What is shown under a code is its standard ISO/SAE title where it has one (`DTCMeaning`), which names
/// what was reported and nothing more.
struct DTCView: View {
    @EnvironmentObject var session: VehicleSession
    @State private var confirmClear = false

    private func count(_ o: VehicleSession.DTCOutcome) -> String {
        if case .answered(let codes) = o { return "\(codes.count)" }
        return "—"
    }

    var body: some View {
        ScreenScroll {
            VStack(alignment: .leading, spacing: Theme.section) {
                // Reading the fault memory is why you opened this screen, so it is the filled button;
                // sweeping every ECU costs real bus time and is the deliberate second choice.
                VStack(spacing: 10) {
                    Button(session.readingDtcs ? "Reading…" : "Read codes") { session.readDTCs() }
                        .buttonStyle(PrimaryButton())
                        .disabled(session.readingDtcs || !session.isLive)
                    Button(session.readingDtcs ? "Reading…" : "Scan every ECU") { session.readUDSFaults() }
                        .buttonStyle(SecondaryButton())
                        .disabled(session.readingDtcs || !session.isLive)
                    // Clearing is a write: always behind a confirmation that says what it resets.
                    Button(session.clearingCodes ? String(localized: "CLEARING") : String(localized: "CLEAR_CODES")) {
                        confirmClear = true
                    }
                    .buttonStyle(SecondaryButton())
                    .disabled(session.readingDtcs || session.clearingCodes || !session.isLive)
                }
                .inset()
                .confirmationDialog(String(localized: "CLEAR_CODES_TITLE"), isPresented: $confirmClear, titleVisibility: .visible) {
                    Button(String(localized: "CLEAR_CODES"), role: .destructive) { session.clearOBDCodes() }
                    Button(String(localized: "CANCEL"), role: .cancel) {}
                } message: {
                    Text(String(localized: "CLEAR_CODES_WARNING"))
                }

                if let note = session.clearNote {
                    Banner(message: note, tone: Theme.inkSecondary, icon: "eraser.fill").inset()
                }

                if let err = session.dtcError { Banner(message: err).inset() }

                if session.dtcResults.isEmpty && session.udsFaults.isEmpty && session.udsNote == nil {
                    Banner(message: String(localized: "DTC_NOTE"),
                           tone: Theme.inkSecondary,
                           icon: "info.circle.fill")
                        .inset()
                }

                if !session.udsFaults.isEmpty || session.udsNote != nil {
                    VStack(alignment: .leading, spacing: Theme.row) {
                        SectionHeader(title: "every ecu", count: session.udsFaults.count)
                        if let note = session.udsNote {
                            Text(note)
                                .font(.text(.footnote))
                                .foregroundStyle(Theme.inkSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .inset()
                        }
                        if !session.udsFaults.isEmpty {
                            Panel(inset: false) {
                                VStack(spacing: 0) {
                                    ForEach(Array(session.udsFaults.enumerated()), id: \.element.id) { n, f in
                                        UDSFaultRow(fault: f)
                                        if n != session.udsFaults.count - 1 { Hairline() }
                                    }
                                }
                            }
                        }
                    }
                }

                ForEach(DTCKind.allCases) { kind in
                    // The freeze frame belongs to the stored codes: it sits right under them, and is read
                    // only when its button is pressed.
                    if kind == .pending, !session.zev, session.dtcResults[DTCKind.stored.rawValue] != nil {
                        FreezeFrameSection()
                    }
                    if let outcome = session.dtcResults[kind.rawValue] {
                        VStack(alignment: .leading, spacing: Theme.row) {
                            SectionHeader(title: kind.title, note: count(outcome))
                            switch outcome {
                            case .noAnswer:
                                // Said plainly, because "none reported" would be a claim the vehicle
                                // never made.
                                Text("DTC_NO_ANSWER")
                                    .font(.text(.subheadline))
                                    .foregroundStyle(Theme.inkSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .inset()
                            case .notSupported:
                                Text("DTC_NOT_SUPPORTED")
                                    .font(.text(.subheadline))
                                    .foregroundStyle(Theme.inkSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .inset()
                            case .failed(let why):
                                Banner(message: why).inset()
                            case .answered(let codes):
                                if codes.isEmpty {
                                    HStack(spacing: 9) {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(Theme.verified)
                                        Text("DTC_ZERO_REPORTED")
                                            .foregroundStyle(Theme.ink)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    .font(.text(.subheadline))
                                    .inset()
                                } else {
                                    Panel(inset: false) {
                                        VStack(spacing: 0) {
                                            ForEach(Array(codes.enumerated()), id: \.offset) { n, code in
                                                VStack(alignment: .leading, spacing: 5) {
                                                    HStack(spacing: 12) {
                                                        StatusLED(color: Theme.alert)
                                                        Text(code)
                                                            .font(.data(.title2, .medium))
                                                            .foregroundStyle(Theme.ink)
                                                        Spacer(minLength: 8)
                                                        Chip(text: session.dtcReads[kind.rawValue]?.fault(code)?.standard ?? "SAE J2012")
                                                    }
                                                    DTCMeaning(code: code)
                                                    DTCActions(code: code)
                                                    // Which ECU holds the code: the engine's P0301 and
                                                    // the gearbox's are not the same finding.
                                                    if let ecus = session.dtcReads[kind.rawValue]?.ecus(reporting: code), !ecus.isEmpty {
                                                        Text("ECU \(ecus.joined(separator: ", "))").provenance()
                                                    }
                                                    // OBD on UDS: the regulated extended data records of
                                                    // this code (19 06), read when asked for.
                                                    ForEach((session.dtcReads[kind.rawValue]?.faults ?? []).filter { $0.fullCode == code && session.extendedDataAvailable($0) }, id: \.self) { fault in
                                                        ExtendedDataRows(fault: fault)
                                                    }
                                                }
                                                .padding(.horizontal, Theme.page)
                                                .padding(.vertical, 12)
                                                if n != codes.count - 1 { Hairline() }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 24)
        }
        .background(Theme.base)
        .safeAreaInset(edge: .top, spacing: 0) {
            ScreenHeader(title: "FAULT CODES", detail: "03 / 07 / 0A")
                .background(Theme.base)
        }
        .toolbar(.hidden, for: .navigationBar)
    }
}

/// One fault from ISO 14229 service 0x19. The status byte is shown in full under the summary, so the word
/// "active" can be checked against the bits it came from rather than taken on trust.
struct UDSFaultRow: View {
    let fault: UDSFault
    /// What the module stored with the fault (19 06), when it was read.
    var environment: FaultEnvironment? = nil
    /// What the module froze with the fault (19 04, other makes), when it was read.
    var snapshot: FaultSnapshot? = nil
    /// False for a module of a manufacturer scan that did not state a J2012 format: its number is the
    /// manufacturer's own, so no J2012 title and no J2012 area is put beside it (`ModuleFaultStyle`).
    var generic = true

    /// A manufacturer's own number: by the module's format, or by how the code is written (`0x16A500`).
    private var manufacturerCode: Bool { !generic || fault.code.hasPrefix("0x") }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 12) {
                StatusLED(color: fault.status.isActive ? Theme.alert : Theme.inkTertiary,
                          lit: fault.status.isActive)
                Text(fault.code)
                    .font(.data(.title2, .medium))
                    .foregroundStyle(Theme.ink)
                Spacer(minLength: 8)
                Text(LocalizedStringKey(fault.status.summaryKey))
                    .font(.text(.subheadline, .medium))
                    .foregroundStyle(fault.status.isActive ? Theme.alert : Theme.inkSecondary)
            }
            // The standard title, for a code ISO/SAE controls. A manufacturer's code gets no title here:
            // the area line below already says it is manufacturer-defined.
            if manufacturerCode {
                Text("DTC_MODULE_MANUFACTURER")
                    .font(.text(.subheadline))
                    .foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                DTCMeaning(code: fault.code, titleOnly: true)
                Text(LocalizedStringKey(fault.area))
                    .font(.text(.subheadline))
                    .foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                DTCActions(code: fault.code)
            }
            // The failure-type byte is SAE J2012 standard text, not manufacturer data, so it can be named.
            if let ftb = FailureType.name(forCode: fault.code) {
                Text(ftb)
                    .font(.text(.footnote))
                    .foregroundStyle(Theme.inkSecondary)
            }
            if let environment, !environment.summary.isEmpty {
                Text(environment.summary)
                    .font(.data(.footnote))
                    .foregroundStyle(Theme.ink)
                    .accessibilityLabel(Text("FAULT_ENVIRONMENT"))
            }
            if let snapshot, !snapshot.summary.isEmpty {
                Text(String(localized: "FAULT_SNAPSHOT") + " · " + snapshot.summary)
                    .font(.data(.footnote))
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // The three DTC bytes as sent, beside the rendered code: the code is J2012 only by the ECU's word
            // (or, when it did not say, by assumption).
            Text("ECU \(fault.ecu) · DTC 0x\(fault.raw) · status 0x\(String(format: "%02X", fault.status.raw)) · \(fault.status.setBits.joined(separator: ", "))")
                .provenance()
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, Theme.page)
        .padding(.vertical, 13)
        .accessibilityElement(children: .combine)
    }
}
