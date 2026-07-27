import SwiftUI
import AppKit
import ServiceManagement

// MARK: - Battery graph
// Filled area chart colored by battery mode. Consecutive same-state samples
// are merged into one Path per region (one draw call, exact transition x).

// Caches segments() output — ~17k samples + Paths + sleep scan, fine once per
// tick but expensive at SwiftUI's render rate (unrelated toggles invalidate
// the body). Cache key includes only the inputs segments actually depends on.
private final class SegmentCache {
    struct Key: Equatable {
        let samplesCount: Int
        let lastSampleEpoch: TimeInterval?
        let sleepCount: Int
        let width: CGFloat
        let height: CGFloat
        let nowEpoch: TimeInterval
        let stdColor: Color
        let chgColor: Color
        let svrColor: Color
    }
    private var lastKey: Key?
    private var lastValue: [BatteryGraphView.Segment]?

    func get(_ key: Key, _ compute: () -> [BatteryGraphView.Segment]) -> [BatteryGraphView.Segment] {
        if lastKey == key, let lastValue { return lastValue }
        let value = compute()
        lastKey = key
        lastValue = value
        return value
    }
}

struct BatteryGraphView: View {
    @ObservedObject var history: BatteryHistory
    @ObservedObject var settings: Settings

    // Stable across body re-evals — @State holds the same class instance for
    // the lifetime of the view identity. Hidden from SwiftUI's diffing.
    @State private var segCache = SegmentCache()

    private let windowDuration: TimeInterval = 24 * 3600   // 24-hour sliding window

