import SwiftUI

/// The instrument face. Everything on it was reported by the vehicle in this session; nothing is inferred.
///
/// The screen is laid out as a panel rather than a feed: a status strip across the top, one large reading
/// under it, then the rest of the readings in a ruled two-column grid — a table of values, which is what
/// they are. A list of label-and-number rows was legible but said nothing about what this app is; a grid
/// of engraved labels over big tabular numerals reads as an instrument from across the car.
struct LiveView: View {
    @EnvironmentObject var session: VehicleSession
    @ObservedObject private var sharing = DataSharing.shared
    @Environment(\.horizontalSizeClass) private var width
    @State private var now = Date()
    /// The full list is long (a modern car announces 60 to 100 PIDs), so it opens on request.
    @State private var showAllValues = false

    /// Big enough to read from the passenger seat, and still tied to the system text-size setting.
    @ScaledMetric(relativeTo: .largeTitle) private var hugeSize: CGFloat = 56

    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    /// The one reading that gets the large face. Engine speed if the car reports it; otherwise whatever
    /// came back first, because an empty hero block on a car that answers is worse than a different number.
    private var primary: Reading? {
        // An electric vehicle has no engine speed: its state of charge takes the large face.
        session.readings.first { $0.key == "rpm" } ?? session.battery.first ?? session.readings.first
    }

    private var secondary: [Reading] {
        // What the battery section shows is not repeated in the grid.
        let battery = Set(session.battery.map(\.key))
        // Nor is a value of another kind of engine than this car's (it stays under "all announced values").
        let cards = session.cardReadings
        guard let primary else { return cards.filter { !battery.contains($0.key) } }
        return cards.filter { $0.id != primary.id && !battery.contains($0.key) }
    }

    var body: some View {
        VStack(spacing: 0) {
            statusStrip
            ScreenScroll(limit: Theme.gridMeasure) {
                VStack(alignment: .leading, spacing: Theme.section) {
                    if session.shareOffered {
                        shareOffer.onAppear { session.shareNoticeAppeared() }
                    }
                    if let primary { hero(primary) }
                    GaugesSection()
                    if session.battery.count > 1 { batterySection }
                    grid
                    if !session.supportedPids.isEmpty { allValuesSection }
                    if !session.marks.isEmpty { marksSection }
                    identitySection
                }
                .padding(.bottom, 24)
            }
        }
        .background(Theme.base)
        // An inset, not a sibling. Two sibling views in a body make a tuple, which TabView counted as a
        // second tab — and a floating overlay would have needed the scroll content padded by hand to
        // stop the last reading hiding under the control. The inset reserves its own space.
        .safeAreaInset(edge: .bottom, spacing: 0) { markButton }
        .onReceive(tick) { now = $0 }
    }

    // MARK: - Status

