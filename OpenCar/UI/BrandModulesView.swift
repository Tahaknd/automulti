import SwiftUI

/// Manufacturer modules from the data package: values a make's own control units report, beyond the
/// standard OBD set.
///
/// Read-only. The requests are the package's own bytes, and only the four read services (`BrandRead`).
/// Most modules were transcribed from open-source projects and have not been confirmed on a car: those
/// are marked as unverified community data on the module itself, not in a footnote, because a number shown
/// without that label reads as a measurement.
///
/// This screen is the list: every module that matches the vehicle, by brand, each with its standing and
/// its source. It is drawn from the index (`BrandIndexEntry`), so nothing is decoded to show
/// it. A module's rows are decoded when its own screen is opened (`BrandModuleDetailView`).
struct BrandModulesView: View {
    @EnvironmentObject var session: VehicleSession

    var body: some View {
        NavigationStack {
            ScreenScroll {
                VStack(alignment: .leading, spacing: Theme.section) {
                    Banner(message: String(localized: "BRAND_NOTE"), tone: Theme.inkSecondary, icon: "info.circle.fill")
                        .inset()

                    // The DQ200 clutch card, for a car whose gearbox file is in its list.
                    if session.brandModules.contains(where: { $0.id == ClutchHealth.moduleID }) {
                        Panel(inset: false) {
                            NavigationLink {
                                ClutchHealthView()
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "gearshape.2").foregroundStyle(Theme.signal)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("CLUTCH_TITLE").font(.text(.subheadline, .semibold)).foregroundStyle(Theme.ink)
                                        Text("CLUTCH_ENTRY_NOTE").font(.text(.footnote)).foregroundStyle(Theme.inkSecondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    Spacer(minLength: 8)
                                    Image(systemName: "chevron.right").font(.text(.footnote)).foregroundStyle(Theme.inkTertiary)
                                }
                                .padding(.horizontal, Theme.page)
                                .padding(.vertical, Theme.row)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if session.brandModules.isEmpty {
                        Text("BRAND_NONE_FOR_VEHICLE")
                            .font(.text(.subheadline))
                            .foregroundStyle(Theme.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .inset()
                    }
                    ForEach(BrandDisplay.groups(session.brandModules)) { group in
                        VStack(alignment: .leading, spacing: 0) {
                            SectionHeader(title: group.title, count: group.entries.count)
                            Panel(inset: false) {
                                VStack(spacing: 0) {
                                    ForEach(Array(group.entries.enumerated()), id: \.element.id) { n, entry in
                                        NavigationLink {
                                            BrandModuleDetailView(entry: entry)
                                        } label: {
                                            BrandEntryRow(entry: entry, automatic: session.brandIsAutomatic(entry))
                                        }
                                        .buttonStyle(.plain)
                                        if n != group.entries.count - 1 { Hairline() }
                                    }
                                }
                            }
                        }
                    }

                    if !session.otherBrandModules.isEmpty {
                        DisclosureGroup {
                            LazyVStack(spacing: 0) {
                                ForEach(session.otherBrandModules) { entry in
                                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(entry.title)
                                                .font(.text(.subheadline))
                                                .foregroundStyle(Theme.ink)
                                                .fixedSize(horizontal: false, vertical: true)
                                            Text(entry.isCommunity ? "BRAND_COMMUNITY" : "BRAND_VERIFIED").provenance()
                                            Text(entry.credit).provenance()
                                        }
                                        Spacer(minLength: 8)
                                        Button(String(localized: "BRAND_ADD")) { session.chooseBrandModule(entry.id, true) }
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
            .toolbar(.hidden, for: .navigationBar)
        }
    }
}

/// How sure the data is and where it is from: the standing with its colour and its words, the source
/// line, and what the file says it applies to. Shown on the list and again on the module.
struct BrandStanding: View {
    let entry: BrandIndexEntry
    let automatic: Bool
    var note = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                // The label and the colour together: unverified must not depend on telling two colours apart.
                Image(systemName: entry.isCommunity ? "person.2.fill" : "checkmark.seal.fill")
                    .foregroundStyle(entry.isCommunity ? Theme.signal : Theme.verified)
                Chip(text: String(localized: entry.isCommunity ? "BRAND_COMMUNITY" : "BRAND_VERIFIED"),
                     tone: entry.isCommunity ? Theme.signal : Theme.verified)
                Chip(text: String(localized: automatic ? "BRAND_BY_VIN" : "BRAND_BY_HAND"))
            }
            if note {
                Text(entry.isCommunity ? "BRAND_COMMUNITY_NOTE" : "BRAND_VERIFIED_NOTE")
                    .font(.text(.footnote))
                    .foregroundStyle(entry.isCommunity ? Theme.ink : Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(String(format: String(localized: "BRAND_SOURCE"), entry.credit))
                .provenance()
                .fixedSize(horizontal: false, vertical: true)
            if note, let applies = entry.appliesTo {
                Text(applies).provenance().fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// One module in the list.
struct BrandEntryRow: View {
    let entry: BrandIndexEntry
    let automatic: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 7) {
                Text(entry.title)
                    .font(.text(.subheadline, .semibold))
                    .foregroundStyle(Theme.ink)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                BrandStanding(entry: entry, automatic: automatic)
                Text(String(format: String(localized: "BRAND_ROWS_COUNT"), entry.parameterCount)).provenance()
            }
            Spacer(minLength: 6)
            Image(systemName: "chevron.right")
                .font(.text(.footnote))
                .foregroundStyle(Theme.inkTertiary)
                .padding(.top, 3)
        }
        .padding(.horizontal, Theme.page)
        .padding(.vertical, 12)
        .frame(minHeight: Theme.tapTarget)
        .contentShape(Rectangle())
    }
}

/// One module: its rows, narrowed to the vehicle, a category and a search, and what was read from them.
///
/// A share-alike pack has up to a thousand rows. They are in a `List`, which builds only the rows on
/// screen; and they are never read all at once — a category, a search result or ticked rows, in runs
/// of at most `BrandRun.cap`, each further run started by hand.
struct BrandModuleDetailView: View {
    @EnvironmentObject var session: VehicleSession
    @Environment(\.dismiss) private var dismiss
    let entry: BrandIndexEntry

    @State private var search = ""
    @State private var category: String?
    @State private var allModels = false
    @State private var selected: Set<String> = []

    private var module: BrandModule? { session.brandOpen?.id == entry.id ? session.brandOpen : nil }

    var body: some View {
        VStack(spacing: 0) {
            ScreenHeader(title: "BRAND_MODULES", detail: "01 / 21 / 22 / 1A")
            if let module {
                rows(module)
            } else {
                VStack(spacing: 12) {
                    if session.brandOpening == entry.id {
                        ProgressView().tint(Theme.signal)
                        Text("BRAND_MODULE_LOADING").font(.text(.subheadline)).foregroundStyle(Theme.inkSecondary)
                    } else {
                        Text("BRAND_MODULE_UNREADABLE").font(.text(.subheadline)).foregroundStyle(Theme.inkSecondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .inset()
            }
        }
        .background(Theme.base)
        .navigationTitle(entry.title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { session.openBrandModule(entry.id) }
        .onDisappear { session.closeBrandModule(entry.id) }
    }

    private func rows(_ module: BrandModule) -> some View {
        let vehicle = session.brandVehicle
        let forVehicle = BrandDisplay.shown(module, vehicle: vehicle, allModels: allModels, category: nil, search: "")
        let shown = BrandDisplay.shown(module, vehicle: vehicle, allModels: allModels, category: category, search: search)
        let hidden = allModels ? 0 : module.parameters.count - forVehicle.count
        let result = session.brandResults[module.id]
        return List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text(entry.title)
                        .font(.text(.subheadline, .semibold))
                        .foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    BrandStanding(entry: entry, automatic: session.brandIsAutomatic(entry), note: true)
                    if !session.brandIsAutomatic(entry) {
                        // A module added by hand can be taken off this vehicle's list again.
                        Button(String(localized: "BRAND_REMOVE")) {
                            session.chooseBrandModule(entry.id, false)
                            dismiss()
                        }
                        .font(.text(.subheadline))
                        .buttonStyle(.borderless)
                        .disabled(session.readingBrand == entry.id)
                    }
                }
                .brandListRow()

                filters(module, forVehicle: forVehicle, hidden: hidden)
                    .brandListRow()

                reading(module, shown: shown)
                    .brandListRow()

                if let result, !result.sessionRefused.isEmpty {
                    Text(String(format: String(localized: "BRAND_SESSION_REFUSED"), result.sessionRefused.sorted().joined(separator: ", ")))
                        .font(.text(.footnote))
                        .foregroundStyle(Theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .brandListRow()
                }
            }

            Section {
                if shown.isEmpty {
                    Text("BRAND_NO_ROWS_SHOWN")
                        .font(.text(.subheadline))
                        .foregroundStyle(Theme.inkSecondary)
                        .brandListRow()
                }
                ForEach(shown, id: \.key) { parameter in
                    BrandParameterRow(parameter: parameter, outcome: result?.outcomes[parameter.key],
                                      skip: result?.skipped[parameter.key], selected: selected.contains(parameter.key)) {
                        if selected.contains(parameter.key) { selected.remove(parameter.key) } else { selected.insert(parameter.key) }
                    }
                    .brandListRow(surface: true)
                }
            } header: {
                Text(String(format: String(localized: "BRAND_ROWS_SHOWN"), shown.count, module.parameters.count))
                    .font(.data(.caption))
                    .foregroundStyle(Theme.inkTertiary)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Theme.base)
    }

    /// Search, category, and the switch that shows the rows of other models and years.
    private func filters(_ module: BrandModule, forVehicle: [BrandParameter], hidden: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.inkTertiary)
                TextField(String(localized: "BRAND_SEARCH"), text: $search)
                    .font(.text(.subheadline))
                    .foregroundStyle(Theme.ink)
                    .autocorrectionDisabled()
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.inkTertiary) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("BRAND_CLEAR_SEARCH"))
                }
            }
            .padding(.horizontal, 10)
            .frame(minHeight: Theme.tapTarget)
            .background(Theme.raised)
            .clipShape(RoundedRectangle(cornerRadius: Theme.controlRadius))

            HStack {
                Text("BRAND_CATEGORY").font(.text(.subheadline)).foregroundStyle(Theme.ink)
                Spacer(minLength: 8)
                Picker("BRAND_CATEGORY", selection: $category) {
                    Text("BRAND_ALL_CATEGORIES").tag(String?.none)
                    ForEach(BrandDisplay.categories(forVehicle)) { item in
                        Text("\(item.name) (\(item.count))").tag(String?.some(item.id))
                    }
                }
                .pickerStyle(.menu)
                .tint(Theme.signal)
            }
            .frame(minHeight: Theme.tapTarget)

            // Only when something is known of the vehicle that a row can be held against, and the
            // module has rows that carry a model or a year.
            if session.brandVehicle.narrows && (hidden > 0 || allModels) {
                Toggle(isOn: $allModels) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("BRAND_SHOW_ALL_MODELS").font(.text(.subheadline)).foregroundStyle(Theme.ink)
                        if hidden > 0 {
                            Text(String(format: String(localized: "BRAND_FILTERED_NOTE"), hidden)).provenance()
                        }
                    }
                }
                .tint(Theme.signal)
                .frame(minHeight: Theme.tapTarget)
            }
        }
    }

    /// What a tap on the read button asks: the ticked rows, or the rows shown when something narrows
    /// them (or the module is small). Nil = nothing yet; a large module is not read whole.
    private func scope(_ module: BrandModule, shown: [BrandParameter]) -> [String]? {
        if !selected.isEmpty {
            let keys = module.parameters.map(\.key).filter(selected.contains)
            return keys.isEmpty ? nil : keys
        }
        if shown.isEmpty { return nil }
        if category != nil || !search.trimmingCharacters(in: .whitespaces).isEmpty || shown.count <= BrandRun.cap {
            return shown.map(\.key)
        }
        return nil
    }

    /// The read button, the run in progress with a way to stop it, and what is waiting for the next run.
    private func reading(_ module: BrandModule, shown: [BrandParameter]) -> some View {
        let keys = scope(module, shown: shown)
        let busy = session.readingBrand != nil
        let remaining = session.brandRemaining[module.id] ?? []
        return VStack(alignment: .leading, spacing: 10) {
            if let progress = session.brandProgress, progress.module == module.id {
                ProgressView(value: Double(progress.asked), total: Double(max(progress.total, 1)))
                    .tint(Theme.signal)
                HStack {
                    Text(String(format: String(localized: "BRAND_READING_PROGRESS"), progress.asked, progress.total))
                        .font(.text(.footnote))
                        .foregroundStyle(Theme.inkSecondary)
                    Spacer(minLength: 8)
                    Button(String(localized: "BRAND_CANCEL_READ")) { session.cancelBrandRead() }
                        .buttonStyle(SecondaryButton())
                        .frame(maxWidth: 140)
                }
            } else {
                Button(selected.isEmpty
                       ? String(format: String(localized: "BRAND_READ_SHOWN"), keys?.count ?? shown.count)
                       : String(format: String(localized: "BRAND_READ_SELECTED"), keys?.count ?? 0)) {
                    if let keys { session.readBrandRows(module, keys: keys) }
                }
                .buttonStyle(SecondaryButton())
                .disabled(keys == nil || busy || session.vagScanning || !session.isLive)

                if keys == nil && !shown.isEmpty {
                    Text(String(format: String(localized: "BRAND_PICK_SCOPE"), shown.count))
                        .font(.text(.footnote))
                        .foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                } else if (keys?.count ?? 0) > BrandRun.cap {
                    Text(String(format: String(localized: "BRAND_RUN_CAP_NOTE"), BrandRun.cap))
                        .font(.text(.footnote))
                        .foregroundStyle(Theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !selected.isEmpty {
                    Button(String(localized: "BRAND_CLEAR_SELECTION")) { selected = [] }
                        .font(.text(.footnote))
                        .buttonStyle(.borderless)
                }

                if !remaining.isEmpty {
                    HStack(spacing: 10) {
                        Text(String(format: String(localized: "BRAND_REMAINING"), remaining.count))
                            .font(.text(.footnote))
                            .foregroundStyle(Theme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button(String(localized: "BRAND_DROP_REMAINING")) { session.dropBrandRemaining(module.id) }
                            .font(.text(.footnote))
                            .buttonStyle(.borderless)
                    }
                    Button(String(format: String(localized: "BRAND_CONTINUE"), min(remaining.count, BrandRun.cap))) {
                        session.continueBrandRead(module)
                    }
                    .buttonStyle(SecondaryButton())
                    .disabled(busy || session.vagScanning || !session.isLive)
                }

                if session.brandRemembers(module) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("BRAND_REMEMBER_NOTE")
                            .font(.text(.footnote))
                            .foregroundStyle(Theme.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(String(localized: "BRAND_ASK_AGAIN")) { session.forgetBrandMemory(module.id) }
                            .font(.text(.footnote))
                            .buttonStyle(.borderless)
                            .disabled(busy)
                    }
                }
            }
        }
    }
}

private extension View {
    /// A row of the module list in the app's own colours, margins and rules.
    func brandListRow(surface: Bool = false) -> some View {
        self
            .listRowInsets(EdgeInsets(top: 10, leading: Theme.page, bottom: 10, trailing: Theme.page))
            .listRowBackground(surface ? Theme.surface : Theme.base)
            .listRowSeparatorTint(Theme.hairline)
    }
}

/// One row of a module: its name, where it is read from, and what the vehicle said — or why it was not
/// asked. Tapping ticks it for the next read.
struct BrandParameterRow: View {
    let parameter: BrandParameter
    let outcome: BrandRead.Outcome?
    let skip: BrandRead.Skip?
    let selected: Bool
    let toggle: () -> Void

    var body: some View {
        let lines = BrandDisplay.lines(parameter, outcome: outcome)
        let remark = BrandDisplay.remark(outcome: outcome, skip: skip)
        return Button(action: toggle) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Theme.signal : Theme.inkTertiary)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 4) {
                    Text(AppLanguage.pick(parameter.name, parameter.nameTR))
                        .font(.text(.subheadline))
                        .foregroundStyle(Theme.ink)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(lines) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            if lines.count > 1 {
                                Text(line.label)
                                    .font(.text(.footnote))
                                    .foregroundStyle(Theme.inkSecondary)
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer(minLength: 6)
                            Text(line.value)
                                .font(.data(.subheadline, .medium))
                                .foregroundStyle(Theme.ink)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                    if let remark {
                        Text(remark)
                            .font(.text(.footnote))
                            .foregroundStyle(Theme.inkSecondary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(provenance).provenance().multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// `22 F4 0D · ecm · 10 03 · Audi A3 · 2019-`: the request as sent, the unit, the session it needs,
    /// and the models and years the source gives for it.
    private var provenance: String {
        var parts = [BrandDisplay.source(parameter)]
        if parameter.needsExtendedSession { parts.append("10 03") }
        if let scope = BrandDisplay.scope(parameter) { parts.append(scope) }
        return parts.joined(separator: " · ")
    }
}
