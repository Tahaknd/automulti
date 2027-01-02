/// "Share sessions with AutoMulti anonymously": the one thing this app sends anywhere on its own, and only
/// after the person has been told.
///
/// On by default (owner's decision, 2026-12-29), with two limits. Someone who ever used the switch keeps
/// what they chose. And nothing is sent, or kept to be sent, until the notice has been drawn on the live
/// screen once (`ShareSettings.maySend`, turned on by `noticeWasShown`): a ticked box, at the top, for the
/// first five sessions, which switches it off with one tap. Profile turns it on and off at any time.
///
/// What is sent is in `ShareBuilder` and `docs/data-sharing.md` in the website repository: the session,
/// the car as it described itself, and the raw adapter traffic with the VIN's serial taken out on the
/// phone. It is tied to nothing but `install_id`, a random UUID made here, which is also the key for
/// deleting everything shared so far.
///
/// Sending is one gzip'd POST per session, when the session ends; a session that cannot go now waits in
/// `ShareQueue` and is tried again when the app opens or comes back to the front, and after the next
/// session. A session often ends because the phone was locked, so iOS is asked for the few seconds that
/// finishing the send takes (`BackgroundTime`); nothing runs in the background beyond that.
import UIKit

@MainActor
final class DataSharing: ObservableObject {
    static let shared = DataSharing()

    static let endpoint = URL(string: "https://api.automulti.com")!
    /// How many sessions show the notice, for someone who never touched the switch.
    static let maxNotices = 5

    @Published private(set) var enabled: Bool
    @Published private(set) var deleting = false

    let queue = ShareQueue()
    let pending = SharePending()
    let journal = ShareJournal.shared
    private let uploader: ShareUploader

    private init() {
        enabled = ShareSettings.enabled
        uploader = ShareUploader(queue: queue, endpoint: Self.endpoint)
    }

    // MARK: - Consent

    func setEnabled(_ on: Bool) {
        ShareSettings.enabled = on
        enabled = on
        if on {
            ShareSettings.enabledSince = Date().timeIntervalSince1970
            flush()
        } else {
            // Off means nothing waiting to go, not just nothing new.
            queue.purge()
            pending.purge()
            TrafficParts.shared.purge()
        }
    }

    /// Called once when a session goes live: whether this session should show the notice. It only decides;
    /// it does not count, because a session going live is not someone having been told. A session can start
    /// and end with the app in a pocket — that is what the background mode is for — and the notice is on the
    /// live screen, which nobody has to open.
    func noticeForNewSession() -> Bool {
        !ShareSettings.hasChosen && ShareSettings.noticesShown < Self.maxNotices
    }

    /// Called when the notice has actually been drawn. This is the moment sending becomes allowed, and the
    /// one that counts against the five: `maySend` turns on here and nowhere else, so nothing can be sent
    /// or queued from a session whose notice was never on screen. Sessions from before it are not picked up.
    func noticeWasShown() {
        if ShareSettings.noticesShown == 0 { ShareSettings.enabledSince = Date().timeIntervalSince1970 }
        ShareSettings.noticesShown += 1
    }

    // MARK: - Sending

    /// The session has ended. If sharing is on, build the payload away from the main thread, queue it and
    /// try to send everything that is waiting.
    func sessionEnded(_ capture: ShareCapture) {
        #if targetEnvironment(simulator)
        // The iOS Simulator has no Bluetooth, so a session there is the fake adapter. Never a car.
        return
        #else
        // Not kept either: tests hosted by the app share its queue, and its next launch would send it.
        guard LiveServer.isReachable, ShareSettings.maySend else { return }
        let client = Self.client()
        let installID = ShareSettings.installID
        let queue = self.queue
        let pending = self.pending
        let journal = self.journal
        let uploader = self.uploader
        // Asked for here, before anything else: when the app is being suspended, this call is still inside
        // the scene-phase change, and a moment later it would be too late to ask.
        let time = BackgroundTime("share.send")
        Task.detached(priority: .utility) {
            // The session ended normally: its checkpoint copy is replaced by the finished capture below.
            pending.removeCheckpoint(capture.sessionID)
            // To disk first (a moment), so that a suspension or a closed app during the build (seconds) does
            // not lose the session: what is left in `pending` is built at the next launch or return.
            let stored = capture.persistable(storedVIN: ShareBuilder.storedVIN(sessionID: capture.sessionID))
            do {
                try pending.save(stored)
            } catch {
                journal.record(capture.sessionID, .queued, "not saved before building: \(error.localizedDescription)")
            }
            Self.buildAndQueue(stored, installID: installID, client: client,
                               queue: queue, pending: pending, journal: journal)
            await uploader.flush()
            await time.end()
        }
        #endif
    }

