import Foundation

/// What can honestly be said about a fault code beyond the code itself.
///
/// SAE J2012 splits the code space in two. Part of it is controlled by ISO/SAE: `P0301` means the same on
/// every make, and the data package carries a title for it. The rest is left to each manufacturer: `P1234`
/// on one make has nothing to do with `P1234` on another, so the only true statement this app can make is
/// that the code is manufacturer-specific — and saying that is better than showing nothing, which reads as
/// "unknown code". A generic title is never applied to a manufacturer-controlled code.
///
/// A title names what the ECU reported, not what is broken: `P0301` is "the ECU counted misfires on
/// cylinder 1", never "replace the coil".
struct DTCInfo: Equatable {
    /// The code as it was given, e.g. `P0301` or `P0171-1C`.
    let code: String
    /// The five-character J2012 part. Nil when the code is not J2012-shaped (a BMW hex fault number, for one).
    let base: String?
    let owner: DataDecode.DTCOwner
    /// The generic title, in the app's language when the package has it and in English otherwise.
    let title: String?
    /// The name of the failure-type byte of a three-byte UDS code (`-1C`), when it has a standard name.
    let failureType: String?

    /// The one line to show under the code. Nil when there is nothing true to add.
    var summary: String? {
        if let title { return title }
        switch owner {
        case .manufacturer: return String(localized: "DTC_OWNER_MANUFACTURER")
        case .reserved: return String(localized: "DTC_OWNER_RESERVED")
        case .generic: return String(localized: "DTC_OWNER_GENERIC_UNTITLED")
        case .unknown: return nil
        }
    }

    static func lookup(
        _ code: String, package: DataPackage = .bundled, turkish: Bool = AppLanguage.isTurkish
    ) -> DTCInfo {
        let parts = code.uppercased().split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let head = parts.first.map(String.init) ?? ""
        let owner = package.dtcOwner(head)
        // Anything the range table does not recognise is not a J2012 code: no title, no failure type.
        guard owner != .unknown else {
            return DTCInfo(code: code, base: nil, owner: .unknown, title: nil, failureType: nil)
        }
        var failure: String?
        if parts.count == 2, parts[1].count == 2, let byte = UInt8(parts[1], radix: 16) {
            failure = package.failureType(byte).map { turkish ? ($0.nameTR ?? $0.name) : $0.name }
                ?? FailureType.names[byte]
        }
        return DTCInfo(
            code: code, base: head, owner: owner,
            // Titles exist only for the ISO/SAE-controlled ranges; never look one up for a manufacturer code.
            title: owner == .generic ? package.dtcTitle(head, turkish: turkish) : nil,
            failureType: failure)
    }
}
