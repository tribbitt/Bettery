import SwiftUI
import AppKit
import ServiceManagement

// MARK: - Main menu

// The order and the words follow Apple's Battery menu.
struct MainMenuView: View {
    @ObservedObject var history: BatteryHistory
    @ObservedObject var settings: Settings
    @ObservedObject var state: AppState
    var onQuit: () -> Void
    var onToggle: (Bool) -> Void
    var onSetUp: () -> Void = {}
    // System Settings or Activity Monitor can already be in front, and then no change of the
    // active app closes the menu.
    var closeMenu: () -> Void = {}

    @State private var showOptions = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            BatteryGraphView(history: history, settings: settings)
                .padding(.horizontal, MenuMetrics.margin)
                .padding(.top, 6)

            MenuDivider()

            Toggle("Automatic Energy Mode", isOn: $settings.autoBoost)
            Toggle("Low Power Mode", isOn: Binding(get: { state.saverOn }, set: { onToggle($0) }))
            // Without the sudo rule, the switch asks for the password and automatic mode cannot switch.
            if !state.canSwitchSilently { setUpRow }

            MenuDivider()

            energyApps

            MenuDivider()

            DisclosureGroup("Options", isExpanded: $showOptions) {
                ScrollView { OptionsView(settings: settings, appState: state, closeMenu: closeMenu) }
                MenuDivider()
            }
            Button("Battery Settings…") {
                closeMenu()
                openSettings("com.apple.Battery-Settings.extension")
            }
            Button("Quit Bettery", action: onQuit)
        }
        .font(settings.font(.body))
        .menuPanel(maxHeight: state.maxMenuHeight)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack {
                Text("Battery").font(settings.font(.body, weight: .semibold))
                Spacer()
                if !settings.showPercentage {
                    Text("\(state.percentage)%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            Group {
                Text("Power Source: \(state.powerSource)")
                if let status = state.chargeStatus { Text(status).monospacedDigit() }
            }
            .font(settings.font(.subheadline))
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, MenuMetrics.margin)
        .padding(.top, 5)
    }

    private var setUpRow: some View {
        Button(action: onSetUp) {
            HStack {
                if state.isSettingUp {
                    Label("Waiting for Your Password…", systemImage: "lock")
                    Spacer()
                    ProgressView().controlSize(.small)
                } else {
                    Label("Allow Changes Without a Password…", systemImage: "lock.open")
                }
            }
        }
        .disabled(state.isSettingUp)
    }

    @ViewBuilder private var energyApps: some View {
        MenuSectionHeader(title: state.significantApps.isEmpty ? "No Apps Using Significant Energy"
                                                               : "Using Significant Energy",
                          font: settings.font(.subheadline, weight: .semibold))
        ForEach(state.significantApps, id: \.runningApp) { app in
            HStack {
                Label { Text(app.name).lineLimit(1) } icon: { Image(nsImage: app.icon ?? NSImage()).resizable() }
                Spacer(minLength: 8)
                Button("Quit") { quitOrReveal(app) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(app.hasQuit)
                    .accessibilityLabel("Quit \(app.name)")
            }
            .menuRow()
        }
    }

    // Asks the app to quit, as its own Quit command does. If that fails, Activity Monitor
    // can force it (there is no public API to select a process there).
    private func quitOrReveal(_ app: EnergyApp) {
        if app.runningApp.isTerminated || app.runningApp.terminate() { return }
        closeMenu()
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"),
                                           configuration: NSWorkspace.OpenConfiguration())
    }
}

private func openSettings(_ pane: String) {
    guard let url = URL(string: "x-apple.systempreferences:\(pane)") else { return }
    NSWorkspace.shared.open(url)
}

// MARK: - Options

