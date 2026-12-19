import SwiftUI

/// Round gauges (engine speed, speed, coolant, boost) and a bar row under them; a tap opens the last 60 readings,
/// min / max / average, the normal range and the thresholds. Shown only for values the car gives.
struct GaugesSection: View {
    @EnvironmentObject var session: VehicleSession
    @State private var history = Gauges.History()
    @State private var open: Gauges.Spec?

    private var latest: [String: Double] {
        Dictionary(session.readings.map { ($0.key, $0.value) }, uniquingKeysWith: { a, _ in a })
    }

    var body: some View {
        let keys = Set(latest.keys)
        let dials = Gauges.dials.filter { Gauges.available($0, keys: keys) }
        let bars = Gauges.bars.filter { Gauges.available($0, keys: keys) }
        if !dials.isEmpty || !bars.isEmpty {
            VStack(alignment: .leading, spacing: Theme.row) {
                SectionHeader(title: "GAUGES")
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    ForEach(dials) { spec in
                        Button { open = spec } label: { DialView(spec: spec, value: Gauges.value(spec, latest)) }
                            .buttonStyle(.plain)
                    }
                }
                .inset()
                if !bars.isEmpty {
                    VStack(spacing: 8) {
                        ForEach(bars) { spec in
                            Button { open = spec } label: { BarView(spec: spec, value: latest[spec.key]) }
                                .buttonStyle(.plain)
                        }
                    }
                    .inset()
                }
            }
            .onChange(of: session.readings.map(\.at)) { _, _ in record() }
            .onAppear { record() }
            .sheet(item: $open) { spec in
                GaugeDetail(spec: spec, values: history.series(spec.key), now: Gauges.value(spec, latest))
                    .presentationDetents([.medium, .large])
            }
        }
    }

    private func record() {
        var at: [String: Date] = [:]
        for r in session.readings { at[r.key] = r.at }
        let l = latest
        for spec in Gauges.dials + Gauges.bars {
            let src = spec.key == "boost" ? "map" : spec.key
            if let v = Gauges.value(spec, l), let t = at[src] { history.add(spec.key, v, at: t) }
        }
    }
}

private func color(_ level: Gauges.Level) -> Color {
    switch level {
    case .normal: return Theme.verified
    case .warning: return Theme.signal
    case .critical: return Theme.alert
    case .unknown: return Theme.inkTertiary
    }
}

private func format(_ v: Double?, _ digits: Int) -> String {
    guard let v else { return "–" }
    return String(format: "%.\(digits)f", v)
}

/// A 240° dial: track, coloured warning/critical zones, the value arc and a needle.
struct DialView: View {
    let spec: Gauges.Spec
    let value: Double?

    var body: some View {
        let level = Gauges.level(value, spec)
        let f = value.map { Gauges.fraction($0, spec) } ?? 0
        VStack(spacing: 4) {
            ZStack {
                arc(0, 1).stroke(Theme.raised, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                if let w = spec.warn.above {
                    arc(Gauges.fraction(w, spec), spec.critical.above.map { Gauges.fraction($0, spec) } ?? 1)
                        .stroke(Theme.signal.opacity(0.45), lineWidth: 10)
                }
                if let c = spec.critical.above {
                    arc(Gauges.fraction(c, spec), 1).stroke(Theme.alert.opacity(0.6), lineWidth: 10)
                }
                if value != nil {
                    arc(0, f).stroke(color(level), style: StrokeStyle(lineWidth: 10, lineCap: .round))
                        .animation(.easeOut(duration: 0.3), value: f)
                }
                VStack(spacing: 0) {
                    Text(format(value, spec.digits))
                        .font(.data(.title2, .semibold))
                        .foregroundStyle(Theme.ink)
                        .contentTransition(.numericText())
                    Text(spec.unit).font(.data(.caption)).foregroundStyle(Theme.inkSecondary)
                }
                .offset(y: 6)
            }
            .aspectRatio(1.15, contentMode: .fit)
            Text(LocalizedStringKey(spec.nameKey)).font(.text(.footnote, .semibold)).foregroundStyle(Theme.inkSecondary)
        }
        .padding(8)
        .background(Theme.surface)
        .accessibilityElement(children: .combine)
    }

    private func arc(_ f0: Double, _ f1: Double) -> some Shape {
        DialArc(from: f0, to: f1)
    }
}

private struct DialArc: Shape {
    var from: Double
    var to: Double
    var animatableData: AnimatablePair<Double, Double> {
        get { .init(from, to) }
        set { from = newValue.first; to = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let r = min(rect.width, rect.height * 1.15) / 2 - 8
        let c = CGPoint(x: rect.midX, y: rect.midY + r * 0.12)
        var p = Path()
        p.addArc(center: c, radius: r, startAngle: .degrees(150 + 240 * from), endAngle: .degrees(150 + 240 * max(from, to)), clockwise: false)
        return p
    }
}

struct BarView: View {
    let spec: Gauges.Spec
    let value: Double?

