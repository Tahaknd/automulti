import SwiftUI

/// The named settings of the car: what OBDeleven calls one-click apps. Each row is a setting from the data
/// package's catalogue with its name, one line of what it does, and what the car holds now — a switch or a
/// choice where the app knows the car's layout, and the reason in plain words where it does not.
///
/// Reading is free: the module scan says which control units the car has, "Read current state" asks each
/// for the values the settings are made of. Changing a setting is a write and needs Pro mode; it goes
/// through one confirmation that lists every byte that changes (`WriteSheet`). Raw coding and adaptation
/// values are under "Advanced" in the module scan.
struct FeaturesView: View {
    @EnvironmentObject var session: VehicleSession

    var body: some View { FeaturesBody(ops: session.ops) }
}

private struct FeaturesBody: View {
    @EnvironmentObject var session: VehicleSession
    @ObservedObject var ops: CarOps
    @AppStorage(VehicleSession.proModeKey) private var proMode = false
    @StateObject private var flow = WriteFlow()
    @State private var showBackups = false
    @State private var error: String?
    @State private var showUnavailable = false

    private static let order = ["lighting", "comfort", "locking", "instrument", "infotainment", "driver_assistance", "other"]

    private var rows: [FeatureEngine.Row] { ops.featureRows() }
    private var canAct: Bool { session.isLive && !session.vagScanning && !ops.writing && !ops.readingFeatures && ops.capture?.state != "running" }

