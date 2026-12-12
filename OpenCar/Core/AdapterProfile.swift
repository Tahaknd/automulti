import Foundation

/// What kind of adapter is on the other end, and what that means for how it is driven.
///
/// "ELM327" on the label says little: a genuine chip, an STN, and the ARM re-implementations sold as
/// v1.5 / v2.1 answer the same commands at different speeds and with different parts missing
/// (`docs/knowledge/51_adapters.md`, field quirks A1, A13, D6). The class is worked out once per
/// connection from the probes the data package lists (`elm327/adapters.json` `clone_probes`): the
/// version the adapter claims against the versions that were ever released, `STI`, and whether it takes
/// `ATAT1` and `ATST32` — both are the power-on defaults, so asking changes nothing.
///
/// The profile then decides, instead of constants scattered through the adapter:
/// - how long each kind of command may take (`Timeouts`). The values the package states — the start-up
///   sequence's "Timeout n s" in `elm327/commands.json` — are read from it; the package has no numbers
///   for the rest, so those are set here per class and named as such;
/// - whether the adapter's own wait can be changed at all (`setTimeout`, `adaptiveTiming`): a clone that
///   answers `?` to `ATST` is never sent one again, and what it waits is then its default, not what a
///   caller asked for;
/// - whether "no answer" on a CAN protocol is its own measurement (`trustsNoData`, `ProtocolDetect`);
/// - whether a request longer than one frame can leave (`segmentsLongRequests`).
struct AdapterProfile: Equatable {
    enum Chip: String, Equatable {
        /// Names itself to `STI`.
        case stn
        /// A released ELM327 version, and nothing a real chip has is missing.
        case elm327 = "elm327_or_compatible"
        /// A version that was never made, or a command of the real chip answered `?`.
        case clone
        /// Not asked yet (before `openAdapter` finished, or a stream opened by something else).
        case unprobed
    }

    struct Timeouts: Equatable {
        /// An adapter-local command (`AT…`, `ST…`).
        var command: TimeInterval
        /// `ATZ`: the reset, plus the link settling on Bluetooth.
        var reset: TimeInterval
        /// The first `01 00` while the adapter searches for the protocol itself.
        var search: TimeInterval
        /// A read on the broadcast address.
        var read: TimeInterval
        /// A read to one ECU on its own address.
        var targeted: TimeInterval
        /// Mode 04 / `14 FF FF 33`: every ECU erases its memory before it answers.
        var clear: TimeInterval
        /// Added to the adapter's own wait when the app waits for a module's answer: the link (BLE
        /// notifications) and a long multi-frame answer.
        var linkMargin: TimeInterval
    }

    var chip: Chip
    /// The version in the banner, lower case ("1.5", "2.2"), when it has one.
    var claimedVersion: String?
    /// Why the adapter is taken for a clone; empty otherwise.
    var tells: [String]
    /// `ATST hh` is accepted.
    var setTimeout: Bool
    /// `ATAT0` / `ATAT1` are accepted.
    var adaptiveTiming: Bool
    var timeouts: Timeouts

    /// An STN sends a long request as ISO-TP segments itself (`STCSEGT1`); nothing else is known to.
    var segmentsLongRequests: Bool { chip == .stn }
    /// NO DATA on a CAN protocol means the frame was acknowledged. A real ELM327 and an STN print
    /// CAN ERROR when nobody did; a clone may print NO DATA for both. Only the STN is taken at its word
    /// (the protocol walk's escape hatch stays open for everything else).
    var trustsNoData: Bool { chip == .stn }

    // MARK: - The adapter's own wait

    /// The ELM default (`ATST32`, PP 03): about 200 ms after the last frame.
    static let defaultST = "32"
    /// The longest: `ATSTFF`, about 1.02 s.
    static let longST = "FF"

    /// `ATST` argument for a wait of `timeout` seconds: 4 ms steps, 0x19 to 0xFF.
    static func stHex(_ timeout: TimeInterval) -> String {
        String(format: "%02X", min(0xFF, max(0x19, Int((timeout * 250).rounded()))))
    }

    static func seconds(st hex: String) -> TimeInterval {
        Double(Int(hex, radix: 16) ?? 0x32) * 0.004
    }

    /// How long the adapter itself will wait for an answer when `st` was asked for: that, when it takes
    /// `ATST`; its default whatever was asked, when it does not.
    func adapterWait(st hex: String) -> TimeInterval {
        Self.seconds(st: setTimeout ? hex : Self.defaultST)
    }

    /// How long the app waits for an adapter that waits `st` itself. The adapter must give up first: if
    /// the app's read times out before it, the next command interrupts the adapter (`STOPPED`) and is lost.
    func readTimeout(st hex: String) -> TimeInterval {
        adapterWait(st: hex) + timeouts.linkMargin
    }

