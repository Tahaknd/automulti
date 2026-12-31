import SwiftUI

/// The manufacturer (VAG) module scan: a read-only pass over the control modules at their own CAN
/// addresses. Each module is shown by the name it declares for itself (DID F197, authoritative), its
/// part/software/hardware numbers, its coding — or "locked" where SFD guards it — and its own fault memory.
///
/// Nothing here writes to the vehicle: the scan sends only ISO 14229 read services (0x22, 0x19). The
/// friendly name is the catalogue's best-effort label and is set in the text face; everything the module
/// itself reported is set in mono, the house rule for "the car said this".
struct ModuleScanView: View {
    @EnvironmentObject var session: VehicleSession
    @AppStorage(VehicleSession.proModeKey) private var proMode = false
    @State private var clearTargets: [VAGModuleResult] = []
    @State private var confirmClear = false

    private var withFaults: [VAGModuleResult] { session.vagModules.filter { !$0.faults.isEmpty } }

    private func askToClear(_ modules: [VAGModuleResult]) {
        clearTargets = modules
        confirmClear = true
    }
    /// BMW chassis code (G20, F30, …): picks the series in the BMW catalogue so each address gets its ECU names.
    @AppStorage(BMWCatalog.chassisKey) private var bmwChassis = ""
    /// The series the car itself gave in the last scan; the typed code is only needed without it.
    @AppStorage(BMWCatalog.readSeriesKey) private var bmwSeriesRead = ""

    /// What the firmware answers say about the model (`FWFingerprint`, opendbc's fingerprints).
    static func modelText(_ m: FWFingerprint.Result) -> String {
        switch m.status {
        case .recognised:
            return String(format: String(localized: "MODEL_MATCH_RECOGNISED"),
                          m.candidates.first?.names.joined(separator: ", ") ?? "", m.observations)
        case .ambiguous:
            return String(format: String(localized: "MODEL_MATCH_AMBIGUOUS"), m.bestNames.joined(separator: " / "), m.observations)
        case .none:
            return String(format: String(localized: "MODEL_MATCH_NONE"), m.observations)
        }
    }