    var body: some View {
        let rows = self.rows
        let usable = rows.filter { $0.availability == .available }
        let others = rows.filter { $0.availability != .available }
        ScreenScroll {
            VStack(alignment: .leading, spacing: Theme.section) {
                VStack(spacing: 10) {
                    Button(String(localized: ops.readingFeatures ? "FEATURES_READING" : "FEATURES_READ")) { read() }
                        .buttonStyle(PrimaryButton())
                        .disabled(!canAct || rows.isEmpty)
                    Button(String(localized: "BACKUPS_OPEN")) { showBackups = true }
                        .buttonStyle(SecondaryButton())
                }
                .inset()

                ForEach(ops.interrupted) { e in
                    Banner(message: String(format: String(localized: "WRITE_INTERRUPTED"), e.module, e.did, e.oldHex)).inset()
                }
                if let error { Banner(message: error).inset() }

                if rows.isEmpty {
                    Banner(message: String(localized: "FEATURES_VAG_ONLY"), tone: Theme.inkSecondary, icon: "info.circle.fill").inset()
                } else if ops.inventory().source == nil {
                    Banner(message: String(localized: "FEATURES_NEED_SCAN"), tone: Theme.inkSecondary, icon: "info.circle.fill").inset()
                } else {
                    if case .backup(let at)? = ops.inventory().source {
                        Text(String(format: String(localized: "FEATURES_FROM_BACKUP"), Date(timeIntervalSince1970: at).formatted(date: .abbreviated, time: .shortened)))
                            .font(.text(.footnote)).foregroundStyle(Theme.inkSecondary).fixedSize(horizontal: false, vertical: true).inset()
                    }
                    if !proMode {
                        Text("FEATURES_PRO_NOTE").font(.text(.footnote)).foregroundStyle(Theme.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true).inset()
                    }
                }

                ForEach(Self.order, id: \.self) { category in
                    let group = usable.filter { $0.category == category }
                    if !group.isEmpty {
                        VStack(alignment: .leading, spacing: 0) {
                            SectionHeader(title: "FEATURE_CAT_" + category.uppercased(), count: group.count)
                            Panel {
                                VStack(spacing: 0) {
                                    ForEach(Array(group.enumerated()), id: \.element.id) { i, row in
                                        if i > 0 { Rule() }
                                        FeatureRowView(row: row, enabled: proMode && canAct) { state in
                                            flow.start(.feature(id: row.id, state: state), ops: ops)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                if !others.isEmpty, ops.inventory().source != nil {
                    VStack(alignment: .leading, spacing: 0) {
                        Button {
                            showUnavailable.toggle()
                        } label: {
                            HStack {
                                FieldLabel(text: "FEATURES_UNAVAILABLE")
                                Spacer()
                                Text("\(others.count)").font(.data(.caption, .medium)).foregroundStyle(Theme.inkTertiary)
                                Image(systemName: showUnavailable ? "chevron.up" : "chevron.down").font(.text(.caption)).foregroundStyle(Theme.inkTertiary)
                            }
                            .frame(minHeight: Theme.tapTarget)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .inset()
                        if showUnavailable {
                            Panel {
                                VStack(spacing: 0) {
                                    ForEach(Array(others.enumerated()), id: \.element.id) { i, row in
                                        if i > 0 { Rule() }
                                        FeatureRowView(row: row, enabled: false) { _ in }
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
            ScreenHeader(title: "FEATURES_TITLE", detail: rows.isEmpty ? nil : "\(usable.count) / \(rows.count)")
                .background(Theme.base)
        }
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $flow.presented) { WriteSheet(flow: flow, ops: ops) }
        .sheet(isPresented: $showBackups) { BackupsView(ops: ops).environmentObject(session) }
    }

    private func read() {
        error = nil
        Task {
            do { try await ops.readFeatures() } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }
}

/// One setting: name, one line, and the control or the reason there is none.
private struct FeatureRowView: View {
    let row: FeatureEngine.Row
    let enabled: Bool
    let choose: (String) -> Void

    private func word(_ state: String?) -> String {
        if let state, let named = row.stateTitle(state) { return named }
        switch state {
        case "on": return String(localized: "FEATURE_STATE_ON")
        case "off": return String(localized: "FEATURE_STATE_OFF")
        case "mixed": return String(localized: "FEATURE_STATE_MIXED")
        case nil, "unknown": return String(localized: "FEATURE_STATE_UNKNOWN")
        default: return state ?? ""
        }
    }

    /// Why there is no control, in plain words.
    static func reasonText(_ row: FeatureEngine.Row) -> String {
        func names(_ labels: [FeatureEngine.ModuleLabel]) -> String { labels.map(\.text).joined(separator: ", ") }
        switch row.reason {
        case .notApplicable, nil:
            switch row.availability {
            case .moduleMissing: return String(format: String(localized: "FEATURE_WHY_MODULE"), "")
            case .locked: return String(localized: "FEATURE_WHY_SFD")
            case .unknownLayout: return String(localized: "FEATURE_WHY_LAYOUT")
            default: return String(localized: "FEATURE_WHY_NOT_APPLICABLE")
            }
        case .noScan: return String(localized: "FEATURE_WHY_NO_SCAN")
        case .moduleMissing(let m): return String(format: String(localized: "FEATURE_WHY_MODULE"), names(m))
        case .refusedThisSession(let m): return String(format: String(localized: "FEATURE_WHY_REFUSED"), names(m))
        case .sfd: return String(localized: "FEATURE_WHY_SFD")
        case .unreadable(let m): return String(format: String(localized: "FEATURE_WHY_UNREADABLE"), names(m))
        case .incomplete(let en, let tr):
            let parts = AppLanguage.isTurkish && !tr.isEmpty ? tr : en
            return String(localized: "FEATURE_WHY_INCOMPLETE") + (parts.isEmpty ? "" : " " + parts.joined(separator: "; "))
        case .layout: return String(localized: "FEATURE_WHY_LAYOUT")
        case .badEntry: return String(localized: "FEATURE_WHY_BAD_ENTRY")
        }
    }

    var body: some View {
        let available = row.availability == .available
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(row.title).font(.text(.subheadline, .medium)).foregroundStyle(available ? Theme.ink : Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !row.detail.isEmpty {
                    Text(row.detail).font(.text(.caption)).foregroundStyle(Theme.inkSecondary).lineLimit(available ? 2 : 3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if available {
                    HStack(spacing: 6) {
                        Text(row.needsRead ? String(localized: "FEATURE_STATE_NOT_READ") : word(row.state))
                            .font(.text(.caption, .medium)).foregroundStyle(row.state == "on" ? Theme.verified : Theme.inkTertiary)
                        if row.risk == "high" { Chip(text: String(localized: "FEATURE_CHIP_RISK"), tone: Theme.alert) }
                        if row.confidence == "low" { Chip(text: String(localized: "FEATURE_CHIP_LOW"), tone: Theme.signal) }
                    }
                } else {
                    Text(Self.reasonText(row)).font(.text(.caption)).foregroundStyle(Theme.inkTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if available {
                if row.isSwitch {
                    // The switch shows what the car holds; moving it asks, it does not write.
                    Toggle("", isOn: Binding(get: { row.state == "on" }, set: { choose($0 ? "on" : "off") }))
                        .labelsHidden()
                        .tint(Theme.signalFill)
                        .disabled(!enabled)
                        .accessibilityLabel(row.title)
                } else {
                    Menu {
                        ForEach(row.states, id: \.self) { state in
                            Button(word(state)) { choose(state) }.disabled(state == row.state)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(word(row.state)).font(.text(.footnote, .medium))
                            Image(systemName: "chevron.up.chevron.down").font(.text(.caption2))
                        }
                        .foregroundStyle(enabled ? Theme.ink : Theme.inkTertiary)
                        .frame(minHeight: Theme.tapTarget)
                    }
                    .disabled(!enabled)
                    .accessibilityLabel(row.title)
                }
            }
        }
        .padding(.vertical, 9)
    }
}
