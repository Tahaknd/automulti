/// The design language.
///
/// Two rules hold the whole thing together.
///
/// **Monospace means the vehicle said it.** Values, units, identifiers, fault codes, VINs, ECU addresses
/// and raw frames are set in the mono face. Everything that is us talking to the person — titles, labels,
/// explanations, buttons — is set in the system text face. You can tell a measurement from a remark
/// without reading either.
///
/// **Structure comes from rules and alignment, not from boxes.** There is no rounded card anywhere in
/// this app. A group of related readings is a band that runs the full width of the screen, closed off by
/// a hairline above and below, the way a row is closed off on a spec sheet or a panel is closed off on an
/// instrument. Rounded cards floating on a dark background is what every app looks like; a ruled sheet of
/// measurements is what this one is. The page margin lives inside the band, so the rules reach the glass.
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
    // The case, a panel resting on it, a control resting on the panel. Darker than before: a band only
    // reads as a band if the case behind it is clearly further back, and at night less light out of the
    // screen is better for the eyes of someone who keeps looking back at an engine bay.

    static let base = Color(dark: 0x090A0B, light: 0xF1F1EF)
    static let surface = Color(dark: 0x15171A, light: 0xFFFFFF)
    static let raised = Color(dark: 0x1C1E21, light: 0xE7E7E5)
    static let hairline = Color(dark: 0x2E3034, light: 0xD4D4D0)
    /// A rule that closes a section rather than separating two rows inside one.
    static let rule = Color(dark: 0x3A3D43, light: 0xB2B2AC)

    // MARK: - Ink
    //
    // Three weights, all of which clear 4.5:1 against every surface above in both appearances. Tertiary
    // is for provenance only — the identifier a value came from — and never for anything a person has to
    // read to use the app.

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
    static let signal = Color(dark: 0xF2A33C, light: 0x9A5500)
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
    // Panels are not rounded at all — they are bands with ruled edges. Only controls are rounded, and
    // only just enough to read as machined rather than cut.

    static let controlRadius: CGFloat = 6
    static let chipRadius: CGFloat = 3

    // MARK: - Space

    /// Side margin for a screen's content. Applied inside a band, never outside it.
    static let page: CGFloat = 18
    /// Between two sections.
    static let section: CGFloat = 22
    /// Between rows inside a section.
    static let row: CGFloat = 10
    /// Nothing you can tap is smaller than this.
    static let tapTarget: CGFloat = 44

    /// How wide the content is allowed to get, whatever the screen does.
    ///
    /// A phone layout let loose on an iPad is not a tablet layout, it is the same layout stretched: a
    /// sentence running the full width of a 13-inch screen loses the reader between the end of one line
    /// and the start of the next, and a button as wide as the glass stops reading as a button. So the
    /// content stops widening here and sits in the middle, and the extra width is used for more columns
    /// rather than longer lines.
    static let measure: CGFloat = 620

    /// The readings grid is allowed to be wider than prose, because width buys it another column of
    /// values rather than a longer line to read across. More of the car at once is the point of it.
    static let gridMeasure: CGFloat = 1040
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

/// A field name on a panel: small, uppercase, letterspaced. These are the engraved labels around an
/// instrument's dials — never a sentence, never more than three words, and never carrying information of
/// their own beyond naming the thing beside them.
///
/// It stays a semantic text style, so it still grows with the system text-size setting.
struct FieldLabel: View {
    let text: String
    var tone: Color = Theme.inkSecondary

    var body: some View {
        Text(LocalizedStringKey(text))
            .font(.text(.caption2, .semibold))
            .tracking(0.9)
            .textCase(.uppercase)
            .foregroundStyle(tone)
    }
}

/// Provenance: the identifier a value came from, or how we know something. Quiet, small, always present.
/// This is the house style of the app — every number on screen can be traced back to the request that
/// produced it, and this is what does the tracing.
struct ProvenanceStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.data(.caption))
            .foregroundStyle(Theme.inkTertiary)
    }
}

extension View {
    func provenance() -> some View { modifier(ProvenanceStyle()) }

