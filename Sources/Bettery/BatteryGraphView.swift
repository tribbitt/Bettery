import SwiftUI
import Charts

// A small form of the "Battery Level" chart in System Settings > Battery. The bars, lines
// and marks keep Apple's size in points, so the menu shows fewer of them: one bar for
// 30 minutes (Apple: 15) and one hour mark for 6 hours (Apple: 3). The rules and colors
// come from the macOS 27 settings extension (PowerPreferences.appex).

// MARK: - Chart data

struct BatteryChart: Equatable {
    enum BarKind { case normal, low, charging, saver, sleep }

    struct Bar: Equatable {
        let slot: Int
        let level: Double
        let kind: BarKind
    }

    struct HourMark: Equatable {
        let date: Date
        let label: String
        let isMidnight: Bool
    }

    static let slotCount = 48
    static let slotLength: TimeInterval = 30 * 60
    static let duration = Double(slotCount) * slotLength
    private static let lowLevel = 10.0
    // Apple fills up to 3 hours without data and leaves longer gaps empty.
    private static let maxFilledSlots = 6
    // After a longer gap the app was not running or the Mac was asleep. The history has a
    // live sample every 65 seconds or more often.
    private static let maxLiveTime: TimeInterval = 70
    // A slow charger needs 20 minutes for 1%.
    private static let maxTimePerPercent: TimeInterval = 45 * 60
    // A gap this short is too narrow to see.
    private static let maxHiddenGap: TimeInterval = 15 * 60
    // The log gives mean levels, and those of a held battery go up and down by less than 1.
    // Not exactly 1, because of rounding errors.
    private static let minRise = 0.99

    let start: Date
    let bars: [Bar]
    let charging: [DateInterval]
    let hourMarks: [HourMark]

    init(samples: [BatterySample], sleep: [SleepInterval], end: Date) {
        start = end.addingTimeInterval(-Self.duration)
        charging = Self.chargingIntervals(samples: samples, start: start, end: end)
        bars = Self.bars(samples: samples, charging: charging,
                         sleep: sleep.map { DateInterval(start: $0.start, end: max($0.start, $0.end)) }, start: start)
        hourMarks = Self.hourMarks(start: start)
    }

    // The chart ends at the next clock hour that is a multiple of 3, as Apple's does. The
    // last hour mark is then always far enough from the edge for its label.
    static func end(for now: Date, calendar: Calendar = .current) -> Date {
        let hour = calendar.component(.hour, from: now)
        var parts = calendar.dateComponents([.year, .month, .day], from: now)
        parts.hour = hour + 3 - hour % 3
        return calendar.date(from: parts) ?? now
    }

    var end: Date { start.addingTimeInterval(Self.duration) }

    func slotRange(_ bar: Bar) -> Range<Date> {
        let from = start.addingTimeInterval(Double(bar.slot) * Self.slotLength)
        return from ..< from.addingTimeInterval(Self.slotLength)
    }

    // The bar shows the mean level. A low level must not disappear in the mean, so one low
    // sample is enough for red. Charging, sleep and Low Power Mode need more than half of the
    // bar. Charging comes before sleep, so the bars match the charging strip below them.
    // A sample counts for the time until the next one, because they are not evenly spaced.
    private static func bars(samples: [BatterySample], charging: [DateInterval], sleep: [DateInterval],
                             start: Date) -> [Bar] {
        struct Slot { var sum = 0.0, time = 0.0, saverTime = 0.0, low = false }
        var slots = [Slot](repeating: Slot(), count: slotCount)
        for (n, sample) in samples.enumerated() {
            let offset = sample.timestamp.timeIntervalSince(start)
            guard offset >= 0, offset < duration else { continue }
            let i = Int(offset / slotLength)
            let gap = n + 1 < samples.count ? samples[n + 1].timestamp.timeIntervalSince(sample.timestamp) : .infinity
            let time = min(max(gap, 1), sample.source == .live ? maxLiveTime : PmsetLogParser.slotLength)
            slots[i].sum += sample.percentage * time
            slots[i].time += time
            slots[i].saverTime += sample.state == .saverOn ? time : 0
            slots[i].low = slots[i].low || sample.percentage <= lowLevel
        }

        func isMostly(in intervals: [DateInterval], _ slot: Int) -> Bool {
            let bar = DateInterval(start: start.addingTimeInterval(Double(slot) * slotLength), duration: slotLength)
            return intervals.reduce(0) { $0 + ($1.intersection(with: bar)?.duration ?? 0) } * 2 > slotLength
        }
        func kind(_ slot: Int, low: Bool, saver: Bool) -> BarKind {
            if low { return .low }
            if isMostly(in: charging, slot) { return .charging }
            if isMostly(in: sleep, slot) { return .sleep }
            return saver ? .saver : .normal
        }

        var bars: [Bar] = []
        for (i, slot) in slots.enumerated() where slot.time > 0 {
            // The small addition keeps 28.999999999999996 from becoming 28.
            let level = min(slot.sum / slot.time + 1e-6, 100).rounded(.down)
            if let previous = bars.last, (2...maxFilledSlots + 1).contains(i - previous.slot) {
                let step = (level - previous.level) / Double(i - previous.slot)
                for missing in previous.slot + 1 ..< i {
                    let level = (previous.level + step * Double(missing - previous.slot)).rounded(.down)
                    bars.append(Bar(slot: missing, level: level,
                                    kind: kind(missing, low: level <= lowLevel, saver: false)))
                }
            }
            bars.append(Bar(slot: i, level: level,
                            kind: kind(i, low: slot.low, saver: slot.saverTime * 2 > slot.time)))
        }
        return bars
    }

