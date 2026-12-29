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

    private var thresholds: Thresholds?
    private var settled: Cause?
    private var pending: Cause?
    private var pendingReadings = 0

    // The state to switch to, or nil to leave Low Power Mode as it is.
    mutating func decide(_ reading: Reading, _ thresholds: Thresholds) -> Bool? {
        if thresholds != self.thresholds {
            self = SaverPolicy()
            self.thresholds = thresholds
        }

        guard let cause = Self.cause(reading, thresholds), cause != settled else {
            pending = nil
            return nil
        }
        pendingReadings = cause == pending ? pendingReadings + 1 : 1
        pending = cause
        guard pendingReadings >= readingsNeeded(for: cause) else { return nil }

        let isNewState = settled?.wantsSaver != cause.wantsSaver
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
    private static func cause(_ reading: Reading, _ thresholds: Thresholds) -> Cause? {
        if reading.onAdapter && !thresholds.saverOnWhileCharging { return .adapter }
        if reading.battery <= thresholds.saverOnAtBatt { return .lowBattery }
        if reading.gpu > thresholds.saverOffAtGPU { return .highLoad }
        guard let cpu = reading.cpu else { return nil }
        if cpu > thresholds.saverOffAtCPU { return .highLoad }
        return cpu <= thresholds.saverOnAtCPU && reading.gpu <= thresholds.saverOnAtGPU ? .lowLoad : nil
    }
}