    var body: some View {
        ScreenScroll {
            VStack(alignment: .leading, spacing: Theme.section) {
                controls

                if let note = session.vagNote {
                    Text(note)
                        .font(.text(.footnote))
                        .foregroundStyle(Theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .inset()
                }

                if let match = session.modelMatch, !session.vagScanning {
                    Banner(message: Self.modelText(match), tone: Theme.inkSecondary,
                           icon: match.status == .none ? "car" : "car.fill")
                        .inset()
                }

                canSection

                if session.vagOtherMake {
                    Banner(message: session.vin == nil ? String(localized: "VAG_SCAN_NO_VIN")
                                : String(format: String(localized: ScanFamily.of(vin: session.vin) == .bmw
                                                              ? "VAG_SCAN_BMW" : "VAG_SCAN_GENERIC"), session.vin ?? ""),
                           tone: Theme.inkSecondary,
                           icon: "info.circle.fill")
                        .inset()
                } else if session.vagModules.isEmpty && !session.vagScanning {
                    Banner(message: String(localized: "VAG_SCAN_NOTE"),
                           tone: Theme.inkSecondary,
                           icon: "info.circle.fill")
                        .inset()
                }

                if let note = session.clearNote {
                    Banner(message: note, tone: Theme.inkSecondary, icon: "eraser.fill").inset()
                }

                LearnedSignalsPanel()

                ForEach(session.vagModules) { module in
                    if let info = module.bmw {
                        BMWModuleCard(module: module, info: info, carVIN: session.vin)
                    } else {
                        VAGModuleCard(module: module, vin: scanVIN)
                    }
                    if session.isLive, !session.vagScanning {
                        ModuleReadsPanel(module: module)
                        if proMode { ModuleWritePanel(ops: session.ops, module: module, carVIN: scanVIN ?? session.vin) }
                    }
                    // Pro mode: this module's fault memory can be cleared, after a confirmation.
                    if proMode, !module.faults.isEmpty, !session.vagScanning {
                        Button(session.clearingModules.contains(module.req) ? String(localized: "CLEARING")
                                                                            : String(localized: "CLEAR_MODULE")) {
                            askToClear([module])
                        }
                        .buttonStyle(SecondaryButton())
                        .disabled(!session.isLive || !session.clearingModules.isEmpty)
                        .inset()
                    }
                }
            }
            .padding(.vertical, 24)
        }
        .background(Theme.base)
        .safeAreaInset(edge: .top, spacing: 0) {
            ScreenHeader(title: "MODULE_SCAN", detail: "UDS 22 / 19")
                .background(Theme.base)
        }
        .toolbar(.hidden, for: .navigationBar)
        .confirmationDialog(String(format: String(localized: "CLEAR_MODULES_TITLE"), clearTargets.count),
                            isPresented: $confirmClear, titleVisibility: .visible) {
            Button(String(localized: "CLEAR_MODULE"), role: .destructive) { session.clearModules(clearTargets) }
            Button(String(localized: "CANCEL"), role: .cancel) {}
        } message: {
            Text(String(localized: "CLEAR_MODULES_WARNING") + "\n\n"
                 + clearTargets.map { "\($0.friendlyName) · \($0.req)" }.joined(separator: "\n"))
        }
    }

    /// Which BMW series the typed chassis code selects, or how to get names when it selects none.
    private var bmwSeriesNote: String {
        if !bmwSeriesRead.isEmpty {
            return String(format: String(localized: "BMW_SERIES_FROM_CAR"), bmwSeriesRead)
        }
        if let series = BMWCatalog.bundled?.series(forChassis: bmwChassis) {
            return String(format: String(localized: "BMW_CHASSIS_SERIES"), series)
        }
        return String(localized: "BMW_CHASSIS_HINT")
    }

    /// The VIN the modules reported (F190): it picks the platform for named coding bits.
    private var scanVIN: String? { session.vagModules.lazy.compactMap(\.vin).first }

    static func canText(_ r: CANSignals.Reading) -> String {
        switch r.match.status {
        case .matched:
            return String(format: String(localized: "CAN_LISTEN_MATCHED"), r.match.best ?? "",
                          r.match.candidates.first?.hits ?? 0, r.match.observed, r.rows.count)
        case .none:
            return String(format: String(localized: "CAN_LISTEN_NONE"), r.match.observed)
        case .noTraffic:
            return String(localized: "CAN_LISTEN_NO_TRAFFIC")
        }
    }

    static func canValue(_ row: CANSignals.Row) -> String {
        let n = row.value == row.value.rounded() && abs(row.value) < 1e15 ? String(Int64(row.value))
                                                                          : String(format: "%.3f", row.value)
        if let text = row.text { return "\(text) (\(n))" }
        if let unit = row.unit, unit != "tbd" { return "\(n) \(unit)" }
        return n
    }

    /// Listening to the car's own broadcast frames (older cars without a gateway).
    @ViewBuilder private var canSection: some View {
        if session.isLive, !session.vagScanning {
            VStack(alignment: .leading, spacing: 8) {
                Button(session.canListening ? "CAN_LISTENING" : "CAN_LISTEN") { session.listenCAN() }
                    .buttonStyle(SecondaryButton())
                    .disabled(session.canListening || session.watchingSignals)
                if let r = session.canReading {
                    Banner(message: Self.canText(r), tone: Theme.inkSecondary,
                           icon: r.match.status == .matched ? "antenna.radiowaves.left.and.right" : "info.circle.fill")
                    ForEach(r.rows, id: \.key) { row in
                        HStack(alignment: .firstTextBaseline) {
                            Text("\(row.message) · \(row.signal)")
                                .font(.text(.footnote))
                                .foregroundStyle(Theme.inkSecondary)
                            Spacer()
                            Text(Self.canValue(row)).font(.text(.footnote)).monospacedDigit()
                        }
                    }
                } else {
                    Text("CAN_LISTEN_NOTE")
                        .font(.text(.footnote))
                        .foregroundStyle(Theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .inset()
        }
    }

    @ViewBuilder private var controls: some View {
        VStack(spacing: 10) {
            if session.vagScanning {
                if let p = session.vagProgress {
                    ProgressView(value: Double(p.done), total: Double(max(p.total, 1))) {
                        Text(String(format: String(localized: "VAG_SCAN_PROGRESS"), p.done, p.total))
                            .font(.text(.footnote))
                            .foregroundStyle(Theme.inkSecondary)
                    }
                    .tint(Theme.signal)
                }
                Button("Cancel") { session.cancelVAGScan() }
                    .buttonStyle(SecondaryButton())
            } else {
                if ScanFamily.of(vin: session.vin) == .bmw {
                    if bmwSeriesRead.isEmpty {
                        TextField("BMW_CHASSIS_PLACEHOLDER", text: $bmwChassis)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .textFieldStyle(.roundedBorder)
                    }
                    Text(bmwSeriesNote)
                        .font(.text(.footnote))
                        .foregroundStyle(Theme.inkSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                // Reading the modules is the point, so it is the filled button; the full 0x700–0x7DF sweep
                // costs far more bus time and is the deliberate second choice.
                Button("VAG_SCAN_ALL") { session.runVAGScan(sweep: false) }
                    .buttonStyle(PrimaryButton())
                    .disabled(!session.isLive || session.watchingSignals)
                if !session.vagOtherMake {  // another make's scan already tries every standard address
                    Button("VAG_SCAN_SWEEP") { session.runVAGScan(sweep: true) }
                        .buttonStyle(SecondaryButton())
                        .disabled(!session.isLive)
                }
                if proMode, !withFaults.isEmpty {
                    Button(String(format: String(localized: "CLEAR_ALL_MODULES"), withFaults.count)) {
                        askToClear(withFaults)
                    }
                    .buttonStyle(SecondaryButton())
                    .disabled(!session.isLive || !session.clearingModules.isEmpty)
                }
            }
        }
        .inset()
    }
}

/// One module, everything it reported. The friendly label and address sit above a band of what the module
/// declared about itself, then its fault memory.
struct VAGModuleCard: View {
    let module: VAGModuleResult
    var vin: String? = nil

    /// The catalogue carries both languages; show the one the app is running in.
    private var friendly: String {
        (Bundle.main.preferredLocalizations.first == "tr") ? module.friendlyNameTR : module.friendlyName
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.row) {
            // The friendly name is ours (text face); the address is the car's (mono chip).
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(friendly)
                    .font(.text(.subheadline, .semibold))
                    .foregroundStyle(Theme.ink)
                Spacer(minLength: 8)
                Chip(text: "\(module.req)→\(module.resp)")
            }
            .inset()

            Panel(inset: false) {
                VStack(spacing: 0) {
                    if let name = module.systemName {
                        DataRow(label: "VAG_SYSTEM_NAME", value: name,
                                tone: Theme.verified, source: "22 F197")
                    } else {
                        DataRow(label: "VAG_SYSTEM_NAME", value: "—", tone: Theme.inkTertiary,
                                source: "22 F197", note: String(localized: "VAG_SYSTEM_UNREADABLE"))
                    }
                    field("VAG_PART_NUMBER", module.partNumber, "22 F187", note: sightingNote)
                    field("VAG_SOFTWARE", module.software, "22 F189")
                    field("VAG_HARDWARE", module.hardware, "22 F191")
                    if let vin = module.vin {
                        Hairline()
                        DataRow(label: "vin", value: vin, tone: Theme.verified, source: "22 F190",
                                note: (try? VINDecoder.bundled?.decode(vin))?.title)
                    }
                    if module.vinStored == false {
                        Hairline()
                        DataRow(label: "vin", value: "—", tone: Theme.inkTertiary, source: "22 F190",
                                note: String(localized: "BMW_VIN_NOT_STORED"))
                    }
                    if let supplier = module.supplier {
                        Hairline()
                        DataRow(label: "BMW_DID_F18A", value: supplier, source: "22 F18A")
                    }
                    if let serial = module.serial {
                        Hairline()
                        DataRow(label: "BMW_DID_F18C", value: serial, source: "22 F18C")
                    }
                    if module.vw {
                        Hairline()
                        coding
                    }
                    if let addr = module.vagAddress {
                        Hairline()
                        DataRow(label: "VAG_ADDRESS", value: addr, ours: true)
                    }
                }
            }

            namedBits

            faults
        }
        .task { await lookUpSighting() }
    }

    /// The coding's comfort bits by name, when exactly one community label pack fits this module (address,
    /// coding length and the VIN's chassis code). Read-only here; the pack is unverified, and says so.
    @ViewBuilder private var namedBits: some View {
        if module.vw, case .bytes(let hex) = module.coding, let bytes = VAGTools.hexBytes(hex),
           let named = LabelPacks.named(LabelPacks.bundled, vagAddress: module.vagAddress, coding: bytes, vin: vin),
           !named.bits.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                SectionHeader(title: "VAG_NAMED_BITS", count: named.bits.count, note: "community")
                Panel(inset: false) {
                    VStack(spacing: 0) {
                        ForEach(Array(named.bits.enumerated()), id: \.element.id) { n, b in
                            DataRow(label: b.label.name,
                                    value: String(localized: b.on ? "VAG_BIT_ON" : "VAG_BIT_OFF"),
                                    tone: b.on ? Theme.verified : Theme.inkSecondary,
                                    source: "byte \(b.label.byte) · bit \(b.label.bit)",
                                    note: b.label.detail)
                            if n != named.bits.count - 1 { Hairline() }
                        }
                    }
                }
                Text(String(format: String(localized: "VAG_PACK_SOURCE"), named.pack.title))
                    .provenance()
                    .fixedSize(horizontal: false, vertical: true)
                    .inset()
                    .padding(.top, 6)
            }
        }
    }

    /// A readable identifier field: the value in mono when the module gave one, or a quiet dash when it did
    /// not — unsupported or locked, never invented.
    @ViewBuilder private func field(_ label: String, _ value: String?, _ source: String,
                                    note: String? = nil) -> some View {
        Hairline()
        if let value {
            DataRow(label: label, value: value, source: source, note: note)
        } else {
            DataRow(label: label, value: "—", tone: Theme.inkTertiary, source: source)
        }
    }

    /// What `FirmwareSightings` found for this module's part number, or nil while the table is still being
    /// read and for the usual case of a part number nobody wrote down.
    @State private var sighting: FirmwareSightings.Sighting?

    /// One line under the part number naming the cars this exact string was recorded on. It says "recorded
    /// on", never "your car is": the table is other people's readings, a part number is shared across a
    /// whole platform, and the absence of a hit means only that nobody wrote this one down.
    private var sightingNote: String? {
        guard let sighting, let first = sighting.vehicles.first else { return nil }
        let rest = sighting.vehicles.count - 1
        return rest > 0
            ? String(format: String(localized: "FW_SEEN_MORE"), first, rest)
            : String(format: String(localized: "FW_SEEN_ONE"), first)
    }

    /// Off the main actor on purpose: the first lookup parses a 600 KiB table, and a scan that has just
    /// finished should not stutter for it. Every later card gets the parsed table for free.
    private func lookUpSighting() async {
        guard sighting == nil, let part = module.partNumber else { return }
        sighting = await Task.detached(priority: .utility) {
            FirmwareSightings.bundled.sighting(for: part)
        }.value
    }

    @ViewBuilder private var coding: some View {
        switch module.coding {
        case .bytes(let hex):
            DataRow(label: "VAG_CODING", value: hex, source: "22 0600")
        case .locked:
            DataRow(label: "VAG_CODING", value: String(localized: "VAG_CODING_LOCKED"),
                    tone: Theme.inkSecondary, source: "22 0600", ours: true)
        case .unsupported:
            DataRow(label: "VAG_CODING", value: String(localized: "VAG_CODING_UNSUPPORTED"),
                    tone: Theme.inkTertiary, source: "22 0600", ours: true)
        }
    }

    @ViewBuilder private var faults: some View {
        VStack(alignment: .leading, spacing: Theme.row) {
            SectionHeader(title: "VAG_MODULE_FAULTS", count: module.faults.count)
            if !module.faultsRead {
                Text("VAG_FAULTS_NOT_OFFERED")
                    .font(.text(.footnote))
                    .foregroundStyle(Theme.inkTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .inset()
            } else if module.faults.isEmpty {
                HStack(spacing: 9) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.verified)
                    Text("VAG_NO_FAULTS")
                        .foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.text(.subheadline))
                .inset()
            } else {
                Panel(inset: false) {
                    VStack(spacing: 0) {
                        ForEach(Array(module.faults.enumerated()), id: \.element.id) { n, f in
                            UDSFaultRow(fault: f, environment: module.environments[f.raw],
                                        snapshot: module.snapshots[f.raw], generic: module.faultTitlesApply)
                            if n != module.faults.count - 1 { Hairline() }
                        }
                    }
                }
            }
        }
    }
}

/// One BMW module: the address and its typical role (a community hint, marked as such), what the module
/// said about itself over ISO 14229 identification, then its faults — only records with a fault bit; the
/// "not tested yet" records BMW lists by the dozen are counted, not shown as faults.
struct BMWModuleCard: View {
    let module: VAGModuleResult
    let info: BMWModuleInfo
    let carVIN: String?
    @AppStorage(BMWCatalog.chassisKey) private var bmwChassis = ""
    @AppStorage(BMWCatalog.readSeriesKey) private var bmwSeriesRead = ""