    // MARK: - Classes

    /// The ELM327 versions Elm Electronics released. The package's `ATI` probe lists them; this is the
    /// copy used when the package cannot be read.
    static let fallbackReleases = ["1.0", "1.0a", "1.1", "1.2", "1.2a", "1.3", "1.3a", "1.4", "1.4b", "2.0", "2.1", "2.2", "2.3"]

    /// The released versions as the package's `ATI` probe states them: the list in parentheses.
    static func releases(_ probes: [ElmCloneProbe]) -> [String] {
        guard let text = probes.first(where: { $0.cmd == "ATI" })?.genuine,
              let open = text.firstIndex(of: "("), let close = text[open...].firstIndex(of: ")") else { return fallbackReleases }
        let listed = text[text.index(after: open)..<close].split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { $0.first?.isNumber ?? false }
        return listed.count >= 5 ? listed : fallbackReleases
    }

    /// The timeouts the package states for the start-up sequence, by command.
    static func stated(_ steps: [ElmInitStep]) -> [String: TimeInterval] {
        Dictionary(steps.compactMap { step in step.timeout.map { (step.cmd, $0) } }, uniquingKeysWith: { first, _ in first })
    }

    /// The timeouts of a class.
    ///
    /// From the package: an adapter command (the `ATE0` step, 2 s), the reset (`ATZ`, 5 s) and the
    /// automatic search (`0100`, 15 s). A clone and an adapter not yet identified get twice the command
    /// and reset times: a Bluetooth clone took 3.7 s over link set-up and reset on the reference
    /// hardware, and `ATZ` is always sent before anything is known.
    ///
    /// Not in the package (it has no field for them), set here: a broadcast read 3 s, a read to one ECU
    /// 5 s, a clear 5 s — the same for every class, because the adapter's own wait (about 0.2 s, 1 s at
    /// most) is far inside them and they only bound a link that has stopped; and the margin on a
    /// module's answer, 1.5 s, 2.5 s on a clone, whose serial bridge delivers a long answer in bursts.
    static func timeouts(for chip: Chip, stated: [String: TimeInterval]) -> Timeouts {
        let patient = chip == .clone || chip == .unprobed
        let factor: TimeInterval = patient ? 2 : 1
        return Timeouts(
            command: (stated["ATE0"] ?? 2.0) * factor,
            reset: (stated["ATZ"] ?? 5.0) * factor,
            search: stated["0100"] ?? 15.0,
            read: 3.0,
            targeted: 5.0,
            clear: 5.0,
            linkMargin: patient ? 2.5 : 1.5)
    }

    /// Before anything was asked: patient, and nothing about its timing assumed to be missing.
    static func unprobed(package: DataPackage = .bundled) -> AdapterProfile {
        AdapterProfile(chip: .unprobed, claimedVersion: nil, tells: [], setTimeout: true, adaptiveTiming: true,
                       timeouts: timeouts(for: .unprobed, stated: stated(package.elmInitSequence)))
    }

    /// "ELM327 v1.5" → "1.5".
    static func version(inBanner banner: String?) -> String? {
        guard let text = banner?.uppercased(), let at = text.range(of: "ELM327") else { return nil }
        var rest = text[at.upperBound...].drop { $0 == " " || $0 == "V" }
        let number = rest.prefix { $0.isNumber || $0 == "." }
        guard number.contains("."), number.first?.isNumber ?? false else { return nil }
        rest = rest.dropFirst(number.count)
        let letter = rest.first.map { $0.isLetter ? String($0) : "" } ?? ""
        return (number + letter).lowercased()
    }

    /// The class from what the adapter answered. `banner` is the `ATZ` / `ATI` line, `sti` the answer to
    /// `STI`, `atat1` and `atst32` whether those two commands were answered `OK`.
    static func classify(banner: String?, sti: String?, atat1: Bool, atst32: Bool,
                         package: DataPackage = .bundled) -> AdapterProfile {
        let claimed = version(inBanner: banner)
        var tells: [String] = []
        if let claimed, !releases(package.elmCloneProbes).contains(claimed) {
            tells.append("version \(claimed) was never released")
        }
        if !atat1 { tells.append("ATAT1 is missing") }
        if !atst32 { tells.append("ATST32 is missing") }
        let stn = sti?.uppercased().hasPrefix("STN") ?? false
        let chip: Chip = stn ? .stn : tells.isEmpty ? .elm327 : .clone
        return AdapterProfile(chip: chip, claimedVersion: claimed, tells: tells, setTimeout: atst32, adaptiveTiming: atat1,
                              timeouts: timeouts(for: chip, stated: stated(package.elmInitSequence)))
    }
}
