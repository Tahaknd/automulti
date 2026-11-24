/// The design language.
///
/// One rule holds the whole thing together: **monospace means the vehicle said it.** Values, units,
/// identifiers, fault codes, VINs, ECU addresses and raw frames are set in the mono face. Everything that
/// is us talking to the person — titles, labels, explanations, buttons — is set in the system text face.
/// You can tell a measurement from a remark without reading either. That is this product's whole claim,
/// made visible: it reports what the car said, and it never dresses its own words up as evidence.
///
/// The previous language set everything in mono, uppercase, at ten or twelve points. That read as costume
/// rather than instrument: nothing led, the smallest type was the most common, and the system text-size
/// setting did nothing at all. Here every size is a semantic text style, so the whole app grows when the
/// person makes type bigger, and nothing sits below a footnote.
///
/// Colour carries meaning and nothing else. Amber is a live reading — not mint, because at night at
/// arm's length blue-white light destroys dark adaptation. Green is a fact the vehicle itself confirmed.
/// Red is a fault or a destructive control. Violet is simulated data, never anything real. Every other
/// surface is a neutral.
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

    /// One token, two appearances, resolved by the system at draw time.
    init(dark: UInt32, light: UInt32) {
        self.init(uiColor: UIColor { trait in
            UIColor(Color(hex: trait.userInterfaceStyle == .dark ? dark : light))
        })
    }
}

enum Theme {

    // MARK: - Surfaces
    //
    // Three layers: the case, a panel resting on it, a control resting on the panel. In the dark it is
    // near-black, because the app is used in a dark car, but lifted off pure black so a panel reads as a
    // panel instead of floating in a void. In the light it is an off-white case with white panels on it,
    // for the same reason in reverse.

    static let base = Color(dark: 0x0E0F11, light: 0xF4F4F7)
    static let surface = Color(dark: 0x17181C, light: 0xFFFFFF)
    static let raised = Color(dark: 0x202126, light: 0xE9E9ED)
    static let hairline = Color(dark: 0x2A2B30, light: 0xDCDCE2)

    // MARK: - Ink
    //
    // Three weights, all of which clear 4.5:1 against `base` in both appearances. Tertiary is for
    // provenance only — the identifier a value came from — and never for anything a person has to read
    // to use the app.

    static let ink = Color(dark: 0xF4F4F6, light: 0x16171A)
    static let inkSecondary = Color(dark: 0xA8A8B2, light: 0x53545C)
    static let inkTertiary = Color(dark: 0x888893, light: 0x64656E)

    // MARK: - Meaning
    //
    // Each of these is read twice: as text, where it must clear 4.5:1 against the surface behind it, and
    // as a fill, where the text sits on top of it instead. On black, amber does both. On white it cannot
    // — #F2A33C against white is about 2:1 — so the text role darkens in the light appearance while the
    // fill role keeps the vivid amber and puts dark ink on top of it. The hue is the identity; the
    // lightness is whatever the contrast demands.

    /// A live reading, and the app's accent, used as text.
    static let signal = Color(dark: 0xF2A33C, light: 0x9C5700)
    /// The same accent used as a fill, with `onSignal` on top of it.
    static let signalFill = Color(hex: 0xF2A33C)
    /// Ink for text sitting on `signalFill`, in either appearance.
    static let onSignal = Color(hex: 0x1A1205)

    /// A fact the vehicle confirmed: a VIN it reported, a value it answered with.
    static let verified = Color(dark: 0x56CE95, light: 0x0C7445)
    /// A fault, a stop, a destructive control. Nothing else.
    static let alert = Color(dark: 0xFF5F65, light: 0xC22329)
    /// Simulated or synthetic data. Never used for anything the car actually said.
    static let synthetic = Color(dark: 0xA893FF, light: 0x5340C4)

    // MARK: - Shape
    //
    // Crisp, not pillowy — but the old three-point radius read as a cheap bevel at this size rather than
    // as something machined.

