import Foundation

/// Reads what an ELM327 printed in answer to one request: the block of text up to the `>` prompt.
///
/// The one parser of adapter answers (an older one, removed, failed the whole block on any error word and
/// hid `BUS INIT: ERROR` behind its own line filter). It follows the rules the data package's vectors (`vectors/elm_responses.json`) pin down:
///
/// - NUL bytes are removed first, lines are split on CR and LF, an echo of the request is dropped.
/// - Every line is classified with `elm327/errors.json`, first match wins. A status line (`SEARCHING...`,
///   `BUS INIT: OK`) is not an error; a line marked `<DATA ERROR` loses only itself; `BUFFER FULL` loses
///   the whole answer; anything else is kept beside the frames that did arrive.
/// - With headers on, CAN frames are reassembled per sender (ISO 15765-2). One sender's broken or
///   incomplete sequence costs that sender's answer only.
/// - With headers off, the adapter has reassembled already: a length line and `0:` / `1:` segments, or
///   one line per answer.
/// - On K-line and J1850 a line is three header bytes, the data and a checksum; there is no ISO-TP.
/// - `7F xx 78` (response pending) from a sender is dropped when that sender's final answer follows; when
///   nothing follows, the last one is delivered so the caller can see that the ECU was still working.
enum ElmReply {
    /// The adapter state the parser is told.
    struct Settings: Equatable {
        /// `ATH1`: every line starts with the sender.
        var headers = true
        /// ISO 15765 CAN, as opposed to K-line / J1850.
        var can = true
        /// 11 or 29 on CAN.
        var idBits = 11
        /// ISO 15765-2 extended addressing (BMW D-CAN): each frame starts with this address byte, dropped.
        var extRx: UInt8?
        /// The request was legislated OBD on CAN (a functional request): ISO 15765-4 §11 asks for DLC 8 on
        /// every diagnostic frame there. A shorter frame is noted (`Parsed.shortDLC`) and read all the same.
        var dlc8 = false

        var headerLen: Int { idBits == 29 ? 8 : 3 }
    }

    struct Parsed: Equatable {
        /// The answers, in the order in which each one's first line appeared. `source` is the sender as
        /// printed (`7E8`, `18DAF110`), the third header byte on K-line/J1850 (`10`), or empty with
        /// headers off.
        var messages: [EcuResponse] = []
        /// The adapter string that was recognised: the first real error, or — when the block carries
        /// nothing else at all — the status line that made up the block. Nil for a clean answer.
        var error: ElmErrorDef?
        /// Something was discarded (junk, a cut line, a broken or unfinished sequence) while the rest was
        /// delivered. With no messages and no error it is the caller's cue that an answer was lost.
        var partial = false
        /// `dlc8` only. Senders that answered with a frame shorter than 8 bytes. A note, never a reason to
        /// drop anything: real cars mix the two in one reply — an Audi A3 8Y's engine pads only the last
        /// frame of a long answer while its gearbox never pads — and an earlier rule that dropped the short
        /// sender "because another ECU pads" threw away every answer of that gearbox.
        var shortSenders: [String] = []
        /// `dlc8` only. Short frames were seen: not conformant, read anyway, and this says so.
        var shortDLC = false
    }

    // MARK: - Lines

