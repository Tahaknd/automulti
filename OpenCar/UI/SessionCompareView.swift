import SwiftUI

/// Two recorded sessions of one vehicle side by side: per signal, the mean and range each session
/// measured and the difference of the means; then the fault codes each held. Our own arithmetic over
/// stored samples, so the figures are set in the text face where they are not the vehicle's own words.
struct SessionCompareView: View {
    let firstID: String
    let secondID: String
    @State private var first: ReportInput?
    @State private var second: ReportInput?
    @State private var failure: String?

    var body: some View {
        ScreenScroll {
            if let failure {
                Banner(message: failure).padding(20).inset()
            } else if let first, let second {
                let rows = SessionCompare.rows(first: first.signals, second: second.signals)
                let faults = SessionCompare.faults(first: first.faults, second: second.faults)
                VStack(alignment: .leading, spacing: Theme.section) {
                    heading(first, second)
                    Banner(message: String(localized: "COMPARE_PREAMBLE"), tone: Theme.inkSecondary, icon: "info.circle.fill")
                        .inset()
                    signals(rows)
                    faultSection(faults)
                }
                .padding(.vertical, 24)
            }
        }
        .background(Theme.base)
        .navigationTitle(String(localized: "COMPARE_TITLE"))
        .navigationBarTitleDisplayMode(.inline)
        .task { load() }
    }

    private func heading(_ a: ReportInput, _ b: ReportInput) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(a.vehicle.title)
                .font(.text(.title2, .bold))
                .foregroundStyle(Theme.ink)
            Text("A · \(stamp(a.sessions.first?.startedAt ?? 0))")
                .font(.text(.subheadline))
                .foregroundStyle(Theme.inkSecondary)
            Text("B · \(stamp(b.sessions.first?.startedAt ?? 0))")
                .font(.text(.subheadline))
                .foregroundStyle(Theme.inkSecondary)
        }
        .inset()
    }

    private func signals(_ rows: [SessionCompare.Row]) -> some View {
        VStack(alignment: .leading, spacing: Theme.row) {
            SectionHeader(title: "COMPARE_SIGNALS", count: rows.filter(\.inBoth).count)
            if rows.isEmpty {
                Text("REPORT_NO_READINGS")
                    .font(.text(.subheadline))
                    .foregroundStyle(Theme.inkSecondary)
                    .inset()
            } else {
                Panel(inset: false) {
                    VStack(spacing: 0) {
                        ForEach(rows) { row in
                            signalRow(row)
                            if row.id != rows.last?.id { Hairline() }
                        }
                    }
                }
            }
        }
    }

    private func signalRow(_ row: SessionCompare.Row) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(row.name)
                    .font(.text(.subheadline, .semibold))
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if let delta = row.meanDelta {
                    Text("Δ \(SessionCompare.signed(delta))\(row.unit.isEmpty ? "" : " \(row.unit)")")
                        .font(.text(.subheadline, .semibold))
                        .foregroundStyle(Theme.ink)
                }
            }
            side("A", row.first, unit: row.unit)
            side("B", row.second, unit: row.unit)
            if let identifier = row.identifier { Text(identifier).provenance() }
        }
        .padding(.horizontal, Theme.page)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }

    private func side(_ label: String, _ stats: SessionCompare.Stats?, unit: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.text(.footnote, .semibold))
                .foregroundStyle(Theme.inkSecondary)
                .frame(width: 16, alignment: .leading)
            if let stats {
                Text(String(format: String(localized: "COMPARE_STATS"), DecodedText.number(stats.mean),
                            DecodedText.number(stats.min), DecodedText.number(stats.max), stats.count))
                    .font(.text(.footnote))
                    .foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("COMPARE_NOT_MEASURED")
                    .font(.text(.footnote))
                    .foregroundStyle(Theme.inkTertiary)
            }
        }
    }

    private func faultSection(_ diff: SessionCompare.FaultDiff) -> some View {
        VStack(alignment: .leading, spacing: Theme.row) {
            SectionHeader(title: "REPORT_FAULTS", count: diff.both.count + diff.onlyFirst.count + diff.onlySecond.count)
            if diff.both.isEmpty && diff.onlyFirst.isEmpty && diff.onlySecond.isEmpty {
                Text("REPORT_NO_FAULTS")
                    .font(.text(.subheadline))
                    .foregroundStyle(Theme.inkSecondary)
                    .inset()
            } else {
                Panel {
                    VStack(alignment: .leading, spacing: 8) {
                        faultList("COMPARE_FAULTS_BOTH", diff.both)
                        faultList("COMPARE_FAULTS_ONLY_A", diff.onlyFirst)
                        faultList("COMPARE_FAULTS_ONLY_B", diff.onlySecond)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    @ViewBuilder
    private func faultList(_ title: LocalizedStringKey, _ codes: [String]) -> some View {
        if !codes.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.text(.footnote, .semibold))
                    .foregroundStyle(Theme.inkSecondary)
                ForEach(codes, id: \.self) { code in
                    Text(code)
                        .font(.data(.callout, .medium))
                        .foregroundStyle(Theme.ink)
                }
            }
        }
    }

    private func stamp(_ t: Double) -> String {
        let f = DateFormatter()
        f.dateFormat = "d MMM yyyy HH:mm"
        return f.string(from: Date(timeIntervalSince1970: t))
    }

    private func load() {
        do {
            try Database.shared.open()
            first = try ReportBuilder.build(sessionID: firstID)
            second = try ReportBuilder.build(sessionID: secondID)
            if first == nil || second == nil { failure = String(localized: "REPORT_MISSING") }
        } catch {
            failure = error.localizedDescription
        }
    }
}
