import Foundation
import SwiftUI
import AppKit
import Combine

final class Settings: ObservableObject {
    static let shared = Settings()

    private let defaults = UserDefaults.standard

    private enum Keys {
        static let cpuOn = "saverOnAtCPU"
        static let gpuOn = "saverOnAtGPU"
        static let cpuOff = "saverOffAtCPU"
        static let gpuOff = "saverOffAtGPU"
        static let battOn = "saverOnAtBatt"
        static let saverWhileCharging = "saverOnWhileCharging"
        static let graphStandard = "graphStandardColorData"
        static let graphSleep = "graphSleepColorData"
        static let graphSaver = "graphSaverColorData"
        static let graphCharging = "graphChargingColorData"
        static let fillCharging = "fillChargingColorData"
        static let fillStandard = "fillStandardColorData"
        static let fillSaver = "fillSaverColorData"
        static let fillLowBatt = "fillLowBatteryColorData"
        static let smileyCharging = "smileyChargingColorData"
        static let smileyStandard = "smileyStandardColorData"
        static let smileySaver = "smileySaverColorData"
        static let smileyLowBatt = "smileyLowBatteryColorData"
        static let smileyChargingAsset    = "smileyChargingAsset"
        static let smileyStandardAsset    = "smileyStandardAsset"
        static let smileySaverAsset       = "smileySaverAsset"
        static let smileyLowBatteryAsset  = "smileyLowBatteryAsset"
        static let fontFamily = "fontFamily"
        static let darkIcon = "darkIcon"
        static let enableFill = "enableFill"
        static let enableSmiley = "enableSmiley"
        static let autoBoost = "autoBoost"
        static let notificationsEnabled = "notificationsEnabled"
        static let showPercentage = "showPercentage"
        static let fillChargingParty   = "fillChargingParty"
        static let fillStandardParty   = "fillStandardParty"
        static let fillSaverParty      = "fillSaverParty"
        static let fillLowBatteryParty = "fillLowBatteryParty"
        static let warningBlink        = "warningBlinkEnabled"
        static let hasNewGraphColors   = "hasNewGraphColors"
    }

    // MARK: - Defaults

    // The gap between the pairs keeps a load near one of them from switching back and forth.
    static let defaultCPUOn: Double = 75
    static let defaultGPUOn: Double = 75
    static let defaultCPUOff: Double = 85
    static let defaultGPUOff: Double = 85
    static let defaultBattOn: Double = 25
    static let defaultSaverWhileCharging: Bool = false
    static let defaultFontFamily: String = "system"
    static let defaultDarkIcon: Bool = false
    static let defaultEnableFill: Bool = true
    static let defaultEnableSmiley: Bool = true
    static let defaultAutoBoost: Bool = true
    static let defaultNotificationsEnabled: Bool = true
    static let defaultShowPercentage: Bool = true
    static let defaultFillParty: Bool = false
    static let defaultWarningBlink: Bool = true

    // Colors of Apple's battery chart. Apple does not mark sleep, so it looks like Normal.
    static let defaultStandardColor: Color = Color(nsColor: .systemGreen)
    static let defaultSleepColor: Color    = Color(nsColor: .systemGreen)
    static let defaultSaverColor: Color    = Color(nsColor: .systemYellow)
    static let defaultChargingColor: Color = Color(nsColor: .systemGreen)

    static let defaultFillCharging:   Color = Color(red: 0.10, green: 0.80, blue: 0.20)
    // Mid-gray so the white smiley stays visible against the fill rect.
    static let defaultFillStandard:   Color = Color(white: 0.65)
    static let defaultFillSaver:      Color = Color(red: 0.92, green: 0.74, blue: 0.10)
    static let defaultFillLowBattery: Color = Color(red: 0.94, green: 0.16, blue: 0.16)

    // White matches pre-feature behavior (smiley PNG was already white).
    static let defaultSmileyColor: Color = .white

