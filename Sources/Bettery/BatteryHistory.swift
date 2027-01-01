import Foundation
import Combine

enum BatterySource: String, Codable {
    case live    // sample taken while the app is running
    case event   // pmset log event, sparse — could be minutes or hours apart
}

struct BatterySample: Codable, Equatable {
    let timestamp: Date
    let percentage: Double
    let state: BatteryState
    let source: BatterySource

    init(timestamp: Date, percentage: Double, state: BatteryState, source: BatterySource) {
        self.timestamp = timestamp
        self.percentage = percentage
        self.state = state
        self.source = source
    }

    private enum CodingKeys: String, CodingKey {
        case timestamp, percentage, state, source
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.timestamp = try c.decode(Date.self, forKey: .timestamp)
        self.percentage = try c.decode(Double.self, forKey: .percentage)
        self.state = try c.decode(BatteryState.self, forKey: .state)

        // GOTCHA: derive source from timestamp on every load — pmset events
        // land on exact 600s boundaries, live samples never do. Overriding any
        // stored `source` lets the file self-heal from older buggy writes.
        let epoch = self.timestamp.timeIntervalSince1970
        let onBoundary = epoch.truncatingRemainder(dividingBy: PmsetLogParser.slotLength) < 0.001
        if onBoundary {
            self.source = .event
        } else if let s = try c.decodeIfPresent(BatterySource.self, forKey: .source) {
            self.source = s
        } else {
            self.source = .live
        }
    }
}

// Main thread only. The samples are always in time order, without copies, from the last
// 24 hours and never from the future. BatteryChart depends on this.
final class BatteryHistory: ObservableObject {
    static let shared = BatteryHistory(storeURL: defaultStoreURL())

    private(set) var samples: [BatterySample] = [] { willSet { publish() } }
    private(set) var sleepIntervals: [SleepInterval] = [] { willSet { publish() } }
    private(set) var adapterChanges: [AdapterChange] = [] { willSet { publish() } }

    // Not @Published: a hidden menu would still lay out and draw the graph for each sample.
    var isMenuOpen = false {
        didSet { publish() }
    }

    private func publish() {
        if isMenuOpen { objectWillChange.send() }
    }

    // The log has the times when the Mac was asleep, and when the power adapter was connected
    // while the app was not running. Only the graph needs them.
    var needsLog = true

    private static let windowDuration: TimeInterval = 24 * 3600
    // An unchanged level is saved once a minute, which is enough for the graph.
    private static let sampleInterval: TimeInterval = 60
    // 5 minutes of 5-second ticks.
    private static let appendsPerSave = 60

    private let storeURL: URL?
    private let saveQueue = DispatchQueue(label: "bettery.history", qos: .utility)
    private var appendsSinceSave = 0

    init(storeURL: URL?) {
        self.storeURL = storeURL
        loadFromDisk()
    }

    private static func defaultStoreURL() -> URL? {
        guard let appSupport = FileManager.default.urls(
                for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return nil }
        let dir = appSupport.appendingPathComponent("Bettery", isDirectory: true)
        // One-time migration from the old "betterysaver" folder name.
        let oldDir = appSupport.appendingPathComponent("betterysaver", isDirectory: true)
        if FileManager.default.fileExists(atPath: oldDir.path) &&
           !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.moveItem(at: oldDir, to: dir)
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.json")
    }

    // Synchronous so the graph has data on first render.
    private func loadFromDisk() {
        guard let storeURL, let data = try? Data(contentsOf: storeURL) else { return }
        do {
            samples = Self.cleaned(try JSONDecoder().decode([BatterySample].self, from: data), now: Date())
        } catch {
            logger.error("Cannot read the history file: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Rules for samples

    static func cleaned(_ samples: [BatterySample], now: Date) -> [BatterySample] {
        let window = now.addingTimeInterval(-windowDuration)...now
        var kept: [BatterySample] = []
        for sample in samples.filter({ window.contains($0.timestamp) && (0...100).contains($0.percentage) })
            .sorted(by: { $0.timestamp < $1.timestamp }) {
            if let last = kept.last, addsNothing(sample, after: last) { continue }
            kept.append(sample)
        }
        return kept
    }

    private static func addsNothing(_ sample: BatterySample, after last: BatterySample) -> Bool {
        let age = sample.timestamp.timeIntervalSince(last.timestamp)
        return age == 0
            || age < sampleInterval && sample.state == last.state && sample.percentage == last.percentage
    }

    // MARK: - New samples

    func append(percentage: Double, state: BatteryState, now: Date = Date()) {
        // The clock was set back.
        while let last = samples.last, last.timestamp > now { samples.removeLast() }

        let sample = BatterySample(timestamp: now, percentage: percentage, state: state, source: .live)
        if (0...100).contains(percentage), samples.last.map({ !Self.addsNothing(sample, after: $0) }) ?? true {
            samples.append(sample)
            // In time order, so everything expired sits at the front.
            let cutoff = now.addingTimeInterval(-Self.windowDuration)
            if let firstFresh = samples.firstIndex(where: { $0.timestamp >= cutoff }), firstFresh > 0 {
                samples.removeFirst(firstFresh)
            }
        }

        appendsSinceSave += 1
        if appendsSinceSave >= Self.appendsPerSave {
            appendsSinceSave = 0
            let snapshot = samples
            saveQueue.async { [weak self] in self?.write(snapshot) }
        }
    }

    // Adds the time when the app was not running or the Mac was asleep. Called when the menu
    // opens: `pmset -g log` takes more than a second of CPU time.
    func loadLogIfNeeded() {
        guard needsLog else { return }
        needsLog = false
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let log = PmsetLogParser.readLog(since: Date().addingTimeInterval(-Self.windowDuration))
            DispatchQueue.main.async {
                if let log { self?.merge(log) } else { self?.needsLog = true }
            }
        }
    }

    func merge(_ log: PmsetLogParser.Log, now: Date = Date()) {
        // The log has all events of the window, so they replace the ones read before. An event
        // stands for 10 minutes, and is not used if there is a live sample in them.
        let live = samples.filter { $0.source == .live }
        let liveSlots = Set(live.map { PmsetLogParser.slot($0.timestamp) })
        let events = log.samples.filter { !liveSlots.contains(PmsetLogParser.slot($0.timestamp)) }
        samples = Self.cleaned(live + events, now: now)
        sleepIntervals = log.sleepIntervals
        adapterChanges = log.adapterChanges
    }

    // MARK: - Saving

    // For quit. Waits for a save that is still running, which would put back older samples.
    func saveNow() {
        let snapshot = samples
        saveQueue.sync { write(snapshot) }
    }

    private func write(_ samples: [BatterySample]) {
        guard let storeURL else { return }
        do {
            try JSONEncoder().encode(samples).write(to: storeURL, options: .atomic)
        } catch {
            logger.error("Cannot save the history file: \(error.localizedDescription, privacy: .public)")
        }
    }
}