    /// One capture into the queue. Its `pending` file goes once the payload is queued, or once it is clear
    /// it never will be (said so in the journal); a failed build is tried again, a few times.
    nonisolated static func buildAndQueue(
        _ capture: ShareCapture, installID: String, client: SharePayload.Client,
        queue: ShareQueue, pending: SharePending, journal: ShareJournal, parts: TrafficParts = .shared
    ) {
        let id = capture.sessionID
        do {
            guard var payload = try ShareBuilder.build(capture, installID: installID, client: client) else {
                pending.remove(id)
                journal.record(id, .skipped, "simulated, a test adapter, or no stored session")
                return
            }
            guard let fitted = try ShareEncoding.fit(payload) else {
                pending.remove(id)
                journal.record(id, .failed, "too large to send even after cutting")
                return
            }
            // Sharing may have been turned off while this was being built.
            guard ShareSettings.maySend else { pending.remove(id); return }
            // v4: every line of the contact, from its spool file, cut into parts that follow the session.
            var ready = fitted.payload
            let spool = capture.trafficFile ?? id
            if TrafficSpool.exists(spool) {
                let vin = payload.vehicle.vin
                let n = (try? parts.store(id, spool: spool, vin: vin, scrub: ShareBuilder.partScrub(capture, vin: vin))) ?? 0
                ready.trafficParts = n > 0 ? n : nil
            }
            payload = ready
            try queue.enqueue(payload)
            pending.remove(id)
            journal.record(id, .queued)
        } catch {
            let tries = pending.recordFailure(id)
            if tries >= SharePending.maxTries {
                pending.remove(id)
                journal.record(id, .failed, "could not be built (\(tries)×): \(error.localizedDescription)")
            } else {
                journal.record(id, .queued, "build failed, tried again later: \(error.localizedDescription)")
            }
        }
    }

    /// A copy of an open session, written at its checkpoint (`SharePending.saveCheckpoint`). Nothing when
    /// sharing is off. Shared only if the session never ends normally.
    func checkpoint(_ capture: ShareCapture) {
        #if targetEnvironment(simulator)
        return
        #else
        guard LiveServer.isReachable, ShareSettings.maySend else { return }
        let pending = self.pending
        let journal = self.journal
        let time = BackgroundTime("share.checkpoint")
        Task.detached(priority: .utility) {
            let stored = capture.persistable(storedVIN: ShareBuilder.storedVIN(sessionID: capture.sessionID))
            do {
                try pending.saveCheckpoint(stored)
            } catch {
                journal.record(capture.sessionID, .queued, "checkpoint copy not saved: \(error.localizedDescription)")
            }
            await time.end()
        }
        #endif
    }

    /// Builds what an earlier run left unbuilt, then tries whatever is queued. At launch, when the app comes
    /// back to the front, and after each session. `openSession`: the stored session still running, if any;
    /// its checkpoint copy is left alone and it is not taken for an unshared one.
    func flush(openSession: String? = nil) {
        // Spool files of sessions never sent (sharing off, or the send gave up) are not kept for ever.
        TrafficSpool.purge(olderThan: TrafficParts.maxAge, keep: openSession)
        guard LiveServer.isReachable, ShareSettings.maySend else { return }
        let uploader = self.uploader
        let queue = self.queue
        let pending = self.pending
        let journal = self.journal
        let installID = ShareSettings.installID
        let client = Self.client()
        Task.detached(priority: .utility) {
            // Sessions iOS ended before they could finish: their checkpoint copy, traffic and all.
            // A copy written just after its session ended normally (it raced the end) is stale: dropped.
            for id in pending.adoptCheckpoints(except: openSession, skip: { journal.latest($0) != nil }) {
                journal.record(id, .queued, "the app was closed before the session ended; sent from its checkpoint")
            }
            Self.buildPending(installID: installID, client: client, queue: queue, pending: pending, journal: journal)
            // And any closed session with no copy at all and no share on record: from the database.
            Self.recoverUnshared(openSession: openSession, installID: installID, client: client,
                                 queue: queue, pending: pending, journal: journal)
            await uploader.flush()
        }
    }