    static let defaultSmileyAsset:           String = "betterywhiteicon"
    static let defaultLowBatterySmileyAsset: String = "betterywhitefrownicon"
    struct SmileyAssetOption: Hashable {
        let id: String        // PNG resource name in the package bundle
        let label: String     // user-facing label in the Picker
    }
    static let availableSmileyAssets: [SmileyAssetOption] = [
        .init(id: "betterywhiteicon",         label: "Smiley"),
        .init(id: "betterywhiteuwuicon",      label: "UwU"),
        .init(id: "betterywhiteangryuwuicon", label: "Angry UwU"),
        .init(id: "betterywhiteangryicon",    label: "Angry"),
        .init(id: "betterywhitefrownicon",    label: "Frown"),
    ]

    // MARK: - Threshold settings

    // didSet clamps on<=off (single pass converges; init assignments skip didSet).
    @Published var saverOnAtCPU: Double {
        didSet {
            defaults.set(saverOnAtCPU, forKey: Keys.cpuOn)
            if saverOffAtCPU < saverOnAtCPU { saverOffAtCPU = saverOnAtCPU }
        }
    }
    @Published var saverOnAtGPU: Double {
        didSet {
            defaults.set(saverOnAtGPU, forKey: Keys.gpuOn)
            if saverOffAtGPU < saverOnAtGPU { saverOffAtGPU = saverOnAtGPU }
        }
    }
    @Published var saverOffAtCPU: Double {
        didSet {
            defaults.set(saverOffAtCPU, forKey: Keys.cpuOff)
            if saverOnAtCPU > saverOffAtCPU { saverOnAtCPU = saverOffAtCPU }
        }
    }
    @Published var saverOffAtGPU: Double {
        didSet {
            defaults.set(saverOffAtGPU, forKey: Keys.gpuOff)
            if saverOnAtGPU > saverOffAtGPU { saverOnAtGPU = saverOffAtGPU }
        }
    }
    @Published var saverOnAtBatt: Double { didSet { defaults.set(saverOnAtBatt, forKey: Keys.battOn) } }
    @Published var saverOnWhileCharging: Bool { didSet { defaults.set(saverOnWhileCharging, forKey: Keys.saverWhileCharging) } }

    // MARK: - Appearance: graph colors

    @Published var graphStandardColor: Color { didSet { defaults.set(Self.encode(graphStandardColor), forKey: Keys.graphStandard) } }
    @Published var graphSleepColor: Color    { didSet { defaults.set(Self.encode(graphSleepColor),    forKey: Keys.graphSleep) } }
    @Published var graphSaverColor: Color    { didSet { defaults.set(Self.encode(graphSaverColor),    forKey: Keys.graphSaver) } }
    @Published var graphChargingColor: Color { didSet { defaults.set(Self.encode(graphChargingColor), forKey: Keys.graphCharging) } }

    // MARK: - Appearance: menu-bar fill colors

    @Published var fillChargingColor: Color   { didSet { defaults.set(Self.encode(fillChargingColor),   forKey: Keys.fillCharging) } }
    @Published var fillStandardColor: Color   { didSet { defaults.set(Self.encode(fillStandardColor),   forKey: Keys.fillStandard) } }
    @Published var fillSaverColor: Color      { didSet { defaults.set(Self.encode(fillSaverColor),      forKey: Keys.fillSaver) } }
    @Published var fillLowBatteryColor: Color { didSet { defaults.set(Self.encode(fillLowBatteryColor), forKey: Keys.fillLowBatt) } }

    // MARK: - Appearance: per-slot smiley color + asset

