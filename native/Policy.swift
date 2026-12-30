import Foundation

enum SiteRules {
    static let aliases = [
        "youtube.com": ["youtu.be", "youtube-nocookie.com", "googlevideo.com", "youtubei.googleapis.com"],
        "discord.com": ["discord.gg", "discordapp.com", "discordapp.net", "discord.media", "discordcdn.com"]
    ]

    static func match(_ host: String, domains: [String]) -> String? {
        func matches(_ name: String) -> Bool { host == name || host.hasSuffix("." + name) }
        let names = domains.map { $0.hasPrefix("*.") ? String($0.dropFirst(2)) : $0 }
        if let direct = names.filter({ $0 != "*" && matches($0) }).max(by: { $0.count < $1.count }) {
            return direct
        }
        for (domain, others) in aliases where names.contains(domain) && others.contains(where: matches) {
            return domain
        }
        return names.contains("*") ? "*" : nil
    }
}

enum ScheduleMode: String, Codable { case allow, block }

struct TimeSlot: Codable, Equatable {
    var start: String
    var end: String
    var days: [Int]

    var valid: Bool {
        let pattern = #"^(?:[01][0-9]|2[0-3]):[0-5][0-9]$"#
        return [start, end].allSatisfy { $0.utf8.count == 5 && $0.range(of: pattern, options: .regularExpression) != nil }
            && start != end && days.allSatisfy { 0...6 ~= $0 }
    }

    func contains(day: Int, time: String) -> Bool {
        if start < end { return days.contains(day) && start <= time && time < end }
        return (days.contains(day) && time >= start) || (days.contains((day + 6) % 7) && time < end)
    }
}

struct AccessWindow: Codable, Equatable {
    // Keep the first interval in its original location. Missing mode means legacy access hours.
    var start: String
    var end: String
    var days: [Int]
    var scheduleEnabled: Bool?
    var limitMinutes: Int?
    var backgroundAudio: Bool?
    var scheduleMode: ScheduleMode?
    var extraSlots: [TimeSlot]?

    var slots: [TimeSlot] { [TimeSlot(start: start, end: end, days: days)] + (extraSlots ?? []) }
    var valid: Bool {
        let list = slots
        return list.count <= 64 && (0...1440).contains(limitMinutes ?? 0) &&
            list.allSatisfy { $0.valid && (!$0.days.isEmpty || (list.count == 1 && scheduleMode != .block)) }
    }

    // The editor accepts up to eight access windows. Older exclusions and
    // larger schedules may still be saved unchanged alongside a timer edit.
    func canReplace(_ previous: AccessWindow) -> Bool {
        guard valid else { return false }
        if scheduleMode != .block && slots.count <= 8 { return true }
        return slots == previous.slots && (scheduleMode ?? .allow) == (previous.scheduleMode ?? .allow)
    }

    var hasRestriction: Bool { scheduleEnabled != false || (limitMinutes ?? 0) > 0 }

    // Compare the union of actual local minutes, not total duration or slot
    // count. A Sunday window can end on Monday, in the next calendar week.
    private var allowedMinutes: IndexSet {
        let day = 1440, week = 7 * day
        let all = IndexSet(integersIn: 0..<week)
        if scheduleEnabled == false { return all }
        func minute(_ time: String) -> Int {
            (Int(time.prefix(2)) ?? 0) * 60 + (Int(time.suffix(2)) ?? 0)
        }
        var minutes = IndexSet()
        for slot in slots {
            let start = minute(slot.start), end = minute(slot.end)
            for weekday in slot.days {
                let offset = day * weekday
                let stop = offset + end + (end < start ? day : 0)
                minutes.insert(integersIn: (offset + start)..<min(stop, week))
                if stop > week { minutes.insert(integersIn: 0..<(stop - week)) }
            }
        }
        return scheduleMode == .block ? all.subtracting(minutes) : minutes
    }

    func isNoLooser(than old: AccessWindow, for key: String, inheritedBy hosts: [String] = []) -> Bool {
        guard valid, old.valid else { return false }
        if let oldLimit = old.limitMinutes, oldLimit > 0 {
            guard let limitMinutes, limitMinutes > 0, limitMinutes <= oldLimit else { return false }
            // Same YouTube fallback as shared.policy.effective. A common rule
            // affects only sites that don't have their own override.
            let sites = key.hasPrefix("domain:") ? [String(key.dropFirst(7))] : hosts
            for site in sites {
                let youtube = site == "youtube.com" || site.hasSuffix(".youtube.com")
                if (old.backgroundAudio ?? youtube) && !(backgroundAudio ?? youtube) { return false }
            }
        }
        return allowedMinutes.isSubset(of: old.allowedMinutes)
    }