    /// `raw` without NUL bytes and the prompt, split into non-empty trimmed lines.
    static func lines(_ raw: String) -> [String] {
        raw.unicodeScalars.filter { $0 != "\u{0}" && $0 != "\u{FFFD}" && $0 != ">" }
            .reduce(into: "") { $0.unicodeScalars.append($1) }
            .split(whereSeparator: { $0 == "\r" || $0 == "\n" || $0 == "\r\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Upper case, every space removed: the form the error table is matched against.
    static func normalized(_ line: String) -> String {
        line.uppercased().filter { $0 != " " && $0 != "\t" }
    }

    /// Whether a block printed in answer to a request to the vehicle is no answer to such a request at
    /// all: nothing but the prompt, an `OK`, or `STOPPED`. A request is answered with frames, `NO DATA`
    /// or an error; an `OK` is the answer to an adapter command, and `STOPPED` means a command arrived
    /// while the adapter was still busy with the one before. Either way the answers are one behind.
    static func isOutOfStep(_ raw: String) -> Bool {
        let all = lines(raw).map(normalized)
        if all.isEmpty { return true }
        return all.contains { $0 == "OK" || $0.contains("STOPPED") }
    }

    /// The first entry of the table that matches a normalized line.
    static func classify(_ line: String, errors: [ElmErrorDef]) -> ElmErrorDef? {
        errors.first { entry in
            switch entry.match {
            case "exact": return line == entry.pattern
            case "prefix": return line.hasPrefix(entry.pattern)
            case "suffix": return line.hasSuffix(entry.pattern)
            case "contains": return line.contains(entry.pattern)
            default: return false
            }
        }
    }

    /// The table the app falls back on when the package cannot be read: enough to tell "no answer" from
    /// an adapter failure, in the package's order.
    static let fallbackErrors: [ElmErrorDef] = [
        .init(key: "unable_to_connect", match: "contains", pattern: "UNABLETOCONNECT", action: "check_ignition"),
        .init(key: "bus_init_ok", match: "exact", pattern: "BUSINIT:OK", action: "ignore"),
        .init(key: "bus_init_ok_slow", match: "exact", pattern: "BUSINIT:...OK", action: "ignore"),
        .init(key: "bus_init_error", match: "prefix", pattern: "BUSINIT", action: "retry"),
        .init(key: "buffer_full", match: "contains", pattern: "BUFFERFULL", action: "retry_slower"),
        .init(key: "data_error_line", match: "contains", pattern: "<DATAERROR", action: "retry"),
        .init(key: "rx_error", match: "contains", pattern: "<RXERROR", action: "retry"),
        .init(key: "no_data", match: "contains", pattern: "NODATA", action: "no_data"),
        .init(key: "can_error", match: "contains", pattern: "CANERROR", action: "next_protocol"),
        .init(key: "bus_busy", match: "contains", pattern: "BUSBUSY", action: "retry"),
        .init(key: "bus_error", match: "contains", pattern: "BUSERROR", action: "retry"),
        .init(key: "fb_error", match: "contains", pattern: "FBERROR", action: "retry"),
        .init(key: "data_error", match: "contains", pattern: "DATAERROR", action: "retry"),
        .init(key: "stopped", match: "contains", pattern: "STOPPED", action: "retry"),
        .init(key: "err94", match: "exact", pattern: "ERR94", action: "reinit"),
        .init(key: "lv_reset", match: "contains", pattern: "LVRESET", action: "reinit"),
        .init(key: "lp_alert", match: "contains", pattern: "LPALERT", action: "reinit"),
        .init(key: "act_alert", match: "contains", pattern: "ACTALERT", action: "ignore"),
        .init(key: "searching", match: "prefix", pattern: "SEARCHING", action: "ignore"),
        .init(key: "err_internal", match: "prefix", pattern: "ERR", action: "reinit"),
        .init(key: "unknown_command", match: "exact", pattern: "?", action: "unsupported_command"),
        .init(key: "ok", match: "exact", pattern: "OK", action: "ignore"),
        .init(key: "banner", match: "prefix", pattern: "ELM327", action: "ignore"),
    ]

    /// Line-level errors: the marked line is discarded, the rest of the block stands.
    private static let lineErrors: Set<String> = ["data_error_line", "rx_error"]
    /// Data was lost somewhere in the block: nothing in it can be trusted.
    private static let blockDiscarding: Set<String> = ["buffer_full"]

    // MARK: - Parsing

    private struct Message {
        let source: String
        let payload: [UInt8]
        /// Index of the line the message began on.
        let order: Int
    }

    private struct Reception {
        var expected: Int
        var data: [UInt8]
        var nextSN: Int
        let order: Int
    }

    /// Parses one block. `request` is the hex text that was sent, for recognising its echo; `errors` is the
    /// package's table in file order.
    static func parse(_ raw: String, request: String? = nil, settings: Settings = Settings(),
                      errors: [ElmErrorDef] = fallbackErrors) -> Parsed {
        var parsed = Parsed()
        var all = lines(raw)
        // Echo still on: a first line equal to the request is the request, not an answer.
        if let request, let first = all.first, !request.isEmpty, normalized(first) == normalized(request) {
            all.removeFirst()
        }

        var messages: [Message] = []
        var firstError: ElmErrorDef?
        var firstStatus: ElmErrorDef?
        var discardAll = false
        // Headers on, CAN: one reception per sender.
        var receptions: [String: Reception] = [:]
        // Headers off, CAN: the adapter's own segmented output, one message at a time.
        var segmented: Reception?
        var lastSingle: String?
        // Legislated OBD: who sent a frame of fewer than 8 bytes, and who was seen to pad (an 8-byte
        // frame that carries less than it could — a full frame alone proves nothing).
        var short = Set<String>()

        func junk() { parsed.partial = true }

        for (index, original) in all.enumerated() {
            var line = normalized(original)
            var entry = classify(line, errors: errors)
            // "SEARCHING...7E8 06 41 00": the result may follow on the same line. Take the prefix off and
            // look at the rest again.
            if let found = entry, found.key == "searching" {
                firstStatus = firstStatus ?? found
                line = String(line.dropFirst(found.pattern.count).drop(while: { $0 == "." }))
                if line.isEmpty { continue }
                entry = classify(line, errors: errors)
            }
            if let entry {
                if entry.isStatus {
                    firstStatus = firstStatus ?? entry
                } else {
                    firstError = firstError ?? entry
                    if lineErrors.contains(entry.key) { parsed.partial = true }
                    if blockDiscarding.contains(entry.key) { discardAll = true }
                }
                lastSingle = nil
                continue
            }

            if settings.can && settings.headers {
                let idLen = settings.headerLen
                guard line.count >= idLen + 2, (line.count - idLen) % 2 == 0, Bytes.isHex(line),
                      var frame = Bytes.fromHex(String(line.dropFirst(idLen))), !frame.isEmpty
                else { junk(); lastSingle = nil; continue }
                let source = String(line.prefix(idLen))
                let dlc = frame.count
                if dlc < 8 { short.insert(source) }
                var addressed = false
                if let ext = settings.extRx {
                    // Extended addressing: a frame that does not start with the tester's address is not
                    // for us (ISO 15765-2 §10.3.3), whatever its bytes would read as without it.
                    guard frame.count > 1, frame[0] == ext else { lastSingle = nil; continue }
                    frame.removeFirst()
                    addressed = true
                }
                switch frame[0] >> 4 {
                case 0x0:
                    let length = Int(frame[0] & 0x0F)
                    // SF_DL 0 is not a classic single frame, and one that promises more bytes than the
                    // line holds is cut: never deliver a short payload.
                    guard length >= 1, length <= frame.count - 1 else { junk(); lastSingle = nil; continue }
                    // The same line twice in a row from one sender is one answer delivered twice.
                    if lastSingle == line { continue }
                    lastSingle = line
                    // A new frame replaces a reception in progress for this sender.
                    if receptions.removeValue(forKey: source) != nil { junk() }
                    messages.append(Message(source: source, payload: Array(frame[1...length]), order: index))
                    continue
                case 0x1:
                    lastSingle = nil
                    guard frame.count >= 2 else { junk(); continue }
                    let length = (Int(frame[0] & 0x0F) << 8) | Int(frame[1])
                    // FF_DL below 8 belongs in a single frame (below 7 with extended addressing, where the
                    // address byte takes one of a single frame's seven); 0 announces a 32-bit length this
                    // app does not read.
                    guard length >= (addressed ? 7 : 8) else { junk(); continue }
                    if receptions[source] != nil { junk() }
                    receptions[source] = Reception(expected: length, data: Array(frame.dropFirst(2)), nextSN: 1, order: index)
                case 0x2:
                    lastSingle = nil
                    // A consecutive frame nobody announced, or one out of order, ends that sender's answer.
                    guard var reception = receptions[source] else { junk(); continue }
                    guard Int(frame[0] & 0x0F) == reception.nextSN else {
                        receptions.removeValue(forKey: source)
                        junk()
                        continue
                    }
                    reception.nextSN = (reception.nextSN + 1) % 16
                    reception.data.append(contentsOf: frame.dropFirst())
                    if reception.data.count >= reception.expected {
                        messages.append(Message(source: source, payload: Array(reception.data.prefix(reception.expected)), order: reception.order))
                        receptions.removeValue(forKey: source)
                    } else {
                        receptions[source] = reception
                    }
                case 0x3:
                    lastSingle = nil   // a flow-control frame is traffic, not an answer and not junk
                default:
                    // PCI types 4–F are reserved: ignored without a word, like any unknown PDU
                    // (ISO 15765-2 Table 23). Nothing was lost, so the block is not marked partial.
                    lastSingle = nil
                }
                continue
            }

            if settings.can {
                // Headers off. "014" = a length line; "0:490201…" = a segment; anything else one answer.
                if line.count == 3, Bytes.isHex(line), let length = Int(line, radix: 16) {
                    if segmented != nil { junk() }
                    segmented = Reception(expected: length, data: [], nextSN: 0, order: index)
                    continue
                }
                if line.count >= 2, line[line.index(after: line.startIndex)] == ":",
                   let sn = Int(String(line.prefix(1)), radix: 16) {
                    let body = String(line.dropFirst(2))
                    guard var reception = segmented, sn == reception.nextSN, body.count % 2 == 0,
                          let bytes = body.isEmpty ? [] : Bytes.fromHex(body)
                    else {
                        // With headers off interleaved answers cannot be told apart: give this one up.
                        segmented = nil
                        junk()
                        continue
                    }
                    reception.nextSN = (reception.nextSN + 1) % 16
                    reception.data.append(contentsOf: bytes)
                    if reception.data.count >= reception.expected, reception.expected > 0 {
                        messages.append(Message(source: "", payload: Array(reception.data.prefix(reception.expected)), order: reception.order))
                        segmented = nil
                    } else {
                        segmented = reception
                    }
                    continue
                }
                guard line.count % 2 == 0, Bytes.isHex(line), let bytes = Bytes.fromHex(line), !bytes.isEmpty else { junk(); continue }
                messages.append(Message(source: "", payload: bytes, order: index))
                continue
            }

            // K-line / J1850. No ISO-TP: one message per line.
            guard line.count % 2 == 0, Bytes.isHex(line), let bytes = Bytes.fromHex(line), !bytes.isEmpty else { junk(); continue }
            if settings.headers {
                // priority/format, target, source, data…, checksum. The adapter verified the checksum and
                // marks a bad line with <DATA ERROR, so it is removed here and not checked again.
                guard bytes.count >= 5 else { junk(); continue }
                messages.append(Message(source: Bytes.hx(Int(bytes[2])), payload: Array(bytes[3..<(bytes.count - 1)]), order: index))
            } else {
                messages.append(Message(source: "", payload: bytes, order: index))
            }
        }

        if settings.dlc8, settings.can, settings.headers {
            parsed.shortSenders = Set(messages.map(\.source)).filter { short.contains($0) }.sorted()
            parsed.shortDLC = !parsed.shortSenders.isEmpty
        }

        // What never finished is not delivered.
        if !receptions.isEmpty || segmented != nil { parsed.partial = true }

        if discardAll {
            parsed.messages = []
        } else {
            parsed.messages = dropPending(messages.sorted { $0.order < $1.order })
                .map { EcuResponse(source: $0.source, payload: $0.payload) }
        }
        parsed.error = firstError ?? (parsed.messages.isEmpty && !parsed.partial ? firstStatus : nil)
        return parsed
    }

    /// How many response-pending frames a block (possibly unfinished, no prompt yet) shows. Counted on
    /// the lines themselves, before anything is dropped.
    ///
    /// `service` is the request's service byte: only `7F <service> 78` counts. A pending frame for some
    /// other request (a late one, or another tester's) says nothing about this one.
    static func pendingCount(_ raw: String, settings: Settings = Settings(), service: UInt8? = nil) -> Int {
        let wanted = service.map { "7F" + Bytes.hx(Int($0)) } ?? "7F"
        return lines(raw).map(normalized).filter { line in
            var body = Substring(line)
            if settings.can {
                if settings.headers { body = body.dropFirst(settings.headerLen) }
                if settings.extRx != nil { body = body.dropFirst(2) }
                // Only a single frame can be a pending answer; a consecutive frame that happens to carry
                // 7F .. 78 in its data is not one.
                guard body.first == "0" else { return false }
                body = body.dropFirst(2)
            } else if settings.headers {
                body = body.dropFirst(6)
            }
            return body.hasPrefix(wanted) && body.dropFirst(4).hasPrefix("78")
        }.count
    }

    /// `7F <sid> 78`.
    static func isPending(_ payload: [UInt8]) -> Bool {
        payload.count >= 3 && payload[0] == 0x7F && payload[2] == 0x78
    }

    /// Per sender: response-pending frames are dropped when anything else from that sender follows them;
    /// when a sender sent nothing but pending frames, only its last one stays.
    private static func dropPending(_ messages: [Message]) -> [Message] {
        // Back to front, remembering who spoke later: one pass, however many lines the adapter printed.
        var out: [Message] = []
        var spokeLater = Set<String>()
        for message in messages.reversed() {
            if !isPending(message.payload) || !spokeLater.contains(message.source) { out.append(message) }
            spokeLater.insert(message.source)
        }
        return out.reversed()
    }

    // MARK: - Does this answer that?

    /// How many bytes after the service byte a positive response repeats from its request: the PID, the
    /// data identifier, the sub-function. Services not listed repeat nothing this app relies on.
    private static let echoed: [UInt8: Int] = [
        0x01: 1, 0x02: 1, 0x06: 1, 0x08: 1, 0x09: 1,
        0x10: 1, 0x11: 1, 0x19: 1, 0x1A: 1, 0x21: 1, 0x22: 2, 0x27: 1,
        0x2E: 2, 0x2F: 2, 0x31: 3, 0x3E: 1,
    ]

    /// Whether `payload` is an answer to `request` and not a late frame for something else: the positive
    /// response (service + 0x40, repeating the identifier or sub-function that was asked) or the negative
    /// response to that very service (`7F <service> <nrc>`).
    ///
    /// Mode 01 and service 22 may be asked for several identifiers at once; the answer then starts with
    /// one of them.
    static func answers(_ payload: [UInt8], to request: [UInt8]) -> Bool {
        guard let service = request.first, let first = payload.first else { return false }
        if first == 0x7F { return payload.count >= 3 && payload[1] == service }
        guard service < 0xC0, first == service + 0x40 else { return false }
        let width = min(echoed[service] ?? 0, request.count - 1)
        guard width > 0 else { return true }
        guard payload.count >= 1 + width else { return false }
        let got = Array(payload[1...width])
        if service == 0x01 || service == 0x22 {
            var at = 1
            while at + width <= request.count {
                if Array(request[at..<(at + width)]) == got { return true }
                at += width
            }
            return false
        }
        return got == Array(request[1...width])
    }
}

// MARK: - Errors

extension ElmReply.Parsed {
    /// The messages, or the error a caller of the old parser expects: `noData` for silence, `adapter` with
    /// the adapter's own words otherwise. Frames that arrived whole are returned even when the block also
    /// carried an error line — one ECU's `<DATA ERROR` must not cost the other ECU's answer.
    func responses() throws -> [EcuResponse] {
        if !messages.isEmpty { return messages }
        if let error {
            if error.action == "no_data" { throw ElmError.noData("NO DATA") }
            // A block that was only a status line (OK, SEARCHING...) carries no answer.
            if error.isStatus { throw ElmError.noData("empty reply") }
            throw ElmError.reported(ElmFault(error))
        }
        if partial { throw ElmError.adapter("incomplete multi-frame response or unreadable lines") }
        throw ElmError.noData("empty reply")
    }
}

/// An adapter error string, classified.
struct ElmFault: Equatable {
    /// Key in `elm327/errors.json` (`can_error`, `unable_to_connect`, `stopped`…).
    let key: String
    /// The client's first reaction, from the same file.
    let action: String
    /// What it means, in the app's language where the package has it.
    let meaning: String

    init(_ entry: ElmErrorDef) {
        key = entry.key
        action = entry.action
        meaning = AppLanguage.pick(entry.meaning ?? entry.key, entry.meaningTR)
    }

    /// The adapter restarted or went to sleep: its settings are gone and the session must be set up again.
    var needsReinit: Bool { action == "reinit" }
    /// Worth one more try of the same read.
    var isTransient: Bool { action == "retry" || action == "retry_slower" }
}

/// The same adapter error several answers in a row is one line and a count, not one line per answer.
///
/// A BMW presence sweep asks every extended address and most hold nothing, so each answers `NO DATA`:
/// 213 identical `adapter: no_data` lines in one recorded drive, burying what else happened. The first of a
/// run is still logged at once, the run's length when it ends; the raw lines stay in the traffic log.
struct RepeatedAdapterNote {
    private(set) var key: String?
    private(set) var repeats = 0

    /// The lines to log for an answer whose error is `next` (nil: an answer without an error).
    mutating func note(_ next: String?) -> [String] {
        if let next, next == key {
            repeats += 1
            return []
        }
        var lines: [String] = []
        if let key, repeats > 0 { lines.append("adapter: \(key), \(repeats + 1) times in a row") }
        if let next { lines.append("adapter: \(next)") }
        key = next
        repeats = 0
        return lines
    }
}
