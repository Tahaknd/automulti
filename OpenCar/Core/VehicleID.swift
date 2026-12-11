/// What the vehicle says about itself, without anyone being asked.
///
/// Apps like Car Scanner make you pick a make, model and engine. They have to, because they read
/// manufacturer-specific identifiers that have no standard. This file does the opposite: it decodes only
/// what SAE J1979 / ISO 15031-5 defines, so the answers come from the vehicle rather than from a database
/// or from the user. Everything here cites the identifier it decodes.
///
/// What this can establish: fuel type, the OBD standard the vehicle conforms to, which oxygen sensors are
/// fitted, the ECU's calibration identity, and the region in the VIN. What it cannot: the model, the trim,
/// the engine code or the displacement. Those are not in OBD, and this file does not pretend otherwise.
import Foundation

struct VehicleIdentity: Equatable {
    var vin: String?
    /// Nil when the vehicle did not answer the request; the distinction matters.
    var fuelType: FuelType?
    var obdStandard: String?
    /// "bank 1: sensors 1, 2" … built from the Mode 01 0x13 or 0x1D bitmap.
    var oxygenSensors: [String] = []
    /// Mode 09 0x04 — the calibration the ECU is running.
    var calibrationID: String?
    /// Mode 09 0x06 — calibration verification number (eight hex digits), of the engine ECU.
    var calibrationVerification: String?
    /// Every calibration ID and CVN, of every ECU that answered, as "7E8 8AA00540".
    var calibrationIDsAll: [String] = []
    var cvnsAll: [String] = []
    /// Mode 09 0x00, per ECU: the info types it announced. Empty when no ECU answered 09 00.
    var infoTypesByECU: [String: Set<UInt8>] = [:]
    /// Mode 09 0x08 / 0x0B: in-use performance tracking counters, of every ECU that reported them.
    var inUseCounters: [OBD.InUseCounter] = []
    /// Mode 09 record InfoTypes (protocol identification 10, operation data, NOx bins …) the ECUs announced.
    var infoRecords: [OBD.InfoRecord] = []
    var vinFacts: VINFacts?

    var isEmpty: Bool {
        vin == nil && fuelType == nil && obdStandard == nil && oxygenSensors.isEmpty
            && calibrationID == nil && calibrationVerification == nil
    }
}

// MARK: - Fuel type (Mode 01, PID 0x51)

/// SAE J1979 / ISO 15031-5, PID 0x51. One byte, one of a fixed list: the data package's PID 51 enum
/// (`pids/sae_j1979_mode01.json`, SAE J1979-DA: 0–32), which a test holds this to. 15–23 are deprecated
/// (23 had two meanings: J1979 bi-fuel diesel and J1939 natural gas; those are now 25 and 26).
enum FuelType: UInt8, Equatable, CaseIterable {
    case notAvailable = 0
    case gasoline = 1
    case methanol = 2
    case ethanol = 3
    case diesel = 4
    case lpg = 5
    case cng = 6
    case propane = 7
    case electric = 8
    case bifuelGasoline = 9
    case bifuelMethanol = 10
    case bifuelEthanol = 11
    case bifuelLPG = 12
    case bifuelCNG = 13
    case bifuelPropane = 14
    case bifuelElectric = 15
    case bifuelElectricAndCombustion = 16
    case hybridGasoline = 17
    case hybridEthanol = 18
    case hybridDiesel = 19
    case hybridElectric = 20
    case hybridElectricAndCombustion = 21
    case hybridRegenerative = 22
    case bifuelDiesel = 23
    case bifuelNaturalGas = 24
    case bifuelDieselCurrent = 25
    case naturalGas = 26
    case dualFuelDieselCNG = 27
    case dualFuelDieselLNG = 28
    case fuelCellHydrogen = 29
    case hydrogenCombustion = 30
    case kerosene = 31
    case heavyFuelOil = 32

