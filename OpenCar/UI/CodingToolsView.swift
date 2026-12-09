import SwiftUI

/// Offline coding tools: calculators over text the person pastes in. Nothing on this screen talks to the
/// vehicle and nothing needs the network — the same tools as the desktop app's "Coding tools" page, on the
/// same rules (`VAGTools`).
struct CodingToolsView: View {
    enum Tool: String, CaseIterable, Identifiable {
        case backup, mk60, svm, dataset, pr
        var id: String { rawValue }
        var title: LocalizedStringKey {
            switch self {
            case .backup: "TOOLS_TAB_BACKUP"
            case .mk60: "TOOLS_TAB_MK60"
            case .svm: "TOOLS_TAB_SVM"
            case .dataset: "TOOLS_TAB_DATASET"
            case .pr: "TOOLS_TAB_PR"
            }
        }
    }

    @State private var tool: Tool = .backup

    var body: some View {
        VStack(spacing: 0) {
            ScreenHeader(title: "CODING_TOOLS", detail: "offline")
            ScreenScroll {
                VStack(alignment: .leading, spacing: Theme.section) {
                    Picker("CODING_TOOLS", selection: $tool) {
                        ForEach(Tool.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .inset()

                    switch tool {
                    case .backup: BackupTool()
                    case .mk60: MK60Tool()
                    case .svm: SVMTool()
                    case .dataset: DatasetTool()
                    case .pr: PRTool()
                    }
                }
                .padding(.vertical, 18)
            }
        }
        .background(Theme.base)
        .toolbar(.hidden, for: .navigationBar)
    }
}

/// A multi-line paste box in the house style.
private struct PasteBox: View {
    let label: String
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            FieldLabel(text: label)
            TextField("", text: $text, axis: .vertical)
                .lineLimit(3...10)
                .font(.data(.footnote))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .foregroundStyle(Theme.ink)
                .padding(10)
                .background(Theme.raised)
                .clipShape(RoundedRectangle(cornerRadius: Theme.controlRadius))
                .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius).stroke(Theme.hairline, lineWidth: 1))
        }
    }
}

private func toolNote(_ key: String) -> some View {
    Text(LocalizedStringKey(key))
        .font(.text(.footnote))
        .foregroundStyle(Theme.inkSecondary)
        .fixedSize(horizontal: false, vertical: true)
        .inset()
}