    /// Closed sessions on this phone that started while sharing was on, within the last 7 days, and that
    /// were never queued, sent or skipped (no journal entry): built from the database, like "send again".
    /// The safety net for a session ended in a way that took no copy (an app killed before its first
    /// checkpoint, or a version older than the checkpoint copies).
    nonisolated static func recoverUnshared(openSession: String?, installID: String, client: SharePayload.Client,
                                            queue: ShareQueue, pending: SharePending, journal: ShareJournal,
                                            now: Double = Date().timeIntervalSince1970,
                                            database: Database = .shared) {
        guard ShareSettings.maySend else { return }
        let since = max(ShareSettings.enabledSinceOrNow, now - ShareRetry.maxAge)
        guard let rows = try? database.query(
            "SELECT id, started_at FROM diagnostic_sessions WHERE ended_at IS NOT NULL AND started_at >= ? "
                + "AND COALESCE(data_source, '') <> 'simulator' ORDER BY started_at",
            [.real(since)]) else { return }
        let queued = Set(queue.pending().map { $0.lowercased() })
        for row in rows {
            guard let id = row["id"]?.stringValue, let started = row["started_at"]?.doubleValue else { continue }
            if let openSession, openSession.caseInsensitiveCompare(id) == .orderedSame { continue }
            if journal.latest(id) != nil || pending.holds(id) || queued.contains(id.lowercased()) { continue }
            journal.record(id, .queued, "found unshared at launch; sent from the database (no traffic)")
            buildAndQueue(ShareCapture.fromStore(sessionID: id, startedAt: Date(timeIntervalSince1970: started)),
                          installID: installID, client: client, queue: queue, pending: pending, journal: journal)
        }
    }

    nonisolated static func buildPending(installID: String, client: SharePayload.Client,
                                         queue: ShareQueue, pending: SharePending, journal: ShareJournal,
                                         now: Double = Date().timeIntervalSince1970) {
        for (id, savedAt) in pending.pending() {
            guard ShareSettings.maySend else { return }
            if now - savedAt >= SharePending.maxAge {
                pending.remove(id)
                journal.record(id, .failed, "waited more than 7 days to be built")
                continue
            }
            guard let capture = pending.load(id) else {
                pending.remove(id)
                journal.record(id, .failed, "its saved copy could not be read")
                continue
            }
            buildAndQueue(capture, installID: installID, client: client, queue: queue, pending: pending, journal: journal)
        }
    }

    /// Sends one stored session again, from its report: for a session that ended before it could be
    /// shared (or was not, for any reason). What is in the database goes; the traffic and module results,
    /// which lived only in memory, cannot. A session the server already has is answered as a duplicate.
    func shareAgain(sessionID: String, startedAt: Date) {
        guard enabled, LiveServer.isReachable else { return }
        // Pressing "send" is a yes of its own, even before the first notice.
        if !ShareSettings.maySend { setEnabled(true) }
        let capture = ShareCapture.fromStore(sessionID: sessionID, startedAt: startedAt)
        let installID = ShareSettings.installID
        let client = Self.client()
        let queue = self.queue
        let pending = self.pending
        let journal = self.journal
        let uploader = self.uploader
        Task.detached(priority: .userInitiated) {
            Self.buildAndQueue(capture, installID: installID, client: client,
                               queue: queue, pending: pending, journal: journal)
            await uploader.flush()
        }
    }

    // MARK: - Deleting

    enum DeleteError: LocalizedError {
        case server(Int)
        case network(String)

        var errorDescription: String? {
            switch self {
            case .server(let s): return String(format: String(localized: "SHARE_DELETE_FAILED_STATUS"), s)
            case .network(let m): return String(format: String(localized: "SHARE_DELETE_FAILED"), m)
            }
        }
    }