    @Published var smileyChargingColor: Color    { didSet { defaults.set(Self.encode(smileyChargingColor),   forKey: Keys.smileyCharging) } }
    @Published var smileyStandardColor: Color    { didSet { defaults.set(Self.encode(smileyStandardColor),   forKey: Keys.smileyStandard) } }
    @Published var smileySaverColor: Color       { didSet { defaults.set(Self.encode(smileySaverColor),      forKey: Keys.smileySaver) } }
    @Published var smileyLowBatteryColor: Color  { didSet { defaults.set(Self.encode(smileyLowBatteryColor), forKey: Keys.smileyLowBatt) } }
    @Published var smileyChargingAsset: String   { didSet { defaults.set(smileyChargingAsset,   forKey: Keys.smileyChargingAsset) } }
    @Published var smileyStandardAsset: String   { didSet { defaults.set(smileyStandardAsset,   forKey: Keys.smileyStandardAsset) } }
    @Published var smileySaverAsset: String      { didSet { defaults.set(smileySaverAsset,      forKey: Keys.smileySaverAsset) } }
    @Published var smileyLowBatteryAsset: String { didSet { defaults.set(smileyLowBatteryAsset, forKey: Keys.smileyLowBatteryAsset) } }

    // MARK: - Appearance: toggles + font

    @Published var fontFamily: String         { didSet { defaults.set(fontFamily, forKey: Keys.fontFamily) } }
    @Published var darkIcon: Bool             { didSet { defaults.set(darkIcon, forKey: Keys.darkIcon) } }
    @Published var enableFill: Bool           { didSet { defaults.set(enableFill, forKey: Keys.enableFill) } }
    @Published var enableSmiley: Bool         { didSet { defaults.set(enableSmiley, forKey: Keys.enableSmiley) } }
    @Published var showPercentage: Bool       { didSet { defaults.set(showPercentage, forKey: Keys.showPercentage) } }
    @Published var warningBlinkEnabled: Bool  { didSet { defaults.set(warningBlinkEnabled, forKey: Keys.warningBlink) } }

    // MARK: - Behavior

    @Published var autoBoost: Bool             { didSet { defaults.set(autoBoost, forKey: Keys.autoBoost) } }
    @Published var notificationsEnabled: Bool  { didSet { defaults.set(notificationsEnabled, forKey: Keys.notificationsEnabled) } }

    // MARK: - Per-state Party Mode

    // When the current slot's flag is on, the fill (or smiley if Fill is off)
    // cycles through the precomputed rainbow LUT instead of its static color.
    @Published var fillChargingParty: Bool   { didSet { defaults.set(fillChargingParty,   forKey: Keys.fillChargingParty) } }
    @Published var fillStandardParty: Bool   { didSet { defaults.set(fillStandardParty,   forKey: Keys.fillStandardParty) } }
    @Published var fillSaverParty: Bool      { didSet { defaults.set(fillSaverParty,      forKey: Keys.fillSaverParty) } }
    @Published var fillLowBatteryParty: Bool { didSet { defaults.set(fillLowBatteryParty, forKey: Keys.fillLowBatteryParty) } }

