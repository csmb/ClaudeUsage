import SwiftUI
import Charts
import Combine

/// Main popover content: usage cards + countdown timers + footer.
struct PopoverView: View {

    @EnvironmentObject private var state:    AppState
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var clock:    PopoverClock
    @Environment(\.openSettings) private var openSettings

    private var now: Date { clock.now }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let response = state.usageResponse {
                usageCards(response)
            } else if state.isLoading {
                loadingView
            } else {
                emptyView
            }
            if let err = state.error {
                errorBanner(err)
            }
        }
        .padding(16)
        .frame(minWidth: 300, idealWidth: 340, maxWidth: 500)
        .onAppear {
            // Screenshot runs open Settings through the same path as the gear
            // button, which is the only one SwiftUI reliably answers.
            if DemoMode.current?.includeSettings == true { openSettings() }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack {
            Button {
                if let url = URL(string: "https://claude.ai/settings/usage") {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                Text("Claude Usage")
                    .font(.headline)
            }
            .buttonStyle(.plain)
            .help("Open usage in browser")
            Spacer()
            if let status = state.statusLine(at: now) {
                Text(status.text)
                    .font(.caption2)
                    .foregroundColor(status.isWarning ? .orange : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Button {
                Task { await state.refresh() }
            } label: {
                if state.isLoading {
                    SpinnerView(size: 12)
                } else if state.canRefresh {
                    Image(systemName: "arrow.clockwise")
                        .imageScale(.small)
                } else {
                    Text("\(state.cooldownRemaining)s")
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(.secondary)
                }
            }
            .buttonStyle(.plain)
            .disabled(state.isLoading || !state.canRefresh)
            .help(state.canRefresh ? "Refresh now" : "Wait \(state.cooldownRemaining)s before refreshing")

            Button {
                openSettings()
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Image(systemName: "gear")
                    .imageScale(.small)
            }
            .buttonStyle(.plain)
            .help("Settings")
        }
    }

    // MARK: - Usage Cards

    private func usageCards(_ response: UsageResponse) -> some View {
        VStack(spacing: 8) {
            if let w = response.fiveHour?.asOf(now) {
                let lastHourData = chartPoints(field: \.fiveHourPct, hours: 1)
                if lastHourData.count >= 2 {
                    let used = UsageDelta.consumed(lastHourData.map(\.pct))
                    UsageCard(
                        label:         "Last Hour",
                        window:        w,
                        now:           now,
                        chartData:     lastHourData,
                        windowHours:   1,
                        showCountdown: false,
                        headline:      "+\(Int(used.rounded()))%",
                        headlineHelp:  "Share of the 5-hour limit used in the last hour"
                    )
                }
                UsageCard(
                    label:       "5 Hour Window",
                    window:      w,
                    now:         now,
                    chartData:   chartPoints(field: \.fiveHourPct, hours: 5),
                    windowHours: 5
                )
            }
            if let w = response.sevenDay?.asOf(now) {
                UsageCard(
                    label:       "7 Day Window",
                    window:      w,
                    now:         now,
                    chartData:   chartPoints(field: \.sevenDayPct, hours: 168),
                    windowHours: 168,
                    surface:     (
                        slices:    SurfaceStack.slices(
                            from:  state.usageHistory,
                            since: now.addingTimeInterval(-168 * 3600)
                        ),
                        breakdown: response.sevenDayBreakdown
                    )
                )
            }
            if let w = response.sevenDayOpus?.asOf(now) {
                UsageCard(
                    label:       "Opus (7 Day)",
                    window:      w,
                    now:         now,
                    chartData:   chartPoints(field: \.sevenDayOpusPct, hours: 168),
                    windowHours: 168
                )
            }
        }
    }

    /// The last `hours` of one field, each point tagged with the start of its
    /// unbroken run (see ChartGaps). Runs are found over the whole history,
    /// before the cut, so series keys never follow the clock. Points without
    /// a value are left out rather than drawn as 0.
    private func chartPoints(
        field: KeyPath<UsageDataPoint, Double?>,
        hours: Double
    ) -> [ChartPoint] {
        let cutoff = now.addingTimeInterval(-hours * 3600)
        let valued = state.usageHistory.compactMap { pt in
            pt[keyPath: field].map { (timestamp: pt.timestamp, pct: $0) }
        }
        let starts = ChartGaps.runStarts(valued.map(\.timestamp))
        return zip(valued, starts)
            .filter { $0.0.timestamp >= cutoff }
            .map { (timestamp: $0.0.timestamp, pct: $0.0.pct, segment: $0.1) }
    }

    // MARK: - States

    private var loadingView: some View {
        HStack {
            Spacer()
            VStack(spacing: 8) {
                SpinnerView(size: 20)
                Text("Loading usage data…")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 20)
    }

    private var emptyView: some View {
        Text("No data yet. Checking…")
            .font(.caption)
            .foregroundColor(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
                .imageScale(.small)
            Text(message)
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(3)
        }
        .padding(8)
        .background(Color.orange.opacity(0.1))
        .cornerRadius(6)
    }

}

// MARK: - UsageCard

/// One history value, with the start of its unbroken run as its series key.
typealias ChartPoint = (timestamp: Date, pct: Double, segment: Date)

struct UsageCard: View {

    let label:         String
    let window:        UsageWindow
    let now:           Date
    let chartData:     [ChartPoint]
    let windowHours:   Double
    var showCountdown: Bool = true
    /// Replaces the window's percentage in the header (the Last Hour card
    /// shows usage over the hour instead).
    var headline:      String? = nil
    var headlineHelp:  String? = nil
    /// Only the 7 Day card passes this; it enables the Total / By surface toggle.
    var surface: (slices: [SurfaceSlice], breakdown: SevenDayBreakdown?)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var settings: AppSettings

    private var canShowSurfaces: Bool { surface?.breakdown != nil }

    private var showsSurfaces: Bool {
        SevenDayChartMode.effective(saved: settings.sevenDayChartMode, hasBreakdown: canShowSurfaces) == .bySurface
    }

    private var level: UtilizationLevel { UtilizationLevel(fraction: window.fraction) }

    private var accentColor: Color {
        let dark = colorScheme == .dark
        switch level {
        case .low:
            return dark ? Color(red: 0.133, green: 0.773, blue: 0.369)
                        : Color(red: 0.086, green: 0.396, blue: 0.204)
        case .medium:
            return dark ? Color(red: 0.984, green: 0.749, blue: 0.141)
                        : Color(red: 0.573, green: 0.251, blue: 0.055)
        case .high:
            return dark ? Color(red: 0.984, green: 0.573, blue: 0.235)
                        : Color(red: 0.604, green: 0.204, blue: 0.071)
        case .critical:
            return dark ? Color(red: 0.973, green: 0.443, blue: 0.443)
                        : Color(red: 0.600, green: 0.106, blue: 0.106)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(label)
                    .font(.subheadline)
                    .fontWeight(.medium)
                Spacer()
                if canShowSurfaces {
                    Picker("", selection: $settings.sevenDayChartMode) {
                        Text("Total").tag(SevenDayChartMode.total)
                        Text("By surface").tag(SevenDayChartMode.bySurface)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.mini)
                    .fixedSize()
                }
                Text(headline ?? "\(window.percent)%")
                    .font(.subheadline.monospacedDigit())
                    .foregroundColor(accentColor)
                    .help(headlineHelp ?? "")
            }

            if showsSurfaces, let surface {
                SurfaceChartView(
                    slices:      surface.slices,
                    breakdown:   surface.breakdown,
                    domainStart: now.addingTimeInterval(-windowHours * 3600),
                    domainEnd:   now,
                    height:      60
                )
            } else {
                usageChart
            }

            if showCountdown {
                HStack {
                    Spacer()
                    if let reset = window.resetsAt {
                        CountdownView(targetDate: reset, now: now)
                    }
                }
            }
        }
        .padding(10)
        .background(Color(NSColor.controlBackgroundColor))
        .cornerRadius(8)
    }

    // MARK: - Time-Series Chart

    @ViewBuilder
    private var usageChart: some View {
        if chartData.isEmpty {
            Text("No history yet — data accumulates as the app polls.")
                .font(.caption2)
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
                .frame(height: 60)
        } else {
            UsageChartView(
                data: chartData,
                domainStart: now.addingTimeInterval(-windowHours * 3600),
                domainEnd: now,
                accentColor: accentColor,
                height: 60,
                windowHours: windowHours,
                compact: windowHours <= 1
            )
        }
    }
}

// MARK: - UsageChartView

struct UsageChartView: View {

    let data: [ChartPoint]
    let domainStart: Date
    let domainEnd: Date
    let accentColor: Color
    let height: CGFloat
    let windowHours: Double
    let compact: Bool

    @State private var hoverInfo: (date: Date, value: Double)?

    /// Where the last-hour chart ends. Its axis is labelled from now ("now",
    /// "15m"…), and the popover redraws every second, so drawn on the clock
    /// its tick values would all be new each second. Swift Charts keeps the
    /// views it makes for every axis value it has shown, which grew memory by
    /// about 0.5 GB an hour until SwiftUI aborted. Drawn against this fixed
    /// instant, its scale and ticks never change; only the points move.
    private static let pinnedEnd = Date(timeIntervalSinceReferenceDate: 0)

    private var labelledFromNow: Bool { windowHours <= 1 }

    /// Where the chart draws `date`.
    func plotted(_ date: Date) -> Date {
        labelledFromNow ? Self.pinnedEnd.addingTimeInterval(date.timeIntervalSince(domainEnd)) : date
    }

    var xDomain: ClosedRange<Date> {
        guard labelledFromNow else { return domainStart...domainEnd }
        return Self.pinnedEnd.addingTimeInterval(-windowHours * 3600)...Self.pinnedEnd
    }

    /// The last-hour chart's ticks: now, then every 15 minutes back to an hour ago.
    var hourTicks: [Date] {
        stride(from: 0.0, through: 60, by: 15).map { xDomain.upperBound.addingTimeInterval(-$0 * 60) }
    }

    private var usageGradient: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: .green, location: 0),
                .init(color: .yellow, location: 0.5),
                .init(color: .orange, location: 0.75),
                .init(color: .red, location: 1.0),
            ],
            startPoint: .bottom,
            endPoint: .top
        )
    }

    /// "31.3%", or "32%" when the value is whole to one decimal.
    static func hoverLabel(_ value: Double) -> String {
        let tenths = (value * 10).rounded() / 10
        return tenths == tenths.rounded() ? "\(Int(tenths))%" : String(format: "%.1f%%", tenths)
    }

    private static func colorForPct(_ pct: Double) -> Color {
        let t = min(max(pct / 100.0, 0), 1)
        if t < 0.5 {
            return Color.green.mix(with: .yellow, by: t / 0.5)
        } else if t < 0.75 {
            return Color.yellow.mix(with: .orange, by: (t - 0.5) / 0.25)
        } else {
            return Color.orange.mix(with: .red, by: (t - 0.75) / 0.25)
        }
    }

    var body: some View {
        if data.isEmpty {
            Text("No history yet")
                .font(.caption2)
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
                .frame(height: height)
        } else {
            baseChart
                .chartYAxis {
                    AxisMarks(values: [0, 50, 100]) { value in
                        AxisValueLabel {
                            if let v = value.as(Int.self) {
                                Text("\(v)%").font(.caption2)
                            }
                        }
                        AxisGridLine().foregroundStyle(Color.secondary.opacity(0.2))
                    }
                }
                .frame(height: height)
        }
    }

    private var baseChart: some View {
        Chart {
            ForEach(data, id: \.timestamp) { point in
                // A series per unbroken run, so gaps stay gaps. Monotone
                // curves never overshoot the data, unlike Catmull-Rom, which
                // bulged above and below a reset cliff.
                AreaMark(
                    x: .value("Time", plotted(point.timestamp)),
                    y: .value("Usage %", point.pct),
                    series: .value("Run", point.segment)
                )
                .foregroundStyle(usageGradient.opacity(0.2))
                .interpolationMethod(.monotone)

                LineMark(
                    x: .value("Time", plotted(point.timestamp)),
                    y: .value("Usage %", point.pct),
                    series: .value("Run", point.segment)
                )
                .foregroundStyle(usageGradient)
                .interpolationMethod(.monotone)
            }

            if let latest = data.last {
                PointMark(
                    x: .value("Time", plotted(latest.timestamp)),
                    y: .value("Usage %", latest.pct)
                )
                .foregroundStyle(Self.colorForPct(latest.pct))
                .symbolSize(30)
            }

            if let hover = hoverInfo {
                RuleMark(x: .value("Hover", plotted(hover.date)))
                    .foregroundStyle(Color.secondary.opacity(0.3))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                PointMark(
                    x: .value("Time", plotted(hover.date)),
                    y: .value("Usage %", hover.value)
                )
                .foregroundStyle(Self.colorForPct(hover.value))
                .symbolSize(40)
                .annotation(position: hover.value > 75 ? .bottom : .top) {
                    Text(Self.hoverLabel(hover.value))
                        .font(.caption2.monospacedDigit().bold())
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(Color(NSColor.controlBackgroundColor))
                        .cornerRadius(3)
                        .shadow(color: .black.opacity(0.1), radius: 1)
                }
            }
        }
        .chartYScale(domain: 0...100)
        .chartXScale(domain: xDomain)
        .chartXAxis {
            if labelledFromNow {
                AxisMarks(values: hourTicks) { value in
                    AxisValueLabel {
                        if let date = value.as(Date.self) {
                            let mins = Int(xDomain.upperBound.timeIntervalSince(date) / 60)
                            Text(mins == 0 ? "now" : mins == 60 ? "1h" : "\(mins)m")
                                .font(.caption2)
                        }
                    }
                    AxisGridLine().foregroundStyle(Color.secondary.opacity(0.2))
                }
            } else if windowHours <= 24 {
                AxisMarks(preset: .automatic, values: .automatic(desiredCount: 4)) { value in
                    AxisValueLabel {
                        if let date = value.as(Date.self) {
                            let hour = Calendar.current.component(.hour, from: date)
                            let h12 = hour == 0 ? 12 : (hour > 12 ? hour - 12 : hour)
                            let ap = hour < 12 ? "a" : "p"
                            Text("\(h12)\(ap)")
                                .font(.caption2)
                        }
                    }
                    AxisGridLine().foregroundStyle(Color.secondary.opacity(0.2))
                }
            } else {
                AxisMarks(preset: .automatic, values: .automatic(desiredCount: 4)) { _ in
                    AxisValueLabel(format: .dateTime.month().day())
                        .font(.caption2)
                    AxisGridLine().foregroundStyle(Color.secondary.opacity(0.2))
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { _ in
                Rectangle()
                    .fill(.clear)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            guard let date: Date = proxy.value(atX: location.x) else {
                                hoverInfo = nil
                                return
                            }
                            guard let nearest = data.min(by: {
                                abs(plotted($0.timestamp).timeIntervalSince(date)) < abs(plotted($1.timestamp).timeIntervalSince(date))
                            }) else {
                                hoverInfo = nil
                                return
                            }
                            hoverInfo = (date: nearest.timestamp, value: nearest.pct)
                        case .ended:
                            hoverInfo = nil
                        }
                    }
            }
        }
    }
}