    /// Asks the server to delete every session sent under this install, then starts a new install id.
    ///
    /// The id is replaced only after the server confirms. Replacing it first would leave the old sessions
    /// on the server under an id nobody holds any more — undeletable, which is the opposite of the point.
    func deleteSharedData() async throws {
        deleting = true
        defer { deleting = false }
        // Nothing queued may go out under the old id after its data was deleted.
        queue.purge()
        pending.purge()
        TrafficParts.shared.purge()
        // What was on this phone before the deletion is never picked up again as "unshared".
        ShareSettings.enabledSince = Date().timeIntervalSince1970
        guard LiveServer.isReachable, ShareSettings.hasInstallID else { return }
        let id = ShareSettings.installID
        var request = URLRequest(url: Self.endpoint.appendingPathComponent("v1/installs/\(id)"))
        request.httpMethod = "DELETE"
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 30
        do {
            let (_, response) = try await ShareUploader.session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            // 404: the server has nothing under this id, which is the state that was asked for.
            guard (200..<300).contains(status) || status == 404 else { throw DeleteError.server(status) }
        } catch let e as DeleteError {
            throw e
        } catch {
            throw DeleteError.network(error.localizedDescription)
        }
        ShareSettings.resetInstallID()
        journal.clear()
    }

    // MARK: - Who is asking

    nonisolated static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    nonisolated static var userAgent: String { "AutoMulti-ios/\(appVersion)" }

    nonisolated static func client() -> SharePayload.Client {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        let os = v.patchVersion > 0
            ? "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
            : "\(v.majorVersion).\(v.minorVersion)"
        return SharePayload.Client(
            appVersion: appVersion, osVersion: os, locale: Locale.current.identifier(.bcp47))
    }
}

// MARK: - Stored settings

/// UserDefaults rather than the database's `app_settings`: "Delete all data" in Profile empties that
/// table, and deleting the readings on this phone is not the same decision as withdrawing consent or
/// forgetting the id the shared data was sent under. Read from any thread; UserDefaults is safe for that.
enum ShareSettings {
    private static let enabledKey = "share.enabled"
    private static let installKey = "share.installID"
    /// Not the old "share.offersShown": that counted the question asked while sharing was off by default.
    private static let noticesKey = "share.noticesShown"
    private static let ownerKeyKey = "share.ownerKey"

    /// What the switch shows: the person's own choice, or on if they never made one.
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    /// Whether the person ever set the switch themselves, either way.
    static var hasChosen: Bool { UserDefaults.standard.object(forKey: enabledKey) != nil }

    /// Whether anything may be sent, or kept to be sent: on, and either chosen or already announced.
    static var maySend: Bool { enabled && (hasChosen || noticesShown > 0) }

    private static let enabledSinceKey = "share.enabledSince"

    /// When sharing was last turned on. Sessions that started before it are never picked up as unshared.
    static var enabledSince: Double? {
        get { UserDefaults.standard.object(forKey: enabledSinceKey) as? Double }
        set { UserDefaults.standard.set(newValue, forKey: enabledSinceKey) }
    }

    /// `enabledSince`, set to now the first time it is asked on an install that turned sharing on before it
    /// was kept: that install's older sessions are left as they are.
    static var enabledSinceOrNow: Double {
        if let t = enabledSince { return t }
        let now = Date().timeIntervalSince1970
        enabledSince = now
        return now
    }

    static var noticesShown: Int {
        get { UserDefaults.standard.integer(forKey: noticesKey) }
        set { UserDefaults.standard.set(newValue, forKey: noticesKey) }
    }