    private init() {
        defaults.register(defaults: [
            Keys.cpuOn: Self.defaultCPUOn,
            Keys.gpuOn: Self.defaultGPUOn,
            Keys.cpuOff: Self.defaultCPUOff,
            Keys.gpuOff: Self.defaultGPUOff,
            Keys.battOn: Self.defaultBattOn,
            Keys.saverWhileCharging: Self.defaultSaverWhileCharging,
            Keys.fontFamily: Self.defaultFontFamily,
            Keys.darkIcon: Self.defaultDarkIcon,
            Keys.enableFill: Self.defaultEnableFill,
            Keys.enableSmiley:    Self.defaultEnableSmiley,
            Keys.autoBoost:             Self.defaultAutoBoost,
            Keys.notificationsEnabled:  Self.defaultNotificationsEnabled,
            Keys.showPercentage:        Self.defaultShowPercentage,
            Keys.fillChargingParty:     Self.defaultFillParty,
            Keys.fillStandardParty:     Self.defaultFillParty,
            Keys.fillSaverParty:        Self.defaultFillParty,
            Keys.fillLowBatteryParty:   Self.defaultFillParty,
            Keys.warningBlink:          Self.defaultWarningBlink,
            Keys.smileyChargingAsset:    Self.defaultSmileyAsset,
            Keys.smileyStandardAsset:    Self.defaultSmileyAsset,
            Keys.smileySaverAsset:       Self.defaultSmileyAsset,
            Keys.smileyLowBatteryAsset:  Self.defaultLowBatterySmileyAsset,
        ])
        Self.replaceFormerGraphColors(in: defaults)
        self.saverOnAtCPU         = defaults.double(forKey: Keys.cpuOn)
        self.saverOnAtGPU         = defaults.double(forKey: Keys.gpuOn)
        self.saverOffAtCPU        = defaults.double(forKey: Keys.cpuOff)
        self.saverOffAtGPU        = defaults.double(forKey: Keys.gpuOff)
        self.saverOnAtBatt        = defaults.double(forKey: Keys.battOn)
        self.saverOnWhileCharging = defaults.bool(forKey: Keys.saverWhileCharging)
        self.fontFamily           = defaults.string(forKey: Keys.fontFamily) ?? Self.defaultFontFamily
        self.graphStandardColor   = Self.decode(defaults.data(forKey: Keys.graphStandard), fallback: Self.defaultStandardColor)
        self.graphSleepColor      = Self.decode(defaults.data(forKey: Keys.graphSleep), fallback: Self.defaultSleepColor)
        self.graphSaverColor      = Self.decode(defaults.data(forKey: Keys.graphSaver), fallback: Self.defaultSaverColor)
        self.graphChargingColor   = Self.decode(defaults.data(forKey: Keys.graphCharging), fallback: Self.defaultChargingColor)
        self.fillChargingColor    = Self.decode(defaults.data(forKey: Keys.fillCharging),  fallback: Self.defaultFillCharging)
        self.fillStandardColor    = Self.decode(defaults.data(forKey: Keys.fillStandard),  fallback: Self.defaultFillStandard)
        self.fillSaverColor       = Self.decode(defaults.data(forKey: Keys.fillSaver),     fallback: Self.defaultFillSaver)
        self.fillLowBatteryColor  = Self.decode(defaults.data(forKey: Keys.fillLowBatt),   fallback: Self.defaultFillLowBattery)
        self.smileyChargingColor   = Self.decode(defaults.data(forKey: Keys.smileyCharging), fallback: Self.defaultSmileyColor)
        self.smileyStandardColor   = Self.decode(defaults.data(forKey: Keys.smileyStandard), fallback: Self.defaultSmileyColor)
        self.smileySaverColor      = Self.decode(defaults.data(forKey: Keys.smileySaver),    fallback: Self.defaultSmileyColor)
        self.smileyLowBatteryColor = Self.decode(defaults.data(forKey: Keys.smileyLowBatt),  fallback: Self.defaultSmileyColor)
        self.smileyChargingAsset   = defaults.string(forKey: Keys.smileyChargingAsset)   ?? Self.defaultSmileyAsset
        self.smileyStandardAsset   = defaults.string(forKey: Keys.smileyStandardAsset)   ?? Self.defaultSmileyAsset
        self.smileySaverAsset      = defaults.string(forKey: Keys.smileySaverAsset)      ?? Self.defaultSmileyAsset
        self.smileyLowBatteryAsset = defaults.string(forKey: Keys.smileyLowBatteryAsset) ?? Self.defaultLowBatterySmileyAsset
        self.darkIcon             = defaults.bool(forKey: Keys.darkIcon)
        self.enableFill           = defaults.bool(forKey: Keys.enableFill)
        self.enableSmiley         = defaults.bool(forKey: Keys.enableSmiley)
        self.autoBoost            = defaults.bool(forKey: Keys.autoBoost)
        self.notificationsEnabled = defaults.bool(forKey: Keys.notificationsEnabled)
        self.showPercentage       = defaults.bool(forKey: Keys.showPercentage)
        self.fillChargingParty    = defaults.bool(forKey: Keys.fillChargingParty)
        self.fillStandardParty    = defaults.bool(forKey: Keys.fillStandardParty)
        self.fillSaverParty       = defaults.bool(forKey: Keys.fillSaverParty)
        self.fillLowBatteryParty  = defaults.bool(forKey: Keys.fillLowBatteryParty)
        self.warningBlinkEnabled  = defaults.bool(forKey: Keys.warningBlink)
    }

