import AppKit
import SwiftUI
import Combine

private extension Publisher where Failure == Never {
    // Drops the initial @Published emission and erases the value, so many
    // publishers with different element types can MergeMany into one sink.
    func voidChanges() -> AnyPublisher<Void, Never> {
        dropFirst().map { _ in () }.eraseToAnyPublisher()
    }
}

// Top-anchored panel: expands downward from a fixed top edge.
final class TopAnchoredPanel: NSPanel {
    var topY: CGFloat = 0
    var onCancel: (() -> Void)?

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        var rect = frameRect
        if topY > 0 { rect.origin.y = topY - rect.size.height }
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
    private var panel: TopAnchoredPanel!
    private var eventMonitor: Any?
    private var switchObserver: AnyCancellable?

    let settings = Settings.shared
    private let history = BatteryHistory.shared
    private let monitor = SystemMonitor()
    private let battery = BatteryManager()
    private let appState = AppState()

    private var timer: Timer?
    private var cancellables = Set<AnyCancellable>()
    private var wakeObserver: NSObjectProtocol?
    private var screenSleepObserver: NSObjectProtocol?
    private var screenWakeObserver: NSObjectProtocol?
    // guards applySaver so two ticks can't stack concurrent osascript
    // admin dialogs while the first is still mid-flight
    private var isApplyingChange = false
    // no Party Mode chroma cycling when the screen is off cus no point
    private var screenAsleep = false

    // Cached last sample so the icon can be rebuilt off-tick when a Settings
    // color/asset change arrives, without waiting for the next 5-sec tick.
    var lastBatteryPct: Double = 100
    var lastBatteryState: BatteryState = .saverOff

    // Icon-rendering state owned here (extensions can't add stored props on classes).
    var iconAssetCache: [String: IconAsset] = [:]
    var partyFrame: Int = 0
    var partyIconLayer: CALayer?
    var partyAnimationKey: PartyCacheKey?
    // Pre-rasterized party frames so per-frame cost is one button.image swap.
    var partyCache: (key: PartyCacheKey, images: [NSImage])?

    // eedge-triggered policy, only toggle on transitions. Level-triggered
    // logic would revert the user's manual flips on the very next tick because
    // the underlying conditions still hold.
    private var prevHighLoad: Bool? = nil
    private var prevBattHealthy: Bool? = nil
    private var prevCharging: Bool? = nil

    // Fires the warning blink when low battery starts
    private var prevFillSlot: FillSlot?

    // 6 phases × 500ms = 3-sec blink. Even = full-fill warning, odd = empty.
    // refreshIcon and syncPartyTimer short-circuit while blinkTimer is live.
    private var blinkTimer: Timer?
    var blinkPhase: Int = 0       // read by renderBlinkFrame (extension)
    private static let blinkPhases: Int = 6
    private static let blinkPhaseInterval: TimeInterval = 0.5

    // boost (LPM off) on high load is instant, re-engage
    // waits for 2 consecutive low-load ticks (~10s) so brief dips between
    // sustained bursts don't rapidly toggle LPM.
    private var lowLoadStreak: Int = 0
    private static let lowLoadReadingsRequired: Int = 2

    // Auto-toggle timestamps within fluctuationWindow. Notifies once per wake
    // cycle when count crosses the threshold; reset on didWakeNotification.
    private var autoToggleTimes: [Date] = []
    private var hasNotifiedFluctuation: Bool = false
    private static let fluctuationWindow: TimeInterval = 300  // 5 min
    private static let fluctuationThreshold: Int = 4

