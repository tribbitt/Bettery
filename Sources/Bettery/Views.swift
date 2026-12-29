import SwiftUI
import AppKit
import ServiceManagement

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
        } catch {
            NSLog("Bettery: cannot turn Launch at Login \(on ? "on" : "off"): \(error)")
        }
        // The user turned it off in System Settings, so only they can turn it on again.
        if on, SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        launchAtLogin = (SMAppService.mainApp.status == .enabled)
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
                    Picker("Appearance", selection: $appearanceTab) {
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
                    .padding(.vertical, 7)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Divider().padding(.vertical, 4)

            Button {
                settings.restoreDefaultSettings()
            } label: {
                Text("Restore Default Settings")
                    .font(settings.font(size: 13))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 7)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        // One XPC on appear, not per body re-eval. One more each time the menu opens,
        // because the user can change it in System Settings while the menu is closed.
        .onAppear { launchAtLogin = (SMAppService.mainApp.status == .enabled) }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)
            .filter { $0.object is TopAnchoredPanel }) { _ in
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        }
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
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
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
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func settingRow(label: String, value: Binding<Double>) -> some View {
        HStack {
            Text(label)
                .font(settings.font(size: 12))
                .frame(maxWidth: .infinity, alignment: .leading)
            NumberField(value: value, range: 0...100)
                .accessibilityLabel(label)
                .frame(width: 44)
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
            Toggle(label, isOn: value)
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
                .accessibilityLabel(label)
                .frame(width: 44, height: 22)
        }
    }

    // Per-slot row: label + asset Picker + color picker.
    private func smileyRow(slot: FillSlot, onActivate: @escaping () -> Void = {}) -> some View {
        HStack {
            Text(slot.rawValue)
                .font(settings.font(size: 12))
                .frame(maxWidth: .infinity, alignment: .leading)
            Picker("\(slot.rawValue) Smiley", selection: settings.smileyAsset(for: slot)) {
                ForEach(Settings.availableSmileyAssets, id: \.id) { opt in
                    Text(opt.label).tag(opt.id)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(width: 110)
            ActivatingColorPicker(color: settings.smileyColor(for: slot), onActivate: onActivate)
                .accessibilityLabel("\(slot.rawValue) Smiley Color")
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
            Picker("Font", selection: Binding(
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

// MARK: - Number field

// Changes `value` only when the user is done typing. A plain TextField changes it on
// every key, and on the way to 95 the number 9 would move the linked threshold.
struct NumberField: View {
    @Binding var value: Double
    let range: ClosedRange<Double>

    @State private var draft: Double
    @FocusState private var isFocused: Bool

    init(value: Binding<Double>, range: ClosedRange<Double>) {
        _value = value
        self.range = range
        _draft = State(initialValue: value.wrappedValue)
    }

    var body: some View {
        TextField("", value: $draft, format: .number)
            .textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.trailing)
            .focused($isFocused)
            .onSubmit(commit)
            .onChange(of: isFocused) { if !$0 { commit() } }
            .onChange(of: value) { draft = $0 }
            .onDisappear(perform: commit)
    }

    private func commit() {
        draft = min(max(draft, range.lowerBound), range.upperBound)
        if value != draft { value = draft }
    }
}

// MARK: - Reusable menu row highlight

private struct MenuRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration)
    }

    private struct Row: View {
        let configuration: Configuration
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .background(background)
                .onHover { isHovered = $0 }
                // Closing the menu may never end the hover, and the row would still look
                // hovered when it opens again.
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
                    isHovered = false
                }
        }

        private var background: Color {
            if configuration.isPressed { return Color(nsColor: .selectedContentBackgroundColor).opacity(0.15) }
            return isHovered ? Color.primary.opacity(0.06) : .clear
        }
    }
}

// Gives a ScrollView the height of its content, up to maxHeight. By itself a
// ScrollView takes all the height it is offered.
private struct CappedHeight: Layout {
    let maxHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let size = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: size.width, height: min(size.height, maxHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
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
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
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
                                .accessibilityLabel("Close \(app.name)")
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
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(MenuRowButtonStyle())

            if showOptions {
                // Taller than the screen with every section open. Scrolling only this
                // part keeps the switches and Quit in reach.
                CappedHeight(maxHeight: maxOptionsHeight) {
                    ScrollView { OptionsView(settings: settings, appState: state) }
                }
            }

            Divider()

            menuRow(label: "Automatic Energy Mode", verticalPadding: 7,
                    action: { settings.autoBoost.toggle() }) {
                Toggle("Automatic Energy Mode", isOn: $settings.autoBoost)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .allowsHitTesting(false)
            }

            Divider()

            menuRow(label: "Low-Power Mode", verticalPadding: 7,
                    action: { onToggle(!state.saverOn) }) {
                Toggle("Low-Power Mode", isOn: Binding(get: { state.saverOn },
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

    // The rest of the menu needs up to about 500 pt, with a banner and a few apps.
    private var maxOptionsHeight: CGFloat {
        max(200, (NSScreen.main?.visibleFrame.height ?? 900) - 500)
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
            .padding(.horizontal, 12)
            .padding(.vertical, verticalPadding)
            .contentShape(Rectangle())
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
    // Not mouseDown, which the keyboard and VoiceOver do not call.
    override func activate(_ exclusive: Bool) {
        // The menu opens without activating the app, and by default the color panel
        // stays hidden until its app is active.
        NSColorPanel.shared.hidesOnDeactivate = false
        NSColorPanel.shared.level = .popUpMenu
        NSColorPanel.shared.collectionBehavior.insert(.fullScreenAuxiliary)
        onActivate?()
        super.activate(exclusive)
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
            Toggle("Party Mode – \(slot.rawValue)", isOn: settings.partyFlag(for: slot))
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