    // MARK: - Restore

    func restoreDefaultColors() {
        graphStandardColor  = Self.defaultStandardColor
        graphSleepColor     = Self.defaultSleepColor
        graphSaverColor     = Self.defaultSaverColor
        graphChargingColor  = Self.defaultChargingColor
        fillChargingColor   = Self.defaultFillCharging
        fillStandardColor   = Self.defaultFillStandard
        fillSaverColor      = Self.defaultFillSaver
        fillLowBatteryColor = Self.defaultFillLowBattery
        smileyChargingColor   = Self.defaultSmileyColor
        smileyStandardColor   = Self.defaultSmileyColor
        smileySaverColor      = Self.defaultSmileyColor
        smileyLowBatteryColor = Self.defaultSmileyColor
        smileyChargingAsset   = Self.defaultSmileyAsset
        smileyStandardAsset   = Self.defaultSmileyAsset
        smileySaverAsset      = Self.defaultSmileyAsset
        smileyLowBatteryAsset = Self.defaultLowBatterySmileyAsset
        fillChargingParty   = Self.defaultFillParty
        fillStandardParty   = Self.defaultFillParty
        fillSaverParty      = Self.defaultFillParty
        fillLowBatteryParty = Self.defaultFillParty
        fontFamily          = Self.defaultFontFamily
        darkIcon            = Self.defaultDarkIcon
        enableFill          = Self.defaultEnableFill
    }

    func restoreDefaultSettings() {
        saverOnAtCPU         = Self.defaultCPUOn
        saverOnAtGPU         = Self.defaultGPUOn
        saverOffAtCPU        = Self.defaultCPUOff
        saverOffAtGPU        = Self.defaultGPUOff
        saverOnAtBatt        = Self.defaultBattOn
        saverOnWhileCharging = Self.defaultSaverWhileCharging
        autoBoost            = Self.defaultAutoBoost
        notificationsEnabled = Self.defaultNotificationsEnabled
        showPercentage       = Self.defaultShowPercentage
        enableSmiley         = Self.defaultEnableSmiley
        warningBlinkEnabled  = Self.defaultWarningBlink
        restoreDefaultColors()
    }

    // MARK: - Font helper

    // Four reserved tags → system font with a design. Anything else is an installed font
    // family, which gets the size that macOS gives to the text style.
    func font(_ style: Font.TextStyle, weight: Font.Weight = .regular) -> Font {
        switch fontFamily {
        case "system":     return .system(style, design: .default, weight: weight)
        case "rounded":    return .system(style, design: .rounded, weight: weight)
        case "monospaced": return .system(style, design: .monospaced, weight: weight)
        case "serif":      return .system(style, design: .serif, weight: weight)
        default:
            let nsStyle: NSFont.TextStyle = style == .subheadline ? .subheadline : .body
            return .custom(fontFamily, size: NSFont.preferredFont(forTextStyle: nsStyle).pointSize, relativeTo: style)
                .weight(weight)
        }
    }

    // MARK: - Color persistence
    // Round-trip via NSColor + NSKeyedArchiver (preserves NSColorPanel color space).

    static func encode(_ color: Color) -> Data {
        let ns = NSColor(color)
        return (try? NSKeyedArchiver.archivedData(withRootObject: ns, requiringSecureCoding: true)) ?? Data()
    }

