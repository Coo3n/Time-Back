import Foundation
import Darwin

/// Only calendar dates and integer totals cross the process boundary.
struct AttemptLog: Sendable {
    enum Event { case site, app, off, pause, minute }
    private struct Day: Codable {
        var sites = 0, apps = 0, off = 0, pauses = 0, minutes = 0
        var totals: [String: Int] {
            ["sites": sites, "apps": apps, "off": off, "pauses": pauses, "minutes": minutes]
        }
        mutating func add(_ event: Event, count: Int) {
            switch event {
            case .app: apps += count
            case .site: sites += count
            case .off: off += count
            case .pause: pauses += count
            case .minute: minutes += count
            }
        }
        static func + (lhs: Day, rhs: Day) -> Day {
            Day(sites: lhs.sites + rhs.sites, apps: lhs.apps + rhs.apps, off: lhs.off + rhs.off,
                pauses: lhs.pauses + rhs.pauses, minutes: lhs.minutes + rhs.minutes)
        }
    }

    let folder: URL
    private var file: URL { folder.appendingPathComponent("attempt-days.json") }

    static func day(_ date: Date) -> String {
        let local = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", local.year!, local.month!, local.day!)
    }

    private func read() throws -> [String: Day] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        return try JSONDecoder().decode([String: Day].self, from: Data(contentsOf: file))
    }

    // Both the agent and the app have a main run loop to keep responsive.
    // All access to pending is confined to this process's serial I/O queue.
    private final class Writer: @unchecked Sendable {
        let queue = DispatchQueue(label: "timeback.attempts", qos: .utility)
        let writes = DispatchGroup()
        var pending: [URL: [String: Day]] = [:]
    }
    private static let writer = Writer()

    static var hasPendingWrites: Bool {
        writer.writes.wait(timeout: .now()) == .timedOut
    }

    // A normal Quit can follow a pause/off action immediately. Give pending
    // work a chance to finish without tying up AppKit or waiting indefinitely.
    static func finishBeforeExit() async -> Bool {
        let deadline = DispatchTime.now() + .milliseconds(200)
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: writer.writes.wait(timeout: deadline) == .success)
            }
        }
    }

    func days() async throws -> [String: [String: Int]] {
        #if DEBUG_PREVIEW
        return [:]
        #else
        return try await withCheckedThrowingContinuation { continuation in
            Self.writer.queue.async {
                do {
                    // A calendar read immediately after an action sees it even
                    // while the other process owns the file lock.
                    let days = try read().merging(Self.writer.pending[file] ?? [:], uniquingKeysWith: +)
                    continuation.resume(returning: days.mapValues { $0.totals })
                } catch { continuation.resume(throwing: error) }
            }
        }
        #endif
    }

    func record(_ event: Event, at date: Date = Date(), count: Int = 1) {
        #if !DEBUG_PREVIEW
        guard count > 0 else { return }
        let key = Self.day(date)
        Self.writer.writes.enter()
        Self.writer.queue.async {
            let first = Self.writer.pending[file] == nil
            Self.writer.pending[file, default: [:]][key, default: Day()].add(event, count: count)
            // The first event keeps the group entered until the whole batch is done.
            if first { flush() } else { Self.writer.writes.leave() }
        }
        #endif
    }

    private func flush() {
        dispatchPrecondition(condition: .onQueue(Self.writer.queue))
        // The lock file keeps the same inode when the JSON file is replaced.
        let lock = folder.appendingPathComponent("attempt-days.lock")
        let fd = open(lock.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        defer { if fd >= 0 { close(fd) } }
        let locked = fd >= 0 && flock(fd, LOCK_EX | LOCK_NB) == 0
        if fd >= 0 && !locked && (errno == EWOULDBLOCK || errno == EINTR) {
            // Only one retry per file. New events accumulate by day, without
            // blocking a thread or adding a wait to application termination.
            Self.writer.queue.asyncAfter(deadline: .now() + .milliseconds(50)) { flush() }
            return
        }
        defer { Self.writer.writes.leave() }
        guard let delta = Self.writer.pending.removeValue(forKey: file),
              locked, var days = try? read() else { return }
        days.merge(delta, uniquingKeysWith: +)
        try? JSONEncoder().encode(days).write(to: file, options: .atomic)
    }
}

/// Agent main queue only. Keep process IDs and short-lived deduplication state in memory.
final class AttemptTracker {
    let log: AttemptLog
    private var previousPIDs: Set<pid_t>?
    private var lastSite: Date?
    private var lastSample: Date?
    private var observedDay: Date?
    private var remainder: TimeInterval = 0
    private var active = false

    init(folder: URL) { log = AttemptLog(folder: folder) }

    func site(at time: Date) {
        guard active else { return }
        if let lastSite, time.timeIntervalSince(lastSite) < 3 { return }
        log.record(.site, at: time)
        lastSite = time
    }

    private func consumeSignal(now: Date) {
        #if !DEBUG_PREVIEW
        struct Signal: Decodable { let at: TimeInterval }
        // Claim the current file so a newer signal can't be lost to a read/unlink race.
        let source = log.folder.appendingPathComponent("site-attempt.json")
        let claimed = log.folder.appendingPathComponent("site-attempt.pending")
        guard rename(source.path, claimed.path) == 0 else { return }
        defer { unlink(claimed.path) }
        guard let data = try? Data(contentsOf: claimed),
              let signal = try? JSONDecoder().decode(Signal.self, from: data),
              (-0.5...5).contains(now.timeIntervalSince1970 - signal.at) else { return }
        site(at: Date(timeIntervalSince1970: signal.at))
        #endif
    }

    func sample(now: Date, enabled: Bool, running: Set<pid_t>, blocked: Set<pid_t>) {
        // A scheduled shutdown of an already-open app isn't a new launch.
        if enabled, let previousPIDs {
            log.record(.app, at: now, count: blocked.subtracting(previousPIDs).count)
        }
        previousPIDs = running
        active = enabled
        consumeSignal(now: now)
        // Count observed time only, excluding sleep, service interruptions and pauses.
        if enabled, let lastSample, (0...5).contains(now.timeIntervalSince(lastSample)) {
            let calendar = Calendar(identifier: .gregorian)
            let today = calendar.startOfDay(for: now)
            // A timer tick can straddle midnight. Credit the old day first,
            // then start the new day's counter even after a pause or sleep.
            if lastSample < today {
                observe(today.timeIntervalSince(lastSample), on: calendar.startOfDay(for: lastSample))
            }
            observe(now.timeIntervalSince(max(lastSample, today)), on: today)
        }
        lastSample = enabled ? now : nil
    }

    private func observe(_ seconds: TimeInterval, on day: Date) {
        if day != observedDay { observedDay = day; remainder = 0 }
        remainder += seconds
        if remainder >= 60 {
            log.record(.minute, at: day)
            remainder -= 60
        }
    }
}