    /// The product owner's own key (entered in a hidden Profile field, never in the repo). Uploads made with it keep
    /// the owner's own text (fault snapshots) unmasked; the API accepts that only if the key matches its secret.
    static var ownerKey: String? {
        get {
            let k = UserDefaults.standard.string(forKey: ownerKeyKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (k?.isEmpty ?? true) ? nil : k
        }
        set {
            let k = newValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let k, !k.isEmpty { UserDefaults.standard.set(k, forKey: ownerKeyKey) }
            else { UserDefaults.standard.removeObject(forKey: ownerKeyKey) }
        }
    }

    /// Made the first time it is needed, so an install that never shares never has one.
    static var installID: String {
        if let id = UserDefaults.standard.string(forKey: installKey), UUID(uuidString: id) != nil {
            return id
        }
        let id = UUID().uuidString.lowercased()
        UserDefaults.standard.set(id, forKey: installKey)
        return id
    }

    /// Whether anything can have been shared from this install. An id is only made when a session is
    /// about to be sent, so without one there is nothing on the server to delete.
    static var hasInstallID: Bool {
        UserDefaults.standard.string(forKey: installKey) != nil
    }

    static func resetInstallID() {
        UserDefaults.standard.removeObject(forKey: installKey)
    }
}

/// Sends what is queued, one session at a time. An actor so that a launch flush and an end-of-session
/// flush cannot send the same file twice at once.
actor ShareUploader {
    /// Ephemeral: no cookies, no cache, nothing about these requests kept on the phone.
    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.urlCache = nil
        c.timeoutIntervalForRequest = 60
        return URLSession(configuration: c)
    }()

    private let queue: ShareQueue
    private let journal: ShareJournal
    private let send: Send
    private let parts: TrafficParts
    private let sendPart: SendPart
    private var running: Task<Void, Never>?
    private var again = false

    /// The status code, or nil if nothing came back; and Retry-After in seconds if the server sent one.
    typealias Send = @Sendable (Data) async -> (Int?, Double?)
    /// One traffic part: session id, part number, part count, the VIN for masking, the gzip body.
    typealias SendPart = @Sendable (String, Int, Int, String?, Data) async -> Int?

    init(queue: ShareQueue, endpoint: URL, journal: ShareJournal = .shared) {
        self.init(queue: queue, journal: journal, send: { await Self.post($0, to: endpoint) },
                  parts: .shared, sendPart: { await Self.put(session: $0, part: $1, of: $2, vin: $3, body: $4, to: endpoint) })
    }

    init(queue: ShareQueue, journal: ShareJournal = .shared, send: @escaping Send,
         parts: TrafficParts = TrafficParts(directory: FileManager.default.temporaryDirectory
             .appendingPathComponent("unused-parts-\(UUID().uuidString)")),
         sendPart: @escaping SendPart = { _, _, _, _, _ in nil }) {
        self.queue = queue
        self.journal = journal
        self.send = send
        self.parts = parts
        self.sendPart = sendPart
    }

    /// Returns when the queue has been gone through. A call that arrives while a pass is running is not
    /// dropped: it asks for one more pass and waits for it. Otherwise a session queued mid-pass, or a
    /// return to the front while a send cut off by suspension is still failing, would wait for next time.
    func flush() async {
        if let running {
            again = true
            await running.value
            return
        }
        let pass = Task {
            repeat {
                again = false
                await sendQueued()
                await sendParts()
            } while again
            running = nil
        }
        running = pass
        await pass.value
    }

    private func sendQueued() async {
        for id in queue.pending() {
            guard ShareSettings.maySend else { return }
            guard let (stored, storedMeta) = queue.load(id) else { queue.remove(id); continue }
            let now = Date().timeIntervalSince1970
            if storedMeta.nextAttemptAt > now { continue }

            var payload = stored
            // Always the current id: a queue that outlived a deletion was purged, so this is the same id
            // in every normal case, and never an id the person has already asked to forget.
            payload.installID = ShareSettings.installID
            var meta = storedMeta
            var offline = false
            // A 413 is answered by cutting and sending again straight away, a few times at most.
            attempt: for _ in 0..<6 {
                guard let fitted = try? ShareEncoding.fit(payload) else {
                    queue.remove(id)
                    parts.remove(id)
                    journal.record(id, .failed, "too large to send")
                    break
                }
                let (status, retryAfter) = await send(fitted.body)
                switch ShareRetry.decide(
                    status: status, retryAfter: retryAfter, meta: meta, now: Date().timeIntervalSince1970) {
                case .done:
                    queue.remove(id)
                    journal.record(id, .sent)
                case .drop:
                    queue.remove(id)
                    parts.remove(id)
                    journal.record(id, .failed, status == 400 ? "refused by the server (HTTP 400)"
                                                              : "not sent within 7 days")
                case .retry(let at):
                    meta.attempts += 1
                    meta.nextAttemptAt = at
                    queue.update(meta, for: id)
                    offline = status == nil
                case .shrink:
                    guard let smaller = ShareEncoding.shrink(fitted.payload, by: 0.5) else {
                        queue.remove(id)
                        parts.remove(id)
                        journal.record(id, .failed, "too large for the server even after cutting")
                        break attempt
                    }
                    payload = smaller
                    try? queue.replace(smaller)
                    continue attempt
                }
                break attempt
            }
            // No answer at all: the rest would fail the same way. The next launch or session tries again.
            if offline { return }
        }
    }