    /// Pulls loose content — prose, a heading, a button — in to the page margin. Bands do this for
    /// themselves, so a screen's outer stack carries no horizontal padding at all.
    func inset() -> some View { padding(.horizontal, Theme.page) }

    /// Stops the content widening past what can be read across, and centres what is left.
    ///
    /// Applied to a screen's scrolling content, not to the screen: the background, the rules and the
    /// bands still run the full width, the way a panel's face does, while the text and controls on them
    /// keep a measure. On a phone nothing changes — the screen is narrower than the limit.
    func readable(_ limit: CGFloat = Theme.measure) -> some View {
        frame(maxWidth: limit).frame(maxWidth: .infinity)
    }
}

// MARK: - Structure

/// The strip at the top of a screen: what you are looking at, and one fact about it. It replaces the
/// system's large title, which spent a third of a phone screen saying a word you already knew.
struct ScreenHeader: View {
    let title: String
    var detail: String?
    var tone: Color = Theme.inkSecondary

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                FieldLabel(text: title, tone: Theme.ink)
                Spacer(minLength: 8)
                if let detail {
                    Text(detail)
                        .font(.data(.caption))
                        .foregroundStyle(tone)
                        .lineLimit(1)
                }
            }
            .inset()
            .padding(.top, 6)
            .padding(.bottom, 9)
            Rule(strong: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A section heading: the engraved label over a band of readings, with an optional count or note.
///
/// It sits directly on the case, above the band it names, with nothing between them — which is what tells
/// you it belongs to the band rather than to the one before it.
struct SectionHeader: View {
    let title: String
    var count: Int?
    var note: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            FieldLabel(text: title, tone: Theme.inkSecondary)
            Spacer(minLength: 8)
            if let note {
                Text(LocalizedStringKey(note))
                    .font(.data(.caption))
                    .foregroundStyle(Theme.inkTertiary)
            }
            if let count {
                Text("\(count)")
                    .font(.data(.caption, .medium))
                    .foregroundStyle(Theme.inkTertiary)
            }
        }
        .inset()
        .padding(.bottom, 7)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A band: a group of related things, running the full width of the screen and closed off by a rule above
/// and below. This is what a card used to be. The page margin is applied inside it, so the rules reach
/// the edge of the glass and the band reads as part of the instrument rather than as a tile on top of it.
struct Panel<Content: View>: View {
    var padding: CGFloat = Theme.page
    var inset: Bool = true
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            Rule()
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, inset ? padding : 0)
                .padding(.vertical, inset ? 2 : 0)
                .background(Theme.surface)
            Rule()
        }
    }
}

/// A hairline. `strong` closes a section; the plain one separates two rows inside one.
struct Rule: View {
    var strong: Bool = false

    var body: some View {
        Rectangle()
            .fill(strong ? Theme.rule : Theme.hairline)
            .frame(height: 1)
    }
}

/// Kept so the hundred existing row separators still compile; it is the plain rule.
typealias Hairline = Rule

// MARK: - Data

/// One measured or reported thing: what it is, what it said, and where that came from.
///
/// The label is our word for it and is engraved; the value came from the car and is set in mono, on a
/// tabular baseline so a column of them lines up down the page. Underneath goes either `source` — the
/// identifier the value came from, in mono, the whole reason to trust it — or `note`, a remark of ours
/// about the value, in the text face. The rule holds inside the component as well: if it is monospaced,
/// the vehicle said it.
struct DataRow: View {
    let label: String
    let value: String
    var tone: Color = Theme.ink
    var source: String?
    var note: String?
    /// Set when the value is ours rather than the vehicle's — a count out of our own database, a file
    /// size, a date we stamped. Then it is set in the text face, because the mono face is a claim that
    /// the car said it and nothing on this screen is allowed to make that claim falsely.
    var ours: Bool = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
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
                .font(ours ? .text(.callout, .medium) : .data(.callout, .medium))
                .monospacedDigit()
                .foregroundStyle(tone)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
        }
        .padding(.vertical, 11)
        .accessibilityElement(children: .combine)
    }
}