private func message(_ error: Error) -> String {
    (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
}

// MARK: - OBDeleven backup

private struct BackupTool: View {
    @State private var text = ""
    @State private var result: VAGTools.Backup?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.section) {
            toolNote("TOOLS_BACKUP_NOTE")
            VStack(spacing: 10) {
                PasteBox(label: "TOOLS_BACKUP_TEXT", text: $text)
                Button("TOOLS_READ") {
                    do { result = try VAGTools.parseObdElevenBackup(text); failure = nil }
                    catch { result = nil; failure = message(error) }
                }
                .buttonStyle(PrimaryButton())
                .disabled(text.isEmpty)
            }
            .inset()
            if let failure { Banner(message: failure).inset() }
            if let b = result {
                Panel {
                    VStack(spacing: 0) {
                        if let car = b.car { DataRow(label: "TOOLS_CAR", value: car) }
                        if let vin = b.vin { Rule(); DataRow(label: "vin", value: vin) }
                        if let km = b.mileage { Rule(); DataRow(label: "TOOLS_MILEAGE", value: km) }
                    }
                }
                ForEach(b.units) { unit in
                    VStack(alignment: .leading, spacing: 0) {
                        SectionHeader(title: "\(unit.address) \(unit.name ?? "")", count: unit.adaptations.count)
                        Panel {
                            VStack(alignment: .leading, spacing: 0) {
                                if let p = unit.partNumber { DataRow(label: "VAG_PART_NUMBER", value: p) }
                                if let s = unit.software { Rule(); DataRow(label: "VAG_SOFTWARE", value: s) }
                                if let c = unit.coding {
                                    Rule()
                                    DataRow(label: "TOOLS_CODING", value: c)
                                        .textSelection(.enabled)
                                }
                                ForEach(Array(unit.adaptations.enumerated()), id: \.offset) { _, a in
                                    Rule()
                                    DataRow(label: a.path.joined(separator: " › "), value: a.value)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - MK60EC1

private struct MK60Tool: View {
    @State private var coding = ""
    @State private var vin = ""
    @State private var rows: [VAGTools.MK60Row] = []
    @State private var built: String?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.section) {
            toolNote("TOOLS_MK60_NOTE")
            VStack(spacing: 10) {
                PasteBox(label: "TOOLS_CODING", text: $coding)
                LabeledField(label: "TOOLS_VIN_OPTIONAL", text: $vin)
                Button("TOOLS_CHECK") {
                    do { rows = try VAGTools.mk60Check(coding, vin: vin); built = nil; failure = nil }
                    catch { rows = []; failure = message(error) }
                }
                .buttonStyle(PrimaryButton())
                .disabled(coding.isEmpty)
                Button("TOOLS_MK60_BUILD") {
                    do {
                        built = VAGTools.spaced(try VAGTools.mk60Build(coding, vin: vin))
                        rows = try VAGTools.mk60Check(built ?? "", vin: vin)
                        failure = nil
                    } catch { built = nil; failure = message(error) }
                }
                .buttonStyle(SecondaryButton())
                .disabled(coding.isEmpty || vin.isEmpty)
            }
            .inset()
            if let failure { Banner(message: failure).inset() }
            if let built {
                Panel {
                    DataRow(label: "TOOLS_PROPOSED", value: built, tone: Theme.signal,
                            note: String(localized: "TOOLS_MK60_PROPOSAL"))
                        .textSelection(.enabled)
                }
            }
            if !rows.isEmpty {
                Panel {
                    VStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                            if i > 0 { Rule() }
                            DataRow(label: "byte \(r.byte)",
                                    value: r.ok ? String(format: "%02X", r.found)
                                                : String(format: "%02X → %02X", r.found, r.expected),
                                    tone: r.ok ? Theme.verified : Theme.alert,
                                    source: r.rule)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - SVM

private struct SVMTool: View {
    @State private var code = ""
    @State private var key: VAGTools.SVMKey?
    @State private var failure: String?
    @State private var vin = ""
    @State private var vinCRC: String?
    @State private var vinInfo: VINInfo?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.section) {
            toolNote("TOOLS_SVM_NOTE")
            VStack(spacing: 10) {
                LabeledField(label: "TOOLS_SVM_CODE", text: $code)
                Button("TOOLS_CALCULATE") {
                    do { key = try VAGTools.svmKey(code); failure = nil }
                    catch { key = nil; failure = message(error) }
                }
                .buttonStyle(PrimaryButton())
                .disabled(code.isEmpty)
            }
            .inset()
            if let failure { Banner(message: failure).inset() }
            if let key {
                Panel {
                    DataRow(label: "TOOLS_SVM_KEY", value: key.key, tone: Theme.verified,
                            source: key.isHex ? "hex ⊕ C9D2" : "dec ⊕ C9D2")
                        .textSelection(.enabled)
                }
            }

            toolNote("TOOLS_VIN_NOTE")
            VStack(spacing: 10) {
                LabeledField(label: "vin", text: $vin)
                HStack(spacing: 10) {
                    Button("TOOLS_DECODE") {
                        guard let decoder = VINDecoder.bundled else { failure = String(localized: "TOOLS_VIN_TABLE_MISSING"); return }
                        do { vinInfo = try decoder.decode(vin); failure = nil }
                        catch { vinInfo = nil; failure = message(error) }
                    }
                    .buttonStyle(SecondaryButton())
                    Button("TOOLS_VIN_CRC_BUTTON") {
                        do { vinCRC = try VAGTools.vinCRC(vin); failure = nil }
                        catch { vinCRC = nil; failure = message(error) }
                    }
                    .buttonStyle(SecondaryButton())
                }
                .disabled(vin.trimmingCharacters(in: .whitespaces).count != 17)
            }
            .inset()
            if let i = vinInfo {
                Panel(inset: false) {
                    VStack(spacing: 0) {
                        DataRow(label: "TOOLS_VIN_CAR", value: i.title, tone: Theme.verified, source: "WMI \(i.wmi) · \(i.modelCode)")
                        Rule()
                        DataRow(label: "TOOLS_VIN_PLATFORM",
                                value: (i.platform?.uppercased() ?? "—") + (i.platformInferred ? " *" : ""),
                                source: String(localized: i.platform == "pq" ? "TOOLS_VIN_PQ" : "TOOLS_VIN_MQB"))
                        Rule()
                        DataRow(label: "TOOLS_VIN_MAKER", value: i.maker ?? "—", source: i.wmi)
                        Rule()
                        DataRow(label: "TOOLS_VIN_PLANT_SERIAL", value: "\(i.plant) · \(i.serial)", source: "11 · 12–17")
                        Rule()
                        DataRow(label: "TOOLS_VIN_CHECK", value: checkText(i.checkDigit),
                                tone: { if case .invalid = i.checkDigit { return Theme.alert } else { return Theme.ink } }(),
                                source: "ISO 3779 · 9")
                    }
                }
                Text("Bitwerk VAGKit (MIT)").provenance().inset()
            }
            toolNote("TOOLS_VIN_CRC_NOTE")
            if let vinCRC {
                Panel {
                    DataRow(label: "TOOLS_VIN_CRC", value: vinCRC, tone: Theme.verified, source: "CRC-16/X-25 ⇄")
                        .textSelection(.enabled)
                }
            }
        }
    }
}

private func checkText(_ c: VINInfo.CheckDigit) -> String {
    switch c {
    case .valid: String(localized: "TOOLS_VIN_CHECK_VALID")
    case .invalid(let e): String(format: String(localized: "TOOLS_VIN_CHECK_INVALID"), String(e))
    case .notUsed: String(localized: "TOOLS_VIN_CHECK_NOT_USED")
    }
}

// MARK: - PR codes

private struct PRTool: View {
    @State private var text = ""
    @State private var result: PRCodes.Result?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.section) {
            toolNote("TOOLS_PR_NOTE")
            VStack(spacing: 10) {
                PasteBox(label: "TOOLS_PR_CODES", text: $text)
                Button("TOOLS_DECODE") {
                    guard let table = PRCodes.bundled else { failure = String(localized: "TOOLS_PR_MISSING"); return }
                    do { result = try table.decode(text); failure = nil }
                    catch { result = nil; failure = message(error) }
                }
                .buttonStyle(PrimaryButton())
                .disabled(text.isEmpty)
            }
            .inset()
            if let failure { Banner(message: failure).inset() }
            if let r = result {
                Panel {
                    VStack(spacing: 0) {
                        ForEach(Array(r.codes.enumerated()), id: \.offset) { i, c in
                            if i > 0 { Rule() }
                            DataRow(label: c.description, value: c.code, source: c.family)
                        }
                    }
                }
                if !r.unknown.isEmpty {
                    Text(String(format: String(localized: "TOOLS_PR_UNKNOWN"), r.unknown.joined(separator: " ")))
                        .provenance()
                        .inset()
                }
                Text("obd-tools (MIT) · 14k")
                    .provenance()
                    .inset()
            }
        }
    }
}

// MARK: - Dataset / CarMenu checksum

private struct DatasetTool: View {
    @State private var hex = ""
    @State private var block: String?
    @State private var check: VAGTools.DatasetCheck?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.section) {
            toolNote("TOOLS_DATASET_NOTE")
            VStack(spacing: 10) {
                PasteBox(label: "TOOLS_HEX", text: $hex)
                Button("TOOLS_DATASET_APPEND") {
                    guard let b = VAGTools.hexBytes(hex) else { failure = String(localized: "TOOLS_HEX_INVALID"); return }
                    block = VAGTools.spaced(VAGTools.datasetBlock(b)); check = nil; failure = nil
                }
                .buttonStyle(PrimaryButton())
                .disabled(hex.isEmpty)
                Button("TOOLS_DATASET_VERIFY") {
                    guard let b = VAGTools.hexBytes(hex) else { failure = String(localized: "TOOLS_HEX_INVALID"); return }
                    do { check = try VAGTools.datasetVerify(b); block = nil; failure = nil }
                    catch { check = nil; failure = message(error) }
                }
                .buttonStyle(SecondaryButton())
                .disabled(hex.isEmpty)
            }
            .inset()
            if let failure { Banner(message: failure).inset() }
            if let block {
                Panel { DataRow(label: "TOOLS_BLOCK", value: block, source: "CRC-16/CCITT-FALSE").textSelection(.enabled) }
            }
            if let c = check {
                Panel {
                    VStack(spacing: 0) {
                        DataRow(label: "TOOLS_CHECKSUM",
                                value: c.ok ? String(format: "%04X ✓", c.found)
                                            : String(format: "%04X → %04X", c.found, c.expected),
                                tone: c.ok ? Theme.verified : Theme.alert, source: "CRC-16/CCITT-FALSE")
                        if !c.ok {
                            Rule()
                            DataRow(label: "TOOLS_FIXED", value: VAGTools.spaced(c.fixed)).textSelection(.enabled)
                        }
                    }
                }
            }
        }
    }
}
