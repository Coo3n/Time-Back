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
    // One cross-site budget. Never put this key in the domain or proxy list.
    static let seriesKey = "category:series"
    var series: Bool?
    var schedules: [String: AccessWindow]?
    var lockedBoot: String?
    var emergencyDay: String?
    var pauseUntil: Double?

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
        guard let session, let lockedBoot, lockedBoot != session else { return false }
        self.lockedBoot = nil
        enabled = false
        pauseUntil = nil
        return true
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
        if series != true && next.series == true {
            guard next.window(for: Self.seriesKey).hasRestriction else { return false }
            keys.append(Self.seriesKey)
            copy.series = series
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