    /// The key is looked up in the strings file; the English text is the key.
    var label: String {
        switch self {
        case .notAvailable: return "not reported"
        case .gasoline: return "petrol"
        case .methanol: return "methanol"
        case .ethanol: return "ethanol"
        case .diesel: return "diesel"
        case .lpg: return "LPG"
        case .cng: return "CNG"
        case .propane: return "propane"
        case .electric: return "electric"
        case .bifuelGasoline: return "bi-fuel, running on petrol"
        case .bifuelMethanol: return "bi-fuel, running on methanol"
        case .bifuelEthanol: return "bi-fuel, running on ethanol"
        case .bifuelLPG: return "bi-fuel, running on LPG"
        case .bifuelCNG: return "bi-fuel, running on CNG"
        case .bifuelPropane: return "bi-fuel, running on propane"
        case .bifuelElectric: return "bi-fuel, running on electricity"
        case .bifuelElectricAndCombustion: return "bi-fuel, electric and combustion"
        case .hybridGasoline: return "hybrid, petrol"
        case .hybridEthanol: return "hybrid, ethanol"
        case .hybridDiesel: return "hybrid, diesel"
        case .hybridElectric: return "hybrid, electric"
        case .hybridElectricAndCombustion: return "hybrid, electric and combustion"
        case .hybridRegenerative: return "hybrid, regenerative"
        case .bifuelDiesel: return "bi-fuel, diesel or natural gas"
        case .bifuelDieselCurrent: return "bi-fuel, running on diesel"
        case .bifuelNaturalGas: return "bi-fuel, running on natural gas"
        case .naturalGas: return "natural gas"
        case .dualFuelDieselCNG: return "dual fuel, diesel and CNG"
        case .dualFuelDieselLNG: return "dual fuel, diesel and LNG"
        case .fuelCellHydrogen: return "fuel cell, hydrogen"
        case .hydrogenCombustion: return "hydrogen combustion engine"
        case .kerosene: return "kerosene"
        case .heavyFuelOil: return "heavy fuel oil"
        }
    }
}

enum VehicleID {
    /// Decodes PID 0x51. An unlisted value is reported as unknown rather than guessed at.
    static func fuelType(_ data: [UInt8]) -> FuelType? {
        guard let b = data.first else { return nil }
        return FuelType(rawValue: b)
    }

    // MARK: - OBD standard (Mode 01, PID 0x1C)

    /// SAE J1979 / ISO 15031-5, PID 0x1C. Only the values the standard assigns are named; anything else is
    /// reported by number, because a wrong name here would be worse than no name.
    /// The package's PID 1C enum (SAE J1979-DA: 1–56, 16 and 22 reserved), held to it by a test.
    static let standards: [UInt8: String] = [
        1: "OBD II (California ARB)", 2: "OBD (Federal EPA)", 3: "OBD and OBD II", 4: "OBD I",
        5: "Not OBD compliant", 6: "EOBD", 7: "EOBD and OBD II", 8: "EOBD and OBD", 9: "EOBD, OBD and OBD II",
        10: "JOBD", 11: "JOBD and OBD II", 12: "JOBD and EOBD", 13: "JOBD, EOBD and OBD II",
        14: "OBD, EOBD and KOBD", 15: "OBD, OBD II, EOBD and KOBD", 17: "Engine Manufacturer Diagnostics (EMD)",
        18: "Engine Manufacturer Diagnostics Enhanced (EMD+)", 19: "Heavy duty OBD (child/partial) (HD OBD-C)",
        20: "Heavy duty OBD (HD OBD)", 21: "World-wide harmonized OBD (WWH OBD)",
        23: "Heavy duty Euro OBD stage I without NOx control (HD EOBD-I)",
        24: "Heavy duty Euro OBD stage I with NOx control (HD EOBD-I N)",
        25: "Heavy duty Euro OBD stage II without NOx control (HD EOBD-II)",
        26: "Heavy duty Euro OBD stage II with NOx control (HD EOBD-II N)", 27: "Heavy duty ZEV (HD ZEV)",
        28: "Brazil OBD phase 1 (OBDBr-1)", 29: "Brazil OBD phase 2 and 2+ (OBDBr-2)", 30: "Korean OBD (KOBD)",
        31: "India OBD I, Bharat stage 4 (IOBD-I-BS4)", 32: "India OBD II, Bharat stage 4 (IOBD-II-BS4)",
        33: "Heavy duty Euro OBD stage VI (HD EOBD-VI)", 34: "OBD, OBD II and HD OBD",
        35: "Brazil OBD phase 3 (OBDBr-3)", 36: "Motorcycle Euro OBD-I", 37: "Motorcycle Euro OBD-II",
        38: "Motorcycle China OBD-I", 39: "Motorcycle Taiwan OBD-I", 40: "Motorcycle Japan OBD-I",
        41: "China nationwide stage 6 (CN-OBD-6)", 42: "Brazil OBD phase 7 (OBDBr-P7)",
        43: "China heavy duty VI (CN-HDOBD-VI)", 44: "India OBD I, Bharat stage 6 (IOBD-I-BS6)",
        45: "India OBD II, Bharat stage 6 (IOBD-II-BS6)", 46: "India heavy duty OBD, Bharat stage VI",
        47: "Brazil OBD phase 8 (OBDBr-P8)", 48: "Japan heavy duty OBD-II", 49: "Korea heavy duty OBD-II",
        50: "China off-road stage IV OBD", 51: "Light duty ZEV, CARB ACC II", 52: "Motorcycle Japan OBD-II",
        53: "Motorcycle California (CARB) OBD", 54: "Motorcycle federal (EPA) OBD",
        55: "Motorcycle 50-state (CARB and EPA) OBD", 56: "Heavy duty ZEV, CARB ZEP",
    ]