    /// The title came from the BMW catalogue (PSdZData) for the typed chassis code.
    private var fromCatalog: Bool {
        guard let c = BMWCatalog.bundled,
              let series = bmwSeriesRead.isEmpty ? c.series(forChassis: bmwChassis) : bmwSeriesRead else { return false }
        return c.label(series: series, address: Int(info.address)) == module.friendlyName
    }

    private var friendly: String {
        (Bundle.main.preferredLocalizations.first == "tr") ? module.friendlyNameTR : module.friendlyName
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.row) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(friendly)
                    .font(.text(.subheadline, .semibold))
                    .foregroundStyle(Theme.ink)
                Spacer(minLength: 8)
                Chip(text: String(format: "0x%02X", info.address))
            }
            .inset()
            if fromCatalog {
                Text("BMW_CATALOG_NAME_NOTE")
                    .provenance()
                    .fixedSize(horizontal: false, vertical: true)
                    .inset()
            } else if BMWScan.typicalName(info.address, turkish: false) != nil {
                Text("BMW_TYPICAL_NAME_NOTE")
                    .provenance()
                    .fixedSize(horizontal: false, vertical: true)
                    .inset()
            }

            Panel(inset: false) {
                VStack(spacing: 0) {
                    ForEach(Array(BMWScan.DID.allCases.enumerated()), id: \.offset) { n, did in
                        if n > 0 { Hairline() }
                        row(did)
                    }
                }
            }

