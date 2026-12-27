import Foundation

/// A narrow view of existing rules. No complete rules database crosses the group bridge.
enum SafariAgentSnapshot {
    static func make(rules: Rules?, usage: UsageState?, workerRunning: Bool, now: Date) -> (targets: [[String: Any]], healthy: Bool) {
        guard let rules else { return ([], false) }
        let seconds = usage?.secondsForDay(now) ?? [:]
        let targets: [[String: Any]] = rules.domains.map { domain in
            let key = "domain:" + domain
            return ["domain": domain, "blocked": rules.closed(at: now, target: key, usedSeconds: seconds[key] ?? 0)]
        }
        let healthy = workerRunning && usage?.proxyRunning == true && usage?.error == nil &&
            SafariPulse.fresh(usage?.updated, now: now.timeIntervalSince1970)
        return (targets, healthy)
    }
}