    static func obdStandard(_ data: [UInt8]) -> String? {
        guard let b = data.first else { return nil }
        return standards[b] ?? "standard \(b) (see SAE J1979-DA)"
    }

    // MARK: - Oxygen sensors present (Mode 01, PID 0x13 or 0x1D)

    /// PID 0x13: two banks of four. Bits 0-3 are bank 1 sensors 1-4, bits 4-7 bank 2 sensors 1-4.
    static func oxygenSensorsTwoBanks(_ data: [UInt8]) -> [String] {
        guard let b = data.first else { return [] }
        return layout(b, banks: 2, perBank: 4)
    }

    /// PID 0x1D: four banks of two. Two bits per bank, bank 1 lowest.
    static func oxygenSensorsFourBanks(_ data: [UInt8]) -> [String] {
        guard let b = data.first else { return [] }
        return layout(b, banks: 4, perBank: 2)
    }

    private static func layout(_ byte: UInt8, banks: Int, perBank: Int) -> [String] {
        var out: [String] = []
        for bank in 0..<banks {
            var sensors: [Int] = []
            for sensor in 0..<perBank where byte & (1 << (bank * perBank + sensor)) != 0 {
                sensors.append(sensor + 1)
            }
            if !sensors.isEmpty {
                out.append("bank \(bank + 1): \(sensors.map(String.init).joined(separator: ", "))")
            }
        }
        return out
    }

    // MARK: - VIN

    /// The parts of a VIN that ISO 3779 fixes. Everything else in a VIN is the manufacturer's own coding,
    /// so the model and the engine are deliberately absent here: they cannot be read without a database.
    static func vinFacts(_ vin: String) -> VINFacts? {
        guard OBD.isPlausibleVin(vin) else { return nil }
        let chars = Array(vin)
        let wmi = String(chars[0..<3])
        return VINFacts(
            wmi: wmi,
            region: region(chars[0]),
            manufacturer: knownWMI[wmi],
            modelYearCandidates: modelYears(chars[9]))
    }

    /// Makers that fill VIN position 10 with the model year on every market, Europe included (BMW group and
    /// the VW group, Porsche). For these the year is a fact the VIN states, not a guess; for other makes it
    /// stays a candidate and is not stored.
    static let yearCodingWMIs: Set<String> = [
        "WBA", "WBS", "WBY", "WMW", "WBX", "WB1",
        "WVW", "WVG", "WV1", "WV2", "WAU", "WUA", "WA1", "TRU", "VSS", "TMB", "WP0", "WP1",
    ]

    /// The model year a VIN states, when its maker is one that always codes it (see `yearCodingWMIs`).
    static func statedModelYear(_ vin: String?) -> Int? {
        guard let vin, let facts = vinFacts(vin), yearCodingWMIs.contains(facts.wmi) else { return nil }
        return facts.modelYearCandidates.first
    }

    /// ISO 3779 assigns the first character to a geographic area. This part is stable and public.
    private static func region(_ c: Character) -> String? {
        switch c {
        case "1", "4", "5": return "United States"
        case "2": return "Canada"
        case "3": return "Mexico"
        case "9": return "Brazil"
        case "J": return "Japan"
        case "K": return "South Korea"
        case "L": return "China"
        case "M": return "India"
        case "S": return "United Kingdom"
        case "T": return "Switzerland or Czechia"
        case "U": return "Romania or Slovakia"
        case "V": return "France or Spain"
        case "W": return "Germany"
        case "X": return "Russia"
        case "Y": return "Sweden or Finland"
        case "Z": return "Italy"
        default: return nil
        }
    }

