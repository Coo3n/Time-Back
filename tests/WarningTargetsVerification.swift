import Foundation

@main struct WarningTargetsVerification {
    static func main() {
        let calendar = Calendar.autoupdatingCurrent
        let close = calendar.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 0, minute: 30))!
        let app = "app:example", website = "domain:example.org", series = Rules.seriesKey
        var rules = Rules(enabled: true, start: "18:00", end: "00:30", days: [0],
                          domains: ["example.org"], apps: ["example"], series: true)
        func sample(_ left: Int, running: [String: String] = [:], usage: UsageState? = nil) -> WarningTargets {
            let now = close.addingTimeInterval(-Double(left))
            return WarningTargets(rules: rules, now: now, running: running,
                                  used: usage?.secondsForDay(now) ?? [:], usage: usage)
        }
        // No browser integration or running app required for scheduled sites.
        precondition(sample(1801).remaining.isEmpty)
        var stages = WarningStages()
        var triggers = [Int]()
        for left in (0...1800).reversed() {
            let snapshot = sample(left)
            if left == 0 { precondition(snapshot.remaining.isEmpty) }
            else { precondition(snapshot.remaining == [website: left, series: left]) }
            if !stages.advance(snapshot.remaining).isEmpty { triggers.append(left) }
        }
        precondition(triggers == [1800, 900, 300, 60])
        let running = [app: "Example"]
        precondition(sample(900, running: running).remaining[app] == 900)
        precondition(sample(900, running: running).appCountdowns.isEmpty)
        precondition(sample(60, running: running).appCountdowns == [app: 60])
        rules.schedules = [website: AccessWindow(start: "18:00", end: "01:00", days: [0], limitMinutes: 5)]
        let now = close.addingTimeInterval(-60)
        var usage = UsageState(updated: now.timeIntervalSince1970, date: "2026-12-29",
                               seconds: [website: 271], active: [website])
        precondition(sample(60, usage: usage).remaining == [website: 29, series: 60])
        usage.updated -= 10
        precondition(sample(60, usage: usage).remaining == [series: 60])
        rules.series = false
        precondition(sample(60).remaining.isEmpty)
        rules.enabled = false
        precondition(sample(60, running: running).remaining.isEmpty)
        print("PASS: 30/15/5/1 at midnight, sites, series, running apps, fresh quota and disabled rules")
    }
}
