import Foundation

/// Schedule warnings work even when the browser can't report the current tab.
/// Only the prediction for a running quota needs a fresh activity sample.
struct WarningTargets {
    private(set) var remaining = [String: Int]()
    private(set) var names = [String: String]()

    // Keep the existing app-list countdown small, without publishing site names.
    var appCountdowns: [String: Int] {
        remaining.filter { $0.value <= 300 && $0.key.hasPrefix("app:") }
    }

    init(rules: Rules?, now: Date, running: [String: String], used: [String: Double], usage: UsageState?) {
        guard let rules, rules.enabled else { return }
        let active = Set(usage.flatMap { (0..<5).contains(now.timeIntervalSince1970 - $0.updated) ? $0.active : nil } ?? [])
        // Hundreds of sites can inherit the same schedule. Evaluate it at most once per tick.
        lazy var shared = rules.secondsToClose("", at: now, used: 0, active: false)
        func add(_ key: String, _ name: String) {
            let left: Int?
            if rules.schedules?[key] == nil && (rules.limitMinutes ?? 0) == 0 {
                left = shared
            } else {
                left = rules.secondsToClose(key, at: now, used: used[key] ?? 0, active: active.contains(key))
            }
            if let left {
                remaining[key] = left
                names[key] = name
            }
        }
        for (key, name) in running { add(key, name) }
        for domain in rules.domains { add("domain:" + domain, domain == "*" ? "Все сайты" : domain) }
        for key in rules.categoryKeys { add(key, Rules.categoryNames[key] ?? "Видео") }
    }
}
