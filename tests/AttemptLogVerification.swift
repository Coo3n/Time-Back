import Foundation
import Darwin

// Run with swiftc native/AttemptLog.swift tests/AttemptLogVerification.swift.
// The fixture is a private temporary directory, never the application's folder.
@main struct AttemptLogVerification {
    static func waitFor(_ condition: () throws -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while try !condition() {
            precondition(Date() < deadline, "Timed out waiting for the test writer")
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    static func main() async throws {
        let fm = FileManager.default
        let child = CommandLine.arguments.count == 3 && ["--writer", "--exit"].contains(CommandLine.arguments[1])
        let folder = child ? URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
            : fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        if !child { try fm.createDirectory(at: folder, withIntermediateDirectories: false) }
        defer { if !child { try? fm.removeItem(at: folder) } }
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
        #if !DEBUG_PREVIEW
        let history = folder.appendingPathComponent("attempt-days.json")
        let ready = folder.appendingPathComponent("test-writer-ready")
        func persisted() throws -> [String: [String: Int]] {
            try JSONDecoder().decode([String: [String: Int]].self, from: Data(contentsOf: history))
        }
        if child {
            // Deliberately submit while the parent holds the same exclusive lock.
            for _ in 0..<50 { log.record(.site, at: tomorrow) }
            let snapshot = try await log.days()
            precondition(snapshot["2026-12-27"]?["sites"] == 50)
            if CommandLine.arguments[1] == "--exit" {
                precondition(AttemptLog.hasPendingWrites)
                let before = DispatchTime.now()
                let drained = await AttemptLog.finishBeforeExit()
                precondition(!drained && DispatchTime.now() < before + .seconds(1),
                             "Quit cannot wait for a persistently unavailable lock")
                return
            }
            try Data().write(to: ready)
            let drained = await AttemptLog.finishBeforeExit()
            precondition(drained && !AttemptLog.hasPendingWrites, "Normal exit must finish a pending write")
            return
        }
        #endif
        let empty = try await log.days()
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
        let first = try await log.days()
        precondition(first == [
            "2026-12-26": ["sites":2, "apps":2, "off":1, "pauses":0, "minutes":2],
            "2026-12-27": ["sites":0, "apps":0, "off":0, "pauses":1, "minutes":0]
        ], "Unexpected daily counts: \(first)")
        DispatchQueue.concurrentPerform(iterations: 40) { _ in
            AttemptLog(folder: folder).record(.off, at: tomorrow)
        }
        let updated = try await log.days()
        precondition(updated["2026-12-27"]?["off"] == 40)
        let stored = try JSONSerialization.jsonObject(with: Data(contentsOf:
            folder.appendingPathComponent("attempt-days.json"))) as? [String:[String:Int]]
        precondition(stored == updated, "Only anonymous daily totals may persist")
        let boundary = Calendar(identifier: .gregorian).startOfDay(for: tomorrow)
        let midnight = AttemptTracker(folder: folder)
        for offset in -58...2 {
            midnight.sample(now: boundary.addingTimeInterval(Double(offset)), enabled: true, running: [], blocked: [])
        }
        let shortDays = try await log.days()
        precondition(shortDays == updated, "Seconds on opposite sides of midnight cannot combine into a monitored minute")
        for offset in 3...60 {
            midnight.sample(now: boundary.addingTimeInterval(Double(offset)), enabled: true, running: [], blocked: [])
        }
        let observed = try await log.days()
        precondition(observed["2026-12-27"]?["minutes"] == 1, "The new day needs its own 60 observed seconds")
        let split = AttemptTracker(folder: folder)
        for offset in stride(from: -60, through: -1, by: 1) {
            split.sample(now: boundary.addingTimeInterval(Double(offset)), enabled: true, running: [], blocked: [])
        }
        split.sample(now: boundary.addingTimeInterval(2), enabled: true, running: [], blocked: [])
        let splitDays = try await log.days()
        precondition(splitDays["2026-12-26"]?["minutes"] == 3 && splitDays["2026-12-27"]?["minutes"] == 1)

        func launch(_ mode: String) throws -> Process {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            process.arguments = [mode, folder.path]
            try process.run()
            return process
        }
        let fd = open(folder.appendingPathComponent("attempt-days.lock").path, O_RDWR)
        precondition(fd >= 0 && flock(fd, LOCK_EX | LOCK_NB) == 0)
        defer { close(fd) }
        let quitting = try launch("--exit")
        try await waitFor { !quitting.isRunning }
        precondition(quitting.terminationStatus == 0, "A held lock must not delay exit")
        let other = try launch("--writer")
        for _ in 0..<60 { log.record(.app, at: tomorrow) }
        try await waitFor { fm.fileExists(atPath: ready.path) }
        let queued = try await log.days()
        precondition(queued["2026-12-27"]?["apps"] == 60, "Read own pending counts")
        let unchanged = try persisted()
        precondition(unchanged == splitDays, "No writer can bypass the lock")
        precondition(flock(fd, LOCK_UN) == 0)
        try await waitFor {
            let day = try persisted()["2026-12-27"]
            return day?["sites"] == 50 && day?["apps"] == 60 && !other.isRunning
        }
        precondition(other.terminationStatus == 0)
        let totals = try await log.days()
        precondition(totals["2026-12-27"] == ["sites":50, "apps":60, "off":40, "pauses":1, "minutes":1])

        let invalid = Data("invalid history".utf8)
        try invalid.write(to: history, options: .atomic)
        log.record(.app)
        do {
            _ = try await log.days()
            preconditionFailure("An unreadable history must stay untouched")
        } catch is DecodingError {}
        let raw = try Data(contentsOf: history)
        precondition(raw == invalid)
        print("PASS: local days, deduplication, privacy, concurrent writers, lock contention, exit and unreadable history")
        #endif
    }
}
