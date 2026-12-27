import Foundation
import Darwin

/// Only calendar dates and integer totals cross the process boundary.
struct AttemptLog {
    enum Event { case site, app, off, pause, minute }
    private struct Day: Codable {
        var sites = 0, apps = 0, off = 0, pauses = 0, minutes = 0
        var totals: [String: Int] {
            ["sites": sites, "apps": apps, "off": off, "pauses": pauses, "minutes": minutes]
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

    func days() throws -> [String: [String: Int]] {
        #if DEBUG_PREVIEW
        return [:]
        #else
        return try read().mapValues { $0.totals }
        #endif
    }

    // Use a separate lock file: atomic replacement changes the inode of the data file.
    // Statistics failures must never interrupt enforcement or replace unreadable history.
    func record(_ event: Event, at date: Date = Date(), count: Int = 1) {
        #if !DEBUG_PREVIEW
        guard count > 0 else { return }
        let lock = folder.appendingPathComponent("attempt-days.lock")
        let fd = open(lock.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { return }
        defer { flock(fd, LOCK_UN) }
        guard var days = try? read() else { return }
        let key = Self.day(date)
        var day = days[key] ?? Day()
        switch event {
        case .app: day.apps += count
        case .site: day.sites += count
        case .off: day.off += count
        case .pause: day.pauses += count
        case .minute: day.minutes += count
        }
        days[key] = day
        try? JSONEncoder().encode(days).write(to: file, options: .atomic)
        #endif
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