    /// World manufacturer identifiers, the first three characters of a VIN.
    ///
    /// ISO 3780 assigns these and they do not change, so this is a lookup of published facts rather than a
    /// guess. It is still a hand-kept table: an identifier that is not here falls back to the region, and a
    /// vehicle is never named after a region, because a region is not a manufacturer.
    ///
    /// Weighted towards what is on the road in Turkey — Ford Otosan, Tofaş, Oyak-Renault, Toyota Sakarya and
    /// Hyundai Assan build here, and their codes would otherwise be the ones most often missing.
    private static let knownWMI: [String: String] = [
        // Turkey
        "NM0": "Ford Otosan", "NM4": "Tofaş", "NMT": "Toyota", "NLH": "Hyundai Assan",
        // France
        "VF1": "Renault", "VF2": "Renault", "VF6": "Renault Trucks", "VF3": "Peugeot", "VF7": "Citroën",
        "VF8": "Matra", "VNK": "Toyota",
        // Romania and Czechia
        "UU1": "Dacia", "UU5": "Dacia", "TMB": "Škoda",
        // Germany
        "WVW": "Volkswagen", "WV1": "Volkswagen", "WV2": "Volkswagen", "WAU": "Audi", "WUA": "Audi Sport",
        "WBA": "BMW", "WBS": "BMW M", "WBY": "BMW i", "WDB": "Mercedes-Benz", "WDD": "Mercedes-Benz",
        "WDC": "Mercedes-Benz", "WME": "smart", "WMW": "MINI", "WP0": "Porsche", "WP1": "Porsche",
        "W0L": "Opel", "W0V": "Opel",
        // Spain and Italy
        "VSS": "SEAT", "ZFA": "Fiat", "ZFF": "Ferrari", "ZAR": "Alfa Romeo", "ZLA": "Lancia",
        // Sweden
        "YV1": "Volvo", "YS3": "Saab",
        // United Kingdom
        "SAL": "Land Rover", "SAJ": "Jaguar", "SCA": "Rolls-Royce", "SCC": "Lotus",
        "SHS": "Honda", "SJN": "Nissan", "SB1": "Toyota",
        // Japan
        "JHM": "Honda", "JH4": "Acura", "JN1": "Nissan", "JN8": "Nissan", "JM1": "Mazda",
        "JF1": "Subaru", "JA3": "Mitsubishi", "JA4": "Mitsubishi", "JS2": "Suzuki", "JS3": "Suzuki",
        "JTD": "Toyota", "JTE": "Toyota", "JTH": "Lexus", "JTM": "Toyota", "JTN": "Toyota",
        // Korea
        "KMH": "Hyundai", "KNA": "Kia", "KND": "Kia", "KNM": "Renault Korea", "KPT": "SsangYong",
        // India
        "MAL": "Hyundai", "MA3": "Maruti Suzuki", "MAT": "Tata",
        // North America
        "1FA": "Ford", "1FM": "Ford", "1FT": "Ford", "1G1": "Chevrolet", "1GC": "Chevrolet",
        "1HG": "Honda", "2HG": "Honda", "1N4": "Nissan", "4T1": "Toyota", "2T1": "Toyota",
        "3VW": "Volkswagen", "5YJ": "Tesla",
    ]

    /// ISO 3780 position 10. The code repeats every 30 years, so a code always names two possible years and
    /// this returns both. It is also only binding where the manufacturer follows the North American
    /// convention: plenty of vehicles sold in Europe do not encode the year here at all.
    private static func modelYears(_ c: Character) -> [Int] {
        let cycle: [Character] = [
            "A", "B", "C", "D", "E", "F", "G", "H", "J", "K", "L", "M", "N", "P", "R", "S", "T", "V",
            "W", "X", "Y", "1", "2", "3", "4", "5", "6", "7", "8", "9",
        ]
        guard let i = cycle.firstIndex(of: c) else { return [] }
        // A model year may run one ahead of the calendar, but never thirty: only candidates up to next
        // year are real, and the most recent of those is the one to show first.
        let limit = Calendar.current.component(.year, from: Date()) + 1
        var years: [Int] = []
        var y = 1980 + i
        while y <= limit {
            years.append(y)
            y += 30
        }
        return years.reversed()
    }
}

struct VINFacts: Equatable {
    let wmi: String
    let region: String?
    let manufacturer: String?
    let modelYearCandidates: [Int]
}