            BMWUnitNotes(address: info.address)

            VStack(alignment: .leading, spacing: Theme.row) {
                SectionHeader(title: "VAG_MODULE_FAULTS", count: module.faults.count)
                if !module.faultsRead {
                    Text("VAG_FAULTS_NOT_OFFERED")
                        .font(.text(.footnote))
                        .foregroundStyle(Theme.inkTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                        .inset()
                } else {
                    if module.faults.isEmpty {
                        HStack(spacing: 9) {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.verified)
                            Text("VAG_NO_FAULTS")
                                .foregroundStyle(Theme.ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .font(.text(.subheadline))
                        .inset()
                    } else {
                        Panel(inset: false) {
                            VStack(spacing: 0) {
                                ForEach(Array(module.faults.enumerated()), id: \.element.id) { n, f in
                                    UDSFaultRow(fault: f, snapshot: module.snapshots[f.raw], generic: module.faultTitlesApply)
                                    if n != module.faults.count - 1 { Hairline() }
                                }
                            }
                        }
                    }
                    let untested = info.faultRecords - module.faults.count
                    if untested > 0 {
                        Text(String(format: String(localized: "BMW_UNTESTED_RECORDS"), untested))
                            .font(.text(.footnote))
                            .foregroundStyle(Theme.inkTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                            .inset()
                    }
                }
            }
        }
    }

    @ViewBuilder private func row(_ did: BMWScan.DID) -> some View {
        let label = "BMW_DID_\(String(format: "%04X", did.rawValue))"
        if let value = info.value(did) {
            if did == .vin, let car = carVIN, car.uppercased() != value.uppercased() {
                DataRow(label: label, value: value, tone: Theme.inkSecondary, source: did.source,
                        note: String(localized: "BMW_VIN_DIFFERS"))
            } else {
                DataRow(label: label, value: value, tone: did == .vin ? Theme.verified : Theme.ink, source: did.source)
            }
        } else {
            DataRow(label: label, value: "—", tone: Theme.inkTertiary, source: did.source,
                    note: did == .vin ? String(localized: "BMW_VIN_NOT_STORED") : nil)
        }
    }
}

/// What is known about the BMW unit at an address beyond its name, from the data package: how to tell the head
/// units apart (a question about the map name narrows them), hardware, coding setting names, reported cars. None
/// of it was said by this car, and the card says so.
struct BMWUnitNotes: View {
    let address: UInt8
    @AppStorage(BMWCatalog.chassisKey) private var bmwChassis = ""
    @AppStorage(BMWCatalog.readSeriesKey) private var bmwSeriesRead = ""
    @AppStorage(BMWUnits.mapNameKey) private var mapName = ""