// MARK: - SurfaceChartView

extension SurfaceStack {
    private static let knownColors: [String: Color] = [
        "claude_code": .teal, "chat": .blue, "cowork": .purple,
        "claude_duet": .orange, "other": .gray,
    ]
    private static let spareColors: [Color] = [.pink, .indigo, .mint, .brown]

    /// Fixed colours for known surfaces; unknown ones cycle through spares in
    /// the order given, so pass keys through `ordered` first.
    static func colors(for orderedKeys: [String]) -> [String: Color] {
        var result: [String: Color] = [:]
        var spare = 0
        for key in orderedKeys {
            if let c = knownColors[key] {
                result[key] = c
            } else {
                result[key] = spareColors[spare % spareColors.count]
                spare += 1
            }
        }
        return result
    }
}

/// The 7 Day card's "By surface" view: each surface's share of the weekly
/// limit, stacked, plus a legend of the current split.
struct SurfaceChartView: View {

    let slices:      [SurfaceSlice]
    let breakdown:   SevenDayBreakdown?
    let domainStart: Date
    let domainEnd:   Date
    let height:      CGFloat

    @State private var hoverTime: Date?

    private var keys: [String] {
        SurfaceStack.ordered(slices.map(\.key) + (breakdown?.rows.map(\.key) ?? []))
    }

