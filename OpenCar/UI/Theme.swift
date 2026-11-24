/// The instrument's case. Colour here is semantic only: if a colour appears, it carries meaning.
/// Follows the design position in the OpenCar DESIGN.md — amber for live readings, red for MARK and
/// disconnect, green for evidence-backed facts, violet for simulated data, everything else greyscale.
import SwiftUI

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xff) / 255,
            green: Double((hex >> 8) & 0xff) / 255,
            blue: Double(hex & 0xff) / 255,
            opacity: 1)
    }
}

enum Theme {
    /// A live reading. Amber, not mint: at night, close range, blue-white light destroys dark adaptation.
    static let signal = Color(hex: 0xF2A33C)
    /// Stop, fault, destructive. The MARK control and the disconnect. Nothing else.
    static let alert = Color(hex: 0xE5484D)
    /// Confirmed by evidence: a VIN read from the car, a signal the vehicle itself reported.
    static let verified = Color(hex: 0x4CC38A)
    /// Simulated or synthetic data. Never used for anything real.
    static let synthetic = Color(hex: 0x9E8CFB)

    static let chassis = Color(hex: 0x0C0C0D)
    static let panel = Color(hex: 0x141416)
    static let raised = Color(hex: 0x1A1A1C)
    static let hairline = Color.white.opacity(0.10)
    static let ink = Color(hex: 0xF2F2F3)
    static let muted = Color(hex: 0x8A8A90)

    /// Machined, not pillowy.
    static let radius: CGFloat = 3
    static let markRadius: CGFloat = 6
}

/// Printed on the case, not styled text: mono, uppercase, wide tracking, quiet.
struct Silkscreen: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.system(size: 10, weight: .medium, design: .monospaced))
            .tracking(1.4)
            .textCase(.uppercase)
            .foregroundStyle(Theme.muted)
    }
}

extension View {
    func silkscreen() -> some View { modifier(Silkscreen()) }
}

/// A section header: a mono uppercase label with a rule running to the edge.
struct TerminalBlock: View {
    let label: String
    var accessory: String?

    var body: some View {
        HStack(spacing: 10) {
            Text(LocalizedStringKey(label)).silkscreen()
            Rectangle().fill(Theme.hairline).frame(height: 1)
            if let accessory { Text(LocalizedStringKey(accessory)).silkscreen() }
        }
    }
}

/// Instruments use rectangular LEDs. A round dot is a chat app.
struct StatusLED: View {
    let color: Color
    var lit: Bool = true

    var body: some View {
        Rectangle()
            .fill(lit ? color : Theme.muted.opacity(0.35))
            .frame(width: 7, height: 7)
            .shadow(color: lit ? color.opacity(0.7) : .clear, radius: 3)
    }
}

/// Every number is mono and tabular: a digit that changes width while a value updates is a defect.
struct Readout: View {
    let text: String
    var size: CGFloat = 34
    var color: Color = Theme.signal

    var body: some View {
        Text(text)
            .font(.system(size: size, weight: .medium, design: .monospaced))
            .monospacedDigit()
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }
}