    func allows(_ date: Date) -> Bool {
        if scheduleEnabled == false { return true }
        let parts = Calendar.autoupdatingCurrent.dateComponents([.weekday, .hour, .minute], from: date)
        let day = ((parts.weekday ?? 2) + 5) % 7
        let time = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        let inside = slots.contains { $0.contains(day: day, time: time) }
        return scheduleMode == .block ? !inside : inside
    }

    var summary: String {
        if scheduleEnabled == false { return "Без расписания" }
        if days.isEmpty { return "Всегда заблокировано" }
        let mode = scheduleMode == .block ? "Блокировка" : "Доступ"
        return mode + " · " + slots.map { $0.start + "–" + $0.end }.joined(separator: ", ")
    }
}

struct PendingChange: Codable, Equatable {
    enum Kind: String, Codable { case save, reset, remove, unlock }
    let at: TimeInterval
    let kind: Kind
    let window: AccessWindow?
}

struct Rules: Codable, Equatable {
    var enabled = false
    var start = "19:30"
    var end = "20:00"
    var days = Array(0...6)
    var domains = [String]()
    var apps = [String]()
    var scheduleEnabled: Bool?
    var limitMinutes: Int?
    var backgroundAudio: Bool?
    var scheduleMode: ScheduleMode?
    var extraSlots: [TimeSlot]?
    var vpnGuard: Bool?
    // One cross-site budget per category. Never put these in the proxy list.
    static let seriesKey = "category:series"
    static let moviesKey = "category:movies"
    static let shortsKey = "category:shorts"
    static let categoryNames = [seriesKey: "Сериалы", moviesKey: "Фильмы", shortsKey: "Короткие видео"]
    var series: Bool?
    var movies: Bool?
    var shorts: Bool?
    var categoryKeys: [String] {
        var keys = [String]()
        if series == true { keys.append(Self.seriesKey) }
        if movies == true { keys.append(Self.moviesKey) }
        if shorts == true { keys.append(Self.shortsKey) }
        return keys
    }
    var hasTargets: Bool { !apps.isEmpty || !domains.isEmpty || !categoryKeys.isEmpty }
    var schedules: [String: AccessWindow]?
    var lockedBoot: String?
    var emergencyDay: String?
    var pauseUntil: Double?
    var persistentLock: Bool?
    var pendingChanges: [String: PendingChange]?
    var lastPauseAt: Double?
    var locked: Bool { enabled && (persistentLock == true || lockedBoot != nil) }
    static let delay: TimeInterval = 24 * 60 * 60

