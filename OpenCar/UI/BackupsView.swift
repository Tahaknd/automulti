import SwiftUI
import UniformTypeIdentifiers

/// Backups of the car's control units: take one ("Back up this car", reads only), see what is stored,
/// compare a backup with the car as it is now or with another backup — byte by byte and in named settings —
/// hand one out as a file, take one in, and put values back (Pro mode; the same confirmed, journalled,
/// verified writes as everything else).
struct BackupsView: View {
    @EnvironmentObject var session: VehicleSession
    @ObservedObject var ops: CarOps
    @Environment(\.dismiss) private var dismiss
    @AppStorage(VehicleSession.proModeKey) private var proMode = false
    @StateObject private var flow = WriteFlow()
    @State private var error: String?
    @State private var note: String?
    @State private var importing = false
    @State private var open: String?
    @State private var diff: CarBackup.Diff?
    @State private var diffAgainst: String?
    @State private var comparing = false
    @State private var deleting: BackupStore.Summary?
    @State private var exported: [String: URL] = [:]

    private var vehicleID: String? { session.store.vehicleID }
    private var backups: [BackupStore.Summary] {
        _ = ops.backupsChanged
        return vehicleID.map { ops.store.list(vehicleID: $0) } ?? []
    }
    private var running: Bool { ops.capture?.state == "running" }
    private var canRead: Bool { session.isLive && !session.vagScanning && !ops.writing && !running && !comparing }

