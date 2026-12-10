/// One vehicle in the garage, as stored.
///
/// The record is plain data, so it lives with the rest of the pure logic: the report builder in this folder
/// takes one, and Core has to compile on its own (the checks run on a machine without Xcode compile exactly
/// this folder). Finding, creating and updating records stays in `Storage/Garage.swift`.
import Foundation

struct VehicleRecord: Identifiable, Equatable {
    let id: String
    var nickname: String?
    var manufacturer: String
    var model: String
    var modelYear: Int?
    var fuelType: String?
    var vin: String?
    var vinSource: String?
    var obdStandard: String?
    var lastConnectedAt: Double?
    var createdAt: Double

    /// What to call it on screen.
    ///
    /// A VIN is an identifier, not a name: seventeen characters tell the owner nothing at a glance. So the
    /// name is the best thing actually known — what the owner called it, else the manufacturer the VIN's
    /// WMI names, else a short tag. The VIN itself belongs in the detail, where it can be read carefully.
    ///
    /// The model is deliberately not invented. OBD does not carry it, so the only honest way for "Duster"
    /// to appear here is for the owner to type it.
    var title: String {
        if let n = nickname, !n.isEmpty { return n }
        var parts = [manufacturer, model].filter { !$0.isEmpty }
        if let y = modelYear, !parts.isEmpty { parts.append(String(y)) }
        if !parts.isEmpty { return parts.joined(separator: " ") }
        return "\(String(localized: "VEHICLE_FALLBACK_NAME")) \(shortTag)"
    }

    /// Four characters that distinguish this car from the next one in the list: the end of the VIN where
    /// there is one, otherwise the start of the record's own id.
    var shortTag: String {
        if let vin, vin.count >= 4 { return String(vin.suffix(4)) }
        return String(id.prefix(4))
    }

    /// Shown under the name: what it is, as far as the vehicle said.
    var subtitleFacts: [String] {
        var out: [String] = []
        if !manufacturer.isEmpty, nickname != nil { out.append(manufacturer) }
        if let f = fuelType { out.append(String(localized: String.LocalizationValue(f))) }
        if vin != nil { out.append(String(localized: "vin read")) }
        return out
    }
}
