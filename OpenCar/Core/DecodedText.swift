import Foundation

/// A decoded value as one line of text, the same wherever it is shown.
enum DecodedText {
    /// A number without noise: whole numbers bare, others with up to three decimals.
    static func number(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        var text = String(format: "%.3f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    /// Text as sent, an enumeration's label, the set flags, or the number with its unit.
    static func value(_ value: DataDecode.Value) -> String {
        if let text = value.text { return text }
        if let label = value.label { return label }
        if let flags = value.flagNames ?? value.flags { return flags.isEmpty ? "—" : flags.joined(separator: ", ") }
        guard let number = value.number else { return "—" }
        let unit = value.unit ?? ""
        return unit.isEmpty ? self.number(number) : "\(self.number(number)) \(unit)"
    }
}
