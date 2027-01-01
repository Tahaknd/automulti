import SwiftUI

/// AI Mekanik: a chat about this car. The make/model/year, the fault codes read in this session, the latest live
/// values and the last recorded drives go along as context (switchable); the VIN never does. Answers are
/// guidance, not a diagnosis.
///
/// In a session it is about the connected car. Opened from the garage it is about that stored car: its recorded
/// drives and its last stored fault codes, and no live values, because there are none.
struct AIMechanicView: View {
    @EnvironmentObject var session: VehicleSession
    /// A question to start with (from a fault code's "Ask AI").
    var initialQuestion: String? = nil
    /// The stored car to ask about when opened from the garage; nil in a session.
    var stored: VehicleRecord? = nil

    @State private var messages: [AIMechanic.Message] = []
    @State private var input = ""
    @State private var busy = false
    @State private var error: String?
    @State private var withContext = true
    /// How many recorded drives would go along; read again with each question.
    @State private var driveCount = 0
    /// The stored car's last fault codes.
    @State private var storedCodes: [AIMechanic.Code] = []

    private var lang: String { AppLanguage.isTurkish ? "tr" : "en" }

    private var car: VehicleRecord? { stored ?? session.vehicle }
    private var isLive: Bool { stored == nil && session.isLive }

    private var presetKeys: [String] { Self.allPresets.filter { isLive || $0 != "AI_PRESET_LIVE" } }
    private static let allPresets = ["AI_PRESET_DRIVE", "AI_PRESET_TEMP", "AI_PRESET_CODES", "AI_PRESET_SAFE", "AI_PRESET_LIVE", "AI_PRESET_INSPECTION", "AI_PRESET_CLEAR"]

    var context: AIMechanic.Context {
        let vehicle = car.map { AIMechanic.Vehicle(make: $0.manufacturer, model: $0.model, year: $0.modelYear, fuel: $0.fuelType) }
        // What the last session read stays in memory until the next one, with the module scan's faults in it.
        let (codes, read) = car?.id == session.vehicle?.id ? sessionCodes : ([], false)
        return AIMechanic.Context(
            vehicle: vehicle,
            dtcs: read ? codes : storedCodes,
            dtcsRead: read || !storedCodes.isEmpty,
            readings: isLive ? session.readings.prefix(30).map { .init(name: $0.name, value: ($0.value * 100).rounded() / 100, unit: $0.unit) } : [])
    }

    /// The fault codes read in this session, the active ones first, and whether any control unit answered.
    private var sessionCodes: (codes: [AIMechanic.Code], read: Bool) {
        var codes: [AIMechanic.Code] = []
        for (kind, outcome) in session.dtcResults.sorted(by: { $0.key < $1.key }) {
            if case .answered(let list) = outcome {
                for c in list { codes.append(.init(code: c, title: DTCInfo.lookup(c).title, status: kind)) }
            }
        }
        // A read nobody answered is not "no codes".
        var read = !session.udsFaults.isEmpty || session.dtcResults.values.contains { if case .answered = $0 { return true } else { return false } }
        for m in session.vagModules where m.faultsRead {
            read = true
            for f in m.faults {
                codes.append(.init(code: f.code, title: DTCInfo.lookup(f.code).title,
                                   status: f.status.isActive ? "active" : "stored",
                                   module: lang == "tr" ? m.friendlyNameTR : m.friendlyName))
            }
        }
        for f in session.udsFaults.prefix(40) { codes.append(.init(code: f.code, title: DTCInfo.lookup(f.code).title,
                                                                    status: f.status.isActive ? "active" : "stored", module: f.ecu)) }
        return (codes.filter { $0.status == "active" } + codes.filter { $0.status != "active" }, read)
    }

