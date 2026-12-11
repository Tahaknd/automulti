import SwiftUI

/// One write from the first tap to the result: prepare (reads, gates, backup, the listed approval), the
/// confirmation that shows exactly what was prepared, the run, the result with undo. Shared by the Features
/// screen, the Backups screen and the raw fields under "Advanced" in the module scan — there is one
/// confirmation and one way a write is made.
///
/// The screen never builds a write. It hands the request to `CarOps`, shows what comes back, and on "Write"
/// hands back the token only. A second tap, a redraw or a sheet left open cannot write again or write
/// something else: the token is spent by the first run and names the list it was issued for.
@MainActor
final class WriteFlow: ObservableObject {
    enum Request {
        case feature(id: String, state: String)
        case restore(backupID: String, items: [CarOps.RestoreItem]?, featureID: String?)
        case undo([WriteJournal.Entry], loginCode: UInt32?)
        case raw(req: String, resp: String, did: UInt16, value: [UInt8], expectOld: [UInt8]?, loginCode: UInt32?)
    }

    /// Something the user has to accept in so many words before the write can be prepared.
    enum Question: Equatable {
        case safety(String)
        case mismatch([String])
    }

    @Published var presented = false
    @Published private(set) var working = false
    @Published private(set) var prepared: CarOps.Prepared?
    @Published private(set) var result: CarOps.Result?
    @Published private(set) var error: String?
    @Published private(set) var question: Question?
    private var request: Request?
    private var acknowledgedSafety = false
    private var acknowledgedMismatch = false
    /// Called after a run, whatever came of it.
    var finished: (CarOps.Result) -> Void = { _ in }

    func start(_ request: Request, ops: CarOps) {
        guard !working else { return }
        self.request = request
        acknowledgedSafety = false
        acknowledgedMismatch = false
        presented = true
        prepare(ops)
    }

    /// The user accepted what `question` asked; prepare again with that said.
    func acknowledge(_ ops: CarOps) {
        switch question {
        case .safety: acknowledgedSafety = true
        case .mismatch: acknowledgedMismatch = true
        case nil: return
        }
        prepare(ops)
    }

