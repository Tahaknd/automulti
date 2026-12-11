import SwiftUI

/// "Will it pass?" — answered only with what the vehicle reported.
///
/// Three facts come off the port: whether the warning light is commanded on, how many emissions faults
/// are stored, and which of the car's own self-tests have finished running since the codes were last
/// cleared. Those are the things an inspection looks at, and all three are the vehicle's own words.
///
/// What this screen never does is say passed or failed. The rules differ by country and by station, and
/// a verdict would be this app claiming something no OBD request ever told it.
struct ReadinessView: View {
    @EnvironmentObject var session: VehicleSession

    var body: some View {
        ScreenScroll {
            VStack(alignment: .leading, spacing: Theme.section) {
                if let r = session.readiness {
                    lamp(r)
                    monitors(r)
                    if !session.readinessOthers.isEmpty { otherUnits }
                    if let cycle = session.readinessThisCycle { thisCycle(cycle) }
                    note
                    MonitorTestsSection()
                    // The fault-code tab is still behind `Features.faultCodes`; the freeze frame (Mode 02,
                    // read only on request) is reachable here meanwhile. Once the tab is on it lives there.
                    if !Features.faultCodes { FreezeFrameSection() }
                } else {
                    Banner(message: String(localized: session.zev ? "READINESS_ZEV"
                                                      : session.isLive ? "READINESS_WAITING" : "READINESS_OFFLINE"),
                           tone: Theme.inkSecondary,
                           icon: "info.circle.fill")
                        .inset()
                }

                if !session.zev { Button(session.readingReadiness ? "Reading…" : "Refresh") {
                    session.refreshReadiness()
                }
                .buttonStyle(SecondaryButton())
                .disabled(session.readingReadiness || !session.isLive)
                .inset() }
            }
            .padding(.vertical, 24)
        }
        .background(Theme.base)
        .safeAreaInset(edge: .top, spacing: 0) {
            ScreenHeader(title: "READINESS", detail: "01 01 / 01 41")
                .background(Theme.base)
        }
    }

    // MARK: - Sections