    static let cardRadius: CGFloat = 14
    static let controlRadius: CGFloat = 11
    static let chipRadius: CGFloat = 5

    // MARK: - Space

    /// Side margin for a screen's content.
    static let page: CGFloat = 20
    /// Between two sections.
    static let section: CGFloat = 28
    /// Between rows inside a section.
    static let row: CGFloat = 12
    /// Nothing you can tap is smaller than this.
    static let tapTarget: CGFloat = 44
}

// MARK: - Type

extension Font {
    /// Words we wrote: titles, labels, prose, buttons.
    static func text(_ style: Font.TextStyle, _ weight: Font.Weight = .regular) -> Font {
        .system(style, design: .default, weight: weight)
    }

    /// Anything that came off the wire: values, units, identifiers, codes, addresses, raw frames.
    /// If it is monospaced, the vehicle said it.
    static func data(_ style: Font.TextStyle, _ weight: Font.Weight = .regular) -> Font {
        .system(style, design: .monospaced, weight: weight)
    }
}

/// Provenance: the identifier a value came from, or how we know something. Quiet, small, always present.
/// This is the house style of the app — every number on screen can be traced back to the request that
/// produced it, and this is what does the tracing.
struct ProvenanceStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.data(.footnote))
            .foregroundStyle(Theme.inkTertiary)
    }
}

extension View {
    func provenance() -> some View { modifier(ProvenanceStyle()) }
}

// MARK: - Structure

/// A section heading. Sentence case in the text face, with an optional count on the right.
///
/// The old header ran a hairline rule from the label to the screen edge, which drew the eye along the
/// rule and away from the words. A heading that is simply bigger than what follows does the same job
/// without the decoration.
struct SectionHeader: View {
    let title: String
    var count: Int?
    var note: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(LocalizedStringKey(title))
                .font(.text(.title3, .semibold))
                .foregroundStyle(Theme.ink)
            Spacer(minLength: 8)
            if let note {
                Text(LocalizedStringKey(note))
                    .font(.text(.subheadline))
                    .foregroundStyle(Theme.inkSecondary)
            }
            if let count {
                Text("\(count)")
                    .font(.data(.subheadline, .medium))
                    .foregroundStyle(Theme.inkSecondary)
            }
        }
        .accessibilityAddTraits(.isHeader)
    }
}

/// A panel: the surface a group of related things sits on.
struct Card<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(padding)
            .background(Theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                    .stroke(Theme.hairline, lineWidth: 1))
    }
}

/// A hairline between rows.
struct Hairline: View {
    var body: some View {
        Rectangle().fill(Theme.hairline).frame(height: 1)
    }
}

// MARK: - Data

/// One measured or reported thing: what it is, what it said, and where that came from.
///
/// The label is our word for it and is set in the text face; the value came from the car and is set in
/// mono. Underneath goes either `source` — the identifier the value came from, in mono, the whole reason
/// to trust it — or `note`, a remark of ours about the value, in the text face. The rule holds inside the
/// component as well: if it is monospaced, the vehicle said it.
struct DataRow: View {
    let label: String
    let value: String
    var tone: Color = Theme.ink
    var source: String?
    var note: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(LocalizedStringKey(label))
                    .font(.text(.subheadline))
                    .foregroundStyle(Theme.inkSecondary)
                if let source {
                    Text(source).provenance()
                }
                if let note {
                    Text(note)
                        .font(.text(.footnote))
                        .foregroundStyle(Theme.inkTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Text(value)
                .font(.data(.body, .medium))
                .monospacedDigit()
                .foregroundStyle(tone)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

/// A number meant to be read at a glance, from a phone wedged somewhere while you listen to the engine.
/// Tabular on purpose: a digit that changes width while a value updates is a defect, not a flourish.
struct Readout: View {
    let text: String
    var unit: String?
    var tone: Color = Theme.signal
    var prominent: Bool = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(text)
                .font(.data(prominent ? .largeTitle : .title3, .medium))
                .monospacedDigit()
                .foregroundStyle(tone)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            if let unit, !unit.isEmpty {
                Text(unit)
                    .font(.data(prominent ? .body : .caption))
                    .foregroundStyle(Theme.inkSecondary)
                    .lineLimit(1)
            }
        }
    }
}

/// Instruments use rectangular LEDs. A round dot is a chat app.
///
/// It never carries meaning on its own: wherever one of these appears, the same state is also written in
/// words nearby, because colour alone is not something every reader can use.
struct StatusLED: View {
    let color: Color
    var lit: Bool = true