    /// The bezel strip: it is live, this is the protocol, this is how long we have been reading, and this
    /// is how you stop. Fixed above the scroll, because all four stay true while you scroll past readings.
    private var statusStrip: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                StatusLED(color: Theme.verified)
                VStack(alignment: .leading, spacing: 2) {
                    FieldLabel(text: "live · vehicle data", tone: Theme.ink)
                    Text(session.identity["protocol"] ?? "connected")
                        .provenance()
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(elapsedText)
                    .font(.data(.callout, .medium))
                    .monospacedDigit()
                    .foregroundStyle(Theme.inkSecondary)
                Button {
                    session.disconnect()
                } label: {
                    Text("stop")
                        .font(.text(.footnote, .semibold))
                        .foregroundStyle(Theme.alert)
                        .padding(.horizontal, 13)
                        .frame(minHeight: 34)
                        .overlay(
                            RoundedRectangle(cornerRadius: Theme.controlRadius)
                                .stroke(Theme.alert.opacity(0.6), lineWidth: 1))
                }
            }
            .inset()
            .padding(.vertical, 9)
            .background(Theme.surface)
            Rule(strong: true)
        }
    }

    private var elapsedText: String {
        let s = Int(session.elapsed)
        return String(format: "%02d:%02d", s / 60, s % 60)
    }

    // MARK: - The one large reading

    /// Corner ticks instead of a border: it marks the instrument without boxing it in, which is the
    /// difference between a panel and a card.
    private func hero(_ r: Reading) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            FieldLabel(text: r.name, tone: Theme.inkSecondary)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(r.display)
                    .font(.system(size: hugeSize, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(Theme.signal)
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                if !r.unit.isEmpty {
                    Text(r.unit)
                        .font(.data(.title3))
                        .foregroundStyle(Theme.inkSecondary)
                }
                Spacer(minLength: 0)
            }
            Text("\(Signals.byKey[r.key]?.identifier ?? "—") · ECU \(r.ecu)")
                .provenance()
        }
        .padding(.vertical, 18)
        .inset()
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(CornerTicks(tone: Theme.signal.opacity(0.55)).padding(.horizontal, 7))
        .accessibilityElement(children: .combine)
    }

    // MARK: - The grid

    /// How many readings sit side by side: two in a hand, three on a screen wide enough that two would
    /// leave the values stranded at the edges with a gutter of nothing down the middle.
    private var columns: Int { width == .regular ? 3 : 2 }

    /// A table of values, ruled between and below. Rows are built by hand rather than with a LazyVGrid
    /// because the rules between cells are the whole point and a grid gives you no place to draw them.
    private var grid: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "readings", count: session.cardReadings.count)
            if session.readings.isEmpty {
                Text("Waiting for the first answer from the vehicle…")
                    .font(.text(.subheadline))
                    .foregroundStyle(Theme.inkSecondary)
                    .inset()
                    .padding(.bottom, 4)
            } else {
                Rule()
                ForEach(Array(rows.enumerated()), id: \.offset) { n, row in
                    HStack(spacing: 0) {
                        ForEach(Array(row.enumerated()), id: \.offset) { i, reading in
                            if i > 0 { Rectangle().fill(Theme.hairline).frame(width: 1) }
                            if let reading {
                                cell(reading)
                            } else {
                                // Keeps a short last row's readings in their own columns instead of
                                // letting one stretch across the width and look like another kind of
                                // thing.
                                Color.clear.frame(maxWidth: .infinity)
                            }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .background(Theme.surface)
                    if n != rows.count - 1 { Rule() }
                }
                Rule()
                let hidden = session.readings.count - session.cardReadings.count
                if hidden > 0 {
                    Text(String(format: String(localized: "LIVE_OTHER_ENGINE_HIDDEN"), hidden))
                        .font(.text(.footnote))
                        .foregroundStyle(Theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .inset()
                        .padding(.top, 8)
                }
            }
        }
    }

    /// ZEV only: the traction battery in a fixed order (charge, health, pack voltage / current / power,
    /// weakest and strongest cell, temperatures), refreshed about once a second. Same ruled table as the
    /// readings below; the one computed value, power, says that it is.
    private var batterySection: some View {
        let list = session.battery.filter { $0.id != primary?.id }
        let n = columns
        let rows: [[Reading?]] = stride(from: 0, to: list.count, by: n).map { i in
            (0..<n).map { j in i + j < list.count ? list[i + j] : nil }
        }
        return VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "ZEV_BATTERY", count: list.count)
            Rule()
            ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
                HStack(spacing: 0) {
                    ForEach(Array(row.enumerated()), id: \.offset) { i, reading in
                        if i > 0 { Rectangle().fill(Theme.hairline).frame(width: 1) }
                        if let reading {
                            if reading.key == ZEVBattery.powerKey {
                                Tile(label: reading.name, value: reading.display, unit: reading.unit,
                                     source: String(localized: "ZEV_PACK_POWER_SOURCE"))
                                    .padding(.horizontal, Theme.page)
                                    .padding(.vertical, 13)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            } else {
                                cell(reading)
                            }
                        } else {
                            Color.clear.frame(maxWidth: .infinity)
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .background(Theme.surface)
                if r != rows.count - 1 { Rule() }
            }
            Rule()
        }
    }

    /// Readings in rows of `columns`, the last row padded with empties so its cells keep their width.
    private var rows: [[Reading?]] {
        let list = secondary
        let n = columns
        return stride(from: 0, to: list.count, by: n).map { i in
            (0..<n).map { j in i + j < list.count ? list[i + j] : nil }
        }
    }

    private func cell(_ r: Reading) -> some View {
        Tile(label: r.name,
             value: r.label ?? r.display,   // an enumerated status reads as its text, not its number
             unit: r.unit,
             source: Signals.byKey[r.key]?.identifier)
            .padding(.horizontal, Theme.page)
            .padding(.vertical, 13)
    }

    // MARK: - Everything the vehicle announced

    /// One row per PID in the vehicle's own support bitmaps, whether or not it has answered: the grid above
    /// is what arrived, this is what was promised. A value that is not there reads "–", never zero.
    private var allValuesSection: some View {
        let rows = SupportedValues.rows(support: session.pidSupport, readings: session.readings, uds: session.identity["obd_dialect"] == "obd_on_uds")
        return VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "ALL_VALUES", count: rows.count)
            Panel(inset: false) {
                VStack(spacing: 0) {
                    Button {
                        showAllValues.toggle()
                    } label: {
                        HStack(spacing: 10) {
                            Text(String(format: String(localized: "ALL_VALUES_SUMMARY"), SupportedValues.reporting(rows), rows.count))
                                .font(.text(.subheadline))
                                .foregroundStyle(Theme.ink)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 8)
                            Image(systemName: showAllValues ? "chevron.up" : "chevron.down")
                                .font(.text(.footnote, .semibold))
                                .foregroundStyle(Theme.inkSecondary)
                        }
                        .padding(.horizontal, Theme.page)
                        .padding(.vertical, 12)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if showAllValues {
                        ForEach(rows) { row in
                            Rule()
                            allValuesRow(row)
                        }
                    }
                }
            }
        }
    }

    private func allValuesRow(_ row: SupportedValues.Row) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(row.name.isEmpty ? String(localized: "ALL_VALUES_UNKNOWN") : row.name)
                    .font(.text(.subheadline))
                    .foregroundStyle(row.note == .unknown ? Theme.inkSecondary : Theme.ink)
                Spacer(minLength: 8)
                Text("\(row.identifier) · \(row.ecus.joined(separator: " "))")
                    .provenance()
            }
            if let note = row.note {
                Text(LocalizedStringKey(note == .elsewhere ? "ALL_VALUES_ELSEWHERE" : note == .notRead ? "ALL_VALUES_NOT_READ" : "ALL_VALUES_NO_DEFINITION"))
                    .font(.text(.footnote))
                    .foregroundStyle(Theme.inkTertiary)
            }
            ForEach(row.values, id: \.key) { v in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    // With one value the row's name already says what it is.
                    if row.values.count > 1 {
                        Text(v.name)
                            .font(.text(.footnote))
                            .foregroundStyle(Theme.inkSecondary)
                    }
                    Spacer(minLength: 8)
                    Text(v.text)
                        .font(.data(.callout, .medium))
                        .monospacedDigit()
                        .foregroundStyle(v.available ? Theme.signal : Theme.inkTertiary)
                    if v.available, !v.unit.isEmpty {
                        Text(v.unit)
                            .font(.data(.footnote))
                            .foregroundStyle(Theme.inkSecondary)
                    }
                }
            }
        }
        .padding(.horizontal, Theme.page)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Marks

    private var marksSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "marks", count: session.marks.count)
            Panel(inset: false) {
                VStack(spacing: 0) {
                    ForEach(Array(session.marks.reversed().enumerated()), id: \.element.id) { n, m in
                        HStack(spacing: 11) {
                            StatusLED(color: Theme.alert)
                            Text("+\(String(format: "%.1f", m.elapsed)) s")
                                .font(.data(.callout, .medium))
                                .monospacedDigit()
                                .foregroundStyle(Theme.ink)
                            Text(m.snapshot["rpm"].map { "rpm \($0)" } ?? "")
                                .font(.data(.footnote))
                                .foregroundStyle(Theme.inkSecondary)
                            Spacer(minLength: 8)
                        }
                        .padding(.horizontal, Theme.page)
                        .padding(.vertical, 11)
                        if n != session.marks.count - 1 { Rule() }
                    }
                }
            }
        }
    }

    // MARK: - Vehicle

    private var identitySection: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "vehicle")
            Panel {
                VStack(spacing: 0) {
                    if let vin = session.vin {
                        DataRow(label: "vin", value: vin, tone: Theme.verified,
                                note: String(localized: "read from the vehicle"))
                    } else {
                        DataRow(label: "vin", value: "—", tone: Theme.inkTertiary, note: session.vinNote)
                    }
                    // The protocol was found by trying the last vehicle's first: say when this is another car.
                    if session.rememberedForOtherVehicle {
                        Text("PROTOCOL_MEMORY_OTHER_VEHICLE")
                            .font(.text(.footnote))
                            .foregroundStyle(Theme.signal)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 8)
                    }
                    // Everything below came from the vehicle's own answers, not from a model database.
                    if let f = session.vehicleFacts.fuelType {
                        Rule()
                        DataRow(label: "fuel type",
                                value: f.displayName,
                                tone: Theme.verified, source: "01 51")
                    }
                    if let std = session.vehicleFacts.obdStandard {
                        Rule()
                        DataRow(label: "obd standard", value: VehicleID.obdStandardName(std), tone: Theme.ink, source: "01 1C")
                    }
                    if !session.vehicleFacts.oxygenSensors.isEmpty {
                        Rule()
                        DataRow(label: "oxygen sensors",
                                value: session.vehicleFacts.oxygenSensors.joined(separator: "  "),
                                tone: Theme.ink, source: "01 13 / 01 1D")
                    }
                    if let facts = session.vehicleFacts.vinFacts {
                        Rule()
                        DataRow(label: "built by",
                                value: [facts.manufacturer, facts.region]
                                    .compactMap { $0 }.joined(separator: ", "),
                                tone: Theme.ink,
                                source: "WMI \(facts.wmi)")
                        if let y = facts.modelYearCandidates.first {
                            Rule()
                            DataRow(label: "model year", value: "\(y)", tone: Theme.inkSecondary,
                                    note: String(localized: "MODEL_YEAR_NOTE"))
                        }
                    }
                    // Every calibration ID and CVN of every ECU that answered, not only the engine's.
                    ForEach(session.vehicleFacts.calibrationIDsAll, id: \.self) { cal in
                        Rule()
                        DataRow(label: "calibration id", value: cal, tone: Theme.ink, source: "09 04")
                    }
                    ForEach(session.vehicleFacts.cvnsAll, id: \.self) { cvn in
                        Rule()
                        DataRow(label: "cvn", value: cvn, tone: Theme.ink, source: "09 06")
                    }
                    ForEach(Array(session.vehicleFacts.inUseCounters.enumerated()), id: \.offset) { _, counter in
                        Rule()
                        DataRow(label: "\(counter.ecu) \(counter.name)", value: "\(counter.value)", tone: Theme.ink,
                                source: "09 08 / 09 0B")
                    }
                    // Record InfoTypes the ECUs announced and answered (protocol id, operation data, bins…).
                    ForEach(Array(session.vehicleFacts.infoRecords.enumerated()), id: \.offset) { _, record in
                        Rule()
                        DataRow(label: "\(record.ecu) \(record.name)", value: record.lines.joined(separator: "\n"),
                                tone: Theme.ink, source: String(format: "09 %02X", Int(record.infoType)))
                    }
                    if !session.vehicleFacts.infoTypesByECU.isEmpty {
                        Rule()
                        DataRow(label: "mode 09 info types",
                                value: session.vehicleFacts.infoTypesByECU.sorted { $0.key < $1.key }
                                    .map { "\($0.key): \($0.value.sorted().map { Bytes.hx(Int($0)) }.joined(separator: " "))" }
                                    .joined(separator: "\n"),
                                tone: Theme.inkSecondary, source: "09 00")
                    }
                    Rule()
                    DataRow(label: "mode 01 pids reported",
                            value: "\(session.supportedPids.count)", tone: Theme.ink)
                    if !session.supportedMids.isEmpty {
                        Rule()
                        DataRow(label: "mode 06 monitors",
                                value: "\(session.supportedMids.count)", tone: Theme.ink)
                    }
                    ForEach(session.ecuNames.sorted(by: { $0.key < $1.key }), id: \.key) { header, name in
                        Rule()
                        DataRow(label: "ECU \(header)", value: name, tone: Theme.ink)
                    }
                    ForEach(["transport", "elm_version", "stn_version", "voltage_v"], id: \.self) { k in
                        if let v = session.identity[k] {
                            Rule()
                            DataRow(label: k.replacingOccurrences(of: "_", with: " "), value: v,
                                    tone: Theme.inkSecondary)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Sharing

    /// The notice that sharing is on, put where the session is rather than in a pop-up: a dialog over the readings
    /// would interrupt the one thing the screen is for, and one at the end would be lost every time the
    /// phone locks, because that ends the session without the app on screen. At the
    /// top, because nothing may be sent before it was shown; for the first five sessions of someone who never
    /// set the switch (`DataSharing.noticeForNewSession`).
    ///
    /// The box mirrors the setting rather than this session alone, and says so: ticking it is a yes for
    /// later sessions too, and unticking it here is the same as switching it off in Profile.
    private var shareOffer: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "SHARE_SECTION")
            Panel {
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        sharing.setEnabled(!sharing.enabled)
                    } label: {
                        HStack(alignment: .top, spacing: 11) {
                            Image(systemName: sharing.enabled ? "checkmark.square.fill" : "square")
                                .font(.text(.title3))
                                .foregroundStyle(sharing.enabled ? Theme.signal : Theme.inkSecondary)
                            Text("SHARE_OFFER")
                                .font(.text(.subheadline, .semibold))
                                .foregroundStyle(Theme.ink)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: Theme.tapTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(sharing.enabled ? .isSelected : [])
                    Text("SHARE_OFFER_NOTE")
                        .font(.text(.footnote))
                        .foregroundStyle(Theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 10)
                }
            }
        }
    }

    // MARK: - The key

    /// The signature moment: you feel the shake, you press. Findable without looking, and the only red
    /// block on the screen. Squared and corner-ticked, like a key on a panel rather than a pill in a feed.
    private var markButton: some View {
        VStack(spacing: 0) {
            // The readings must not appear to run through the control: fade them out, then sit on solid case.
            LinearGradient(
                colors: [Theme.base.opacity(0), Theme.base],
                startPoint: .top, endPoint: .bottom)
                .frame(height: 44)
            Button {
                session.mark()
                UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
            } label: {
                VStack(spacing: 2) {
                    Text("MARK")
                        .font(.text(.title2, .bold))
                        .tracking(6)
                    Text("press when you feel it")
                        .font(.text(.caption))
                        .foregroundStyle(Theme.alert.opacity(0.9))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 17)
                .background(Theme.alert.opacity(0.13))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.controlRadius)
                        .stroke(Theme.alert, lineWidth: 1.5))
                .overlay(CornerTicks(tone: Theme.alert, length: 9).padding(4))
                .clipShape(RoundedRectangle(cornerRadius: Theme.controlRadius))
                .foregroundStyle(Theme.alert)
            }
            .buttonStyle(.plain)
            .inset()
            // The key keeps a hand's width even on a tablet: a red block the full width of an iPad
            // is a wall, not a button, and your thumb would have to hunt for the middle of it.
            .readable(Theme.measure)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity)
            .background(Theme.base)
        }
    }
}