    private var timestamps: [Date] {
        var seen = Set<Date>()
        return slices.map(\.timestamp).filter { seen.insert($0).inserted }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if timestamps.count < 2 {
                Text("Collecting per-surface data. It fills in as the app polls.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .frame(height: height)
            } else {
                chart.frame(height: height)
            }
            if let breakdown {
                legend(breakdown)
            }
        }
    }

    private var chart: some View {
        let keys = self.keys
        let colors = SurfaceStack.colors(for: keys)
        return Chart {
            ForEach(slices) { s in
                // A series per surface per unbroken run, so gaps stay gaps.
                // Linear, so stacked layers can't cross between samples.
                AreaMark(
                    x: .value("Time", s.timestamp),
                    y: .value("Usage %", s.value),
                    series: .value("Series", "\(s.segment)-\(s.key)"),
                    stacking: .standard
                )
                .foregroundStyle(by: .value("Surface", s.key))
                .interpolationMethod(.linear)
            }
            if let t = hoverTime {
                RuleMark(x: .value("Hover", t))
                    .foregroundStyle(Color.secondary.opacity(0.3))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .annotation(position: .top, alignment: Self.annotationAlignment(for: t, in: domainStart...domainEnd), spacing: 0) {
                        Text(hoverText(at: t))
                            .font(.caption2.monospacedDigit().bold())
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .background(Color(NSColor.controlBackgroundColor))
                            .cornerRadius(3)
                            .shadow(color: .black.opacity(0.1), radius: 1)
                    }
            }
        }
        .chartForegroundStyleScale(domain: keys, range: keys.map { colors[$0] ?? .gray })
        .chartLegend(.hidden)
        .chartYScale(domain: 0...100)
        .chartXScale(domain: domainStart...domainEnd)
        .chartYAxis {
            AxisMarks(values: [0, 50, 100]) { value in
                AxisValueLabel {
                    if let v = value.as(Int.self) {
                        Text("\(v)%").font(.caption2)
                    }
                }
                AxisGridLine().foregroundStyle(Color.secondary.opacity(0.2))
            }
        }
        .chartXAxis {
            AxisMarks(preset: .automatic, values: .automatic(desiredCount: 4)) { _ in
                AxisValueLabel(format: .dateTime.month().day())
                    .font(.caption2)
                AxisGridLine().foregroundStyle(Color.secondary.opacity(0.2))
            }
        }
        .chartOverlay { proxy in
            GeometryReader { _ in
                Rectangle()
                    .fill(.clear)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            guard let date: Date = proxy.value(atX: location.x) else {
                                hoverTime = nil
                                return
                            }
                            hoverTime = timestamps.min {
                                abs($0.timeIntervalSince(date)) < abs($1.timeIntervalSince(date))
                            }
                        case .ended:
                            hoverTime = nil
                        }
                    }
            }
        }
    }

    /// The label is wider than half the card, so it opens away from the
    /// nearer edge instead of centring on the rule and clipping.
    static func annotationAlignment(for t: Date, in domain: ClosedRange<Date>) -> Alignment {
        let mid = domain.lowerBound.addingTimeInterval(domain.upperBound.timeIntervalSince(domain.lowerBound) / 2)
        return t < mid ? .leading : .trailing
    }

    /// "7% · Duet 4.7 · Chats 0.9 …" for the bucket at `t`.
    private func hoverText(at t: Date) -> String {
        let here = slices.filter { $0.timestamp == t }
        let total = here.map(\.value).reduce(0, +)
        let parts = here.filter { $0.value > 0 }.map {
            "\(SurfaceStack.shortName(for: $0.key, in: breakdown)) \(String(format: "%.1f", $0.value))"
        }
        return (["\(Int(total.rounded()))%"] + parts).joined(separator: " · ")
    }

    private func legend(_ breakdown: SevenDayBreakdown) -> some View {
        let colors = SurfaceStack.colors(for: keys)
        return LegendLayout(spacing: 8, lineSpacing: 2) {
            ForEach(SurfaceStack.legend(breakdown), id: \.key) { row in
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(colors[row.key] ?? .gray)
                        .frame(width: 7, height: 7)
                    Text(SurfaceStack.legendLabel(row, in: breakdown))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
        }
    }
}