    var body: some View {
        // Pin `now` to the latest sample, not Date() — Party Mode's CA loop
        // re-evals body at 60Hz; without pinning, segments rebuilds every
        // frame (~4% CPU vs ~0.8%). 5-sec lag on a 24h axis is sub-pixel.
        let now         = history.samples.last?.timestamp ?? Date()
        let windowStart = now.addingTimeInterval(-windowDuration)

        return VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geo in
                let segs = segCache.get(SegmentCache.Key(
                    samplesCount: history.samples.count,
                    lastSampleEpoch: history.samples.last?.timestamp.timeIntervalSince1970,
                    sleepCount: history.sleepIntervals.count,
                    width: geo.size.width,
                    height: geo.size.height,
                    nowEpoch: now.timeIntervalSince1970,
                    stdColor: settings.graphStandardColor,
                    chgColor: settings.graphChargingColor,
                    svrColor: settings.graphSaverColor
                )) {
                    segments(width: geo.size.width, height: geo.size.height,
                             windowStart: windowStart, now: now)
                }
                ZStack(alignment: .bottom) {
                    // Horizontal grid at 25 / 50 / 75 %
                    ForEach([0.25, 0.50, 0.75], id: \.self) { frac in
                        let y = geo.size.height * CGFloat(1.0 - frac)
                        Path { p in
                            p.move(to: CGPoint(x: 0, y: y))
                            p.addLine(to: CGPoint(x: geo.size.width, y: y))
                        }
                        .stroke(Color.secondary.opacity(0.15),
                                style: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                    }
                    // Filled area, one path per merged same-color run.
                    ForEach(segs.indices, id: \.self) { i in
                        segs[i].path.fill(segs[i].color)
                    }
                    // Specular highlight along the data line — the "wet" top edge
                    // that sells the glass effect. Sleep segments are excluded
                    // because the gray overlay below would clash with it.
                    Canvas { ctx, size in
                        for seg in segs where !seg.isSleep {
                            ctx.stroke(seg.topEdge,
                                       with: .color(Color.white.opacity(0.55)),
                                       style: StrokeStyle(lineWidth: 0.9, lineJoin: .round))
                        }
                    }
                    // Awake pmset segments: dark crosshatch overlay, clipped to polygon.
                    Canvas { ctx, size in
                        for seg in segs where seg.crosshatched && !seg.isSleep {
                            ctx.drawLayer { layer in
                                layer.clip(to: seg.path)
                                drawDiagonalHatch(in: &layer, size: size,
                                                  color: Color(white: 0.2),
                                                  opacity: 0.55,
                                                  lineWidth: 0.8)
                            }
                        }
                    }
                    // Sleep segments: opaque gray fill + dim-white hatch, clipped
                    // to the polygon so the pattern stops at the data line.
                    Canvas { ctx, size in
                        for seg in segs where seg.isSleep {
                            ctx.fill(seg.path, with: .color(settings.graphSleepColor))
                            ctx.drawLayer { layer in
                                layer.clip(to: seg.path)
                                drawDiagonalHatch(in: &layer, size: size,
                                                  color: Color(white: 0.75),
                                                  opacity: 0.95,
                                                  lineWidth: 0.6)
                            }
                        }
                    }
                }
                .background(Color.primary.opacity(0.04))
            }
            .frame(height: 64)

            GeometryReader { geo in
                xAxisCanvas(width: geo.size.width, windowStart: windowStart, now: now)
            }
            .frame(height: 12)
        }
    }

    // MARK: - Segment computation

    fileprivate struct Segment {
        let color: Color
        let crosshatched: Bool      // true when ≥1 endpoint is a pmset event (macOS history)
        let isSleep: Bool           // true when the segment's midpoint falls inside a sleep interval
        let path: Path
        let topEdge: Path           // just the data-line portion, used for the glass highlight
    }

    // Fallback sleep detector when pmset events are missing (aged off log tail).
    // 5-sec live samples can only gap this wide if the system went down.
    private let liveGapSleepThreshold: TimeInterval = 30 * 60

    private func segments(width: CGFloat, height: CGFloat,
                          windowStart: Date, now: Date) -> [Segment] {
        let samples = history.samples
        guard !samples.isEmpty else { return [] }

        let xFor: (Date)   -> CGFloat = { CGFloat($0.timeIntervalSince(windowStart) / windowDuration) * width }
        let yFor: (Double) -> CGFloat = { (1 - CGFloat($0 / 100.0)) * height }

        let sleepIntervals = combinedSleepIntervals(samples: samples)
        func isSleepAt(_ t: Date) -> Bool {
            sleepIntervals.contains { $0.start <= t && t < $0.end }
        }

        // GOTCHA: merge same-classification links into one polygon — separate
        // adjacent trapezoids would leave hairline anti-aliasing seams.
        struct Run {
            let color: Color
            let crosshatched: Bool
            let isSleep: Bool
            var first: Int
            var last: Int
        }
        var runs: [Run] = []
        for i in 0..<(samples.count - 1) {
            let a = samples[i]
            let b = samples[i + 1]
            // Midpoint classification — avoids splitting tiny boundary slivers.
            let midEpoch = (a.timestamp.timeIntervalSince1970 + b.timestamp.timeIntervalSince1970) / 2
            let mid = Date(timeIntervalSince1970: midEpoch)
            let segIsSleep = isSleepAt(mid)
            // Awake pmset segments crosshatch; sleep gets its own overlay.
            let segCrosshatched = !segIsSleep && (a.source == .event || b.source == .event)
            // pmset history has no recorded state — color by battery delta.
            // Live segments keep the recorded state's color.
            let segColor: Color = segCrosshatched
                ? (b.percentage > a.percentage ? chargingColor : normalColor)
                : stateColor(a.state)
            if !runs.isEmpty,
               runs[runs.count - 1].color == segColor,
               runs[runs.count - 1].crosshatched == segCrosshatched,
               runs[runs.count - 1].isSleep == segIsSleep,
               runs[runs.count - 1].last == i {
                runs[runs.count - 1].last = i + 1
            } else {
                runs.append(Run(color: segColor,
                                crosshatched: segCrosshatched,
                                isSleep: segIsSleep,
                                first: i, last: i + 1))
            }
        }

        var out: [Segment] = []
        for run in runs {
            let pts: [CGPoint] = (run.first...run.last).map {
                CGPoint(x: xFor(samples[$0].timestamp), y: yFor(samples[$0].percentage))
            }
            guard pts.count >= 2 else { continue }
            var path = Path()
            var top = Path()
            path.move(to: CGPoint(x: pts.first!.x, y: height))
            for (idx, p) in pts.enumerated() {
                path.addLine(to: p)
                if idx == 0 { top.move(to: p) } else { top.addLine(to: p) }
            }
            path.addLine(to: CGPoint(x: pts.last!.x, y: height))
            path.closeSubpath()
            out.append(Segment(color: run.color,
                               crosshatched: run.crosshatched,
                               isSleep: run.isSleep,
                               path: path, topEdge: top))
        }
        // Extend the latest sample horizontally to "now".
        if let last = samples.last {
            let lastX = xFor(last.timestamp)
            let nowX = xFor(now)
            if lastX < nowX {
                let y = yFor(last.percentage)
                var path = Path()
                path.move(to: CGPoint(x: lastX, y: height))
                path.addLine(to: CGPoint(x: lastX, y: y))
                path.addLine(to: CGPoint(x: nowX, y: y))
                path.addLine(to: CGPoint(x: nowX, y: height))
                path.closeSubpath()
                var top = Path()
                top.move(to: CGPoint(x: lastX, y: y))
                top.addLine(to: CGPoint(x: nowX, y: y))
                out.append(Segment(color: stateColor(last.state),
                                   crosshatched: last.source == .event,
                                   isSleep: false,
                                   path: path, topEdge: top))
            }
        }
        return out
    }

    // pmset intervals + heuristic: any live-to-live gap >30 min is sleep.
    private func combinedSleepIntervals(samples: [BatterySample]) -> [SleepInterval] {
        var intervals: [SleepInterval] = history.sleepIntervals
        var lastLive: Date? = nil
        for s in samples where s.source == .live {
            if let prev = lastLive,
               s.timestamp.timeIntervalSince(prev) > liveGapSleepThreshold {
                intervals.append(SleepInterval(start: prev, end: s.timestamp))
            }
            lastLive = s.timestamp
        }
        return intervals
    }

    // Bottom-left → top-right hatch lines, ~6px perpendicular spacing. Caller
    // clips the context to the target shape.
    private func drawDiagonalHatch(in ctx: inout GraphicsContext, size: CGSize,
                                    color: Color, opacity: Double, lineWidth: CGFloat) {
        let spacing: CGFloat = 6
        let step = spacing * sqrt(2)
        let style = StrokeStyle(lineWidth: lineWidth)
        // c = line's x at bottom edge; line ends at (c + H, 0). Range −H…W.
        var c: CGFloat = -size.height
        while c <= size.width {
            var line = Path()
            line.move(to: CGPoint(x: c, y: size.height))
            line.addLine(to: CGPoint(x: c + size.height, y: 0))
            ctx.stroke(line, with: .color(color.opacity(opacity)), style: style)
            c += step
        }
    }

    // MARK: - Colors (live-bound to the Appearance pickers).
    private var chargingColor: Color { settings.graphChargingColor }
    private var saverColor:    Color { settings.graphSaverColor }
    private var normalColor:   Color { settings.graphStandardColor }

    private func stateColor(_ state: BatteryState) -> Color {
        switch state {
        case .charging: return chargingColor
        case .saverOn:  return saverColor
        case .saverOff: return normalColor
        }
    }

    // DateFormatter alloc isn't free; cache the fixed "HH" formatter.
    private static let hourFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH"
        f.locale = Locale.current
        return f
    }()

    // Pixel-exact hour labels via Canvas.
    private func xAxisCanvas(width: CGFloat, windowStart: Date, now: Date) -> some View {
        let ticks = hourTicks(windowStart: windowStart, now: now)
        let fmt   = Self.hourFormatter
        return Canvas { ctx, size in
            for tick in ticks {
                let frac     = CGFloat(tick.timeIntervalSince(windowStart) / windowDuration)
                let x        = frac * size.width
                let resolved = ctx.resolve(
                    Text(fmt.string(from: tick))
                        .font(.system(size: 8, weight: .regular, design: .monospaced))
                        .foregroundColor(.secondary)
                )
                // Center-anchor except within ~3% of either edge (would clip).
                let anchor: UnitPoint
                if      frac < 0.03 { anchor = .topLeading  }
                else if frac > 0.97 { anchor = .topTrailing }
                else                { anchor = .top         }
                ctx.draw(resolved, at: CGPoint(x: x, y: 0), anchor: anchor)
            }
        }
    }

    // Every-4h labels at hour boundaries (00, 04, 08, 12, 16, 20). Hourly
    // would overlap at the ~256px width; right edge slides freely with "now".
    private func hourTicks(windowStart: Date, now: Date) -> [Date] {
        let cal = Calendar.current
        guard var t = cal.nextDate(after: windowStart,
                                   matching: DateComponents(minute: 0, second: 0),
                                   matchingPolicy: .nextTime) else { return [] }
        var ticks: [Date] = []
        while t < now {
            if cal.component(.hour, from: t) % 4 == 0 {
                ticks.append(t)
            }
            t = t.addingTimeInterval(3600)
        }
        return ticks
    }

}

