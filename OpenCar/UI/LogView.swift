import SwiftUI

/// Everything that went over the wire. On a real car this is the difference between "the app is broken" and
/// "the adapter answered something odd", so it is a first-class screen, not a debug menu.
struct LogView: View {
    @EnvironmentObject var session: VehicleSession
    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                FieldLabel(text: "ADAPTER TRAFFIC", tone: Theme.ink)
                Spacer()
                Button {
                    UIPasteboard.general.string = session.log.asText
                    copied = true
                } label: {
                    Label(copied ? "copied" : "copy",
                          systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.text(.footnote, .semibold))
                        .foregroundStyle(copied ? Theme.verified : Theme.signal)
                }
                .frame(minHeight: 36)
            }
            .padding(.horizontal, Theme.page)
            .padding(.vertical, 11)
            .background(Theme.surface)
            .overlay(Rule(strong: true), alignment: .bottom)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(session.log.lines) { line in
                            HStack(alignment: .top, spacing: 8) {
                                Text(line.direction.rawValue)
                                    .font(.data(.caption2, .medium))
                                    .foregroundStyle(tone(line.direction))
                                    .frame(width: 34, alignment: .leading)
                                Text(line.text)
                                    .font(.data(.caption))
                                    .foregroundStyle(line.direction == .error ? Theme.alert : Theme.ink)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                            .id(line.id)
                        }
                    }
                    .padding(14)
                    // Wider than prose, like the readings grid: this is a dump of frames, and width
                    // buys more of the exchange on screen rather than a longer line to read across.
                    .readable(Theme.gridMeasure)
                }
                .onChange(of: session.log.lines.count) {
                    if let last = session.log.lines.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
        }
        .background(Theme.base)
    }

    private func tone(_ d: TrafficLine.Direction) -> Color {
        switch d {
        case .tx: return Theme.signal
        case .rx: return Theme.verified
        case .info: return Theme.inkSecondary
        case .error: return Theme.alert
        }
    }
}