    // Apple marks the time the battery takes charge. A sample only says that the power
    // adapter is connected, so charging stops at the last rise of the level: a full
    // battery, or one held at a charge limit, gets no mark.
    private static func chargingIntervals(samples: [BatterySample], start: Date, end: Date) -> [DateInterval] {
        var intervals: [DateInterval] = []
        var begin: Date?
        var lastRise = start
        var level = 0.0     // the next rise counts from here
        func close() {
            defer { begin = nil }
            guard let begin, lastRise > begin else { return }
            if let last = intervals.last, begin.timeIntervalSince(last.end) < maxHiddenGap {
                intervals[intervals.count - 1].end = lastRise
            } else {
                intervals.append(DateInterval(start: begin, end: lastRise))
            }
        }

        var previous: BatterySample?
        for sample in samples where start <= sample.timestamp && sample.timestamp <= end {
            defer { previous = sample }
            guard sample.state == .charging else {
                close()
                continue
            }
            // After a gap without samples nobody knows when the battery took charge.
            guard let previous, previous.state == .charging,
                  sample.timestamp.timeIntervalSince(previous.timestamp) <= maxTimePerPercent else {
                close()
                begin = sample.timestamp
                lastRise = sample.timestamp
                level = sample.percentage
                continue
            }
            if sample.percentage >= level + minRise {
                if begin == nil { begin = previous.timestamp }
                lastRise = sample.timestamp
                level = sample.percentage
            } else {
                level = min(level, sample.percentage)
                if sample.timestamp.timeIntervalSince(lastRise) > maxTimePerPercent { close() }
            }
            if sample.percentage >= 100 { close() }
        }
        close()
        return intervals
    }

    static func hourMarks(start: Date, locale: Locale = .autoupdatingCurrent) -> [HourMark] {
        let uses24Hours = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: locale)?
            .contains(where: { "Hk".contains($0) }) ?? true
        let short = DateFormatter()
        short.locale = locale
        short.dateFormat = uses24Hours ? "HH" : "h"
        let long = DateFormatter()
        long.locale = locale
        // With 24 hours, "00" and "12" need no more text.
        if uses24Hours { long.dateFormat = "HH" } else { long.setLocalizedDateFormatFromTemplate("ja") }
        // Apple writes "12 A" and "12 P" in English.
        if locale.identifier.hasPrefix("en") {
            long.amSymbol = "A"
            long.pmSymbol = "P"
        }

        // Each real hour is tested, so a clock change moves the marks to the right place.
        return (0..<24).compactMap { i in
            let date = start.addingTimeInterval(Double(i) * 3600)
            let hour = Calendar.current.component(.hour, from: date)
            guard hour % 6 == 0 else { return nil }
            return HourMark(date: date,
                            label: (hour % 12 == 0 ? long : short).string(from: date),
                            isMidnight: hour == 0)
        }
    }
}

// MARK: - View

struct BatteryGraphView: View {
    @ObservedObject var history: BatteryHistory
    @ObservedObject var settings: Settings

    // @State keeps one instance for the life of the view and hides it from SwiftUI's diffing.
    @State private var cache = ChartCache()

    var body: some View {
        BatteryLevelChart(chart: cache.chart(for: history),
                          normal: settings.graphStandardColor,
                          saver: settings.graphSaverColor,
                          sleep: settings.graphSleepColor,
                          charging: settings.graphChargingColor)
            .equatable()
    }
}

// The body runs again for every Settings and AppState change, but the chart changes only
// with a new sample or a new time window.
private final class ChartCache {
    private struct Key: Equatable {
        let sampleCount: Int
        let lastSample: Date?
        let sleep: [SleepInterval]
        let end: Date
    }
    private var key: Key?
    private var chart: BatteryChart?

    func chart(for history: BatteryHistory) -> BatteryChart {
        let key = Key(sampleCount: history.samples.count,
                      lastSample: history.samples.last?.timestamp,
                      sleep: history.sleepIntervals,
                      end: BatteryChart.end(for: Date()))
        if key == self.key, let chart { return chart }
        let chart = BatteryChart(samples: history.samples, sleep: key.sleep, end: key.end)
        self.key = key
        self.chart = chart
        return chart
    }
}

// Equatable, so .equatable() skips the drawing when nothing in the chart changed.
struct BatteryLevelChart: View, Equatable {
    let chart: BatteryChart
    let normal: Color
    let saver: Color
    let sleep: Color
    let charging: Color