// MARK: - Options rows

struct OptionsView: View {
    @ObservedObject var settings: Settings
    @ObservedObject var appState: AppState

    @State private var showThresholds = false
    @State private var showAppearance = false
    @State private var appearanceTab: AppearanceTab = .graph
    // Placeholder — real status loads in .onAppear. Calling SMAppService here
    // would XPC on every body re-eval (~0.4% CPU sustained).
    @State private var launchAtLogin: Bool = false

    private enum AppearanceTab: String, CaseIterable {
        case graph = "Graph"
        case fill = "Fill"
        case smiley = "Smiley"
    }

    private func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() }
            else  { try SMAppService.mainApp.unregister() }
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        } catch {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {

            toggleRow(label: "Launch at Login", value: Binding(
                get: { launchAtLogin },
                set: { setLaunchAtLogin($0) }
            )).padding(.vertical, 4)

            Divider()

            toggleRow(label: "Notifications", value: $settings.notificationsEnabled)
                .padding(.bottom, 4)

            // Only warn when the user wants notifications but the OS blocks them.
            if settings.notificationsEnabled && appState.notificationsBlocked {
                notificationsBlockedBanner
            }

            if settings.autoBoost {
                sectionHeader(label: "Toggle Thresholds", expanded: $showThresholds)
                if showThresholds {
                    VStack(alignment: .leading, spacing: 0) {
                        settingRow(label: "Low-Power Off at CPU", value: $settings.saverOffAtCPU)
                        settingRow(label: "Low-Power Off at GPU", value: $settings.saverOffAtGPU)
                        settingRow(label: "Low-Power On at CPU",  value: $settings.saverOnAtCPU)
                        settingRow(label: "Low-Power On at GPU",  value: $settings.saverOnAtGPU)
                        Divider().padding(.vertical, 4)
                        settingRow(label: "Low-Power On at Battery", value: $settings.saverOnAtBatt)
                        Divider().padding(.vertical, 4)
                        toggleRow(label: "Low-Power On When Charging", value: $settings.saverOnWhileCharging)
                    }
                    .padding(.leading, 10)
                    .padding(.bottom, 4)
                }
            }

            Divider()

            sectionHeader(label: "Appearance", expanded: $showAppearance)
            if showAppearance {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("", selection: $appearanceTab) {
                        ForEach(AppearanceTab.allCases, id: \.self) { tab in
                            Text(tab.rawValue).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    switch appearanceTab {
                    case .graph:
                        let clearSlot = { appState.activeFillSlot = nil }
                        colorRow(label: "Charging",       binding: $settings.graphChargingColor, onActivate: clearSlot)
                        colorRow(label: "Normal",         binding: $settings.graphStandardColor, onActivate: clearSlot)
                        colorRow(label: "Low-Power Mode", binding: $settings.graphSaverColor,    onActivate: clearSlot)
                        colorRow(label: "Sleep",          binding: $settings.graphSleepColor,    onActivate: clearSlot)
                    case .fill:
                        toggleRow(label: "Fill", value: $settings.enableFill)
                        if settings.enableFill {
                            ForEach(FillSlot.allCases, id: \.self) { slot in
                                colorRow(label: slot.rawValue, binding: settings.fillColor(for: slot)) {
                                    appState.activeFillSlot = slot
                                }
                            }
                        }
                    case .smiley:
                        // No party flags on smiley rows — clear activeFillSlot so the
                        // color panel's accessory binds to nothing on open.
                        let clearSlot = { appState.activeFillSlot = nil }
                        ForEach(FillSlot.allCases, id: \.self) { slot in
                            smileyRow(slot: slot, onActivate: clearSlot)
                        }
                    }

                    FontPickerRow(
                        currentFont: settings.fontFamily,
                        labelFont: settings.font(size: 12),
                        onSelect: { settings.fontFamily = $0 }
                    )
                    .equatable()
                    .padding(.top, 4)
                    toggleRow(label: "Battery Percentage", value: $settings.showPercentage)
                    toggleRow(label: "Smiley",             value: $settings.enableSmiley)
                    toggleRow(label: "Dark Icon",          value: $settings.darkIcon)
                    toggleRow(label: "Warning Blink at Low Battery", value: $settings.warningBlinkEnabled)
                    Button("Restore Default Colors") {
                        settings.restoreDefaultColors()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 2)
                }
                .padding(.leading, 10)
                .padding(.vertical, 6)
            }

            Divider()

            // System Battery pane.
            Button {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.battery") {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                Text("Open System Battery Settings")
                    .font(settings.font(size: 13))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .padding(.vertical, 7)
            }
            .buttonStyle(.plain)

            Divider().padding(.vertical, 4)

            Button {
                settings.restoreDefaultSettings()
            } label: {
                Text("Restore Default Settings")
                    .font(settings.font(size: 13))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .padding(.vertical, 7)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        // One XPC on appear, not per body re-eval.
        .onAppear { launchAtLogin = (SMAppService.mainApp.status == .enabled) }
    }

    // Inline banner — opens the Notifications pane when macOS has blocked us.
    private var notificationsBlockedBanner: some View {
        Button {
            // No public deep-link to a per-app page; lands on the list.
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.notifications") {
                NSWorkspace.shared.open(url)
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "bell.slash")
                    .font(.system(size: 11, weight: .semibold))
                Text("Notifications Blocked by macOS")
                    .font(settings.font(size: 12, weight: .medium))
                Spacer()
                Text("Open Settings")
                    .font(settings.font(size: 10))
                    .foregroundColor(.white.opacity(0.7))
            }
            .foregroundColor(.white)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.orange)
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .padding(.bottom, 4)
    }

    // Disclosure header — chevron + tap target.
    private func sectionHeader(label: String, expanded: Binding<Bool>) -> some View {
        Button {
            expanded.wrappedValue.toggle()
        } label: {
            HStack {
                Text(label).font(settings.font(size: 12, weight: .medium))
                Spacer()
                Image(systemName: expanded.wrappedValue ? "chevron.up" : "chevron.down")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .padding(.vertical, 7)
        }
        .buttonStyle(.plain)
    }

    private func settingRow(label: String, value: Binding<Double>) -> some View {
        HStack {
            Text(label)
                .font(settings.font(size: 12))
                .frame(maxWidth: .infinity, alignment: .leading)
            TextField("", value: value, format: .number)
                .multilineTextAlignment(.trailing)
                .frame(width: 44)
                .textFieldStyle(.roundedBorder)
                .font(settings.font(size: 12))
            Text("%")
                .font(settings.font(size: 12))
                .foregroundColor(.secondary)
                .frame(width: 14)
        }
        .padding(.vertical, 5)
    }

    private func toggleRow(label: String, value: Binding<Bool>) -> some View {
        HStack {
            Text(label)
                .font(settings.font(size: 12))
                .frame(maxWidth: .infinity, alignment: .leading)
            Toggle("", isOn: value)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
        }
        .padding(.vertical, 5)
    }

    // onActivate fires before NSColorPanel opens — sets activeFillSlot so the
    // panel's accessory binds to the right per-slot Party flag.
    private func colorRow(label: String, binding: Binding<Color>, onActivate: @escaping () -> Void = {}) -> some View {
        HStack {
            Text(label)
                .font(settings.font(size: 12))
                .frame(maxWidth: .infinity, alignment: .leading)
            ActivatingColorPicker(color: binding, onActivate: onActivate)
                .frame(width: 44, height: 22)
        }
    }

    // Per-slot row: label + asset Picker + color picker.
    private func smileyRow(slot: FillSlot, onActivate: @escaping () -> Void = {}) -> some View {
        HStack {
            Text(slot.rawValue)
                .font(settings.font(size: 12))
                .frame(maxWidth: .infinity, alignment: .leading)
            Picker("", selection: settings.smileyAsset(for: slot)) {
                ForEach(Settings.availableSmileyAssets, id: \.id) { opt in
                    Text(opt.label).tag(opt.id)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(width: 110)
            ActivatingColorPicker(color: settings.smileyColor(for: slot), onActivate: onActivate)
                .frame(width: 44, height: 22)
        }
    }

}

// Equatable so .equatable() can skip rebuilding the ~400-item ForEach when
// only currentFont matters. Without this, any unrelated Settings change
// rebuilt the full installed-fonts Picker (~10 samples per 5-sec window).
struct FontPickerRow: View, Equatable {
    let currentFont: String
    let labelFont: Font
    let onSelect: (String) -> Void

    // Enumerating installed fonts isn't free; the list is stable.
    private static let installedFontFamilies: [String] = NSFontManager.shared
        .availableFontFamilies
        .sorted()

    // labelFont is a pure function of currentFont, so comparing both is redundant.
    static func == (lhs: FontPickerRow, rhs: FontPickerRow) -> Bool {
        lhs.currentFont == rhs.currentFont
    }

    var body: some View {
        HStack {
            Text("Font")
                .font(labelFont)
                .frame(maxWidth: .infinity, alignment: .leading)
            Picker("", selection: Binding(
                get: { currentFont },
                set: { onSelect($0) }
            )) {
                Text("System").tag("system")
                Text("Rounded").tag("rounded")
                Text("Monospaced").tag("monospaced")
                Text("Serif").tag("serif")
                Divider()
                ForEach(Self.installedFontFamilies, id: \.self) { family in
                    Text(family).tag(family)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .frame(width: 120)
        }
    }
}

// MARK: - Reusable menu row highlight

private struct MenuRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed
                ? Color(nsColor: .selectedContentBackgroundColor).opacity(0.15)
                : Color.clear)
    }
}

// MARK: - Main menu

struct MainMenuView: View {
    @ObservedObject var history: BatteryHistory
    @ObservedObject var settings: Settings
    @ObservedObject var state: AppState
    var onQuit: () -> Void
    var onToggle: (Bool) -> Void
    var onInstallSudoers: () -> Bool = { false }

    @State private var showOptions = false
    @State private var sudoersInstalled: Bool = BatteryManager.sudoersInstalled()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {

            BatteryGraphView(history: history, settings: settings)
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 4)

            Divider()

            // Prominent setup banner — without sudoers, every toggle prompts for password.
            if !sudoersInstalled {
                Button {
                    if onInstallSudoers() { sudoersInstalled = true }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "lock.open")
                            .font(.system(size: 11, weight: .semibold))
                        Text("Enable Passwordless Toggling")
                            .font(settings.font(size: 12, weight: .medium))
                        Spacer()
                        Text("One-Time")
                            .font(settings.font(size: 10))
                            .foregroundColor(.white.opacity(0.7))
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.accentColor)
                }
                .buttonStyle(.plain)
                Divider()
            }

            HStack {
                Text("Power Source")
                    .font(settings.font(size: 13))
                Spacer()
                Text(state.powerSource)
                    .font(settings.font(size: 12, weight: .medium))
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)

            Divider()

            // Significant-energy apps. The empty-state line stands alone — no header above it.
            VStack(alignment: .leading, spacing: 6) {
                if state.significantApps.isEmpty {
                    Text("No Apps Using Significant Energy")
                        .font(settings.font(size: 13))
                } else {
                    Text("Apps Using Significant Energy")
                        .font(settings.font(size: 11, weight: .medium))
                        .foregroundColor(.secondary)
                    ForEach(state.significantApps, id: \.pid) { app in
                        HStack(spacing: 8) {
                            if let icon = app.icon {
                                Image(nsImage: icon)
                                    .resizable()
                                    .frame(width: 16, height: 16)
                            } else {
                                Color.clear.frame(width: 16, height: 16)   // align with iconed rows
                            }
                            Text(app.name)
                                .font(settings.font(size: 12))
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer()
                            Button("Close") { closeOrReveal(app) }
                                .font(settings.font(size: 11))
                                .buttonStyle(.plain)
                                .foregroundColor(.accentColor)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            Button {
                showOptions.toggle()
            } label: {
                HStack {
                    Text("Options")
                        .font(settings.font(size: 13))
                    Spacer()
                    Image(systemName: showOptions ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
            }
            .buttonStyle(MenuRowButtonStyle())

            if showOptions {
                OptionsView(settings: settings, appState: state)
                Divider()
            }

            Divider()

            menuRow(label: "Automatic Energy Mode", verticalPadding: 7,
                    action: { settings.autoBoost.toggle() }) {
                Toggle("", isOn: $settings.autoBoost)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .allowsHitTesting(false)
            }

            Divider()

            menuRow(label: "Low-Power Mode", verticalPadding: 7,
                    action: { onToggle(!state.saverOn) }) {
                Toggle("", isOn: Binding(get: { state.saverOn },
                                         set: { onToggle($0) }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .allowsHitTesting(false)
            }

            Divider()

            menuRow(label: "Quit", action: onQuit)
        }
        .frame(width: 280)
        .background(VisualEffectBlur())
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.secondary.opacity(0.35), lineWidth: 0.5)
        )
    }

    // Full-width row used for Low-Power Mode / Quit / etc.
    private func menuRow<Trailing: View>(
        label: String,
        verticalPadding: CGFloat = 9,
        action: @escaping () -> Void,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) -> some View {
        Button(action: action) {
            HStack {
                Text(label).font(settings.font(size: 13))
                Spacer()
                trailing()
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .padding(.horizontal, 12)
            .padding(.vertical, verticalPadding)
        }
        .buttonStyle(MenuRowButtonStyle())
    }

    // Graceful Apple Event quit; falls back to surfacing Activity Monitor
    // (no public API to pre-select a PID there).
    private func closeOrReveal(_ app: EnergyApp) {
        if let running = NSRunningApplication(processIdentifier: app.pid),
           running.terminate() {
            return
        }
        let url = URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")
        NSWorkspace.shared.openApplication(at: url,
                                            configuration: NSWorkspace.OpenConfiguration(),
                                            completionHandler: nil)
    }
}

// MARK: - Native vibrancy background

// Fires onActivate before super so activeFillSlot is set when NSColorPanel
// opens. SwiftUI's ColorPicker has no open hook; .simultaneousGesture is
// swallowed by NSColorWell.
final class ActivatingColorWell: NSColorWell {
    var onActivate: (() -> Void)?
    override func mouseDown(with event: NSEvent) {
        onActivate?()
        super.mouseDown(with: event)
    }
}

struct ActivatingColorPicker: NSViewRepresentable {
    @Binding var color: Color
    var onActivate: () -> Void

    func makeNSView(context: Context) -> ActivatingColorWell {
        let well = ActivatingColorWell()
        well.color = NSColor(color)
        well.target = context.coordinator
        well.action = #selector(Coordinator.colorChanged(_:))
        well.onActivate = onActivate
        return well
    }
    func updateNSView(_ nsView: ActivatingColorWell, context: Context) {
        let ns = NSColor(color)
        if nsView.color != ns { nsView.color = ns }
        nsView.onActivate = onActivate
    }
    func makeCoordinator() -> Coordinator { Coordinator(color: $color) }

    final class Coordinator: NSObject {
        @Binding var color: Color
        init(color: Binding<Color>) { _color = color }
        @objc func colorChanged(_ sender: NSColorWell) {
            let new = Color(nsColor: sender.color)
            // Idempotency: skip assignment if value is unchanged, else updateNSView re-fires.
            if NSColor(color) != sender.color { color = new }
        }
    }
}

// Accessory strip at the bottom of NSColorPanel — Party toggle for the
// currently open slot. AppDelegate rebuilds it when activeFillSlot changes.
struct ColorPanelAccessory: View {
    @ObservedObject var settings: Settings
    let slot: FillSlot

    var body: some View {
        HStack {
            Text("Party Mode – \(slot.rawValue)")
                .font(settings.font(size: 12))
            Spacer()
            Toggle("", isOn: settings.partyFlag(for: slot))
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

struct VisualEffectBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .popover
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

// MARK: - Shared app state

enum FillSlot: String, CaseIterable {
    case charging      = "Charging"
    case standard      = "Normal"
    case saver         = "Low-Power Mode"
    case lowBattery    = "Low-Battery"
}

final class AppState: ObservableObject {
    @Published var saverOn: Bool = false
    @Published var powerSource: String = "—"
    @Published var significantApps: [EnergyApp] = []
    // Which color picker is currently open (drives NSColorPanel accessory binding).
    @Published var activeFillSlot: FillSlot? = nil
    // True only on .denied — silent for .notDetermined / .authorized / etc.
    @Published var notificationsBlocked: Bool = false
}