    var body: some View {
        let backups = self.backups
        ScreenScroll {
            VStack(alignment: .leading, spacing: Theme.section) {
                HStack {
                    FieldLabel(text: "BACKUPS_TITLE", tone: Theme.ink)
                    Spacer()
                    Button(String(localized: "DONE")) { dismiss() }.font(.text(.subheadline, .semibold))
                }
                .inset()

                VStack(spacing: 10) {
                    if running, let run = ops.capture {
                        ProgressView(value: Double(run.done), total: Double(max(run.total, 1))) {
                            Text(String(format: String(localized: "BACKUP_PROGRESS"), run.done, run.total) + (run.module.map { " · \($0)" } ?? ""))
                                .font(.text(.footnote)).foregroundStyle(Theme.inkSecondary)
                        }
                        .tint(Theme.signal)
                        Button(String(localized: "CANCEL")) { ops.cancelCapture() }.buttonStyle(SecondaryButton())
                    } else {
                        Button(String(localized: "BACKUP_CAPTURE")) { capture(resume: nil) }
                            .buttonStyle(PrimaryButton())
                            .disabled(!canRead || ops.inventory().modules.isEmpty)
                        Button(String(localized: "BACKUP_IMPORT")) { importing = true }
                            .buttonStyle(SecondaryButton())
                            .disabled(vehicleID == nil)
                    }
                    Text(ops.inventory().modules.isEmpty && session.isLive ? "BACKUP_NEEDS_SCAN" : "BACKUP_CAPTURE_NOTE")
                        .font(.text(.footnote)).foregroundStyle(Theme.inkSecondary).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .inset()

                if let error { Banner(message: error).inset() }
                if let note { Banner(message: note, tone: Theme.inkSecondary, icon: "info.circle.fill").inset() }

                if backups.isEmpty {
                    Text("BACKUPS_EMPTY").font(.text(.subheadline)).foregroundStyle(Theme.inkSecondary).inset()
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        SectionHeader(title: "BACKUPS_LIST", count: backups.count)
                        ForEach(backups) { b in
                            Panel { row(b, all: backups) }
                        }
                    }
                }
            }
            .padding(.vertical, 24)
        }
        .background(Theme.base)
        .sheet(isPresented: $flow.presented) { WriteSheet(flow: flow, ops: ops) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url): importFile(url)
            case .failure(let e): error = e.localizedDescription
            }
        }
        .confirmationDialog(String(localized: "BACKUP_DELETE_TITLE"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button(String(localized: "BACKUP_DELETE"), role: .destructive) {
                if let d = deleting { ops.deleteBackup(d.id); if open == d.id { open = nil; diff = nil } }
                deleting = nil
            }
            Button(String(localized: "CANCEL"), role: .cancel) { deleting = nil }
        } message: {
            Text("BACKUP_DELETE_NOTE")
        }
        .onAppear { flow.finished = { _ in diff = nil } }
    }

    private func sourceWord(_ b: BackupStore.Summary) -> String {
        switch b.source {
        case "capture": return String(localized: "BACKUP_SOURCE_CAPTURE")
        case "auto": return String(localized: "BACKUP_SOURCE_AUTO")
        case "import": return String(localized: "BACKUP_SOURCE_IMPORT")
        default: return b.source
        }
    }

    private func statusWord(_ b: BackupStore.Summary) -> String? {
        switch b.status {
        case "partial": return String(localized: "BACKUP_STATUS_PARTIAL")
        case "cancelled": return String(localized: "BACKUP_STATUS_CANCELLED")
        case "running": return String(localized: "BACKUP_STATUS_RUNNING")
        default: return nil
        }
    }

    @ViewBuilder private func row(_ b: BackupStore.Summary, all: [BackupStore.Summary]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                open = open == b.id ? nil : b.id
                diff = nil
                diffAgainst = nil
            } label: {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(b.date.formatted(date: .abbreviated, time: .shortened)).font(.text(.subheadline, .medium)).foregroundStyle(Theme.ink)
                        Text(String(format: String(localized: "BACKUP_COUNTS"), b.modules, b.values, b.unreadable))
                            .font(.text(.caption)).foregroundStyle(Theme.inkSecondary)
                        Text([b.adapter, b.packageVersion.map { String(format: String(localized: "BACKUP_PACKAGE"), $0) }].compactMap { $0 }.joined(separator: " · "))
                            .font(.data(.caption2)).foregroundStyle(Theme.inkTertiary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Chip(text: sourceWord(b), tone: b.isOwnRead ? Theme.verified : Theme.inkSecondary)
                    if let status = statusWord(b) { Chip(text: status, tone: Theme.signal) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if open == b.id {
                VStack(spacing: 8) {
                    if ["partial", "cancelled"].contains(b.status), b.isOwnRead {
                        Button(String(localized: "BACKUP_RESUME")) { capture(resume: b.id) }.buttonStyle(SecondaryButton()).disabled(!canRead)
                    }
                    Button(String(localized: comparing && diffAgainst == nil ? "BACKUP_COMPARING" : "BACKUP_COMPARE_CAR")) { compare(b.id, with: nil) }
                        .buttonStyle(SecondaryButton()).disabled(!canRead)
                    if all.count > 1 {
                        Menu {
                            ForEach(all.filter { $0.id != b.id }) { other in
                                Button(other.date.formatted(date: .abbreviated, time: .shortened) + " · " + sourceWord(other)) { compare(b.id, with: other.id) }
                            }
                        } label: {
                            Text("BACKUP_COMPARE_OTHER").frame(maxWidth: .infinity, minHeight: Theme.tapTarget)
                                .font(.text(.subheadline, .semibold)).foregroundStyle(Theme.ink)
                                .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius).stroke(Theme.rule, lineWidth: 1))
                        }
                    }
                    if let url = exported[b.id] {
                        ShareLink(item: url) { Label(String(localized: "BACKUP_SHARE"), systemImage: "square.and.arrow.up").frame(maxWidth: .infinity) }
                            .buttonStyle(SecondaryButton())
                    } else {
                        Button(String(localized: "BACKUP_EXPORT")) { export(b) }.buttonStyle(SecondaryButton())
                    }
                    if proMode {
                        Button(String(localized: "BACKUP_RESTORE_ALL")) { flow.start(.restore(backupID: b.id, items: nil, featureID: nil), ops: ops) }
                            .buttonStyle(DestructiveButton()).disabled(!canRead)
                    }
                    Button(String(localized: "BACKUP_DELETE")) { deleting = b }.buttonStyle(SecondaryButton())
                }
                if let diff { diffView(diff, backup: b) }
            }
        }
        .padding(.vertical, 9)
    }

    @ViewBuilder private func diffView(_ d: CarBackup.Diff, backup b: BackupStore.Summary) -> some View {
        let againstCar = diffAgainst == nil
        VStack(alignment: .leading, spacing: 8) {
            Rule()
            if d.identical {
                Text(againstCar ? "DIFF_SAME_CAR" : "DIFF_SAME_BACKUP").font(.text(.footnote)).foregroundStyle(Theme.verified)
            } else {
                Text(String(format: String(localized: againstCar ? "DIFF_COUNT_CAR" : "DIFF_COUNT_BACKUP"), d.changed))
                    .font(.text(.footnote, .medium)).foregroundStyle(Theme.ink)
            }
            ForEach(d.features) { f in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(AppLanguage.pick(f.name, f.nameTR)).font(.text(.footnote, .medium)).foregroundStyle(Theme.ink)
                        Text("\(f.a) → \(f.b)").font(.data(.caption)).foregroundStyle(Theme.inkSecondary)
                    }
                    Spacer()
                    if proMode, againstCar {
                        Button(String(localized: "BACKUP_RESTORE_ONE")) { flow.start(.restore(backupID: b.id, items: nil, featureID: f.id), ops: ops) }
                            .font(.text(.footnote, .semibold)).disabled(!canRead)
                    }
                }
            }
            ForEach(d.modules) { m in
                VStack(alignment: .leading, spacing: 4) {
                    Text([m.name, m.vagAddress, m.module].compactMap { $0 }.joined(separator: " · ")).font(.text(.footnote, .medium)).foregroundStyle(Theme.ink)
                    if let only = m.onlyIn {
                        Text(only == "a" ? "DIFF_ONLY_A" : "DIFF_ONLY_B").font(.text(.caption)).foregroundStyle(Theme.inkSecondary)
                    }
                    ForEach(m.identityChanges, id: \.key) { c in
                        Text("\(c.key.replacingOccurrences(of: "_", with: " ")): \(c.a) → \(c.b)").font(.data(.caption)).foregroundStyle(Theme.signal)
                    }
                    ForEach(m.items) { item in
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("DID \(item.did) · " + itemWord(item)).font(.data(.caption)).foregroundStyle(Theme.inkSecondary)
                                ForEach(item.bytes.prefix(8), id: \.byte) { c in
                                    Text(String(format: String(localized: "WRITE_SHEET_BYTE"), c.byte, Int(c.from), Int(c.to))).font(.data(.caption)).foregroundStyle(Theme.ink)
                                }
                                if item.bytes.count > 8 { Text("… +\(item.bytes.count - 8)").font(.data(.caption)).foregroundStyle(Theme.inkTertiary) }
                            }
                            Spacer()
                            if proMode, againstCar, item.status == .changed {
                                Button(String(localized: "BACKUP_RESTORE_ONE")) {
                                    flow.start(.restore(backupID: b.id, items: [.init(item.module, item.did)], featureID: nil), ops: ops)
                                }
                                .font(.text(.footnote, .semibold)).disabled(!canRead)
                            }
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    private func itemWord(_ item: CarBackup.ValueDiff) -> String {
        switch item.status {
        case .changed: return String(format: String(localized: "DIFF_BYTES"), item.bytes.count)
        case .lengthDiffers: return String(localized: "DIFF_LENGTH")
        case .unreadable: return String(localized: "DIFF_UNREADABLE")
        case .onlyA: return String(localized: "DIFF_ONLY_A")
        case .onlyB: return String(localized: "DIFF_ONLY_B")
        case .same: return ""
        }
    }

    private func message(_ error: Error) -> String { (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }

    private func capture(resume: String?) {
        error = nil
        note = nil
        Task {
            do {
                let s = try await ops.captureBackup(resume: resume)
                note = s.status == "cancelled" ? String(localized: "BACKUP_CANCELLED_NOTE")
                    : String(format: String(localized: "BACKUP_DONE"), s.modules, s.values, s.unreadable)
            } catch { self.error = message(error) }
        }
    }

    private func compare(_ id: String, with other: String?) {
        error = nil
        diff = nil
        diffAgainst = other
        if let other {
            do { diff = try ops.diff(id, other) } catch { self.error = message(error) }
            return
        }
        comparing = true
        Task {
            defer { comparing = false }
            do { diff = try await ops.diffWithCar(id) } catch { self.error = message(error) }
        }
    }

    private func export(_ b: BackupStore.Summary) {
        guard let data = ops.exportBackup(b.id) else { return }
        let stamp = ISO8601DateFormatter().string(from: b.date).replacingOccurrences(of: ":", with: "")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("automulti-backup-\(stamp).\(CarBackup.fileExtension)")
        do {
            try data.write(to: url, options: .atomic)
            exported[b.id] = url
        } catch { self.error = message(error) }
    }

    private func importFile(_ url: URL) {
        error = nil
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size <= CarBackup.maxImportBytes else { throw CarBackup.ImportError.tooLarge }
            _ = try ops.importBackup(try Data(contentsOf: url))
            note = String(localized: "BACKUP_IMPORTED")
        } catch { self.error = message(error) }
    }
}