    // Both the agent and the editor must use the same boot identifier.
    // A rules file's modification time can change independently of a reboot.
    static let bootSession: String? = {
        var size = 0
        if sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1 {
            var bytes = [CChar](repeating: 0, count: size)
            if sysctlbyname("kern.bootsessionuuid", &bytes, &size, nil, 0) == 0 {
                return String(cString: bytes)
            }
        }
        var bootTime = timeval()
        size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &bootTime, &size, nil, 0) == 0 else { return nil }
        return "boot-\(bootTime.tv_sec)-\(bootTime.tv_usec)"
    }()

    mutating func releaseAfterRestart(session: String?) -> Bool {
        guard persistentLock != true, let session, let lockedBoot, lockedBoot != session else { return false }
        unlock()
        enabled = false
        if lastPauseAt == nil, let pauseUntil { lastPauseAt = pauseUntil - 900 }
        pauseUntil = nil
        return true
    }

    private mutating func unlock() {
        lockedBoot = nil
        persistentLock = nil
        _ = cancelChange("unlock")
    }

    func canPause(at date: Date) -> Bool {
        guard !paused(at: date) else { return false }
        if let began = lastPauseAt ?? pauseUntil.map({ $0 - 900 }) {
            return date.timeIntervalSince1970 >= began + Self.delay
        }
        return emergencyDay != Self.dayKey(date)
    }

    static func dayKey(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    func paused(at date: Date) -> Bool {
        (pauseUntil ?? 0) > date.timeIntervalSince1970
    }

    var common: AccessWindow { AccessWindow(start: start, end: end, days: days, scheduleEnabled: scheduleEnabled, limitMinutes: limitMinutes, backgroundAudio: backgroundAudio, scheduleMode: scheduleMode, extraSlots: extraSlots) }

    func window(for key: String?) -> AccessWindow {
        key.flatMap { schedules?[$0] } ?? common
    }

    // A subdomain or an alias of a limited site must not acquire a fresh budget.
    // A broader direct match must not steal an alias, e.g. googleapis.com.
    func canAppendDomain(_ domain: String) -> Bool {
        guard SiteRules.match(domain, domains: domains) == nil else { return false }
        return !domains.contains { existing in
            let name = existing.hasPrefix("*.") ? String(existing.dropFirst(2)) : existing
            return SiteRules.aliases[name]?.contains { $0.hasSuffix("." + domain) } == true
        }
    }

    func permitsAdditions(_ next: Rules) -> Bool {
        guard next.apps.starts(with: apps), next.domains.starts(with: domains) else { return false }
        let newApps = next.apps.dropFirst(apps.count)
        let newDomains = next.domains.dropFirst(domains.count)
        var seenApps = Set(apps.map { $0.lowercased() })
        guard newApps.allSatisfy({ seenApps.insert($0.lowercased()).inserted }),
              Set(newDomains).count == newDomains.count,
              newDomains.allSatisfy(canAppendDomain) else { return false }

        // Every old field and override must match after subtracting only the
        // new targets and the personal rules assigned to them in this save.
        var copy = next
        copy.apps = apps
        copy.domains = domains
        var keys = newApps.map { "app:" + $0 } + newDomains.map { "domain:" + $0 }
        for key in next.categoryKeys where !categoryKeys.contains(key) {
            guard next.window(for: key).hasRestriction else { return false }
            keys.append(key)
            switch key {
            case Self.seriesKey: copy.series = series
            case Self.moviesKey: copy.movies = movies
            case Self.shortsKey: copy.shorts = shorts
            default: return false
            }
        }
        for key in keys {
            guard schedules?[key] == nil else { return false }
            if let personal = copy.schedules?.removeValue(forKey: key) {
                guard personal.canReplace(common) else { return false }
            }
        }
        if schedules == nil && copy.schedules?.isEmpty == true { copy.schedules = nil }
        return copy == self
    }

    func closed(at date: Date, target: String? = nil, usedSeconds: Double = 0) -> Bool {
        let setting = window(for: target)
        return enabled && !paused(at: date) && (!setting.allows(date) || ((setting.limitMinutes ?? 0) > 0 && usedSeconds >= Double(setting.limitMinutes! * 60)))
    }

}

extension Rules {
    // Store only the changed field. A future release must never restore a
    // stale copy of another target, the lock or a spent emergency pause.
    mutating func request(_ kind: PendingChange.Kind, key: String, window proposed: AccessWindow? = nil, now: Date) -> Bool {
        let current = window(for: key)
        let stricter: Bool
        if kind == .unlock {
            guard key == "unlock", locked, pendingChanges?[key] == nil else { return false }
            stricter = false
        } else {
            guard key == "common" || categoryKeys.contains(key) ||
                    (key.hasPrefix("app:") && apps.contains(String(key.dropFirst(4)))) ||
                    (key.hasPrefix("domain:") && domains.contains(String(key.dropFirst(7)))) else { return false }
            if kind == .save {
                guard let proposed, proposed.canReplace(current) else { return false }
                let sites = key == "common" && proposed.backgroundAudio != current.backgroundAudio
                    ? domains.filter { schedules?["domain:" + $0] == nil } : []
                stricter = proposed.isNoLooser(than: current, for: key, inheritedBy: sites)
            } else {
                guard key != "common" else { return false }
                stricter = kind == .reset && common.isNoLooser(than: current, for: key)
            }
        }
        let change = PendingChange(at: now.timeIntervalSince1970 + Self.delay, kind: kind, window: proposed)
        if locked && !stricter {
            if pendingChanges == nil { pendingChanges = [:] }
            pendingChanges?[key] = change
        } else {
            _ = cancelChange(key)
            apply(change, key: key)
        }
        return true
    }

    mutating func cancelChange(_ key: String) -> Bool {
        guard pendingChanges?.removeValue(forKey: key) != nil else { return false }
        if pendingChanges?.isEmpty == true { pendingChanges = nil }
        return true
    }