    /// The glow is what makes it read as lit rather than printed, and it only works against a dark
    /// case. In the light appearance it would be a smudge, so there it is simply a solid square.
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        RoundedRectangle(cornerRadius: 1.5)
            .fill(lit ? color : Theme.inkTertiary.opacity(0.4))
            .frame(width: 9, height: 9)
            .shadow(color: lit && scheme == .dark ? color.opacity(0.65) : .clear, radius: 4)
            .accessibilityHidden(true)
    }
}

/// A short stamp: a protocol name, an ECU address, a state. Mono, because all of them came from the car.
struct Chip: View {
    let text: String
    var tone: Color = Theme.inkSecondary

    var body: some View {
        Text(text)
            .font(.data(.caption2, .medium))
            .foregroundStyle(tone)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(tone.opacity(0.13))
            .clipShape(RoundedRectangle(cornerRadius: Theme.chipRadius, style: .continuous))
    }
}

// MARK: - Messages

/// Something went wrong, or something needs saying before the person acts. Never a bare red string.
struct Banner: View {
    let message: String
    var tone: Color = Theme.alert
    var icon: String = "exclamationmark.triangle.fill"

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: icon)
                .font(.text(.subheadline))
                .foregroundStyle(tone)
            Text(message)
                .font(.text(.subheadline))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(13)
        .background(tone.opacity(0.11))
        .clipShape(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
                .stroke(tone.opacity(0.3), lineWidth: 1))
    }
}

// MARK: - Controls
//
// Three weights of button and no more, each at least a 44-point target: the one thing this screen is
// for, the things it also offers, and the one you cannot undo.

struct PrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.text(.headline))
            .foregroundStyle(enabled ? Theme.onSignal : Theme.inkTertiary)
            .frame(maxWidth: .infinity, minHeight: Theme.tapTarget)
            .background(enabled ? Theme.signalFill : Theme.raised)
            .opacity(configuration.isPressed ? 0.82 : 1)
            .clipShape(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
    }
}

struct SecondaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.text(.headline))
            .foregroundStyle(enabled ? Theme.ink : Theme.inkTertiary)
            .frame(maxWidth: .infinity, minHeight: Theme.tapTarget)
            .background(configuration.isPressed ? Theme.surface : Theme.raised)
            .clipShape(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
                    .stroke(Theme.hairline, lineWidth: 1))
    }
}

/// Outlined, never filled: a destructive action should look like a decision rather than a default.
struct DestructiveButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.text(.headline))
            .foregroundStyle(enabled ? Theme.alert : Theme.inkTertiary)
            .frame(maxWidth: .infinity, minHeight: Theme.tapTarget)
            .background(configuration.isPressed ? Theme.alert.opacity(0.16) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
                    .stroke((enabled ? Theme.alert : Theme.inkTertiary).opacity(0.55), lineWidth: 1))
    }
}

/// A labelled text field, for the few things the person tells us rather than the car.
struct LabeledField: View {
    let label: String
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(LocalizedStringKey(label))
                .font(.text(.subheadline))
                .foregroundStyle(Theme.inkSecondary)
            TextField("", text: $text)
                .font(.data(.body))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 12)
                .frame(minHeight: Theme.tapTarget)
                .background(Theme.raised)
                .clipShape(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
                        .stroke(Theme.hairline, lineWidth: 1))
        }
    }
}