    /// The warning light and the stored count, which are the two things that stop an inspection outright.
    private func lamp(_ r: MonitorStatus) -> some View {
        VStack(alignment: .leading, spacing: Theme.row) {
            SectionHeader(title: "READINESS_LAMP")
            Panel {
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        StatusLED(color: r.milOn == true ? Theme.alert : Theme.verified,
                                  lit: r.milOn == true)
                        Text(r.milOn == true ? "LAMP_ON" : "LAMP_OFF")
                            .font(.text(.headline))
                            .foregroundStyle(r.milOn == true ? Theme.alert : Theme.ink)
                        Spacer(minLength: 8)
                        Text(session.readinessECU.map { "01 01 · ECU \($0)" } ?? "01 01").provenance()
                    }
                    .padding(.vertical, 6)
                    .accessibilityElement(children: .combine)
                    Hairline()
                    DataRow(label: "READINESS_STORED",
                            value: "\(r.storedFaultCount ?? 0)",
                            tone: (r.storedFaultCount ?? 0) > 0 ? Theme.alert : Theme.ink,
                            source: "01 01")
                }
            }
        }
    }

    private func monitors(_ r: MonitorStatus) -> some View {
        VStack(alignment: .leading, spacing: Theme.row) {
            SectionHeader(
                title: "READINESS_MONITORS",
                note: String(format: String(localized: "READINESS_SUMMARY"),
                             r.supported.count - r.incomplete.count, r.supported.count))
            if r.supported.isEmpty {
                Text("READINESS_NONE_SUPPORTED")
                    .font(.text(.subheadline))
                    .foregroundStyle(Theme.inkSecondary)
                    .inset()
            } else {
                Panel(inset: false) {
                    VStack(spacing: 0) {
                        ForEach(Array(r.supported.enumerated()), id: \.element.id) { n, m in
                            HStack(spacing: 12) {
                                // A tick or a clock, not two colours: the state has to be readable
                                // without relying on the difference between green and amber.
                                Image(systemName: m.complete ? "checkmark.circle.fill" : "clock")
                                    .font(.text(.body))
                                    .foregroundStyle(m.complete ? Theme.verified : Theme.signal)
                                Text(m.displayName)
                                    .font(.text(.subheadline))
                                    .foregroundStyle(Theme.ink)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 8)
                                Text(m.complete ? "READINESS_COMPLETE" : "READINESS_INCOMPLETE")
                                    .font(.text(.footnote))
                                    .foregroundStyle(m.complete ? Theme.inkSecondary : Theme.signal)
                            }
                            .padding(.horizontal, Theme.page)
                            .padding(.vertical, 12)
                            .accessibilityElement(children: .combine)
                            if session.readinessGroupAvailable(m.key) { groupDetail(m) }
                            if n != r.supported.count - 1 { Hairline() }
                        }
                    }
                }
            }
            // A bit whose meaning changed between revisions of the standard: named, not counted.
            ForEach(r.uncounted) { m in
                Text(String(format: String(localized: "READINESS_UNCOUNTED"), m.displayName))
                    .font(.text(.footnote))
                    .foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .inset()
            }
        }
    }

    /// OBD on UDS only: the fault codes behind one readiness group (`19 56`), read when asked for. On
    /// these cars readiness is per code, so this is the list of what the group is still waiting for.
    @ViewBuilder
    private func groupDetail(_ m: MonitorStatus.Monitor) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let group = session.readinessGroups[m.key] {
                if group.codes.isEmpty {
                    Text("READINESS_GROUP_EMPTY")
                        .font(.text(.footnote))
                        .foregroundStyle(Theme.inkSecondary)
                } else {
                    Text(String(format: String(localized: "READINESS_GROUP_SUMMARY"),
                                group.codes.count - group.waiting.count, group.codes.count))
                        .font(.text(.footnote))
                        .foregroundStyle(Theme.inkSecondary)
                    ForEach(group.codes) { code in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: code.completedSinceClear ? "checkmark" : "clock")
                                .font(.text(.caption))
                                .foregroundStyle(code.completedSinceClear ? Theme.verified : Theme.signal)
                            Text(code.code)
                                .font(.data(.footnote, .medium))
                                .foregroundStyle(Theme.ink)
                            DTCMeaning(code: code.code, titleOnly: true)
                            Spacer(minLength: 4)
                            if !code.completedThisCycle {
                                Text("READINESS_GROUP_NOT_THIS_DRIVE")
                                    .font(.text(.caption))
                                    .foregroundStyle(Theme.inkTertiary)
                            }
                        }
                    }
                }
                Text("19 56 33 \(Bytes.hx(Int(group.rgid))) · ECU \(group.ecu)").provenance()
            } else {
                if let note = session.readinessGroupNotes[m.key] {
                    Text(note)
                        .font(.text(.footnote))
                        .foregroundStyle(Theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button(session.readingReadinessGroup == m.key ? String(localized: "Reading…") : String(localized: "READINESS_GROUP_READ")) {
                    session.readReadinessGroup(m.key)
                }
                .font(.text(.footnote, .semibold))
                .foregroundStyle(Theme.signal)
                .disabled(session.readingReadinessGroup != nil || !session.isLive)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.page)
        .padding(.leading, 30)
        .padding(.bottom, 10)
    }

    /// Secondary, because it answers a different question: not "is the car ready" but "has anything run
    /// since I started driving". Useful while completing a drive cycle, confusing if it leads.
    private func thisCycle(_ r: MonitorStatus) -> some View {
        VStack(alignment: .leading, spacing: Theme.row) {
            SectionHeader(title: "READINESS_THIS_CYCLE")
            Panel {
                // PID 41's "supported" bit means "enabled for this drive cycle", so this is not the count
                // above: it is how many of the tests that can run on this drive have run (AUD-30).
                DataRow(label: "READINESS_CYCLE_DONE",
                        value: "\(r.supported.count - r.incomplete.count) / \(r.supported.count)",
                        source: "01 41")
            }
        }
    }

    /// The other ECUs that answered the readiness request. The summary above is one ECU's; a second
    /// one with its warning-light bit set or a code stored must not be invisible.
    private var otherUnits: some View {
        VStack(alignment: .leading, spacing: Theme.row) {
            SectionHeader(title: "READINESS_OTHER_UNITS", count: session.readinessOthers.count)
            Panel(inset: false) {
                VStack(spacing: 0) {
                    ForEach(Array(session.readinessOthers.enumerated()), id: \.element.id) { n, entry in
                        let alert = entry.status.milOn == true || (entry.status.storedFaultCount ?? 0) > 0
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            StatusLED(color: alert ? Theme.alert : Theme.verified, lit: alert)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("ECU \(entry.ecu)")
                                    .font(.data(.callout, .medium))
                                    .foregroundStyle(Theme.ink)
                                Text(String(format: String(localized: "READINESS_OTHER_UNIT_LINE"),
                                            String(localized: entry.status.milOn == true ? "LAMP_ON" : "LAMP_OFF"),
                                            entry.status.storedFaultCount ?? 0, entry.done, entry.total))
                                    .font(.text(.footnote))
                                    .foregroundStyle(alert ? Theme.alert : Theme.inkSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 8)
                        }
                        .padding(.horizontal, Theme.page)
                        .padding(.vertical, 11)
                        .accessibilityElement(children: .combine)
                        if n != session.readinessOthers.count - 1 { Hairline() }
                    }
                }
            }
        }
    }

    private var note: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "info.circle")
                .font(.text(.footnote))
                .foregroundStyle(Theme.inkTertiary)
            Text("READINESS_NOTE")
                .font(.text(.footnote))
                .foregroundStyle(Theme.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .inset()
    }
}
