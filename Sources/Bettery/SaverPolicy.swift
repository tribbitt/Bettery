// Decides when automatic mode switches Low Power Mode. It gets one reading every 5 seconds
// and answers once for each change of the wanted state, so a later change by the user stays
// until the wanted state changes again.
struct SaverPolicy {
    struct Reading {
        var cpu: Double?        // nil: not measured yet
        var gpu: Double
        var battery: Double
        var onAdapter: Bool
        var saverOn: Bool
        // False while another user of this Mac has the screen.
        var isSessionActive = true
    }

    struct Thresholds: Equatable {
        var saverOnAtCPU: Double
        var saverOffAtCPU: Double
        var saverOnAtGPU: Double
        var saverOffAtGPU: Double
        var saverOnAtBatt: Double
        var saverOnWhileCharging: Bool
    }

    private enum Cause {
        case adapter, lowBattery, highLoad, lowLoad
        var wantsSaver: Bool { self == .lowBattery || self == .lowLoad }
    }

    // One minute. A shorter wait switches back and forth during work with short pauses.
    static let readingsAfterLoad = 12
    // A loose plug drops the power for a second, so one reading is not enough.
    static let readingsForOthers = 2
    // A low battery ends this much above the limit, so that a level at the limit does not
    // switch back and forth.
    static let batteryMargin = 2.0

    private var thresholds: Thresholds?
    private var settled: Cause?
    private var pending: Cause?
    private var pendingReadings = 0

    // The state to switch to, or nil to leave Low Power Mode as it is.
    mutating func decide(_ reading: Reading, _ thresholds: Thresholds) -> Bool? {
        // Each user can have Bettery open with other thresholds. Only the one at the screen
        // decides.
        guard reading.isSessionActive else {
            self = SaverPolicy()
            return nil
        }
        if thresholds != self.thresholds {
            self = SaverPolicy()
            self.thresholds = thresholds
        }

        guard let cause = cause(reading, thresholds), cause != settled else {
            pending = nil
            return nil
        }
        pendingReadings = cause == pending ? pendingReadings + 1 : 1
        pending = cause
        guard pendingReadings >= readingsNeeded(for: cause) else { return nil }

        // A battery that gets low is always news, also if the user turned Low Power Mode off.
        let isNewState = cause == .lowBattery || settled?.wantsSaver != cause.wantsSaver
        settled = cause
        pending = nil
        return isNewState && reading.saverOn != cause.wantsSaver ? cause.wantsSaver : nil
    }

    private func readingsNeeded(for cause: Cause) -> Int {
        switch cause {
        case .highLoad: return 1
        case .lowLoad where settled == .highLoad: return Self.readingsAfterLoad
        default: return Self.readingsForOthers
        }
    }

    // nil between the "on" and "off" thresholds: no change is wanted.
    private func cause(_ reading: Reading, _ thresholds: Thresholds) -> Cause? {
        if reading.onAdapter && !thresholds.saverOnWhileCharging { return .adapter }
        if reading.battery <= thresholds.saverOnAtBatt
            || settled == .lowBattery && reading.battery < thresholds.saverOnAtBatt + Self.batteryMargin {
            return .lowBattery
        }
        if reading.gpu > thresholds.saverOffAtGPU { return .highLoad }
        guard let cpu = reading.cpu else { return nil }
        if cpu > thresholds.saverOffAtCPU { return .highLoad }
        return cpu <= thresholds.saverOnAtCPU && reading.gpu <= thresholds.saverOnAtGPU ? .lowLoad : nil
    }
}
