import SwiftUI

/// Everything that went over the wire. On a real car this is the difference between "the app is broken" and
/// "the adapter answered something odd", so it is a first-class screen, not a debug menu.
struct LogView: View {
    @EnvironmentObject var session: VehicleSession
    @State private var copied = false

    var body: some View {
        ZStack {
            Theme.chassis.ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    Text("ADAPTER TRAFFIC")
                        .font(.system(size: 14, weight: .semibold, design: .monospaced))
                        .tracking(2)
                    Spacer()
                    Button {
                        UIPasteboard.general.string = session.log.asText
                        copied = true
                    } label: {
                        Text(copied ? "copied" : "copy").silkscreen()
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Theme.panel)
                .overlay(Rectangle().fill(Theme.hairline).frame(height: 1), alignment: .bottom)

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 3) {
                            ForEach(session.log.lines) { line in
                                HStack(alignment: .top, spacing: 8) {
                                    Text(line.direction.rawValue)
                                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                                        .foregroundStyle(tone(line.direction))
                                        .frame(width: 32, alignment: .leading)
                                    Text(line.text)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(line.direction == .error ? Theme.alert : Theme.ink)
                                        .textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 0)
                                }
                                .id(line.id)
                            }
                        }
                        .padding(14)
                    }
                    .onChange(of: session.log.lines.count) {
                        if let last = session.log.lines.last { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
            }
        }
    }

    private func tone(_ d: TrafficLine.Direction) -> Color {
        switch d {
        case .tx: return Theme.signal
        case .rx: return Theme.verified
        case .info: return Theme.muted
        case .error: return Theme.alert
        }
    }
}