/// One reading in the measurement grid: the engraved name, the number at a size you can read from the
/// passenger seat, and the request it came from. Everything is left-aligned on a single column so the
/// grid reads as a table of values rather than as a row of widgets.
struct Tile: View {
    let label: String
    let value: String
    var unit: String?
    var tone: Color = Theme.signal
    var source: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            FieldLabel(text: label)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.data(.title2, .medium))
                    .monospacedDigit()
                    .foregroundStyle(tone)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                if let unit, !unit.isEmpty {
                    Text(unit)
                        .font(.data(.caption2))
                        .foregroundStyle(Theme.inkSecondary)
                        .lineLimit(1)
                }
            }
            if let source {
                Text(source).provenance().lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
                .font(.data(prominent ? .largeTitle : .callout, .medium))
                .monospacedDigit()
                .foregroundStyle(tone)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            if let unit, !unit.isEmpty {
                Text(unit)
                    .font(.data(prominent ? .body : .caption2))
                    .foregroundStyle(Theme.inkSecondary)
                    .lineLimit(1)
            }
        }
    }
}

/// Four corner ticks: the bezel of the one instrument on the screen that matters. Drawn rather than
/// bordered, because a full border would make it a card again.
struct CornerTicks: View {
    var tone: Color = Theme.signal
    var length: CGFloat = 13

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            Path { p in
                for x in [0.0, w] {
                    for y in [0.0, h] {
                        p.move(to: CGPoint(x: x, y: y))
                        p.addLine(to: CGPoint(x: x == 0 ? length : w - length, y: y))
                        p.move(to: CGPoint(x: x, y: y))
                        p.addLine(to: CGPoint(x: x, y: y == 0 ? length : h - length))
                    }
                }
            }
            .stroke(tone, style: StrokeStyle(lineWidth: 1.5, lineCap: .square))
        }
        .accessibilityHidden(true)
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
        Rectangle()
            .fill(lit ? color : Theme.inkTertiary.opacity(0.4))
            .frame(width: 8, height: 8)
            .shadow(color: lit && scheme == .dark ? color.opacity(0.7) : .clear, radius: 4)
            .accessibilityHidden(true)
    }
}

/// A short stamp: a protocol name, an ECU address, a state. Mono, because all of them came from the car.
/// Outlined rather than filled — a filled pill is a tag on a blog.
struct Chip: View {
    let text: String
    var tone: Color = Theme.inkSecondary

    var body: some View {
        Text(text)
            .font(.data(.caption2, .medium))
            .foregroundStyle(tone)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .overlay(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .stroke(tone.opacity(0.45), lineWidth: 1))
    }
}

// MARK: - Messages

/// Something went wrong, or something needs saying before the person acts. Never a bare red string.
/// A bar down the left edge rather than a tinted box: it marks the text without turning it into a card.
struct Banner: View {
    let message: String
    var tone: Color = Theme.alert
    var icon: String = "exclamationmark.triangle.fill"

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Rectangle().fill(tone).frame(width: 2)
            Image(systemName: icon)
                .font(.text(.footnote))
                .foregroundStyle(tone)
                .padding(.top, 2)
            Text(message)
                .font(.text(.subheadline))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Controls
//
// Three weights of button and no more, each at least a 44-point target: the one thing this screen is
// for, the things it also offers, and the one you cannot undo. Squared off, because every control on the
// rest of the screen is.

struct PrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.text(.subheadline, .semibold))
            .foregroundStyle(enabled ? Theme.onSignal : Theme.inkTertiary)
            .frame(maxWidth: .infinity, minHeight: Theme.tapTarget)
            .background(enabled ? Theme.signalFill : Theme.raised)
            .opacity(configuration.isPressed ? 0.82 : 1)
            .clipShape(RoundedRectangle(cornerRadius: Theme.controlRadius))
    }
}

struct SecondaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.text(.subheadline, .semibold))
            .foregroundStyle(enabled ? Theme.ink : Theme.inkTertiary)
            .frame(maxWidth: .infinity, minHeight: Theme.tapTarget)
            .background(configuration.isPressed ? Theme.raised : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: Theme.controlRadius))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.controlRadius)
                    .stroke(enabled ? Theme.rule : Theme.hairline, lineWidth: 1))
    }
}