    mutating func applyDueChanges(at date: Date) {
        guard let due = pendingChanges?.filter({ $0.value.at <= date.timeIntervalSince1970 }) else { return }
        for (key, change) in due.sorted(by: { $0.value.at < $1.value.at }) {
            if cancelChange(key) { apply(change, key: key) }
        }
    }

    private mutating func apply(_ change: PendingChange, key: String) {
        switch change.kind {
        case .save:
            guard let window = change.window, window.valid else { return }
            if key == "common" {
                start = window.start; end = window.end; days = window.days
                scheduleEnabled = window.scheduleEnabled; limitMinutes = window.limitMinutes
                backgroundAudio = window.backgroundAudio
                scheduleMode = window.scheduleMode; extraSlots = window.extraSlots
            } else {
                if schedules == nil { schedules = [:] }
                schedules?[key] = window
            }
        case .reset:
            schedules?[key] = nil
        case .remove:
            switch key {
            case Self.seriesKey: series = nil
            case Self.moviesKey: movies = nil
            case Self.shortsKey: shorts = nil
            default:
                if key.hasPrefix("app:") { apps.removeAll { $0 == key.dropFirst(4) } }
                if key.hasPrefix("domain:") { domains.removeAll { $0 == key.dropFirst(7) } }
            }
            schedules?[key] = nil
            if !hasTargets { unlock() }
        case .unlock:
            if key == "unlock" { unlock() }
        }
    }
}

extension Rules {
    // Both the agent and the editor may wake at a deadline. Use a separate
    // file for locking because an atomic rename changes the JSON file's inode.
    // Never block the UI or overwrite a concurrent edit. The agent retries
    // on its next tick and the editor prompts the user to retry stale edits.
    func write(to file: URL, replacing base: Rules, automaticTransition: Bool = false) throws {
        let fd = open(file.appendingPathExtension("lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        let conflict = NSError(domain: "TimeBack", code: 2, userInfo: [
            NSLocalizedDescriptionKey: "Правила изменились. Повтори действие."
        ])
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw conflict }
        if FileManager.default.fileExists(atPath: file.path) {
            let latest = try JSONDecoder().decode(Rules.self, from: Data(contentsOf: file))
            if latest == self { return }
            guard latest == base else { throw conflict }
        }
        try JSONEncoder().encode(self).write(to: file, options: .atomic)

        // A scheduled removal can fire with the UI closed. Mirror the desktop
        // bridge's automatic shutdown, preserving any manually connected filter.
        if automaticTransition && base.enabled && !base.domains.isEmpty && (!enabled || domains.isEmpty) {
            let control = file.deletingLastPathComponent().appendingPathComponent("network-enabled.json")
            if let data = try? Data(contentsOf: control),
               let flags = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               flags["enabled"] as? Bool == true, flags["automatic"] as? Bool == true {
                try? JSONEncoder().encode(["enabled": false, "automatic": false]).write(to: control, options: .atomic)
            }
        }
    }

    static func read(from file: URL, now: Date, session: String?, legacy: URL? = nil) -> Rules? {
        let data = (try? Data(contentsOf: file)) ?? legacy.flatMap { try? Data(contentsOf: $0) }
        guard let data, let saved = try? JSONDecoder().decode(Rules.self, from: data) else { return nil }
        var current = saved
        _ = current.releaseAfterRestart(session: session)
        current.applyDueChanges(at: now)
        if current == saved { return saved }
        do {
            try current.write(to: file, replacing: saved, automaticTransition: true)
            return current
        } catch {
            return (try? JSONDecoder().decode(Rules.self, from: Data(contentsOf: file))) ?? saved
        }
    }
}

struct AgentStatus: Codable {
    let updated: Double
    let proxyRunning: Bool
    let error: String?
    var browserStatus: [String: String]?
    var countdowns: [String: Int]?
    var build: String?
}

struct UsageState: Codable {
    func proxyReady(at now: Date) -> Bool {
        proxyRunning == true && (0..<5).contains(now.timeIntervalSince1970 - updated)
    }

    func secondsForDay(_ now: Date) -> [String: Double] {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: now)
        let today = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        return date == today ? seconds : [:]
    }

    var updated: Double
    var date: String
    var seconds: [String: Double]
    var active: [String]?
    var browsers: [String]?
    var proxyRunning: Bool?
    var error: String?
}