    private var summary: String {
        let c = context
        return isLive
            ? String(format: String(localized: "AI_CONTEXT_SUMMARY"), c.dtcs.count, c.readings.count, driveCount)
            : String(format: String(localized: "AI_CONTEXT_STORED"), c.dtcs.count, driveCount)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let stored { Text(stored.title).font(.text(.headline)).foregroundStyle(Theme.ink) }
                        Toggle(isOn: $withContext) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("AI_SEND_CONTEXT").font(.text(.subheadline))
                                Text(summary)
                                    .font(.text(.footnote)).foregroundStyle(Theme.inkSecondary)
                            }
                        }
                        if messages.isEmpty {
                            Text("AI_PRESETS").font(.text(.footnote, .semibold)).foregroundStyle(Theme.inkSecondary)
                            ForEach(presetKeys, id: \.self) { key in
                                Button { send(String(localized: String.LocalizationValue(key))) } label: {
                                    Text(LocalizedStringKey(key)).font(.text(.subheadline)).multilineTextAlignment(.leading)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(SecondaryButton())
                            }
                        }
                        ForEach(messages) { m in
                            HStack {
                                if m.role == .user { Spacer(minLength: 40) }
                                Text(m.content)
                                    .font(.text(.subheadline))
                                    .foregroundStyle(m.role == .user ? Theme.onSignal : Theme.ink)
                                    .padding(10)
                                    .background(m.role == .user ? Theme.signalFill : Theme.raised)
                                    .clipShape(RoundedRectangle(cornerRadius: Theme.controlRadius))
                                    .textSelection(.enabled)
                                if m.role == .assistant { Spacer(minLength: 40) }
                            }
                            .id(m.id)
                        }
                        if busy { ProgressView().frame(maxWidth: .infinity) }
                        if let error {
                            Text(error).font(.text(.footnote)).foregroundStyle(Theme.alert)
                        }
                        Text("AI_DISCLAIMER").font(.text(.caption)).foregroundStyle(Theme.inkTertiary)
                    }
                    .padding(Theme.page)
                }
                .onChange(of: messages.count) { _, _ in
                    if let last = messages.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
            }
            HStack(spacing: 8) {
                TextField(String(localized: "AI_PLACEHOLDER"), text: $input, axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { send(input) }
                Button { send(input) } label: { Image(systemName: "paperplane.fill") }
                    .disabled(busy || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel(Text("AI_SEND"))
            }
            .padding(Theme.page)
            .background(Theme.surface)
        }
        .background(Theme.base)
        .navigationTitle("AI Mekanik")
        .toolbar {
            if !messages.isEmpty {
                Button("AI_NEW_CHAT") { messages = []; error = nil }
            }
        }
        .task(id: car?.id) {
            if let stored {
                storedCodes = session.store.lastFaults(vehicleID: stored.id).map {
                    AIMechanic.storedCode($0, title: DTCInfo.lookup($0.code).title)
                }
            }
            driveCount = await drives().count
        }
        .onAppear {
            if let q = initialQuestion, messages.isEmpty, input.isEmpty { input = q }
        }
    }

    /// Read off the main thread: a long drive is tens of thousands of samples. The running session counts too,
    /// without the last couple of seconds still in the store's buffer.
    @MainActor private func drives() async -> [AIMechanic.Drive] {
        guard let id = car?.id else { return [] }
        let store = session.store
        return await Task.detached(priority: .userInitiated) { store.recentDrives(vehicleID: id) }.value
    }

    private func send(_ text: String) {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !busy else { return }
        let before = messages
        messages.append(.init(role: .user, content: q))
        input = ""
        busy = true
        error = nil
        let asked = messages
        let base = withContext ? context : nil
        Task { @MainActor in
            var ctx = base
            if ctx != nil {
                let recorded = await drives()
                ctx?.drives = recorded
                driveCount = recorded.count
            }
            let req = AIMechanic.request(lang: lang, messages: asked, context: ctx)
            let r = await AIMechanic.ask(req)
            await MainActor.run {
                busy = false
                switch r {
                case .success(let text):
                    messages.append(.init(role: .assistant, content: text))
                case .failure(let f):
                    messages = before
                    input = q
                    switch f {
                    case .unreachable: error = String(localized: "AI_ERROR_OFFLINE")
                    case .http(_, let msg): error = msg ?? String(localized: "AI_ERROR_GENERIC")
                    case .badAnswer: error = String(localized: "AI_ERROR_GENERIC")
                    }
                }
            }
        }
    }
}

/// Severity chip + "Ask AI" + web search under a fault code.
struct DTCActions: View {
    let code: String
    @EnvironmentObject var session: VehicleSession
    @State private var asking = false

    var body: some View {
        let sev = DTCSeverity.of(code).level
        HStack(spacing: 10) {
            if sev != .unrated {
                Chip(text: String(localized: String.LocalizationValue(sev.labelKey)),
                     tone: sev == .critical ? Theme.alert : sev == .warning ? Theme.signal : Theme.inkSecondary)
            }
            Spacer(minLength: 4)
            Button { asking = true } label: { Label("AI_ASK", systemImage: "sparkles").font(.text(.footnote, .semibold)) }
                .foregroundStyle(Theme.signal)
            if let url = DTCSeverity.searchURL(code: code, make: session.vehicle?.manufacturer) {
                Link(destination: url) { Label("DTC_SEARCH_WEB", systemImage: "magnifyingglass").font(.text(.footnote)) }
                    .foregroundStyle(Theme.inkSecondary)
            }
        }
        .sheet(isPresented: $asking) {
            NavigationStack {
                AIMechanicView(initialQuestion: String(format: String(localized: "AI_ASK_CODE"), code.split(separator: "-").first.map(String.init) ?? code))
            }
            .environmentObject(session)
        }
    }
}
