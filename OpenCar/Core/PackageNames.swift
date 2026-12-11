/// Names the screen shows, in the app's language, from the data package where it has them.
///
/// The package (2026.12.4) carries a Turkish string beside every English name, enumeration label, counter
/// name and readiness monitor. These are the lookups for the values whose English text is written in this
/// app (the hand-picked signals, the readiness keys, fuel type, OBD standard): Turkish comes from the
/// package, and the strings file stays the fallback for anything the package does not name.
import Foundation

extension SignalDef {
    /// The signal's name in the app's language.
    var displayName: String {
        guard AppLanguage.isTurkish else { return name }
        if let turkish = DataPackage.bundled.field(key)?.field.nameTR, !turkish.isEmpty { return turkish }
        return NSLocalizedString(name, comment: "")
    }
}

extension MonitorStatus.Monitor {
    /// The package's key for this monitor (`misfire`, `catalyst` …), nil for one only this app names.
    var packageKey: String? { MonitorStatus.packageKeys[key] }

    /// The monitor's name in the app's language: the package's `monitors[]` entry, else the strings file.
    /// `MON_EGR_VVT` and `MON_EGR` share the package's `egr_vvt` bit and keep their own, more exact, wording.
    var displayName: String {
        if AppLanguage.isTurkish, key != "MON_EGR", let packageKey,
           let turkish = DataPackage.bundled.monitorNames[packageKey]?.nameTR, !turkish.isEmpty {
            return turkish
        }
        return NSLocalizedString(key, comment: "")
    }
}

extension FuelType {
    /// PID 51 in the app's language: the package's `enum_tr` in Turkish, the strings file otherwise.
    var displayName: String {
        if AppLanguage.isTurkish, let field = DataPackage.bundled.pid(0x51)?.fields.first,
           let turkish = field.labelsTR?[String(rawValue)], !turkish.isEmpty {
            return turkish
        }
        return NSLocalizedString(label, comment: "")
    }
}

extension VehicleID {
    /// PID 1C for the screen. What is stored and shared is the English text `obdStandard` returns, so the
    /// record means the same on every phone; this finds its byte again and gives the package's Turkish.
    static func obdStandardName(_ stored: String) -> String {
        guard AppLanguage.isTurkish, let byte = standards.first(where: { $0.value == stored })?.key,
              let turkish = DataPackage.bundled.pid(0x1C)?.fields.first?.labelsTR?[String(byte)], !turkish.isEmpty
        else { return stored }
        return turkish
    }
}