/// Lays children out left to right, wrapping to a new line when full.
struct LegendLayout: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for i in row.indices {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(.unspecified)
            let needed = rows[rows.count - 1].indices.isEmpty ? size.width : rows[rows.count - 1].width + spacing + size.width
            if needed > width, !rows[rows.count - 1].indices.isEmpty {
                rows.append(Row())
            }
            var row = rows[rows.count - 1]
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(i)
            rows[rows.count - 1] = row
        }
        return rows
    }
}

// MARK: - SpinnerView

struct SpinnerView: View {
    let size: CGFloat
    @State private var angle: Double = 0

    var body: some View {
        Image(systemName: "arrow.clockwise")
            .resizable()
            .frame(width: size, height: size)
            .foregroundColor(.secondary)
            .rotationEffect(.degrees(angle))
            .onAppear {
                withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) {
                    angle = 360
                }
            }
    }
}

// MARK: - CountdownView

struct CountdownView: View {

    let targetDate: Date
    let now:        Date

    private var remaining: TimeInterval { targetDate.timeIntervalSince(now) }

    var body: some View {
        if remaining > 0 {
            Text("Resets in \(formatted)")
                .font(.caption2)
                .foregroundColor(.secondary)
        } else {
            Text("Reset pending…")
                .font(.caption2)
                .foregroundColor(.secondary)
        }
    }

    private var formatted: String {
        let total = Int(remaining)
        let days  = total / 86400
        let hours = (total % 86400) / 3600
        let mins  = (total % 3600) / 60
        let secs  = total % 60
        if days > 0 {
            return "\(days)d \(hours)h \(mins)m"
        } else if hours > 0 {
            return mins > 0 ? "\(hours)h \(mins)m" : "\(hours)h"
        } else if mins > 0 {
            return secs > 0 ? "\(mins)m \(secs)s" : "\(mins)m"
        } else {
            return "\(secs)s"
        }
    }
}
