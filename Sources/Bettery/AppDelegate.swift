import AppKit
import SwiftUI
import Combine
import IOKit.ps

private extension Publisher where Failure == Never {
    // Drops the initial @Published emission and erases the value, so many
    // publishers with different element types can MergeMany into one sink.
    // @Published emits before it stores the value, so hop once: a sink that
    // reads the setting right away would still see the old one.
    func voidChanges() -> AnyPublisher<Void, Never> {
        dropFirst().map { _ in () }.receive(on: DispatchQueue.main).eraseToAnyPublisher()
    }
}

// Top-anchored panel: expands downward from a fixed top edge.
final class TopAnchoredPanel: NSPanel {
    var topY: CGFloat?
    var onCancel: (() -> Void)?

    // The left edges of the menu and the status item line up, as in Apple's menus. If the
    // menu does not fit on the screen, the right edges do.
    static func leftEdge(below item: NSRect, width: CGFloat, visibleFrame: NSRect) -> CGFloat {
        let x = item.minX + width <= visibleFrame.maxX ? item.minX : item.maxX - width
        return max(min(x, visibleFrame.maxX - width), visibleFrame.minX)
    }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        var rect = frameRect
        if let topY { rect.origin.y = topY - rect.size.height }
        super.setFrame(rect, display: flag)
    }
    // ColorPicker needs both true so its popover can become key/main.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    // Skip Auto Layout while offscreen otherwise NSDisplayCycle reloads
    // everything on every CA transaction commit
    override func layoutIfNeeded() {
        guard isVisible else { return }
        super.layoutIfNeeded()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    // Status item / panel infrastructure used by the IconRendering extension
    // Left at default (internal) access so the extension in another file
    // can reach them. Otherwise default to `private`.
    var statusItem: NSStatusItem!
    // nil until the user first opens the menu — see ensurePanel().
    private var panel: TopAnchoredPanel?
    // These exist only while the menu is open.
    private var eventMonitors: [Any] = []
    private var panelObservers: [AnyCancellable] = []
    // The app that had the focus when the panel opened.
    private var userApp: NSRunningApplication?
    // Set while closePanel ends the macOS 27 session itself; the value is its `returningFocus`.
    private var sessionEnd: Bool?

    let settings = Settings.shared
    private let history = BatteryHistory.shared
    private let monitor = SystemMonitor()
    private let energyMonitor = EnergyMonitor()
    private let battery = BatteryManager()
    private let appState = AppState()

    private var timer: Timer?
    private var cancellables = Set<AnyCancellable>()
    private var wakeObserver: NSObjectProtocol?
    private var screenSleepObserver: NSObjectProtocol?
    private var screenWakeObserver: NSObjectProtocol?
    private var screenParamsObserver: NSObjectProtocol?
    private var colorPanelCloseObserver: NSObjectProtocol?
    private var powerModeObserver: NSObjectProtocol?
    private var powerSourceHook: CFRunLoopSource?
    // True while Low Power Mode or the sudoers rule changes, so that only one change runs
    // and only one password dialog is open.
    private var isApplyingChange = false
    // On a light menu bar the white outline and smiley need to be black.
    var menuBarIsLight = false
    private var appearanceObserver: NSKeyValueObservation?
    // no Party Mode chroma cycling when the screen is off cus no point
    private var screenAsleep = false
    // False while another user of this Mac has the screen (fast user switching).
    private var isSessionActive = AppDelegate.isOnConsole(CGSessionCopyCurrentDictionary() as? [String: Any])
    private var isOnScreen: Bool { !screenAsleep && isSessionActive }

    // Cached last sample so the icon can be rebuilt off-tick when a Settings
    // color/asset change arrives, without waiting for the next 5-sec tick.
    var lastBatteryPct: Double = 100
    var lastBatteryState: BatteryState = .saverOff

    // Icon-rendering state owned here (extensions can't add stored props on classes).
    var iconAssetCache: [String: IconAsset] = [:]
    var partyFrame: Int = 0
    var partyIconLayer: CALayer?
    var partyAnimationKey: PartyCacheKey?
    // Pre-rasterized party frames, handed straight to the keyframe animation.
    var partyCache: (key: PartyCacheKey, size: NSSize, frames: [CGImage])?
    // Identity of the icon currently on the button. nil forces the next repaint
    // (set whenever something other than refreshIcon owns button.image).
    var lastIconKey: IconKey?

    private var policy = SaverPolicy()

    // Fires the warning blink when low battery starts
    private var prevFillSlot: FillSlot?

    // 6 phases × 500ms = 3-sec blink. Even = full-fill warning, odd = empty.
    // refreshIcon and syncPartyTimer short-circuit while blinkTimer is live.
    private var blinkTimer: Timer?
    var blinkPhase: Int = 0       // read by renderBlinkFrame (extension)
    private static let blinkPhases: Int = 6
    private static let blinkPhaseInterval: TimeInterval = 0.5

    // Auto-toggle timestamps within fluctuationWindow. Notifies once per wake
    // cycle when count crosses the threshold; reset on didWakeNotification.
    private var autoToggleTimes: [Date] = []
    private var hasNotifiedFluctuation: Bool = false
    private static let fluctuationWindow: TimeInterval = 300  // 5 min
    private static let fluctuationThreshold: Int = 4

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = Self.makeMainMenu()
        if settings.notificationsEnabled { Notifier.shared.requestAuthorization() }

        // Prime lastBattery* BEFORE setupStatusItem → refreshIcon, otherwise
        // the first paint flashes the property defaults (100%, saverOff).
        let power = battery.readPowerSource()
        let pct = power.percentage ?? 100
        let charging = power.isCharging ?? false
        let saverOn = battery.isLowPowerModeEnabled()
        lastBatteryPct = pct
        lastBatteryState = charging ? .charging : saverOn ? .saverOn : .saverOff
        appState.saverOn = saverOn

        setupStatusItem()
        setupColorPanelAccessory()
        observeWake()
        observePower()
        startLoop()
        refreshNotificationAuthStatus()
    }

    deinit {
        removePanelMonitors()
    }

    func applicationWillTerminate(_ notification: Notification) {
        removePanelMonitors()
        let nc = NSWorkspace.shared.notificationCenter
        [wakeObserver, screenSleepObserver, screenWakeObserver]
            .compactMap { $0 }
            .forEach { nc.removeObserver($0) }
        // Registered on the default center, not NSWorkspace's.
        [screenParamsObserver, colorPanelCloseObserver, powerModeObserver]
            .compactMap { $0 }
            .forEach { NotificationCenter.default.removeObserver($0) }
        if let powerSourceHook { CFRunLoopSourceInvalidate(powerSourceHook) }
        // Flush samples since the last throttled write.
        history.saveNow()
    }

    private func observeWake() {
        let nc = NSWorkspace.shared.notificationCenter
        wakeObserver = nc.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // Re-arm fluctuation notifier for this wake cycle.
            self?.hasNotifiedFluctuation = false
            // Not tick(): the timer is late and ticks now too, and the two readings would
            // count as 10 seconds. The load of the wake itself does not count either.
            self?.monitor.resetCPU()
            self?.powerDidChange()
            // OS notification permission may have changed during sleep.
            self?.refreshNotificationAuthStatus()
            // The log now has the sleep that just ended.
            self?.history.needsLog = true
        }
        // Pause party animation while the display is off — no visible payoff.
        screenSleepObserver = nc.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.screenAsleep = true
            self.stopPartyAnimation()
        }
        screenWakeObserver = nc.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.screenAsleep = false
            self.syncPartyTimer()
        }
        for (name, isActive) in [(NSWorkspace.sessionDidResignActiveNotification, false),
                                 (NSWorkspace.sessionDidBecomeActiveNotification, true)] {
            nc.publisher(for: name)
                .sink { [weak self] _ in self?.sessionDidChange(isActive: isActive) }
                .store(in: &cancellables)
        }
        // Icons are baked bitmaps, so a change in the attached screens' backing
        // scale means the cached ones are the wrong resolution. Drop and rebake.
        screenParamsObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            // The menu was placed for the screens before the change.
            self.closePanel()
            self.lastIconKey = nil
            self.partyCache = nil
            self.partyAnimationKey = nil
            self.partyIconLayer?.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
            self.refreshIcon()
        }
    }

    static func isOnConsole(_ session: [String: Any]?) -> Bool {
        (session?[kCGSessionOnConsoleKey] as? NSNumber)?.boolValue ?? true
    }

    // Another user can have Bettery open too. Only the copy of the user at the screen
    // switches Low Power Mode, and decides again after coming back.
    private func sessionDidChange(isActive: Bool) {
        isSessionActive = isActive
        if isActive {
            restartPolicy()
            showPower(readPower())
        } else {
            closePanel()
            cancelBlinkIfActive()
            refreshIcon()
        }
    }

    // Never on screen, but Command-C, Command-V and the like do nothing without it.
    private static func makeMainMenu() -> NSMenu {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll), keyEquivalent: "a")
        let main = NSMenu()
        main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
        return main
    }

    // Shows plug, unplug, percentage and Low Power Mode changes at once. The
    // 5-sec timer stays as the fallback if either hook is missing or silent.
    private func observePower() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        powerSourceHook = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            Unmanaged<AppDelegate>.fromOpaque(context).takeUnretainedValue().powerDidChange()
        }, context)?.takeRetainedValue()
        if let powerSourceHook {
            CFRunLoopAddSource(CFRunLoopGetMain(), powerSourceHook, .commonModes)
        }
        // Can be posted off the main thread; the .main queue brings it back.
        powerModeObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in self?.powerDidChange() }
    }

    // MARK: - Status item

    // The size of the menu-bar text, which the user can change in System Settings. Digits of
    // equal width, so that the other menu-bar icons do not move when the percentage changes.
    private static var titleFont: NSFont {
        .monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            // .imageRight places the image tothe right of the title (percentage)
            button.imagePosition = .imageRight
            button.font = Self.titleFont
            button.imageHugsTitle = true
            if #available(macOS 27, *) {
                statusItem.expandedInterfaceDelegate = self
            } else {
                button.action = #selector(togglePanel(_:))
                button.target = self
                // Fire on mouse down so closing the open panel doesn't race with mouse up.
                button.sendAction(on: [.leftMouseDown, .rightMouseDown])
            }
            appearanceObserver = button.observe(\.effectiveAppearance, options: .initial) { [weak self] button, _ in
                let isLight = button.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua
                guard let self, self.menuBarIsLight != isLight else { return }
                self.menuBarIsLight = isLight
                DispatchQueue.main.async { self.refreshIcon() }
            }
            // Sublayer hosts the party-mode CAKeyframeAnimation; aligned to the
            // cell's imageRect, hidden until party is active.
            button.wantsLayer = true
            if let buttonLayer = button.layer {
                let layer = CALayer()
                // disable implicit animations or frame/contents swaps blur.
                layer.actions = [
                    "contents": NSNull(),
                    "hidden": NSNull(),
                    "bounds": NSNull(),
                    "position": NSNull(),
                ]
                layer.contentsGravity = .resizeAspect
                layer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
                layer.isHidden = true
                buttonLayer.addSublayer(layer)
                partyIconLayer = layer
            }
        }
        refreshIcon()

        // Subscribes to per-property publishers (not objectWillChange, that
        // goes before the new value lands).
        Publishers.MergeMany([
            settings.$fillChargingColor.voidChanges(),
            settings.$fillStandardColor.voidChanges(),
            settings.$fillSaverColor.voidChanges(),
            settings.$fillLowBatteryColor.voidChanges(),
            settings.$smileyChargingColor.voidChanges(),
            settings.$smileyStandardColor.voidChanges(),
            settings.$smileySaverColor.voidChanges(),
            settings.$smileyLowBatteryColor.voidChanges(),
            settings.$smileyChargingAsset.voidChanges(),
            settings.$smileyStandardAsset.voidChanges(),
            settings.$smileySaverAsset.voidChanges(),
            settings.$smileyLowBatteryAsset.voidChanges(),
            settings.$darkIcon.voidChanges(),
            settings.$enableFill.voidChanges(),
            settings.$enableSmiley.voidChanges(),
            settings.$saverOnAtBatt.voidChanges(),
        ])
        .sink { [weak self] in self?.refreshIcon() }
        .store(in: &cancellables)

        // Title content (showPercentage) + color (darkIcon) both restyle 
        Publishers.MergeMany([
            settings.$showPercentage.voidChanges(),
            settings.$darkIcon.voidChanges(),
        ])
        .sink { [weak self] in
            guard let self else { return }
            self.updateMenuBarTitle(percentage: self.lastBatteryPct)
        }
        .store(in: &cancellables)

        settings.$autoBoost.dropFirst()
            .filter { $0 }
            .sink { [weak self] _ in self?.restartPolicy() }
            .store(in: &cancellables)

        // Re-check macOS notification permission when the user toggles the
        // Bettery notifications setting on — covers the case where they
        // disabled then re-enabled via System Settings, or first-time enable
        // after the OS prompt was declined. macOS shows the prompt only once, so
        // asking again is harmless.
        settings.$notificationsEnabled.dropFirst()
            .filter { $0 }
            .sink { [weak self] _ in
                Notifier.shared.requestAuthorization()
                self?.refreshNotificationAuthStatus()
            }
            .store(in: &cancellables)

        // Start/stop the rainbow ticker on any per-state Party flag change.
        // syncPartyTimer also picks the right action based on the *current*
        // state, so flipping a flag for an inactive state correctly does
        // nothing visible until that state becomes active.
        Publishers.MergeMany([
            settings.$fillChargingParty.voidChanges(),
            settings.$fillStandardParty.voidChanges(),
            settings.$fillSaverParty.voidChanges(),
            settings.$fillLowBatteryParty.voidChanges(),
        ])
        .sink { [weak self] in self?.syncPartyTimer() }
        .store(in: &cancellables)
        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
            .sink { [weak self] _ in self?.syncPartyTimer() }
            .store(in: &cancellables)
        syncPartyTimer()
    }

    // Mounts a per-slot Party toggle in NSColorPanel.accessoryView while a
    // fill picker is open. Avoid touching NSColorPanel.shared at launch —
    // instantiating it eagerly loads the entire system color picker (~20 MB).
    private func setupColorPanelAccessory() {
        appState.$activeFillSlot
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] slot in
                guard let self else { return }
                if let slot = slot {
                    let hosting = NSHostingView(rootView: ColorPanelAccessory(settings: self.settings, slot: slot))
                    hosting.frame.size = hosting.fittingSize
                    NSColorPanel.shared.accessoryView = hosting
                } else if NSColorPanel.sharedColorPanelExists {
                    NSColorPanel.shared.accessoryView = nil
                }
            }
            .store(in: &cancellables)

        colorPanelCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard note.object is NSColorPanel else { return }
            self?.appState.activeFillSlot = nil
        }
    }

    // Early-return guard: lets not reapply every 5 secs
    private var lastAppliedTitle: String?
    private var lastAppliedDark: Bool?

    // Dark Icon = black via attributedTitle; otherwise plain .title so
    // macOS picks the auto menubar color (light/dark aware).
    private func updateMenuBarTitle(percentage: Double) {
        let pct = max(0, min(100, Int(percentage.rounded())))
        let newTitle = settings.showPercentage ? "\(pct)%" : ""
        guard let button = statusItem.button else { return }

        // Before the early return, because the title stays "" while the percentage is hidden.
        let label = "Battery \(pct)%"
        if button.accessibilityLabel() != label { button.setAccessibilityLabel(label) }

        let dark = settings.darkIcon
        if lastAppliedTitle == newTitle, lastAppliedDark == dark { return }

        let widthChanged = lastAppliedTitle != newTitle
        button.font = Self.titleFont
        if dark {
            button.attributedTitle = NSAttributedString(
                string: newTitle,
                attributes: [
                    .foregroundColor: NSColor.black,
                    .font: Self.titleFont
                ]
            )
        } else {
            // Assigning .title clears any previous attributedTitle
            button.title = newTitle
        }
        lastAppliedTitle = newTitle
        lastAppliedDark = dark

        // moves the cell's imageRect, so realign the party sublayer
        if widthChanged, partyAnimationKey != nil {
            DispatchQueue.main.async { [weak self] in self?.updatePartyLayerFrame() }
        }
    }

    // Routes between party animation and a static composed icon. While a blink
    // is in progress the blink owns the icon — refreshIcon no-ops.
    private func refreshIcon() {
        if blinkTimer != nil { return }
        if currentStateIsParty && isOnScreen {
            lastIconKey = nil       // the animation owns button.image from here
            ensurePartyAnimation()
        } else {
            stopPartyAnimation()
            partyCache = nil
            paintStaticIcon()
        }
    }

    // Composes and assigns only when the icon's identity actually changed.
    // Skipping the assignment is the point: each one schedules an NSStatusItem
    // replicant snapshot, which software-renders the button and runs Auto Layout.
    private func paintStaticIcon() {
        guard let button = statusItem.button else { return }
        let key = iconKey(percentage: lastBatteryPct, state: lastBatteryState)
        guard key != lastIconKey else { return }
        button.image = composedIcon(percentage: lastBatteryPct, state: lastBatteryState)
        lastIconKey = key
    }

    // 3-second warning blink. Idempotent — re-trigger during a blink is a no-op.
    private func triggerLowBatteryBlink() {
        guard blinkTimer == nil, !reducesMotion else { return }
        blinkPhase = 0
        stopPartyAnimation()
        renderBlinkFrame()
        blinkPhase = 1
        let timer = Timer.scheduledTimer(withTimeInterval: Self.blinkPhaseInterval, repeats: true) { [weak self] _ in
            self?.advanceBlink()
        }
        RunLoop.main.add(timer, forMode: .common)
        blinkTimer = timer
    }

    private func advanceBlink() {
        if blinkPhase >= Self.blinkPhases {
            blinkTimer?.invalidate()
            blinkTimer = nil
            blinkPhase = 0
            refreshIcon()       // restores normal icon (and re-engages party if applicable)
            return
        }
        renderBlinkFrame()
        blinkPhase += 1
    }

    // MARK: - Slot + party-state helpers
    // composedIcon (IconRendering.swift) and the policy code both go through
    // these, so they're left at default (internal) access.

    // Charging wins, then low-battery (urgency), then saver/standard.
    func fillSlot(percentage: Double, state: BatteryState) -> FillSlot {
        if state == .charging { return .charging }
        if percentage <= settings.saverOnAtBatt { return .lowBattery }
        return state == .saverOn ? .saver : .standard
    }

    func isPartyState(percentage: Double, state: BatteryState) -> Bool {
        !reducesMotion && settings.isParty(for: fillSlot(percentage: percentage, state: state))
            && Self.partyHasSurface(fill: settings.enableFill, smiley: settings.enableSmiley, darkIcon: settings.darkIcon)
    }

    // Party Mode colors the fill or, without it, the smiley, which Dark Icon keeps black.
    static func partyHasSurface(fill: Bool, smiley: Bool, darkIcon: Bool) -> Bool {
        fill || smiley && !darkIcon
    }

    private var reducesMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private var currentStateIsParty: Bool {
        isPartyState(percentage: lastBatteryPct, state: lastBatteryState)
    }

    // Single decision point for party animation lifecycle. Short-circuits
    // during blinks; the blink's tail calls refreshIcon to re-enter party.
    private func syncPartyTimer() {
        if blinkTimer != nil { return }
        if currentStateIsParty && isOnScreen {
            lastIconKey = nil
            ensurePartyAnimation()
        } else {
            stopPartyAnimation()
            // Restore the static icon if we just left party.
            if !currentStateIsParty { paintStaticIcon() }
        }
    }

    // MARK: - Panel

    // Built on first open, not at launch. A live NSHostingController re-evaluates
    // MainMenuView (and the 24-hour graph) on every @Published write, so an
    // eagerly-built panel pays SwiftUI's full invalidation cost on every 5-sec
    // tick while never being on screen.
    private func ensurePanel() -> TopAnchoredPanel {
        if let panel { return panel }
        let created = makePanel()
        panel = created
        return created
    }

    private func makePanel() -> TopAnchoredPanel {
        let root = MainMenuView(
            history: history,
            settings: settings,
            state: appState,
            onQuit: { NSApp.terminate(nil) },
            onToggle: { [weak self] on in
                // The change takes a moment; the switch must not wait for it.
                self?.appState.saverOn = on
                self?.manualToggle(on)
            },
            onSetUp: { [weak self] in self?.setUpSilentSwitching() },
            closeMenu: { [weak self] in self?.closePanel() }
        )
        // .preferredContentSize lets the panel auto-resize as the SwiftUI tree changes.
        let hc = NSHostingController(rootView: root)
        hc.sizingOptions = [.preferredContentSize]

        // .nonactivatingPanel lets it take clicks and typing while another app stays active.
        let created = TopAnchoredPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        created.contentViewController = hc
        created.isOpaque = false
        created.backgroundColor = .clear
        created.level = .popUpMenu
        created.animationBehavior = .none
        created.isMovable = false
        created.hasShadow = true
        // Hide it ourselves so that the monitors are removed too.
        created.hidesOnDeactivate = false
        // Without this, opening it over a full-screen app shows it on another Space.
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        created.onCancel = { [weak self] in self?.closePanel(returningFocus: true) }
        return created
    }

    // Shows a macOS password dialog, so the row in the menu must say what it waits for.
    private func setUpSilentSwitching() {
        guard !appState.isSettingUp else { return }
        appState.isSettingUp = true
        runChange({ $0.installSudoersRule() }) { [weak self] ok in
            guard let self else { return }
            self.appState.isSettingUp = false
            self.appState.canSwitchSilently = BatteryManager.sudoersInstalled()
            // A change that failed without the rule counts as done until then.
            if ok { self.restartPolicy() }
        }
    }

    // The status-item button calls this before macOS 27 only.
    @objc private func togglePanel(_ sender: Any?) {
        if panel?.isVisible == true {
            closePanel(returningFocus: true)
        } else {
            showPanel()
        }
    }

    private func showPanel() {
        guard let button = statusItem.button,
              let buttonWindow = button.window else { return }
        let panel = ensurePanel()
        // The panel's bindings are only fed while it is open — refresh them now
        // so the first frame is current rather than whatever the last close left.
        refreshPanelState()
        // Only here, so that no row moves under the pointer while the menu is open.
        appState.significantApps = energyMonitor.appsUsingSignificantEnergy()
        history.loadLogIfNeeded()

        // OS permission may have changed since last check.
        refreshNotificationAuthStatus()

        // The menu hangs below the status item, on the screen that shows it.
        let item = buttonWindow.frame
        let screen = buttonWindow.screen ?? NSScreen.screens.first { $0.frame.intersects(item) } ?? NSScreen.main
        let top = item.minY - MenuMetrics.gap
        panel.topY = top
        if let screen { appState.maxMenuHeight = max(0, top - screen.visibleFrame.minY - MenuMetrics.gap) }

        // Force initial layout so preferredContentSize is populated.
        panel.contentViewController?.view.layoutSubtreeIfNeeded()
        let size = panel.contentViewController?.preferredContentSize ?? CGSize(width: MenuMetrics.width, height: 320)
        let left = TopAnchoredPanel.leftEdge(below: item, width: size.width, visibleFrame: screen?.visibleFrame ?? item)
        panel.setFrame(NSRect(x: left, y: 0, width: size.width, height: size.height), display: true)
        panel.animationBehavior = .none
        // Do not activate the app: that takes the focus from the user's window and does not
        // give it back. A key panel still gets Escape and typing, and draws active switches.
        userApp = NSWorkspace.shared.frontmostApplication
        panel.orderFrontRegardless()
        panel.makeKey()
        if #unavailable(macOS 27) { highlightStatusItem() }

        // Drop any stale monitors before installing fresh ones.
        removePanelMonitors()

        // Escape goes to the key window. In the color panel it must close the menu too.
        let escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53, event.window is NSColorPanel else { return event }
            self?.closePanel(returningFocus: true)
            return nil
        }
        // The color panel makes this app active, and then a click on the empty menu bar comes
        // here. The menu, the color panel and what opens above them are at the pop-up level.
        let ownClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            if let self, (event.window?.level ?? .normal) < .popUpMenu, !self.pointerIsOnStatusItem {
                self.closePanel()
            }
            return event
        }

        // Global monitor fires on clicks in other apps (and can fire for status-bar
        // clicks when inactive). Ignore clicks on our status item: they close the menu
        // in another way, and closing it here too would open it again.
        let clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, !self.pointerIsOnStatusItem else { return }
            self.closePanel()
        }
        eventMonitors = [escapeMonitor, ownClickMonitor, clickMonitor].compactMap { $0 }
        let center = NSWorkspace.shared.notificationCenter
        panelObservers = [
            center.publisher(for: NSWorkspace.didActivateApplicationNotification)
                // The color panel activates this app.
                .filter { $0.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication != .current }
                .merge(with: center.publisher(for: NSWorkspace.activeSpaceDidChangeNotification))
                .sink { [weak self] _ in self?.closePanel() },
            center.publisher(for: NSWorkspace.didTerminateApplicationNotification)
                .sink { [weak self] _ in self?.markQuitApps() },
        ]
    }

    private var pointerIsOnStatusItem: Bool {
        statusItem.button?.window?.frame.contains(NSEvent.mouseLocation) ?? false
    }

    // Not at once: the button clears its highlight when it finishes handling the click.
    private func highlightStatusItem() {
        DispatchQueue.main.async { [weak self] in
            if self?.panel?.isVisible == true { self?.statusItem.button?.highlight(true) }
        }
    }

    // Menu-only state, so it runs on open and on ticks while open — never while
    // the panel is closed.
    private func refreshPanelState(_ reading: PowerReading? = nil) {
        let power = reading ?? readPower()
        update(\.saverOn, power.saverOn)
        update(\.percentage, Int(power.percentage.rounded()))
        update(\.powerSource, power.sourceName)
        update(\.chargeStatus, power.chargeStatus)
        update(\.canSwitchSilently, BatteryManager.sudoersInstalled())
        markQuitApps()
    }

    // Every write to a @Published value redraws the menu, also one that changes nothing.
    private func update<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<AppState, Value>, _ value: Value) {
        if appState[keyPath: keyPath] != value { appState[keyPath: keyPath] = value }
    }

    // The rows stay, so that no other app moves under the pointer.
    private func markQuitApps() {
        for (i, app) in appState.significantApps.enumerated() where !app.hasQuit && app.runningApp.isTerminated {
            appState.significantApps[i].hasQuit = true
        }
    }

    // Every way to close the menu goes through here, except a click on the status item on
    // macOS 27: there the end of the session closes it.
    private func closePanel(returningFocus: Bool = false) {
        if #available(macOS 27, *), let session = statusItem.expandedInterfaceSession {
            sessionEnd = returningFocus
            session.cancel()
            sessionEnd = nil
        }
        hidePanel(returningFocus: returningFocus)
    }

    // `returningFocus` is false when the user has already chosen another app.
    private func hidePanel(returningFocus: Bool) {
        guard let panel, panel.isVisible else { return }
        removePanelMonitors()
        // Saves the number the user is typing.
        panel.makeFirstResponder(nil)
        panel.orderOut(nil)
        statusItem.button?.highlight(false)
        if NSColorPanel.sharedColorPanelExists { NSColorPanel.shared.close() }
        // A click in the color panel activates this app.
        if returningFocus, NSWorkspace.shared.frontmostApplication == .current { userApp?.activate() }
        userApp = nil
    }

    private func removePanelMonitors() {
        eventMonitors.forEach(NSEvent.removeMonitor)
        eventMonitors = []
        panelObservers = []
    }

    // MARK: - Sampling loop

    private func startLoop() {
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in self?.tick() }
        timer.tolerance = 0.5
        // The default mode stops while a menu or a slider is in use.
        RunLoop.main.add(timer, forMode: .common)
        timer.fire()
        self.timer = timer
    }

    private func tick() {
        let power = readPower()
        showPower(power)
        history.append(percentage: power.percentage, state: power.state)
        energyMonitor.tick()
        // Skip CPU/GPU polling completely when auto-boost is off.
        if settings.autoBoost {
            evaluatePolicy(cpu: monitor.sampleCPU(), gpu: monitor.sampleGPU(), power: power)
        }
    }

    // Hook handler. Display only: the policy stays on the tick, because it counts
    // readings that are 5 seconds apart.
    private func powerDidChange() {
        // applySaver shows and records its own change when it finishes.
        guard !isApplyingChange else { return }
        let power = readPower()
        let stateChanged = power.state != lastBatteryState
        // Most wake-ups only carry a new time estimate, which only the open menu shows.
        // The saver switch can also change without a state change, while charging.
        guard stateChanged || power.percentage != lastBatteryPct || panelIsStale(power) else { return }
        showPower(power)
        // Exact transition point for the graph; plain percentages wait for the tick.
        if stateChanged { history.append(percentage: power.percentage, state: power.state) }
    }

    private func panelIsStale(_ power: PowerReading) -> Bool {
        panel?.isVisible == true
            && (appState.saverOn != power.saverOn || appState.powerSource != power.sourceName
                || appState.chargeStatus != power.chargeStatus)
    }

    private struct PowerReading {
        let percentage: Double
        let charging: Bool
        let saverOn: Bool
        let sourceName: String
        let chargeStatus: String?
        var state: BatteryState { charging ? .charging : saverOn ? .saverOn : .saverOff }
    }

    // `saverOn` is for a change that macOS may not report yet.
    private func readPower(saverOn: Bool? = nil) -> PowerReading {
        // Single IOKit power-source snapshot for percentage, charging, and source name.
        let power = battery.readPowerSource()
        return PowerReading(
            // A failed read keeps the last known values: it must not look like an unplug.
            percentage: power.percentage ?? lastBatteryPct,
            charging: power.isCharging ?? (lastBatteryState == .charging),
            saverOn: saverOn ?? battery.isLowPowerModeEnabled(),
            sourceName: power.powerSourceName,
            chargeStatus: power.chargeStatus
        )
    }

    private func showPower(_ power: PowerReading) {
        // Only feed the panel's bindings while it can actually be seen. Each
        // @Published write invalidates the SwiftUI tree whether or not it is
        // on screen.
        if panel?.isVisible == true {
            refreshPanelState(power)
        }
        updateMenuBarTitle(percentage: power.percentage)

        lastBatteryPct = power.percentage
        lastBatteryState = power.state

        // Warning blink on the transition INTO low-battery. Skipped (along
        // with prevFillSlot updates) while nobody can see it, so the post-wake
        // tick can still see the transition and blink for the now-visible user.
        // First tick (prevFillSlot == nil) is also exempt.
        let newSlot = fillSlot(percentage: power.percentage, state: power.state)
        if newSlot != .lowBattery { cancelBlinkIfActive() }
        if isOnScreen {
            if settings.warningBlinkEnabled,
               let prev = prevFillSlot, prev != .lowBattery, newSlot == .lowBattery {
                triggerLowBatteryBlink()
            }
            prevFillSlot = newSlot
        }

        syncPartyTimer()
        refreshIcon()
    }

    private func evaluatePolicy(cpu: Double?, gpu: Double, power: PowerReading) {
        // The policy gives each change once, so do not ask while none can start.
        guard !isApplyingChange else { return }
        let reading = SaverPolicy.Reading(cpu: cpu, gpu: gpu, battery: power.percentage,
                                          onAdapter: power.charging, saverOn: power.saverOn,
                                          isSessionActive: isSessionActive)
        let thresholds = SaverPolicy.Thresholds(saverOnAtCPU: settings.saverOnAtCPU,
                                                saverOffAtCPU: settings.saverOffAtCPU,
                                                saverOnAtGPU: settings.saverOnAtGPU,
                                                saverOffAtGPU: settings.saverOffAtGPU,
                                                saverOnAtBatt: settings.saverOnAtBatt,
                                                saverOnWhileCharging: settings.saverOnWhileCharging)
        if let saverOn = policy.decide(reading, thresholds) { applySaver(saverOn, source: .auto) }
    }

    private func restartPolicy() {
        monitor.resetCPU()
        policy = SaverPolicy()
    }

    // Distinguishes manual flips (skip notifications + fluctuation tracking).
    private enum ToggleSource { case auto, manual }

    private func applySaver(_ on: Bool, source: ToggleSource) {
        runChange({ $0.setLowPowerMode(on, mayPrompt: source == .manual) }) { [weak self] ok in
            guard let self else { return }
            guard ok else {
                self.appState.saverOn = self.battery.isLowPowerModeEnabled()
                return
            }
            if source == .manual {
                self.settings.autoBoost = false
                self.cancelBlinkIfActive()
            }
            // Repaint now — don't wait up to 5s for the next tick.
            let power = self.readPower(saverOn: on)
            self.showPower(power)
            self.history.append(percentage: power.percentage, state: power.state)
            if source == .auto {
                if self.settings.notificationsEnabled, self.isSessionActive { Notifier.shared.notifyToggle(saverOn: on) }
                self.recordAutoToggle()
            }
        }
    }

    // Off the main thread, and one at a time: fails at once while another change runs.
    private func runChange(_ change: @escaping (BatteryManager) -> Bool, completion: @escaping (Bool) -> Void) {
        guard !isApplyingChange else { return completion(false) }
        isApplyingChange = true
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let ok = change(battery)
            DispatchQueue.main.async {
                self.isApplyingChange = false
                completion(ok)
            }
        }
    }

    // Polls OS permission and updates appState.notificationsBlocked.
    private func refreshNotificationAuthStatus() {
        Notifier.shared.checkAuthorizationStatus { [weak self] status in
            // Only .denied flags the banner; .notDetermined keeps it silent.
            self?.update(\.notificationsBlocked, status == .denied)
        }
    }

    // Rolling-window flap detector. Notifies once per wake cycle when count
    // crosses the threshold; the flag clears on didWakeNotification.
    private func recordAutoToggle() {
        let now = Date()
        autoToggleTimes.append(now)
        autoToggleTimes.removeAll { now.timeIntervalSince($0) > Self.fluctuationWindow }
        guard autoToggleTimes.count >= Self.fluctuationThreshold else { return }
        guard settings.notificationsEnabled, isSessionActive, !hasNotifiedFluctuation else { return }
        hasNotifiedFluctuation = true
        Notifier.shared.notifyFluctuation()
    }

    // The user's switch in the menu. If it works, it also turns automatic mode off.
    private func manualToggle(_ on: Bool) {
        applySaver(on, source: .manual)
    }

    // Idempotent blink-timer teardown; the caller repaints.
    private func cancelBlinkIfActive() {
        guard blinkTimer != nil else { return }
        blinkTimer?.invalidate()
        blinkTimer = nil
        blinkPhase = 0
    }
}