    /// Reads the car again and builds a fresh list (an approval that ran out, a value that changed).
    func prepare(_ ops: CarOps) {
        guard let request, !working else { return }
        working = true
        prepared = nil
        result = nil
        error = nil
        question = nil
        Task {
            defer { working = false }
            do {
                switch request {
                case .feature(let id, let state):
                    prepared = try await ops.prepareFeature(id, state: state, acknowledgeSafety: acknowledgedSafety)
                case .restore(let backupID, let items, let featureID):
                    prepared = try await ops.prepareRestore(backupID, items: items, featureID: featureID, acknowledgeSafety: acknowledgedSafety,
                                                            acknowledgeMismatch: acknowledgedMismatch)
                case .undo(let entries, let loginCode):
                    prepared = try await ops.prepareUndo(entries, loginCode: loginCode, acknowledgeSafety: acknowledgedSafety)
                case .raw(let req, let resp, let did, let value, let expectOld, let loginCode):
                    prepared = try await ops.prepareRaw(req: req, resp: resp, did: did, value: value, expectOld: expectOld, loginCode: loginCode,
                                                        acknowledgeSafety: acknowledgedSafety)
                }
            } catch CarOps.Problem.safetyAck(let system) {
                question = .safety(system)
            } catch CarOps.Problem.mismatch(let warnings) {
                question = .mismatch(warnings)
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    /// "Write": hands the token back. Whatever happens, this confirmation is over.
    func confirm(_ ops: CarOps) {
        guard let token = prepared?.token, !working else { return }
        working = true
        let shown = prepared
        prepared?.token = nil      // the button is gone before the first await
        Task {
            defer { working = false }
            do {
                let r = try await ops.run(token)
                result = r
                finished(r)
            } catch {
                prepared = shown.map { var p = $0; p.token = nil; return p }
                self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    /// Undo of the result on screen: a new prepare, a new confirmation.
    func undo(_ ops: CarOps) {
        guard let result, !working else { return }
        let entries = ops.journal.batch(result.batchID)
        request = .undo(entries, loginCode: nil)
        acknowledgedSafety = false
        prepare(ops)
    }

    func close() {
        presented = false
        prepared = nil
        result = nil
        error = nil
        question = nil
        request = nil
    }
}

/// The confirmation and the result of one write.
struct WriteSheet: View {
    @ObservedObject var flow: WriteFlow
    @ObservedObject var ops: CarOps

    var body: some View {
        ScreenScroll {
            VStack(alignment: .leading, spacing: Theme.section) {
                HStack {
                    FieldLabel(text: flow.result != nil ? "WRITE_SHEET_RESULT" : "WRITE_SHEET_CONFIRM", tone: Theme.ink)
                    Spacer()
                    Button(String(localized: flow.result != nil ? "DONE" : "CANCEL")) { flow.close() }
                        .font(.text(.subheadline, .semibold))
                        .disabled(ops.writing)
                }
                .inset()

                if flow.working {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(flow.prepared == nil && flow.result == nil ? "WRITE_SHEET_CHECKING" : "WRITE_SHEET_WRITING")
                            .font(.text(.subheadline)).foregroundStyle(Theme.inkSecondary)
                    }
                    .inset()
                }
                if let error = flow.error {
                    Banner(message: error).inset()
                    if !flow.working {
                        Button(String(localized: "WRITE_SHEET_CHECK_AGAIN")) { flow.prepare(ops) }
                            .buttonStyle(SecondaryButton()).inset()
                    }
                }
                if let question = flow.question { ask(question) }
                if let result = flow.result {
                    resultView(result)
                } else if let prepared = flow.prepared {
                    confirmation(prepared)
                }
            }
            .padding(.vertical, 24)
        }
        .background(Theme.base)
        .interactiveDismissDisabled(flow.working)
    }

    @ViewBuilder private func ask(_ question: WriteFlow.Question) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            switch question {
            case .safety(let system):
                Banner(message: String(format: String(localized: "WRITE_SAFETY_QUESTION"), system))
            case .mismatch(let warnings):
                ForEach(warnings, id: \.self) { Banner(message: $0) }
                Text("RESTORE_MISMATCH_QUESTION").font(.text(.subheadline)).foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(String(localized: "WRITE_ACKNOWLEDGE")) { flow.acknowledge(ops) }
                .buttonStyle(DestructiveButton())
        }
        .inset()
    }

    private func moduleTitle(_ item: WriteApprovals.Item) -> String {
        let name = AppLanguage.pick(item.moduleName ?? "", item.moduleNameTR)
        return (name.isEmpty ? "" : name + " · ") + (item.vagAddress.map { "\($0) · " } ?? "") + item.req
    }

    @ViewBuilder private func confirmation(_ p: CarOps.Prepared) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(p.feature?.title ?? p.title).font(.text(.title3, .semibold)).foregroundStyle(Theme.ink)
            if let row = p.feature, let to = p.toState {
                Text("\(row.stateTitle(p.fromState ?? "") ?? stateWord(p.fromState))  →  \(row.stateTitle(to) ?? stateWord(to))")
                    .font(.text(.subheadline, .medium)).foregroundStyle(Theme.signal)
                if !row.detail.isEmpty {
                    Text(row.detail).font(.text(.footnote)).foregroundStyle(Theme.inkSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .inset()

        if p.unchanged {
            Banner(message: String(localized: "WRITE_SHEET_NOTHING"), tone: Theme.inkSecondary, icon: "checkmark.circle.fill").inset()
        }

        if !p.changes.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                SectionHeader(title: "WRITE_SHEET_CHANGES", count: p.changes.count)
                Panel {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(p.changes) { change in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(moduleTitle(change.item)).font(.text(.subheadline, .medium)).foregroundStyle(Theme.ink)
                                Text((change.item.didText == CarBackup.codingDID ? String(localized: "WRITE_SHEET_CODING") : String(localized: "WRITE_SHEET_ADAPTATION"))
                                     + " · DID \(change.item.didText)")
                                    .font(.data(.caption)).foregroundStyle(Theme.inkSecondary)
                                ForEach(change.item.what, id: \.self) {
                                    Text($0).font(.text(.caption)).foregroundStyle(Theme.inkSecondary).fixedSize(horizontal: false, vertical: true)
                                }
                                ForEach(change.bytes.prefix(12), id: \.byte) { b in
                                    Text(String(format: String(localized: "WRITE_SHEET_BYTE"), b.byte, Int(b.from), Int(b.to)))
                                        .font(.data(.caption)).foregroundStyle(Theme.ink)
                                }
                                if change.bytes.count > 12 { Text("… +\(change.bytes.count - 12)").font(.data(.caption)).foregroundStyle(Theme.inkTertiary) }
                                if let safety = change.safety {
                                    Text(String(format: String(localized: "WRITE_SHEET_SAFETY_MODULE"), safety))
                                        .font(.text(.caption, .medium)).foregroundStyle(Theme.alert)
                                }
                            }
                            .padding(.vertical, 6)
                        }
                    }
                }
            }
        }

        VStack(alignment: .leading, spacing: 10) {
            if let backup = p.backup {
                let when = backup.createdAt.map { Date(timeIntervalSince1970: $0).formatted(date: .abbreviated, time: .shortened) } ?? "—"
                Banner(message: String(format: String(localized: "WRITE_SHEET_BACKUP"), when), tone: Theme.verified, icon: "externaldrive.fill.badge.checkmark")
            }
            if let row = p.feature {
                if ["community", "low"].contains(row.confidence) {
                    Banner(message: String(localized: row.confidence == "low" ? "FEATURE_CONFIDENCE_LOW" : "FEATURE_CONFIDENCE_COMMUNITY"),
                           tone: Theme.signal, icon: "person.2.fill")
                }
                let hardware = AppLanguage.isTurkish ? row.hardwareTR : row.hardware
                if !hardware.isEmpty {
                    Text(String(localized: "FEATURE_REQUIRES") + " " + hardware.joined(separator: "; "))
                        .font(.text(.footnote)).foregroundStyle(Theme.inkSecondary).fixedSize(horizontal: false, vertical: true)
                }
                if let notes = AppLanguage.isTurkish ? row.requiresNotesTR : row.requiresNotes, !notes.isEmpty {
                    Text(notes).font(.text(.footnote)).foregroundStyle(Theme.inkSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let risk = p.risk {
                Text(String(localized: risk == "high" ? "FEATURE_RISK_HIGH" : risk == "medium" ? "FEATURE_RISK_MEDIUM" : "FEATURE_RISK_LOW"))
                    .font(.text(.footnote, .medium)).foregroundStyle(risk == "high" ? Theme.alert : Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(p.warnings, id: \.self) { Banner(message: $0) }
            if !p.skipped.isEmpty {
                Text(String(format: String(localized: "WRITE_SHEET_SKIPPED"), p.skipped.count) + " "
                     + p.skipped.prefix(8).map { "\($0.module)/\($0.did): \(skipWord($0.why))" }.joined(separator: "; "))
                    .font(.text(.caption)).foregroundStyle(Theme.inkTertiary).fixedSize(horizontal: false, vertical: true)
            }
            if p.token != nil {
                Text(p.rollback ? "WRITE_SHEET_NOTE_ROLLBACK" : "WRITE_SHEET_NOTE").font(.text(.caption)).foregroundStyle(Theme.inkTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(String(format: String(localized: "WRITE_SHEET_WRITE"), p.changes.count)) { flow.confirm(ops) }
                    .buttonStyle(DestructiveButton())
                    .disabled(flow.working)
            }
        }
        .inset()
    }

    @ViewBuilder private func resultView(_ r: CarOps.Result) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(r.title).font(.text(.title3, .semibold)).foregroundStyle(Theme.ink)
            Banner(message: r.message, tone: r.ok ? Theme.verified : r.outcome == .rolledBack || r.outcome == .failed ? Theme.signal : Theme.alert,
                   icon: r.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
        }
        .inset()
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "WRITE_SHEET_STEPS", count: r.steps.count)
            Panel {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(r.steps) { step in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(step.req) · DID \(step.did)").font(.data(.footnote, .medium)).foregroundStyle(Theme.ink)
                            Text(holdsWord(step)).font(.text(.caption)).foregroundStyle(step.holds == .unknown ? Theme.alert : Theme.inkSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                            if let reason = step.reason, !step.verified {
                                Text(reason).font(.text(.caption)).foregroundStyle(Theme.inkTertiary).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    if r.notSent > 0 {
                        Text(String(format: String(localized: "WRITE_SHEET_NOT_SENT"), r.notSent)).font(.text(.caption)).foregroundStyle(Theme.inkTertiary)
                    }
                }
            }
        }
        if r.canUndo, r.kind != .undo, !ops.journal.batch(r.batchID).filter(\.canUndo).isEmpty {
            Button(String(localized: "WRITE_UNDO")) { flow.undo(ops) }
                .buttonStyle(SecondaryButton())
                .disabled(flow.working)
                .inset()
        }
    }

    private func stateWord(_ state: String?) -> String {
        switch state {
        case "on": return String(localized: "FEATURE_STATE_ON")
        case "off": return String(localized: "FEATURE_STATE_OFF")
        case "mixed": return String(localized: "FEATURE_STATE_MIXED")
        case nil, "unknown": return String(localized: "FEATURE_STATE_UNKNOWN")
        default: return state ?? ""
        }
    }

    private func holdsWord(_ step: CarOps.Step) -> String {
        if step.rolledBack == true { return String(localized: "STEP_PUT_BACK") }
        if step.rolledBack == false { return String(localized: "STEP_NOT_PUT_BACK") }
        switch step.holds {
        case .new: return String(localized: step.verified ? "STEP_VERIFIED" : "STEP_HOLDS_NEW")
        case .old: return String(localized: "STEP_HOLDS_OLD")
        case .unknown: return String(localized: "STEP_UNKNOWN")
        }
    }

    private func skipWord(_ why: CarOps.Skipped.Why) -> String {
        switch why {
        case .notInBackup: return String(localized: "SKIP_NOT_IN_BACKUP")
        case .unreadableNow: return String(localized: "SKIP_UNREADABLE")
        case .lengthDiffers(let backup, let car): return String(format: String(localized: "SKIP_LENGTH"), backup, car)
        case .same: return String(localized: "SKIP_SAME")
        case .alreadyOld: return String(localized: "SKIP_ALREADY_OLD")
        case .changedSince: return String(localized: "SKIP_CHANGED_SINCE")
        }
    }
}