/// Outlined, never filled: a destructive action should look like a decision rather than a default.
struct DestructiveButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.text(.subheadline, .semibold))
            .foregroundStyle(enabled ? Theme.alert : Theme.inkTertiary)
            .frame(maxWidth: .infinity, minHeight: Theme.tapTarget)
            .background(configuration.isPressed ? Theme.alert.opacity(0.16) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: Theme.controlRadius))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.controlRadius)
                    .stroke((enabled ? Theme.alert : Theme.inkTertiary).opacity(0.6), lineWidth: 1))
    }
}

/// A labelled text field, for the few things the person tells us rather than the car.
struct LabeledField: View {
    let label: String
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            FieldLabel(text: label)
            TextField("", text: $text)
                .font(.data(.body))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 12)
                .frame(minHeight: Theme.tapTarget)
                .background(Theme.raised)
                .clipShape(RoundedRectangle(cornerRadius: Theme.controlRadius))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.controlRadius)
                        .stroke(Theme.hairline, lineWidth: 1))
        }
    }
}

// MARK: - Report components

/// One cell of a summary strip: a figure read at a glance, with what it counts engraved under it.
struct Figure: View {
    let value: String
    let label: String
    var tone: Color = Theme.ink

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value)
                .font(.data(.title3, .medium))
                .monospacedDigit()
                .foregroundStyle(tone)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            FieldLabel(text: label, tone: Theme.inkTertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 13)
        .padding(.vertical, 13)
        .accessibilityElement(children: .combine)
    }
}

/// A row of figures, ruled apart like the cells of the live grid.
struct FigureStrip<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        Panel(inset: false) {
            HStack(spacing: 0) { content }
        }
    }
}

/// A divider between two figures in a strip.
struct CellRule: View {
    var body: some View {
        Rectangle().fill(Theme.hairline).frame(width: 1)
    }
}

/// Where the vehicle actually went, inside what the signal is able to report.
///
/// The track is the signal's own plausible range, which is declared beside the signal in `SignalDef`
/// rather than invented here; the bar is the span the readings covered, and the notch is their mean.
/// A signal with no declared range gets no bar: a span drawn against its own extremes would fill the
/// width whatever the car did, which is a picture that says nothing.
struct RangeBar: View {
    let lo: Double
    let hi: Double
    let low: Double
    let high: Double
    var mean: Double?
    var tone: Color = Theme.signalFill

    var body: some View {
        GeometryReader { p in
            let span = max(hi - lo, 0.000_1)
            let x = { (v: Double) in
                CGFloat((Swift.min(Swift.max(v, lo), hi) - lo) / span) * p.size.width
            }
            let start = x(low)
            ZStack(alignment: .leading) {
                Rectangle().fill(Theme.raised)
                // At least two points wide, so a signal that never moved is still visible as a mark
                // rather than disappearing into the track.
                Rectangle().fill(tone)
                    .frame(width: Swift.max(x(high) - start, 2))
                    .offset(x: start)
                if let mean {
                    Rectangle().fill(Theme.ink)
                        .frame(width: 2)
                        .offset(x: Swift.min(Swift.max(x(mean) - 1, 0), p.size.width - 2))
                }
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

/// A screen's scrolling content: held to a readable width, and centred in the glass when it is
/// shorter than the screen.
///
/// A phone screen is always full, so a phone layout never had to answer what happens when the content
/// runs out. On a tablet it runs out constantly, and a plain ScrollView answers by hanging everything
/// from the top and leaving two thirds of the glass empty — which reads as a broken screen rather than
/// a short one. Centring it makes the same content read as a panel that is simply not very tall.
struct ScreenScroll<Content: View>: View {
    var limit: CGFloat = Theme.measure
    /// Where short content sits on a wide screen. Ignored on a phone, which always hangs from the top:
    /// a phone screen is nearly always full, and centring the one screen that is not pushes the content
    /// down past the header into the middle of the glass, which reads as a bug rather than a layout.
    var wideAlignment: Alignment = .center
    @ViewBuilder var content: Content

    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                content
                    .frame(maxWidth: limit)
                    .frame(maxWidth: .infinity,
                           minHeight: geo.size.height,
                           alignment: width == .regular ? wideAlignment : .top)
            }
        }
    }
}

