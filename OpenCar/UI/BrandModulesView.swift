import SwiftUI

/// Manufacturer modules from the data package: values a make's own control units report, beyond the
/// standard OBD set.
///
/// Read-only. The requests are the package's own bytes, and only the four read services (`BrandRead`).
/// Most modules were transcribed from open-source projects and have not been confirmed on a car: those
/// are marked as unverified community data on the module itself, not in a footnote, because a number shown
/// without that label reads as a measurement.
struct BrandModulesView: View {
    @EnvironmentObject var session: VehicleSession

    var body: some View {
        ScreenScroll {
            VStack(alignment: .leading, spacing: Theme.section) {
                Banner(message: String(localized: "BRAND_NOTE"), tone: Theme.inkSecondary, icon: "info.circle.fill")
                    .inset()

                if session.brandModules.isEmpty {
                    Text("BRAND_NONE_FOR_VEHICLE")
                        .font(.text(.subheadline))
                        .foregroundStyle(Theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .inset()
                }
                ForEach(session.brandModules) { module in
                    BrandModuleSection(module: module)
                }

                if !session.otherBrandModules.isEmpty {
                    DisclosureGroup {
                        VStack(spacing: 0) {
                            ForEach(session.otherBrandModules) { module in
                                HStack(alignment: .firstTextBaseline, spacing: 12) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(module.title)
                                            .font(.text(.subheadline))
                                            .foregroundStyle(Theme.ink)
                                            .fixedSize(horizontal: false, vertical: true)
                                        Text(module.isCommunity ? "BRAND_COMMUNITY" : "BRAND_VERIFIED").provenance()
                                    }
                                    Spacer(minLength: 8)
                                    Button(String(localized: "BRAND_ADD")) { session.chooseBrandModule(module.id, true) }
                                        .font(.text(.subheadline))
                                }
                                .padding(.vertical, 10)
                                Hairline()
                            }
                        }
                    } label: {
                        Text("BRAND_ADD_BY_HAND")
                            .font(.text(.subheadline))
                            .foregroundStyle(Theme.ink)
                    }
                    .inset()
                }
            }
            .padding(.vertical, 24)
        }
        .background(Theme.base)
        .safeAreaInset(edge: .top, spacing: 0) {
            ScreenHeader(title: "BRAND_MODULES", detail: "01 / 21 / 22 / 1A")
                .background(Theme.base)
        }
    }
}

/// One module: what it is, how sure the data is, a button to read it, and what came back.
struct BrandModuleSection: View {
    @EnvironmentObject var session: VehicleSession
    let module: BrandModule

    private var result: VehicleSession.BrandModuleResult? { session.brandResults[module.id] }
    private var reading: Bool { session.readingBrand == module.id }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.row) {
            SectionHeader(title: module.title, count: module.parameters.count)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    // The label and the colour together: unverified must not depend on telling two colours apart.
                    Image(systemName: module.isCommunity ? "person.2.fill" : "checkmark.seal.fill")
                        .foregroundStyle(module.isCommunity ? Theme.signal : Theme.verified)
                    Chip(text: String(localized: module.isCommunity ? "BRAND_COMMUNITY" : "BRAND_VERIFIED"),
                         tone: module.isCommunity ? Theme.signal : Theme.verified)
                    Chip(text: String(localized: session.brandIsAutomatic(module) ? "BRAND_BY_VIN" : "BRAND_BY_HAND"))
                }
                Text(module.isCommunity ? "BRAND_COMMUNITY_NOTE" : "BRAND_VERIFIED_NOTE")
                    .font(.text(.footnote))
                    .foregroundStyle(module.isCommunity ? Theme.ink : Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let applies = module.file.appliesTo {
                    Text(applies).provenance()
                }
            }
            .inset()

            HStack(spacing: 10) {
                Button(reading ? String(localized: "Reading…") : String(localized: "BRAND_READ")) {
                    session.readBrandModule(module)
                }
                .buttonStyle(SecondaryButton())
                .disabled(session.readingBrand != nil || session.vagScanning || !session.isLive)
                if !session.brandIsAutomatic(module) {
                    Button(String(localized: "BRAND_REMOVE")) { session.chooseBrandModule(module.id, false) }
                        .font(.text(.subheadline))
                        .disabled(reading)
                }
            }
            .inset()

            if let result {
                values(result)
                unanswered(result)
                skipped(result)
            }
        }
    }

    /// The rows that answered, one line per decoded field.
    private func values(_ result: VehicleSession.BrandModuleResult) -> some View {
        let rows = BrandDisplay.rows(module, outcomes: result.outcomes)
        return Group {
            if rows.isEmpty {
                Text("BRAND_NO_VALUES")
                    .font(.text(.subheadline))
                    .foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .inset()
            } else {
                Panel(inset: false) {
                    VStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { n, row in
                            DataRow(label: row.label, value: row.value, source: row.source)
                                .padding(.horizontal, Theme.page)
                                .padding(.vertical, 8)
                            if n != rows.count - 1 { Hairline() }
                        }
                    }
                }
            }
        }
    }

    /// Rows that were asked and gave nothing: counted, and listed on demand with what the ECU said.
    private func unanswered(_ result: VehicleSession.BrandModuleResult) -> some View {
        let rows = BrandDisplay.unanswered(module, outcomes: result.outcomes)
        return Group {
            if !rows.isEmpty {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(rows) { row in
                            Text("\(row.label): \(row.value)")
                                .font(.text(.footnote))
                                .foregroundStyle(Theme.inkSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.top, 6)
                } label: {
                    Text(String(format: String(localized: "BRAND_ROWS_UNANSWERED"), rows.count))
                        .font(.text(.footnote))
                        .foregroundStyle(Theme.inkSecondary)
                }
                .inset()
            }
            if !result.sessionRefused.isEmpty {
                Text(String(format: String(localized: "BRAND_SESSION_REFUSED"), result.sessionRefused.sorted().joined(separator: ", ")))
                    .font(.text(.footnote))
                    .foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .inset()
            }
        }
    }

    /// Rows that were never asked, each with its reason.
    private func skipped(_ result: VehicleSession.BrandModuleResult) -> some View {
        let reasons = BrandDisplay.skipReasons(result.skipped)
        return Group {
            if !reasons.isEmpty {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(reasons) { reason in
                            Text("\(reason.count) × \(reason.text)")
                                .font(.text(.footnote))
                                .foregroundStyle(Theme.inkSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.top, 6)
                } label: {
                    Text(String(format: String(localized: "BRAND_ROWS_SKIPPED"), result.skipped.count))
                        .font(.text(.footnote))
                        .foregroundStyle(Theme.inkSecondary)
                }
                .inset()
            }
        }
    }
}