    private var match: BMWUnits.Match? {
        guard let units = DataPackage.bundled.bmwUnits else { return nil }
        let catalog = BMWCatalog.bundled
        let series = bmwSeriesRead.isEmpty ? catalog?.series(forChassis: bmwChassis) : bmwSeriesRead
        let names = series.flatMap { s in catalog?.candidates(series: s, address: Int(address)).map(\.name) } ?? []
        return units.resolve(address: String(format: "%02X", address), candidates: names,
                             choice: mapName.isEmpty ? nil : mapName)
    }

    var body: some View {
        if let match, match.question != nil || !match.units.isEmpty {
            VStack(alignment: .leading, spacing: Theme.row) {
                SectionHeader(title: "BMW_UNIT_KNOWN")
                if let q = match.question { question(q) }
                if match.status == .conflict { note("BMW_UNIT_CONFLICT") }
                if match.status == .possible { note("BMW_UNIT_POSSIBLE") }
                ForEach(match.units, id: \.key) { unit in
                    DisclosureGroup {
                        details(unit)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(AppLanguage.pick(unit.name, unit.name_tr))
                                .font(.text(.subheadline, .semibold))
                                .foregroundStyle(Theme.ink)
                            Text(AppLanguage.pick(unit.summary, unit.summary_tr))
                                .font(.text(.footnote))
                                .foregroundStyle(Theme.inkSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .multilineTextAlignment(.leading)
                    }
                    .tint(Theme.signal)
                    .inset()
                }
                if !match.units.isEmpty { note("BMW_UNIT_SOURCE") }
            }
        }
    }

    private func note(_ key: LocalizedStringKey) -> some View {
        Text(key)
            .font(.text(.footnote))
            .foregroundStyle(Theme.inkTertiary)
            .fixedSize(horizontal: false, vertical: true)
            .inset()
    }

    private func question(_ q: BMWUnits.Question) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(AppLanguage.pick(q.question, q.question_tr))
                .font(.text(.subheadline))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Picker(AppLanguage.pick(q.question, q.question_tr), selection: $mapName) {
                Text("BMW_UNIT_NOT_ANSWERED").tag("")
                ForEach(q.choices, id: \.key) { Text(AppLanguage.pick($0.label, $0.label_tr)).tag($0.key) }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .tint(Theme.signal)
            Text(AppLanguage.pick(q.help, q.help_tr))
                .font(.text(.footnote))
                .foregroundStyle(Theme.inkTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .inset()
    }

    private func details(_ unit: BMWUnits.Unit) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(unit.facts, id: \.key) { f in
                pair(AppLanguage.pick(f.label, f.label_tr), AppLanguage.pick(f.value, f.value_tr))
            }
            if !unit.settings.isEmpty {
                pair(String(localized: "BMW_UNIT_SETTINGS"), String(localized: "BMW_UNIT_SETTINGS_NOTE"))
                ForEach(Array(unit.settings.enumerated()), id: \.offset) { _, s in
                    VStack(alignment: .leading, spacing: 3) {
                        Text((s.group.map { "\($0): " } ?? "") + s.names.joined(separator: ", "))
                            .font(.data(.footnote))
                            .foregroundStyle(Theme.ink)
                        Text(AppLanguage.pick(s.effect, s.effect_tr)
                             + (s.confidence == "low" ? " " + String(localized: "BMW_UNIT_ONE_CAR") : ""))
                            .font(.text(.footnote))
                            .foregroundStyle(Theme.inkSecondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !unit.cars.isEmpty {
                pair(String(localized: "BMW_UNIT_CARS"), unit.cars.map(Self.car).joined(separator: "\n"))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 10)
    }

    private func pair(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.text(.footnote)).foregroundStyle(Theme.inkTertiary)
            Text(value).font(.text(.subheadline)).foregroundStyle(Theme.ink)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private static func car(_ c: BMWUnits.Car) -> String {
        ["\(c.model), \(c.year)", c.screen.map { AppLanguage.pick($0, c.screen_tr) },
         c.note.map { AppLanguage.pick($0, c.note_tr) }, c.software].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Reads on demand from one scanned module, all read-only: every ISO 14229-1 identification DID it answers
/// (F180–F19F, any make), and one data identifier the user types in (`22 <DID>`), e.g. a value a
/// manufacturer's documentation names.
struct ModuleReadsPanel: View {
    @EnvironmentObject var session: VehicleSession
    let module: VAGModuleResult
    @State private var ident: [UDSIdent.Entry]?
    @State private var didText = ""
    @State private var didResult: String?
    @State private var busy = false
    @State private var error: String?

    private var turkish: Bool { Bundle.main.preferredLocalizations.first == "tr" }
    private var did: UInt16? {
        let t = didText.trimmingCharacters(in: .whitespaces)
        return t.count == 4 ? UInt16(t, radix: 16) : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(busy ? String(localized: "MODULE_READING") : String(localized: "MODULE_IDENT")) {
                Task { await readIdent() }
            }
            .buttonStyle(SecondaryButton())
            .disabled(busy)

            if let ident {
                if ident.isEmpty {
                    Text("MODULE_IDENT_NONE").font(.text(.footnote)).foregroundStyle(Theme.inkTertiary)
                } else {
                    Panel(inset: false) {
                        VStack(spacing: 0) {
                            ForEach(Array(ident.enumerated()), id: \.element.id) { n, e in
                                if n > 0 { Hairline() }
                                DataRow(label: e.label(turkish: turkish), value: e.value ?? e.hex,
                                        source: "22 \(e.didText)")
                            }
                        }
                    }
                }
            }

            HStack(spacing: 10) {
                TextField("F190", text: $didText)
                    .font(.data(.body))
                    .autocorrectionDisabled()
                    .frame(maxWidth: 90)
                Button(String(localized: "MODULE_READ_DID")) { Task { await readDID() } }
                    .buttonStyle(SecondaryButton())
                    .disabled(busy || did == nil)
            }
            if let didResult {
                Text(didResult).font(.data(.footnote)).foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error {
                Text(error).font(.text(.footnote)).foregroundStyle(Theme.alert)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .inset()
    }

    private func readIdent() async {
        busy = true
        error = nil
        defer { busy = false }
        do {
            ident = try await session.readModuleIdent(module)
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func readDID() async {
        guard let did else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            switch try await session.readModuleDID(module, did: did) {
            case .value(let e):
                didResult = "22 \(e.didText) → \(e.value ?? e.hex)" + (e.value != nil && e.value != e.hex.replacingOccurrences(of: " ", with: "") ? "  (\(e.hex))" : "")
            case .refused(let nrc):
                didResult = String(format: String(localized: "MODULE_DID_REFUSED"), String(format: "%04X", did), Int(nrc))
            case .silent:
                didResult = String(format: String(localized: "MODULE_DID_SILENT"), String(format: "%04X", did))
            }
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

/// Pro mode, under "Advanced": the raw coding (0600) of one module or any data identifier (an adaptation
/// channel) as hex, and the undo of an earlier write. The named settings of the Features screen are the
/// ordinary way; this is for whoever knows the bytes. Every write here is prepared and run by `CarOps` like
/// any other: stationary, a backup of the value first, one confirmation that lists the bytes that change,
/// journalled, read back. Safety-relevant modules need an explicit acknowledgement. The login code is the
/// owner's, typed in; the app computes the answer, it searches nothing.
struct ModuleWritePanel: View {
    @EnvironmentObject var session: VehicleSession
    @ObservedObject var ops: CarOps
    let module: VAGModuleResult
    let carVIN: String?

    @StateObject private var flow = WriteFlow()
    @State private var expanded = false
    @State private var codingText = ""
    @State private var didText = ""
    @State private var valueText = ""
    @State private var didOld: [UInt8]?
    @State private var loginText = ""
    @State private var note: String?
    @State private var error: String?

    private var currentCoding: [UInt8]? {
        if module.vw, case .bytes(let hex) = module.coding { return VAGTools.hexBytes(hex) }
        return nil
    }
    private var loginCode: UInt32? { UInt32(loginText.trimmingCharacters(in: .whitespaces)) }
    private var busy: Bool { ops.writing || ops.capture?.state == "running" || flow.working }
    private var journal: [WriteJournal.Entry] { ops.journal.forModule(module.req) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                expanded.toggle()
            } label: {
                HStack {
                    FieldLabel(text: "WRITE_ADVANCED")
                    Spacer()
                    Text("Pro").font(.data(.caption)).foregroundStyle(Theme.inkTertiary)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.text(.caption)).foregroundStyle(Theme.inkTertiary)
                }
                .frame(minHeight: Theme.tapTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded { fields }
        }
        .inset()
        .onAppear { if codingText.isEmpty, let c = currentCoding { codingText = VAGTools.spaced(c) } }
        .sheet(isPresented: $flow.presented) { WriteSheet(flow: flow, ops: ops) }
    }

    @ViewBuilder private var fields: some View {
        Text("WRITE_ADVANCED_NOTE").font(.text(.footnote)).foregroundStyle(Theme.inkSecondary).fixedSize(horizontal: false, vertical: true)
        if let current = currentCoding { codingEditor(current) }

        HStack(spacing: 8) {
            TextField("DID", text: $didText).font(.data(.body)).autocorrectionDisabled().frame(maxWidth: 70)
            TextField(String(localized: "WRITE_VALUE_HEX"), text: $valueText).font(.data(.body)).autocorrectionDisabled()
        }
        HStack(spacing: 10) {
            Button(String(localized: "WRITE_READ_CURRENT")) { Task { await readCurrent() } }
                .buttonStyle(SecondaryButton()).disabled(busy || parsedDID == nil)
            Button(String(localized: "WRITE_DID")) {
                guard let did = parsedDID, let new = VAGTools.hexBytes(valueText) else { return }
                write(did: did, old: didOld, new: new)
            }
            .buttonStyle(SecondaryButton())
            .disabled(busy || parsedDID == nil || VAGTools.hexBytes(valueText) == nil || didOld == nil)
        }

        TextField(String(localized: "WRITE_LOGIN_CODE"), text: $loginText)
            .font(.data(.body)).autocorrectionDisabled()
        if let note { Text(note).font(.text(.footnote)).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true) }
        if let error { Text(error).font(.text(.footnote)).foregroundStyle(Theme.alert).fixedSize(horizontal: false, vertical: true) }

        if !journal.isEmpty {
            SectionHeader(title: "WRITE_JOURNAL", count: journal.count)
            ForEach(journal) { e in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("DID \(e.did) · \(e.date.formatted(date: .abbreviated, time: .shortened))")
                            .font(.text(.footnote, .medium))
                        if let label = e.label, !label.isEmpty {
                            Text(label).font(.text(.caption)).foregroundStyle(Theme.inkSecondary).lineLimit(2)
                        }
                        Text("\(e.oldHex) → \(e.newHex)").font(.data(.caption)).foregroundStyle(Theme.inkSecondary)
                            .lineLimit(2)
                        Text(LocalizedStringKey(e.undone ? "WRITE_UNDONE" : e.verified == true ? "WRITE_VERIFIED"
                                                : e.outcome == .refused ? "WRITE_REFUSED_ROW" : e.outcome == .unknown ? "WRITE_UNKNOWN_ROW"
                                                : e.verified == false ? "WRITE_UNVERIFIED" : "WRITE_UNFINISHED"))
                            .font(.text(.caption)).foregroundStyle(Theme.inkTertiary)
                    }
                    Spacer()
                    if e.canUndo {   // also a write whose outcome is unknown: the undo reads first and writes only if the new value is there
                        Button(String(localized: "WRITE_UNDO")) {
                            error = nil
                            note = nil
                            flow.start(.undo([e], loginCode: loginCode), ops: ops)
                        }
                        .buttonStyle(SecondaryButton()).disabled(busy)
                    }
                }
            }
        }
    }

    @ViewBuilder private func codingEditor(_ current: [UInt8]) -> some View {
        let edited = VAGTools.hexBytes(codingText)
        if let named = LabelPacks.named(LabelPacks.bundled, vagAddress: module.vagAddress, coding: edited ?? current, vin: carVIN),
           !named.bits.isEmpty {
            ForEach(named.bits) { b in
                Toggle(b.label.name, isOn: Binding(
                    get: { b.on },
                    set: { on in
                        let base = VAGTools.hexBytes(codingText) ?? current
                        codingText = VAGTools.spaced(CodingWrite.setBit(base, byte: b.label.byte, bit: b.label.bit, on: on))
                    }))
                .font(.text(.footnote))
            }
        }
        TextField(String(localized: "VAG_CODING"), text: $codingText, axis: .vertical)
            .font(.data(.footnote)).autocorrectionDisabled()
        Button(String(localized: "WRITE_CODING")) {
            guard let new = VAGTools.hexBytes(codingText) else { return }
            write(did: CodingWrite.codingDID, old: current, new: new)
        }
        .buttonStyle(SecondaryButton())
        .disabled(busy || edited == nil || edited == current)
    }

    private var parsedDID: UInt16? {
        let t = didText.trimmingCharacters(in: .whitespaces)
        return t.count == 4 ? UInt16(t, radix: 16) : nil
    }

    /// Hands the typed value to `CarOps`: what is written is what it prepares and the sheet then shows.
    private func write(did: UInt16, old: [UInt8]?, new: [UInt8]) {
        error = nil
        note = nil
        flow.finished = { result in
            if result.ok, did != CodingWrite.codingDID { didOld = new }
        }
        flow.start(.raw(req: module.req, resp: module.resp, did: did, value: new, expectOld: old, loginCode: loginCode), ops: ops)
    }

    private func readCurrent() async {
        guard let did = parsedDID else { return }
        error = nil
        do {
            switch try await session.readModuleDID(module, did: did) {
            case .value(let e):
                didOld = VAGTools.hexBytes(e.hex)
                valueText = e.hex
                note = String(format: String(localized: "WRITE_CURRENT"), e.didText, e.hex)
            case .refused(let nrc):
                didOld = nil
                error = String(format: String(localized: "MODULE_DID_REFUSED"), String(format: "%04X", Int(did)), Int(nrc))
            case .silent:
                didOld = nil
                error = String(format: String(localized: "MODULE_DID_SILENT"), String(format: "%04X", Int(did)))
            }
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}