    // Apple's bars are about 3.1 pt wide with a 1 pt gap. Whole and half points stay sharp.
    private static let slotWidth: CGFloat = 4.5
    private static let barWidth: CGFloat = 3.5
    private static let plotWidth = slotWidth * CGFloat(BatteryChart.slotCount)
    private static let plotHeight: CGFloat = 64
    private static let labelInset: CGFloat = 6        // half of the "100%" label is above the plot
    private static let chargingRow: CGFloat = 18      // between the plot and the hour labels
    private static let hourRow: CGFloat = 14
    private static let stripCenter = plotHeight + chargingRow / 2
    private static let stripHeight: CGFloat = 4
    private static let boltWidth: CGFloat = 9
    private static let secondsPerPoint = BatteryChart.duration / plotWidth
    private static let gridColor = Color(nsColor: .tertiaryLabelColor)

    var body: some View {
        Chart {
            chargingAreas
            levels
            chargingStrips
        }
        .chartXScale(domain: chart.start...chart.end)
        .chartYScale(domain: 0...100)
        .chartXAxis { hourAxis }
        .chartYAxis { levelAxis }
        .chartPlotStyle { $0.frame(width: Self.plotWidth, height: Self.plotHeight) }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: Self.plotHeight + Self.chargingRow + Self.hourRow, alignment: .top)
        .padding(.top, Self.labelInset)
        .accessibilityLabel("Battery Level, Last 24 Hours")
    }

    private var levels: some ChartContent {
        ForEach(chart.bars, id: \.slot) { bar in
            BarMark(x: .value("Time", chart.slotRange(bar)),
                    y: .value("Level", bar.level),
                    width: .fixed(Self.barWidth))
                .foregroundStyle(color(bar.kind))
        }
    }

    // Behind the bars. Apple draws them over the bars, which gives a red bar a green tint.
    private var chargingAreas: some ChartContent {
        ForEach(chart.charging, id: \.start) { interval in
            RectangleMark(xStart: .value("Start", interval.start), xEnd: .value("End", interval.end),
                          yStart: 0, yEnd: Self.stripCenter)
                .foregroundStyle(charging.opacity(0.25))
        }
    }

    private var chargingStrips: some ChartContent {
        ForEach(chart.charging, id: \.start) { interval in
            ForEach(strips(of: interval), id: \.start) { strip in
                RectangleMark(xStart: .value("Start", strip.start), xEnd: .value("End", strip.end),
                              yStart: Self.stripCenter - Self.stripHeight / 2,
                              yEnd: Self.stripCenter + Self.stripHeight / 2)
                    .foregroundStyle(charging)
                    .cornerRadius(Self.stripHeight / 2)
            }
            if hasBolt(interval) {
                PointMark(x: .value("Time", interval.start.addingTimeInterval(interval.duration / 2)),
                          y: Self.stripCenter)
                    .symbol {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(charging)
                    }
            }
        }
    }

    // On a shorter strip the bolt leaves only two dots.
    private func hasBolt(_ interval: DateInterval) -> Bool {
        interval.duration > 24 * Self.secondsPerPoint
    }

    private func strips(of interval: DateInterval) -> [DateInterval] {
        guard hasBolt(interval) else { return [interval] }
        let half = (interval.duration - Self.boltWidth * Self.secondsPerPoint) / 2
        return [DateInterval(start: interval.start, duration: half),
                DateInterval(start: interval.end.addingTimeInterval(-half), duration: half)]
    }

    private var hourAxis: some AxisContent {
        AxisMarks(values: chart.hourMarks.map(\.date)) { value in
            let mark = chart.hourMarks[value.index]
            let dash: [CGFloat] = mark.isMidnight ? [] : [2, 2]
            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: dash))
                .foregroundStyle(Self.gridColor)
            AxisTick(length: Self.chargingRow + Self.hourRow, stroke: StrokeStyle(lineWidth: 0.5, dash: dash))
                .foregroundStyle(Self.gridColor)
            AxisValueLabel(anchor: .topLeading, horizontalSpacing: 3, verticalSpacing: Self.chargingRow) {
                Text(mark.label)
            }
            .font(.caption2)
            .foregroundStyle(Color.secondary)
        }
    }

    private var levelAxis: some AxisContent {
        AxisMarks(values: [0.0, 50, 100]) { _ in
            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                .foregroundStyle(Self.gridColor)
            AxisValueLabel(format: FloatingPointFormatStyle<Double>.Percent().scale(1), anchor: .leading, horizontalSpacing: 8)
                .font(.caption2)
                .foregroundStyle(Color.secondary)
        }
    }

    private func color(_ kind: BatteryChart.BarKind) -> Color {
        switch kind {
        case .normal: return normal
        case .low:    return Color(nsColor: .systemRed)
        case .charging: return charging
        case .saver:  return saver
        case .sleep:  return sleep
        }
    }
}