// MARK: - Status-item session

// With this delegate AppKit handles the clicks on the status item, its highlight, and the
// keyboard navigation of the menu bar. SwiftUI's MenuBarExtra works in the same way.
@available(macOS 27, *)
extension AppDelegate: NSStatusItemExpandedInterfaceDelegate {
    func statusItem(_ statusItem: NSStatusItem, didBegin session: NSStatusItemExpandedInterfaceSession) {
        guard panel?.isVisible == true else { return showPanel() }
        // The menu stayed open without a session (see below), so this click closes it.
        DispatchQueue.main.async { [weak self] in self?.closePanel(returningFocus: true) }
    }

    func statusItemDidEndExpandedInterfaceSession(_ statusItem: NSStatusItem, animated: Bool) {
        // macOS may end the session when the focus moves. If it moved to our color panel,
        // the user still works in the menu.
        if sessionEnd == nil, NSColorPanel.sharedColorPanelExists, NSColorPanel.shared.isVisible,
           !pointerIsOnStatusItem,
           NSColorPanel.shared.isKeyWindow || NSColorPanel.shared.frame.contains(NSEvent.mouseLocation) {
            highlightStatusItem()
            return
        }
        if animated { panel?.animationBehavior = .utilityWindow }
        hidePanel(returningFocus: sessionEnd ?? pointerIsOnStatusItem)
    }
}