    func applicationDidFinishLaunching(_ notification: Notification) {
        Notifier.shared.requestAuthorization()

        // Prime lastBattery* BEFORE setupStatusItem → refreshIcon, otherwise
        // the first paint flashes the property defaults (100%, saverOff).
        let pct = battery.batteryPercentage() ?? 100
        let charging = battery.isCharging()
        let saverOn = battery.isLowPowerModeEnabled()
        lastBatteryPct = pct
        lastBatteryState = charging ? .charging : saverOn ? .saverOn : .saverOff
        appState.saverOn = saverOn

        setupStatusItem()
        setupPanel()
        setupColorPanelAccessory()
        history.loadHistorical()
        observeWake()
        startLoop()
        refreshNotificationAuthStatus()
        // Settling reconcile: lets IOKit + CPU/GPU samples stabilize before policy fires.
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            self?.reconcileBehavior()
        }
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
        // Flush samples since the last throttled write.
        history.saveNow()
    }

    // didWake: re-parse pmset so just-ended sleep intervals show up. 2.5s
    // delay lets powerd flush the Wake event before we re-read the log.
    private func observeWake() {
        let nc = NSWorkspace.shared.notificationCenter
        wakeObserver = nc.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // Re-arm fluctuation notifier for this wake cycle.
            self?.hasNotifiedFluctuation = false
            // Immediate tick — don't wait up to 5s for the timer.
            self?.tick()
            // OS notification permission may have changed during sleep.
            self?.refreshNotificationAuthStatus()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                self?.history.loadHistorical()
            }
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
    }

    // MARK: - Status item

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            // .imageRight places the image tothe right of the title (percentage)
            button.imagePosition = .imageRight
            button.font = NSFont.systemFont(ofSize: 11, weight: .medium)
            button.imageHugsTitle = true
            button.action = #selector(togglePanel(_:))
            button.target = self
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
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

        // Reset edge-detection state when autoBoost re-enable so stale prevs
        // don't make issues on first tick
        settings.$autoBoost.dropFirst()
            .filter { $0 }
            .sink { [weak self] _ in
                self?.prevHighLoad = nil
                self?.prevBattHealthy = nil
                self?.prevCharging = nil
                self?.lowLoadStreak = 0
            }
            .store(in: &cancellables)

        // Threshold/policy changes → reconcileBehavior, debounced 400ms.
        // Without debounce, dragging a slider from 50→90 fires ~40 pmset attempts.
        Publishers.MergeMany([
            settings.$autoBoost.voidChanges(),
            settings.$saverOnWhileCharging.voidChanges(),
            settings.$saverOnAtCPU.voidChanges(),
            settings.$saverOffAtCPU.voidChanges(),
            settings.$saverOnAtGPU.voidChanges(),
            settings.$saverOffAtGPU.voidChanges(),
            settings.$saverOnAtBatt.voidChanges(),
        ])
        .debounce(for: .milliseconds(400), scheduler: RunLoop.main)
        .sink { [weak self] in self?.reconcileBehavior() }
        .store(in: &cancellables)

        // Re-check macOS notification permission when the user toggles the
        // Bettery notifications setting on — covers the case where they
        // disabled then re-enabled via System Settings, or first-time enable
        // after the OS prompt was declined.
        settings.$notificationsEnabled.dropFirst()
            .filter { $0 }
            .sink { [weak self] _ in self?.refreshNotificationAuthStatus() }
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
        syncPartyTimer()
    }

    // Mounts a per-slot Party toggle in NSColorPanel.accessoryView while a
    // fill picker is open. Each fill row sets appState.activeFillSlot before
    // the panel opens; closing the panel clears the slot.
    private func setupColorPanelAccessory() {
        appState.$activeFillSlot
            .removeDuplicates()
            .sink { [weak self] slot in
                guard let self else { return }
                if let slot = slot {
                    let hosting = NSHostingView(rootView: ColorPanelAccessory(settings: self.settings, slot: slot))
                    hosting.frame = NSRect(x: 0, y: 0, width: 260, height: 36)
                    NSColorPanel.shared.accessoryView = hosting
                } else {
                    NSColorPanel.shared.accessoryView = nil
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: NSColorPanel.shared,
            queue: .main
        ) { [weak self] _ in
            self?.appState.activeFillSlot = nil
        }
    }

    // Early-return guard: lets not reapply every 5 secs
    private var lastAppliedTitle: String?
    private var lastAppliedDark: Bool?

    // Dark Icon = black via attributedTitle; otherwise plain .title so
    // macOS picks the auto menubar color (light/dark aware).
    // icon itself won't be native bc 
    private func updateMenuBarTitle(percentage: Double) {
        let newTitle: String
        if settings.showPercentage {
            let pct = max(0, min(100, Int(percentage.rounded())))
            newTitle = "\(pct)%"
        } else {
            newTitle = ""
        }
        guard let button = statusItem.button else { return }

        let dark = settings.darkIcon
        if lastAppliedTitle == newTitle, lastAppliedDark == dark { return }

        let widthChanged = lastAppliedTitle != newTitle
        if dark {
            button.attributedTitle = NSAttributedString(
                string: newTitle,
                attributes: [
                    .foregroundColor: NSColor.black,
                    .font: NSFont.menuBarFont(ofSize: 0)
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
        guard let button = statusItem.button else { return }
        if currentStateIsParty && !screenAsleep {
            ensurePartyAnimation()
        } else {
            stopPartyAnimation()
            partyCache = nil
            button.image = composedIcon(percentage: lastBatteryPct, state: lastBatteryState)
        }
    }

    // 3-second warning blink. Idempotent — re-trigger during a blink is a no-op.
    private func triggerLowBatteryBlink() {
        guard blinkTimer == nil else { return }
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
        if percentage < settings.saverOnAtBatt { return .lowBattery }
        return state == .saverOn ? .saver : .standard
    }

    func isPartyState(percentage: Double, state: BatteryState) -> Bool {
        settings.isParty(for: fillSlot(percentage: percentage, state: state))
    }

    private var currentStateIsParty: Bool {
        isPartyState(percentage: lastBatteryPct, state: lastBatteryState)
    }

    // Single decision point for party animation lifecycle. Short-circuits
    // during blinks; the blink's tail calls refreshIcon to re-enter party.
    private func syncPartyTimer() {
        if blinkTimer != nil { return }
        if currentStateIsParty && !screenAsleep {
            ensurePartyAnimation()
        } else {
            stopPartyAnimation()
            // Restore the static icon if we just left party.
            if !currentStateIsParty, let button = statusItem.button {
                button.image = composedIcon(percentage: lastBatteryPct, state: lastBatteryState)
            }
        }
    }

    // MARK: - Panel

    private func setupPanel() {
        let root = MainMenuView(
            history: history,
            settings: settings,
            state: appState,
            onQuit: { NSApp.terminate(nil) },
            onToggle: { [weak self] on in self?.manualToggle(on) },
            onInstallSudoers: { [weak self] in self?.battery.installSudoersRule() ?? false }
        )
        // .preferredContentSize lets the panel auto-resize as the SwiftUI tree changes.
        let hc = NSHostingController(rootView: root)
        hc.sizingOptions = [.preferredContentSize]

        // .nonactivatingPanel lets it take clicks and typing while another app stays active.
        panel = TopAnchoredPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.contentViewController = hc
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .popUpMenu
        panel.animationBehavior = .none
        panel.isMovable = false
        panel.hasShadow = true
        // Hide it ourselves so that the monitors are removed too.
        panel.hidesOnDeactivate = false
        // Without this, opening it over a full-screen app shows it on another Space.
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.onCancel = { [weak self] in self?.hidePanel() }
    }

    @objc private func togglePanel(_ sender: Any?) {
        if panel.isVisible {
            hidePanel()
        } else {
            showPanel()
        }
    }

    private func showPanel() {
        guard let button = statusItem.button,
              let buttonWindow = button.window else { return }

        // OS permission may have changed since last check.
        refreshNotificationAuthStatus()

        // Anchor the panel's top to the button's bottom.
        let buttonRect = buttonWindow.convertToScreen(
            button.convert(button.bounds, to: nil)
        )
        panel.topY = buttonRect.minY

        // Force initial layout so preferredContentSize is populated.
        panel.contentViewController?.view.layoutSubtreeIfNeeded()
        let size = panel.contentViewController?.preferredContentSize ?? CGSize(width: 280, height: 320)
        // Right-align to button, clamped to the screen bounds.
        let screenMaxX = buttonRect.minX > 0
            ? (NSScreen.screens.first(where: { $0.frame.contains(buttonRect.origin) }) ?? NSScreen.main)?.frame.maxX ?? buttonRect.maxX
            : (NSScreen.main?.frame.maxX ?? buttonRect.maxX)
        var panelX = buttonRect.maxX - size.width
        panelX = min(panelX, screenMaxX - size.width)
        panelX = max(panelX, 0)
        panel.setFrame(NSRect(x: panelX, y: 0, width: size.width, height: size.height),
                       display: true)
        // Do not activate the app: that takes the focus from the user's window and does not
        // give it back. A key panel still gets Escape and typing, and draws active switches.
        panel.orderFrontRegardless()
        panel.makeKey()

        // Drop any stale monitors before installing fresh ones.
        removePanelMonitors()

        // Global monitor fires on clicks in other apps (and can fire for status-bar
        // clicks when inactive). Ignore clicks inside our status-bar button so
        // togglePanel closes the panel instead of closing and immediately reopening.
        eventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self else { return }
            if let buttonFrame = self.statusItem.button?.window?.frame,
               buttonFrame.contains(NSEvent.mouseLocation) {
                return
            }
            self.hidePanel()
        }
        let center = NSWorkspace.shared.notificationCenter
        switchObserver = center.publisher(for: NSWorkspace.didActivateApplicationNotification)
            // The color panel activates this app.
            .filter { $0.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication != .current }
            .merge(with: center.publisher(for: NSWorkspace.activeSpaceDidChangeNotification))
            .sink { [weak self] _ in self?.hidePanel() }
    }

    private func hidePanel() {
        panel.orderOut(nil)
        removePanelMonitors()
    }

    private func removePanelMonitors() {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
        switchObserver = nil
    }

    // MARK: - Sampling loop

    private func startLoop() {
        _ = monitor.sampleCPU()
        timer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        timer?.fire()
    }

    private func tick() {
        let cpu = monitor.sampleCPU()
        let gpu = monitor.sampleGPU()
        // Last-known fallback so a transient IOKit nil doesn't mask low-battery.
        let battPct = battery.batteryPercentage() ?? lastBatteryPct
        let charging = battery.isCharging()
        let saverOn = battery.isLowPowerModeEnabled()
        appState.saverOn = saverOn
        appState.powerSource = battery.powerSourceName()
        appState.significantApps = AssertionsMonitor.appsUsingSignificantEnergy()
        updateMenuBarTitle(percentage: battPct)

        let state: BatteryState = charging ? .charging : saverOn ? .saverOn : .saverOff
        lastBatteryPct = battPct
        lastBatteryState = state

        // Warning blink on the transition INTO low-battery. Skipped (along
        // with prevFillSlot updates) while display is asleep, so the post-wake
        // tick can still see the transition and blink for the now-visible user.
        // First tick (prevFillSlot == nil) is also exempt.
        let newSlot = fillSlot(percentage: battPct, state: state)
        if !screenAsleep {
            if settings.warningBlinkEnabled,
               let prev = prevFillSlot, prev != .lowBattery, newSlot == .lowBattery {
                triggerLowBatteryBlink()
            }
            prevFillSlot = newSlot
        }

        syncPartyTimer()
        refreshIcon()
        history.append(percentage: battPct, state: state)
        if settings.autoBoost {
            evaluatePolicy(cpu: cpu, gpu: gpu, batt: battPct, charging: charging, saverOn: saverOn)
        }
    }

    private func evaluatePolicy(cpu: Double, gpu: Double, batt: Double, charging: Bool, saverOn: Bool) {
        // No stacking — one pending toggle is enough.
        guard !isApplyingChange else { return }

        let highLoad = cpu > settings.saverOffAtCPU || gpu > settings.saverOffAtGPU
        let loadLow = cpu <= settings.saverOnAtCPU && gpu <= settings.saverOnAtGPU
        let battHealthy = batt > settings.saverOnAtBatt
        let wantsSaver = !charging || settings.saverOnWhileCharging

        // Streak counts consecutive ticks where we're boosted AND would
        // re-engage saver — non-qualifying ticks reset it. Drives the
        // asymmetric debounce (boost-off immediate, boost-on delayed).
        if !saverOn && loadLow && battHealthy && wantsSaver {
            lowLoadStreak += 1
        } else {
            lowLoadStreak = 0
        }

        defer {
            prevHighLoad = highLoad
            prevBattHealthy = battHealthy
            prevCharging = charging
        }

        // First tick has nothing to compare against.
        guard let wasHighLoad = prevHighLoad,
              let wasBattHealthy = prevBattHealthy,
              let wasCharging = prevCharging else { return }

        // Plugged in → apply saver-while-charging preference.
        if !wasCharging && charging {
            if settings.saverOnWhileCharging && !saverOn { applySaver(true); return }
            if !settings.saverOnWhileCharging && saverOn { applySaver(false); return }
        }
        // Unplugged → saver on (skip if load is high; streak will catch up later).
        if wasCharging && !charging && !saverOn && loadLow {
            lowLoadStreak = 0
            applySaver(true)
            return
        }
        // Load rose past threshold → saver off (immediate; user wants perf now).
        if !wasHighLoad && highLoad && battHealthy && saverOn {
            applySaver(false)
            return
        }
        // Debounced re-engage: load held low for N consecutive ticks.
        if lowLoadStreak >= Self.lowLoadReadingsRequired && !saverOn {
            lowLoadStreak = 0
            applySaver(true)
            return
        }
        // Battery dropped below threshold → saver on (urgent, no debounce).
        if wasBattHealthy && !battHealthy && !saverOn {
            applySaver(true)
        }
    }

    // Distinguishes manual flips (skip notifications + fluctuation tracking).
    private enum ToggleSource { case auto, manual }

    private func applySaver(_ on: Bool, source: ToggleSource = .auto) {
        isApplyingChange = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let ok = self.battery.setLowPowerMode(on)
            DispatchQueue.main.async {
                self.isApplyingChange = false
                guard ok else { return }
                self.appState.saverOn = on
                // Repaint now — don't wait up to 5s for the next tick.
                let charging = self.battery.isCharging()
                self.lastBatteryState = charging ? .charging : on ? .saverOn : .saverOff
                self.history.append(percentage: self.lastBatteryPct, state: self.lastBatteryState)
                self.updateMenuBarTitle(percentage: self.lastBatteryPct)
                self.syncPartyTimer()
                self.refreshIcon()
                if self.settings.notificationsEnabled, source == .auto {
                    Notifier.shared.notifyToggle(saverOn: on)
                }
                if source == .auto {
                    self.recordAutoToggle()
                }
            }
        }
    }

    // Polls OS permission and updates appState.notificationsBlocked.
    private func refreshNotificationAuthStatus() {
        Notifier.shared.checkAuthorizationStatus { [weak self] status in
            // Only .denied flags the banner; .notDetermined keeps it silent.
            self?.appState.notificationsBlocked = (status == .denied)
        }
    }

    // Rolling-window flap detector. Notifies once per wake cycle when count
    // crosses the threshold; the flag clears on didWakeNotification.
    private func recordAutoToggle() {
        let now = Date()
        autoToggleTimes.append(now)
        autoToggleTimes.removeAll { now.timeIntervalSince($0) > Self.fluctuationWindow }
        guard autoToggleTimes.count >= Self.fluctuationThreshold else { return }
        guard settings.notificationsEnabled, !hasNotifiedFluctuation else { return }
        hasNotifiedFluctuation = true
        Notifier.shared.notifyFluctuation()
    }

    // User-driven flip in our menu. Disables autoBoost (policy would undo it
    // on the next tick) and cancels any active blink for instant feedback.
    private func manualToggle(_ on: Bool) {
        cancelBlinkIfActive()
        settings.autoBoost = false
        applySaver(on, source: .manual)
    }

    // Idempotent blink-timer teardown; the next applySaver completion repaints.
    private func cancelBlinkIfActive() {
        guard blinkTimer != nil else { return }
        blinkTimer?.invalidate()
        blinkTimer = nil
        blinkPhase = 0
    }

    // Re-evaluates intended state and repaints. Always repaints because
    // threshold changes can shift the fill color even without flipping saver.
    private func reconcileBehavior() {
        if settings.autoBoost { reconcileSaverState() }
        refreshIcon()
    }

    // Applies the autoBoost target state if it diverges from the live state.
    private func reconcileSaverState() {
        guard !isApplyingChange else { return }
        let cpu = monitor.sampleCPU()
        let gpu = monitor.sampleGPU()
        // Last-known fallback so a transient IOKit nil doesn't mask low-battery.
        let batt = battery.batteryPercentage() ?? lastBatteryPct
        let charging = battery.isCharging()
        let saverOn = battery.isLowPowerModeEnabled()

        let highLoad = cpu > settings.saverOffAtCPU || gpu > settings.saverOffAtGPU
        let battHealthy = batt > settings.saverOnAtBatt
        let wantsSaver = !charging || settings.saverOnWhileCharging

        let desired: Bool
        if !battHealthy {
            desired = true                  // low battery overrides everything
        } else if highLoad && wantsSaver {
            desired = false                 // high load — back off temporarily
        } else {
            desired = wantsSaver
        }

        if desired != saverOn { applySaver(desired) }
    }
}