    var body: some View {
        let level = Gauges.level(value, spec)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(LocalizedStringKey(spec.nameKey)).font(.text(.footnote)).foregroundStyle(Theme.inkSecondary)
                Spacer()
                Text("\(format(value, spec.digits)) \(spec.unit)").font(.data(.footnote, .semibold)).foregroundStyle(Theme.ink)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.raised)
                    Capsule().fill(color(level))
                        .frame(width: g.size.width * (value.map { Gauges.fraction($0, spec) } ?? 0))
                        .animation(.easeOut(duration: 0.3), value: value)
                }
            }
            .frame(height: 6)
        }
        .accessibilityElement(children: .combine)
    }
}

struct GaugeDetail: View {
    let spec: Gauges.Spec
    let values: [Double]
    let now: Double?

    var body: some View {
        let st = Gauges.stats(values)
        let level = Gauges.level(now, spec)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Chip(text: String(localized: String.LocalizationValue(levelKey(level))), tone: color(level))
                    HStack {
                        stat("GAUGE_MIN", st.min)
                        stat("GAUGE_MAX", st.max)
                        stat("GAUGE_AVG", st.avg)
                        stat("GAUGE_NOW", now)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(String(format: String(localized: "GAUGE_LAST_READINGS"), st.last.count))
                            .font(.text(.footnote)).foregroundStyle(Theme.inkSecondary)
                        Sparkline(values: st.last, spec: spec).frame(height: 90)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        row("GAUGE_NORMAL_RANGE", "\(format(spec.normal.lowerBound, spec.digits)) – \(format(spec.normal.upperBound, spec.digits)) \(spec.unit)")
                        row("GAUGE_WARNING", threshold(spec.warn))
                        row("GAUGE_CRITICAL", threshold(spec.critical))
                    }
                    Text(LocalizedStringKey(spec.aboutKey)).font(.text(.subheadline)).foregroundStyle(Theme.ink)
                    Text("GAUGE_DISCLAIMER").font(.text(.footnote)).foregroundStyle(Theme.inkSecondary)
                }
                .padding(Theme.page)
            }
            .navigationTitle(Text(LocalizedStringKey(spec.nameKey)))
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func levelKey(_ l: Gauges.Level) -> String {
        switch l {
        case .normal: return "GAUGE_LEVEL_NORMAL"
        case .warning: return "GAUGE_LEVEL_WARNING"
        case .critical: return "GAUGE_LEVEL_CRITICAL"
        case .unknown: return "GAUGE_LEVEL_UNKNOWN"
        }
    }

    private func stat(_ key: String, _ v: Double?) -> some View {
        VStack(spacing: 2) {
            Text(LocalizedStringKey(key)).font(.text(.caption2)).foregroundStyle(Theme.inkSecondary)
            Text(format(v, spec.digits)).font(.data(.headline, .semibold)).foregroundStyle(Theme.ink)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Theme.raised)
    }

    private func row(_ key: String, _ value: String) -> some View {
        HStack {
            Text(LocalizedStringKey(key)).font(.text(.subheadline)).foregroundStyle(Theme.inkSecondary)
            Spacer()
            Text(value).font(.data(.subheadline)).foregroundStyle(Theme.ink)
        }
    }

    private func threshold(_ t: Gauges.Threshold) -> String {
        let parts = [t.below.map { "≤ \(format($0, spec.digits)) \(spec.unit)" }, t.above.map { "≥ \(format($0, spec.digits)) \(spec.unit)" }]
        let s = parts.compactMap { $0 }.joined(separator: " · ")
        return s.isEmpty ? "–" : s
    }
}

private struct Sparkline: View {
    let values: [Double]
    let spec: Gauges.Spec

    var body: some View {
        GeometryReader { g in
            if values.count > 1 {
                let lo = min(spec.min, values.min() ?? spec.min), hi = max(spec.max, values.max() ?? spec.max)
                let y = { (v: Double) in g.size.height * (1 - (v - lo) / max(hi - lo, 0.0001)) }
                ZStack {
                    Rectangle().fill(Theme.verified.opacity(0.1))
                        .frame(height: max(0, y(spec.normal.lowerBound) - y(spec.normal.upperBound)))
                        .position(x: g.size.width / 2, y: (y(spec.normal.lowerBound) + y(spec.normal.upperBound)) / 2)
                    Path { p in
                        for (i, v) in values.enumerated() {
                            let pt = CGPoint(x: g.size.width * Double(i) / Double(values.count - 1), y: y(v))
                            i == 0 ? p.move(to: pt) : p.addLine(to: pt)
                        }
                    }
                    .stroke(Theme.signal, lineWidth: 2)
                }
            } else {
                Text(String(format: String(localized: "GAUGE_LAST_READINGS"), values.count))
                    .font(.text(.footnote)).foregroundStyle(Theme.inkTertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.raised)
    }
}