    /// The full traffic of sessions the server already has, part by part. A part the server holds (201, or 200 for
    /// one it had) is removed; 404 means the session is not there yet, and the rest waits for the next pass.
    private func sendParts(now: Double = Date().timeIntervalSince1970) async {
        let unsent = Set(queue.pending())
        for id in parts.sessions() {
            guard ShareSettings.maySend else { return }
            if unsent.contains(id) { continue }  // the session itself goes first
            guard let meta = parts.meta(id) else { parts.remove(id); continue }
            if now - meta.createdAt > TrafficParts.maxAge {
                parts.remove(id)
                journal.record(id, .failed, "full traffic not sent within 7 days")
                continue
            }
            var stopped = false
            for n in parts.waiting(id) {
                guard let body = parts.part(id, n) else { parts.done(id, n); continue }
                let status = await sendPart(id, n, meta.of, meta.vin, body)
                switch status {
                case 200, 201:
                    parts.done(id, n)
                case 400, 403, 413:
                    parts.done(id, n)
                    journal.record(id, .failed, "traffic part \(n + 1) of \(meta.of) refused (HTTP \(status!))")
                case nil:
                    return  // no answer: offline, the rest would fail the same way
                default:
                    stopped = true  // 404 (session not there yet), 429, 5xx: next pass
                }
                if stopped { break }
            }
            if !stopped, parts.waiting(id).isEmpty {
                parts.remove(id)
                if let spool = meta.spool { TrafficSpool.remove(spool) }
                journal.record(id, .sent, "with its full traffic (\(meta.of) part\(meta.of == 1 ? "" : "s"))")
            }
        }
    }

    private static func put(session id: String, part: Int, of: Int, vin: String?, body: Data,
                            to endpoint: URL) async -> Int? {
        guard LiveServer.isReachable else { return nil }
        var request = URLRequest(url: endpoint.appendingPathComponent("v1/sessions/\(id)/traffic/\(part)"))
        request.httpMethod = "PUT"
        request.setValue("application/x-ndjson", forHTTPHeaderField: "Content-Type")
        request.setValue(DataSharing.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(ShareSettings.installID, forHTTPHeaderField: "X-Install-Id")
        request.setValue(String(of), forHTTPHeaderField: "X-Parts")
        if let vin { request.setValue(vin, forHTTPHeaderField: "X-Vin") }
        if let key = ShareSettings.ownerKey { request.setValue(key, forHTTPHeaderField: "X-Owner-Key") }
        do {
            let (_, response) = try await session.upload(for: request, from: body)
            return (response as? HTTPURLResponse)?.statusCode
        } catch {
            return nil
        }
    }

    private static func post(_ body: Data, to endpoint: URL) async -> (Int?, Double?) {
        guard LiveServer.isReachable else { return (nil, nil) }
        var request = URLRequest(url: endpoint.appendingPathComponent("v1/sessions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("gzip", forHTTPHeaderField: "Content-Encoding")
        request.setValue(DataSharing.userAgent, forHTTPHeaderField: "User-Agent")
        if let key = ShareSettings.ownerKey { request.setValue(key, forHTTPHeaderField: "X-Owner-Key") }
        do {
            let (_, response) = try await session.upload(for: request, from: body)
            guard let http = response as? HTTPURLResponse else { return (nil, nil) }
            let retryAfter = (http.value(forHTTPHeaderField: "Retry-After")).flatMap(Double.init)
            return (http.statusCode, retryAfter)
        } catch {
            return (nil, nil)
        }
    }
}

/// The short while iOS grants an app that is leaving the screen to finish what it started. Given back as
/// soon as the work is done, or when iOS says time is up; an unfinished send stays in the queue.
@MainActor
final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(_ name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