struct OptionsView: View {
    @ObservedObject var settings: Settings
    @ObservedObject var appState: AppState
    var closeMenu: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
            logger.error("cannot turn \(on ? "on" : "off", privacy: .public) Launch at Login: \(error.localizedDescription, privacy: .public)")
        }
        // The user turned it off in System Settings, so only they can turn it on again.
        if on, SMAppService.mainApp.status == .requiresApproval {
            closeMenu()
            SMAppService.openSystemSettingsLoginItems()
        }
        launchAtLogin = (SMAppService.mainApp.status == .enabled)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Toggle("Launch at Login", isOn: Binding(get: { launchAtLogin }, set: { setLaunchAtLogin($0) }))
            Toggle("Notifications", isOn: $settings.notificationsEnabled)
            // Only when the user wants notifications but macOS blocks them.
            if settings.notificationsEnabled && appState.notificationsBlocked {
                Button(action: openNotificationSettings) {
                    Label("Allow Notifications in Settings…", systemImage: "bell.slash")
                }
            }
            if settings.autoBoost {
                DisclosureGroup("Thresholds", isExpanded: $showThresholds) { thresholds }
            }
            DisclosureGroup("Appearance", isExpanded: $showAppearance) { appearance }
            Button("Restore Default Settings", action: settings.restoreDefaultSettings)
        }
        .menuStyles()
        // One XPC on appear, not per body re-eval. One more each time the menu opens,
        // because the user can change it in System Settings while the menu is closed.
        .onAppear { launchAtLogin = (SMAppService.mainApp.status == .enabled) }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)
            .filter { $0.object is TopAnchoredPanel }) { _ in
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        }
    }

    // No public link to the page of one app; this opens the list.
    private func openNotificationSettings() {
        closeMenu()
        openSettings("com.apple.Notifications-Settings.extension")
    }

    private func sectionHeader(_ title: String) -> some View {
        MenuSectionHeader(title: title, font: settings.font(.subheadline, weight: .semibold))
    }

    // MARK: Thresholds

    @ViewBuilder private var thresholds: some View {
        sectionHeader("Turn Low Power Mode Off Above")
        thresholdRow("CPU", value: $settings.saverOffAtCPU, accessibilityLabel: "Low Power Mode Off Above CPU")
        thresholdRow("GPU", value: $settings.saverOffAtGPU, accessibilityLabel: "Low Power Mode Off Above GPU")
        sectionHeader("Turn Low Power Mode On Below")
        thresholdRow("CPU", value: $settings.saverOnAtCPU, accessibilityLabel: "Low Power Mode On Below CPU")
        thresholdRow("GPU", value: $settings.saverOnAtGPU, accessibilityLabel: "Low Power Mode On Below GPU")
        thresholdRow("Battery", value: $settings.saverOnAtBatt, accessibilityLabel: "Low Power Mode On Below Battery")
        Toggle("Low Power Mode When Charging", isOn: $settings.saverOnWhileCharging)
        MenuDivider()
    }

    private func thresholdRow(_ label: String, value: Binding<Double>, accessibilityLabel: String) -> some View {
        HStack(spacing: 4) {
            Text(label)
            Spacer(minLength: 8)
            NumberField(value: value, range: 0...100)
                .accessibilityLabel(accessibilityLabel)
                .font(.body)
                .frame(width: 40)
            Text("%").foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .menuRow()
    }

    // MARK: Appearance

    @ViewBuilder private var appearance: some View {
        Picker("Appearance", selection: $appearanceTab) {
            ForEach(AppearanceTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fillsMenuWidth()
        .padding(.vertical, 4)
        .menuRow()

        switch appearanceTab {
        case .graph:
            colorRow("Charging",       color: $settings.graphChargingColor)
            colorRow("Normal",         color: $settings.graphStandardColor)
            colorRow("Low Power Mode", color: $settings.graphSaverColor)
            colorRow("Sleep",          color: $settings.graphSleepColor)
        case .fill:
            Toggle("Fill", isOn: $settings.enableFill)
            if settings.enableFill {
                ForEach(FillSlot.allCases, id: \.self) { slot in
                    colorRow(slot.rawValue, color: settings.fillColor(for: slot), slot: slot)
                }
            }
        case .smiley:
            Toggle("Smiley", isOn: $settings.enableSmiley)
            if settings.enableSmiley {
                ForEach(FillSlot.allCases, id: \.self, content: smileyRow)
            }
        }

        MenuDivider()

        FontPickerRow(currentFont: settings.fontFamily,
                      labelFont: settings.font(.body),
                      onSelect: { settings.fontFamily = $0 })
            .equatable()
        Toggle("Battery Percentage", isOn: $settings.showPercentage)
        Toggle("Dark Icon", isOn: $settings.darkIcon)
        Toggle("Blink at Low Battery", isOn: $settings.warningBlinkEnabled)
            .disabled(reduceMotion)
            .help(reduceMotion ? "Off while Reduce Motion is on in System Settings" : "")
        Button("Restore Default Colors", action: settings.restoreDefaultColors)
        MenuDivider()
    }

    // `slot` is set for the fill colors only: it puts the slot's Party Mode switch in the
    // color panel.
    private func colorRow(_ label: String, color: Binding<Color>, slot: FillSlot? = nil) -> some View {
        HStack {
            Text(label)
            Spacer(minLength: 8)
            ActivatingColorPicker(color: color) { appState.activeFillSlot = slot }
                .fixedSize()
                .accessibilityLabel(label)
        }
        .padding(.vertical, 2)
        .menuRow()
    }

    private func smileyRow(_ slot: FillSlot) -> some View {
        HStack(spacing: 5) {
            Text(slot.rawValue).frame(maxWidth: .infinity, alignment: .leading)
            Picker("\(slot.rawValue) Smiley", selection: settings.smileyAsset(for: slot)) {
                ForEach(Settings.availableSmileyAssets, id: \.id) { Text($0.label).tag($0.id) }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            .frame(width: 88)
            ActivatingColorPicker(color: settings.smileyColor(for: slot)) { appState.activeFillSlot = nil }
                .fixedSize()
                .accessibilityLabel("\(slot.rawValue) Smiley Color")
        }
        .padding(.vertical, 2)
        .menuRow()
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
            Text("Font").font(labelFont)
            Spacer(minLength: 8)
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
            .controlSize(.small)
            .labelsHidden()
            .frame(maxWidth: 140, alignment: .trailing)
        }
        .menuRow()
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

// MARK: - Color wells

// Fires onActivate before super so activeFillSlot is set when NSColorPanel
// opens. SwiftUI's ColorPicker has no open hook; .simultaneousGesture is
// swallowed by NSColorWell.
final class ActivatingColorWell: NSColorWell {
    var onActivate: (() -> Void)?
    // Not mouseDown, which the keyboard and VoiceOver do not call.
    override func activate(_ exclusive: Bool) {
        // The menu opens without activating the app, and by default the color panel
        // stays hidden until its app is active, and on the Space where it opened first.
        NSColorPanel.shared.hidesOnDeactivate = false
        NSColorPanel.shared.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        onActivate?()
        super.activate(exclusive)
        // After it opens, because opening resets the level, and the panel would be behind the menu.
        NSColorPanel.shared.level = .popUpMenu
        // The user works in the panel now, so it gets the focus, also for clicks on the color
        // wheel. Closing the menu gives the focus back to the other app.
        NSColorPanel.shared.becomesKeyOnlyIfNeeded = false
        NSApp.activate(ignoringOtherApps: true)
        NSColorPanel.shared.makeKeyAndOrderFront(nil)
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

// At the bottom of the color panel while it is open for a fill color. AppDelegate builds
// it again when activeFillSlot changes.
struct ColorPanelAccessory: View {
    @ObservedObject var settings: Settings
    let slot: FillSlot
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Toggle("Party Mode – \(slot.rawValue)", isOn: settings.partyFlag(for: slot))
            .font(settings.font(.body))
            .toggleStyle(MenuSwitchStyle())
            .disabled(reduceMotion)
            .help(reduceMotion ? "Off while Reduce Motion is on in System Settings" : "")
            .padding(.vertical, 6)
            // The color panel has this much space and cuts off a wider view. A long name wraps.
            .frame(width: 226)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Shared app state

enum FillSlot: String, CaseIterable {
    case charging      = "Charging"
    case standard      = "Normal"
    case saver         = "Low Power Mode"
    case lowBattery    = "Low Battery"
}

final class AppState: ObservableObject {
    @Published var saverOn: Bool = false
    @Published var percentage: Int = 100
    @Published var powerSource: String = "Battery"
    @Published var chargeStatus: String?
    @Published var significantApps: [EnergyApp] = []
    // False until the sudo rule is installed.
    @Published var canSwitchSilently: Bool = true
    @Published var isSettingUp: Bool = false
    // The space below the menu bar of the screen that shows the menu.
    @Published var maxMenuHeight: CGFloat = .infinity
    // Which color picker is currently open (drives NSColorPanel accessory binding).
    @Published var activeFillSlot: FillSlot? = nil
    // True only on .denied — silent for .notDetermined / .authorized / etc.
    @Published var notificationsBlocked: Bool = false
}