    private static func decode(_ data: Data?, fallback: Color) -> Color {
        guard let data,
              let ns = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: data)
        else { return fallback }
        return Color(nsColor: ns)
    }

    // "Restore Default Colors" saves the defaults like custom colors. So in an earlier version
    // a saved color equal to its default was not chosen by the user, and it is removed once.
    // After that, the user can choose any color.
    static func replaceFormerGraphColors(in defaults: UserDefaults) {
        guard !defaults.bool(forKey: Keys.hasNewGraphColors) else { return }
        defaults.set(true, forKey: Keys.hasNewGraphColors)
        let former: [(key: String, red: CGFloat, green: CGFloat, blue: CGFloat)] = [
            (Keys.graphStandard, 1, 1, 1),
            (Keys.graphSleep, 0.45, 0.45, 0.45),
            (Keys.graphSaver, 0.92, 0.74, 0.10),
            (Keys.graphCharging, 0.10, 0.80, 0.20),
        ]
        for (key, red, green, blue) in former {
            guard let data = defaults.data(forKey: key),
                  let rgb = NSColor(decode(data, fallback: .clear)).usingColorSpace(.sRGB),
                  abs(rgb.redComponent - red) < 0.002, abs(rgb.greenComponent - green) < 0.002,
                  abs(rgb.blueComponent - blue) < 0.002, rgb.alphaComponent == 1 else { continue }
            defaults.removeObject(forKey: key)
        }
    }
}

// MARK: - Slot-keyed bindings
// Lets views ForEach over FillSlot.allCases without per-row hand-naming.
// FillSlot is defined in Views.swift for shared SwiftUI/AppKit access.

extension Settings {
    func fillColor(for slot: FillSlot) -> Binding<Color> {
        switch slot {
        case .charging:   return Binding(get: { self.fillChargingColor },   set: { self.fillChargingColor = $0 })
        case .standard:   return Binding(get: { self.fillStandardColor },   set: { self.fillStandardColor = $0 })
        case .saver:      return Binding(get: { self.fillSaverColor },      set: { self.fillSaverColor = $0 })
        case .lowBattery: return Binding(get: { self.fillLowBatteryColor }, set: { self.fillLowBatteryColor = $0 })
        }
    }
    func smileyColor(for slot: FillSlot) -> Binding<Color> {
        switch slot {
        case .charging:   return Binding(get: { self.smileyChargingColor },   set: { self.smileyChargingColor = $0 })
        case .standard:   return Binding(get: { self.smileyStandardColor },   set: { self.smileyStandardColor = $0 })
        case .saver:      return Binding(get: { self.smileySaverColor },      set: { self.smileySaverColor = $0 })
        case .lowBattery: return Binding(get: { self.smileyLowBatteryColor }, set: { self.smileyLowBatteryColor = $0 })
        }
    }
    func smileyAsset(for slot: FillSlot) -> Binding<String> {
        switch slot {
        case .charging:   return Binding(get: { self.smileyChargingAsset },    set: { self.smileyChargingAsset = $0 })
        case .standard:   return Binding(get: { self.smileyStandardAsset },    set: { self.smileyStandardAsset = $0 })
        case .saver:      return Binding(get: { self.smileySaverAsset },       set: { self.smileySaverAsset = $0 })
        case .lowBattery: return Binding(get: { self.smileyLowBatteryAsset },  set: { self.smileyLowBatteryAsset = $0 })
        }
    }
    func smileyAssetName(for slot: FillSlot) -> String {
        switch slot {
        case .charging:   return smileyChargingAsset
        case .standard:   return smileyStandardAsset
        case .saver:      return smileySaverAsset
        case .lowBattery: return smileyLowBatteryAsset
        }
    }
    func partyFlag(for slot: FillSlot) -> Binding<Bool> {
        switch slot {
        case .charging:   return Binding(get: { self.fillChargingParty },   set: { self.fillChargingParty = $0 })
        case .standard:   return Binding(get: { self.fillStandardParty },   set: { self.fillStandardParty = $0 })
        case .saver:      return Binding(get: { self.fillSaverParty },      set: { self.fillSaverParty = $0 })
        case .lowBattery: return Binding(get: { self.fillLowBatteryParty }, set: { self.fillLowBatteryParty = $0 })
        }
    }
    // Hot-path read (avoids Binding boxing).
    func isParty(for slot: FillSlot) -> Bool {
        switch slot {
        case .charging:   return fillChargingParty
        case .standard:   return fillStandardParty
        case .saver:      return fillSaverParty
        case .lowBattery: return fillLowBatteryParty
        }
    }
}
