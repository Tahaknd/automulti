/// What is known about a BMW control unit beyond its catalogue name: `units/bmw.json` of the data package (kind
/// `brand_units`; facts from the EntryNav2-CarPlay project in our own words, knowledge note 73).
///
/// The car does not name its head unit, so a unit is `known` only through the catalogue and the owner's answer
/// about the map name. `resolve` is the Swift port of the package's `tools/brand_units.py`; both run
/// `vectors/brand_units.json`. Coding setting names are information: the app writes no BMW coding.
import Foundation

struct BMWUnits: Decodable, PackageFile {
    struct Fact: Decodable {
        let key, label, label_tr, value, value_tr: String
    }

    struct Setting: Decodable {
        let names: [String]
        let group: String?
        let effect, effect_tr, confidence: String
    }

    struct Car: Decodable {
        let model: String
        let year: Int
        let software, screen, screen_tr, note, note_tr: String?
    }

    struct Unit: Decodable {
        let key, address: String
        let variants: [String]
        let name, name_tr, summary, summary_tr: String
        let facts: [Fact]
        let settings: [Setting]
        let cars: [Car]
    }

    struct Choice: Decodable {
        let key, label, label_tr: String
        let variants: [String]
    }

    struct Question: Decodable {
        let address, key, question, question_tr, help, help_tr: String
        let choices: [Choice]
    }

    enum Status: String { case known, possible, none, conflict }

    struct Match {
        let status: Status
        let units: [Unit]
        let variants: [String]
        let question: Question?
    }

    let schema: Int
    let questions: [Question]
    let units: [Unit]
    var dropped: Int { 0 }

    /// UserDefaults key of the owner's answer about the map name; "" = not answered. It is about one car, so a
    /// scan of another car clears it together with the series.
    static let mapNameKey = "bmwMapName"

    /// `candidates` are the catalogue variants at the address (empty when the series is not known); `choice` is
    /// the key of the owner's answer. An answer narrows the candidates, stands alone when there are none, and is
    /// a conflict when none of them fits.
    func resolve(address: String, candidates: [String], choice: String? = nil) -> Match {
        let address = address.uppercased()
        let question = questions.first { $0.address == address }
        let answer = choice.flatMap { key in question?.choices.first { $0.key == key } }
        var names: [String] = []
        for n in candidates where !names.contains(n) { names.append(n) }
        if let answer {
            let fits = names.isEmpty ? answer.variants : names.filter(answer.variants.contains)
            if fits.isEmpty { return Match(status: .conflict, units: [], variants: [], question: question) }
            names = fits
        }
        let found = units.filter { $0.address == address && !Set($0.variants).isDisjoint(with: names) }
        let status: Status = found.isEmpty ? .none : names.count == 1 ? .known : .possible
        return Match(status: status, units: found, variants: names, question: question)
    }
}
