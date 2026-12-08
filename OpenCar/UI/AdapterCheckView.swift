import SwiftUI

/// The adapter's own report card.
///
/// Everything this app knows about a car arrives through a small plastic box, and the boxes differ
/// enormously. This screen measures the box: how fast it answers, whether it drops requests, whether a
/// reply too long for one frame survives, and whether a single control unit can be addressed. When a
/// read comes back empty, the first question is whether the car was silent or the adapter could not
/// carry the answer — and until now there was no way to tell them apart.
struct AdapterCheckView: View {
    @EnvironmentObject var session: VehicleSession

    var body: some View {
        ScreenScroll {
            VStack(alignment: .leading, spacing: Theme.section) {
                if let c = session.adapterCheck {
                    headline(c)
                    identity(c)
                    speed(c.latency)
                    capabilities(c)
                } else {
                    Banner(message: String(localized: session.isLive ? "ADAPTER_CHECK_INTRO"
                                                                     : "ADAPTER_CHECK_OFFLINE"),
                           tone: Theme.inkSecondary,
                           icon: "info.circle.fill")
                        .inset()
                }

                Button(session.checkingAdapter ? "ADAPTER_CHECK_RUNNING" : "ADAPTER_CHECK_RUN") {
                    session.runAdapterCheck()
                }
                .buttonStyle(PrimaryButton())
                .disabled(session.checkingAdapter || !session.isLive)
                .inset()

                Text("ADAPTER_CHECK_NOTE")
                    .font(.text(.footnote))
                    .foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .inset()
            }
            .padding(.vertical, 24)
        }
        .background(Theme.base)
        .safeAreaInset(edge: .top, spacing: 0) {
            ScreenHeader(title: "ADAPTER_TAB",
                         detail: session.adapterCheck?.device)
                .background(Theme.base)
        }
    }

    // MARK: - Sections

    private func headline(_ c: AdapterCheck) -> some View {
        let tone: Color = switch c.headlineTone {
        case .good: Theme.verified
        case .mixed: Theme.signal
        case .bad: Theme.alert
        }
        let icon = switch c.headlineTone {
        case .good: "checkmark.circle.fill"
        case .mixed: "exclamationmark.circle.fill"
        case .bad: "xmark.circle.fill"
        }
        return Banner(message: String(localized: String.LocalizationValue(c.headlineKey)),
                      tone: tone, icon: icon)
    }

    private func identity(_ c: AdapterCheck) -> some View {
        VStack(alignment: .leading, spacing: Theme.row) {
            SectionHeader(title: "ADAPTER_IDENTITY")
            Panel {
                VStack(spacing: 0) {
                    // What it calls itself, which is a claim and not a measurement. Clones routinely
                    // report a version they do not implement, so the tests below are what counts.
                    DataRow(label: "ADAPTER_DEVICE", value: c.device ?? "—", source: "ATI",
                            note: String(localized: "ADAPTER_DEVICE_NOTE"))
                    Hairline()
                    DataRow(label: "ADAPTER_PROTOCOL", value: c.claimedProtocol ?? "—", source: "ATDP")
                }
            }
        }
    }

    private func speed(_ l: AdapterCheck.Latency) -> some View {
        VStack(alignment: .leading, spacing: Theme.row) {
            SectionHeader(title: "ADAPTER_SPEED")
            Panel {
                VStack(spacing: 0) {
                    DataRow(label: "ADAPTER_MEDIAN", value: ms(l.median),
                            tone: (l.median ?? 0) > 0.25 ? Theme.signal : Theme.ink)
                    Hairline()
                    DataRow(label: "ADAPTER_FASTEST", value: ms(l.fastest), tone: Theme.inkSecondary)
                    Hairline()
                    DataRow(label: "ADAPTER_SLOWEST", value: ms(l.slowest), tone: Theme.inkSecondary)
                    Hairline()
                    DataRow(label: "ADAPTER_RATE",
                            value: l.perSecond.map { String(format: "%.1f/s", $0) } ?? "—",
                            tone: Theme.inkSecondary,
                            note: String(localized: "ADAPTER_RATE_NOTE"))
                    Hairline()
                    DataRow(label: "ADAPTER_UNANSWERED",
                            value: "\(l.unanswered) / \(l.attempted)",
                            tone: l.unanswered > 0 ? Theme.alert : Theme.ink,
                            source: "01 00")
                }
            }
        }
    }

    private func capabilities(_ c: AdapterCheck) -> some View {
        VStack(alignment: .leading, spacing: Theme.row) {
            SectionHeader(title: "ADAPTER_CAPABILITIES")
            Panel(inset: false) {
                VStack(spacing: 0) {
                    capability("ADAPTER_MULTIFRAME", "ADAPTER_MULTIFRAME_WHY", c.multiFrame)
                    Hairline()
                    capability("ADAPTER_TARGETED", "ADAPTER_TARGETED_WHY", c.targeted)
                }
            }
        }
    }

    /// Each capability says what it is, what happened, and what not having it costs — because "targeted
    /// addressing failed" means nothing to most people until you say which feature it takes away.
    private func capability(_ title: String, _ why: String, _ outcome: AdapterCheck.Outcome) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: outcome.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                .font(.text(.body))
                .foregroundStyle(outcome.ok ? Theme.verified : Theme.alert)
            VStack(alignment: .leading, spacing: 3) {
                Text(LocalizedStringKey(title))
                    .font(.text(.subheadline, .medium))
                    .foregroundStyle(Theme.ink)
                Text(outcome.detail)
                    .font(.text(.footnote))
                    .foregroundStyle(outcome.ok ? Theme.inkSecondary : Theme.alert)
                    .fixedSize(horizontal: false, vertical: true)
                if !outcome.ok {
                    Text(LocalizedStringKey(why))
                        .font(.text(.footnote))
                        .foregroundStyle(Theme.inkTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.page)
        .padding(.vertical, 13)
        .accessibilityElement(children: .combine)
    }

    private func ms(_ t: TimeInterval?) -> String {
        guard let t else { return "—" }
        return "\(Int((t * 1000).rounded())) ms"
    }
}
