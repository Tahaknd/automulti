import SwiftUI

/// Monitor test results (Mode 06) under the readiness list: the numbers behind "complete", with the
/// limits the ECU tests them against. Read only when asked for.
struct MonitorTestsSection: View {
    @EnvironmentObject var session: VehicleSession

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.row) {
            SectionHeader(title: "MODE06_TITLE", note: "06")
            if session.supportedMids.isEmpty {
                Text("MODE06_UNSUPPORTED")
                    .font(.text(.footnote))
                    .foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .inset()
            } else {
                Button(session.readingMonitorTests ? String(localized: "Reading…") : String(localized: "MODE06_READ")) {
                    session.readMonitorTests()
                }
                .buttonStyle(SecondaryButton())
                .disabled(session.readingMonitorTests || !session.isLive)
                .inset()
            }
            if let tests = session.monitorTests {
                if tests.isEmpty {
                    Text("MODE06_NONE")
                        .font(.text(.subheadline))
                        .foregroundStyle(Theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .inset()
                } else {
                    Panel(inset: false) {
                        VStack(spacing: 0) {
                            ForEach(Array(tests.enumerated()), id: \.offset) { n, test in
                                MonitorTestRow(test: test)
                                if n != tests.count - 1 { Hairline() }
                            }
                        }
                    }
                    Text("MODE06_NOTE")
                        .font(.text(.footnote))
                        .foregroundStyle(Theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .inset()
                }
            }
        }
    }
}

struct MonitorTestRow: View {
    let test: MonitorTest

    private var verdict: (key: String, icon: String, tone: Color) {
        switch test.verdict {
        case .passed: return ("MODE06_PASSED", "checkmark.circle.fill", Theme.verified)
        case .failed: return ("MODE06_FAILED", "xmark.octagon.fill", Theme.alert)
        case .notRun: return ("MODE06_NOT_RUN", "clock", Theme.inkSecondary)
        case .unknownScaling: return ("MODE06_UNKNOWN", "questionmark.circle", Theme.inkSecondary)
        }
    }

    var body: some View {
        let text = MonitorTestText(test)
        VStack(alignment: .leading, spacing: 4) {
            Text(text.title)
                .font(.text(.subheadline))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(text.value)
                    .font(.data(.body, .medium))
                    .foregroundStyle(Theme.ink)
                Spacer(minLength: 8)
                // An icon and a word, not a colour alone.
                Image(systemName: verdict.icon).foregroundStyle(verdict.tone)
                Text(LocalizedStringKey(verdict.key))
                    .font(.text(.footnote))
                    .foregroundStyle(verdict.tone)
            }
            Text(String(format: String(localized: "MODE06_LIMITS"), text.min, text.max)).provenance()
            Text(text.source).provenance()
        }
        .padding(.horizontal, Theme.page)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
}
