import Foundation

// Run with swiftc native/AttemptLog.swift tests/AttemptLogVerification.swift.
// The fixture is a private temporary directory, never the application's folder.
@main struct AttemptLogVerification {
    static func main() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        let tracker = AttemptTracker(folder: folder)
        let log = tracker.log
        let start = Calendar(identifier: .gregorian).date(from: DateComponents(
            year: 2026, month: 12, day: 26, hour: 12))!
        let tomorrow = start.addingTimeInterval(86400)
        let signal = folder.appendingPathComponent("site-attempt.json")
        func publish(_ offset: Double) throws {
            try JSONEncoder().encode(["at": start.timeIntervalSince1970 + offset])
                .write(to: signal, options: .atomic)
        }
        func sample(_ seconds: Double, _ running: Set<pid_t> = [], _ blocked: Set<pid_t> = [],
                    enabled: Bool = true) {
            tracker.sample(now: start.addingTimeInterval(seconds), enabled: enabled, running: running, blocked: blocked)
        }
        let empty = try log.days()
        precondition(empty.isEmpty)
        #if DEBUG_PREVIEW
        log.record(.off, at: start)
        for t in 0...61 { sample(Double(t)) }
        tracker.site(at: start)
        let files = try fm.contentsOfDirectory(atPath: folder.path)
        precondition(files.isEmpty)
        print("PASS: preview has no history or writes")
        #else
        sample(0, [40])                                  // app already open
        sample(1, [40], [40])                            // schedule boundary, no launch
        sample(2, [40,41], [40,41])                      // one actual launch
        tracker.site(at: start.addingTimeInterval(2))
        try publish(2.4)                                  // guard + extension: same attempt
        sample(3, [40,41], [40,41])
        precondition(!fm.fileExists(atPath: signal.path))
        try publish(5)
        sample(5, [40,41], [40,41])
        tracker.site(at: start.addingTimeInterval(5.1))  // extension + guard: same attempt
        try publish(-20)
        sample(6)
        for t in 7...61 { sample(Double(t), [41], [41]) } // second launch, same PID
        sample(620)                                      // sleep
        try publish(621)
        sample(621, enabled: false)
        tracker.site(at: start.addingTimeInterval(622))
        sample(720)
        for t in 721...779 { sample(Double(t)) }
        log.record(.off, at: start)
        log.record(.pause, at: tomorrow)
        let first = try log.days()
        precondition(first == [
            "2026-12-26": ["sites":2, "apps":2, "off":1, "pauses":0, "minutes":2],
            "2026-12-27": ["sites":0, "apps":0, "off":0, "pauses":1, "minutes":0]
        ], "Unexpected daily counts: \(first)")
        DispatchQueue.concurrentPerform(iterations: 40) { _ in
            AttemptLog(folder: folder).record(.off, at: tomorrow)
        }
        let updated = try log.days()
        precondition(updated["2026-12-27"]?["off"] == 40)
        let stored = try JSONSerialization.jsonObject(with: Data(contentsOf:
            folder.appendingPathComponent("attempt-days.json"))) as? [String:[String:Int]]
        precondition(stored == updated, "Only anonymous daily totals may persist")
        let boundary = Calendar(identifier: .gregorian).startOfDay(for: tomorrow)
        let midnight = AttemptTracker(folder: folder)
        for offset in -58...2 {
            midnight.sample(now: boundary.addingTimeInterval(Double(offset)), enabled: true, running: [], blocked: [])
        }
        let shortDays = try log.days()
        precondition(shortDays == updated, "Seconds on opposite sides of midnight cannot combine into a monitored minute")
        for offset in 3...60 {
            midnight.sample(now: boundary.addingTimeInterval(Double(offset)), enabled: true, running: [], blocked: [])
        }
        let observed = try log.days()
        precondition(observed["2026-12-27"]?["minutes"] == 1, "The new day needs its own 60 observed seconds")
        let split = AttemptTracker(folder: folder)
        for offset in stride(from: -60, through: -1, by: 1) {
            split.sample(now: boundary.addingTimeInterval(Double(offset)), enabled: true, running: [], blocked: [])
        }
        split.sample(now: boundary.addingTimeInterval(2), enabled: true, running: [], blocked: [])
        let splitDays = try log.days()
        precondition(splitDays["2026-12-26"]?["minutes"] == 3 && splitDays["2026-12-27"]?["minutes"] == 1)
        print("PASS: local days, deduplication, process relaunch, pause, sleep, privacy and concurrent increments")
        #endif
    }
}
