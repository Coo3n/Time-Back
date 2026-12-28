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
        precondition(sample(1803).remaining.isEmpty)
        var stages = WarningStages()
        var triggers = [Int]()
        for left in (0...1802).reversed() {
            let snapshot = sample(left)
            if left == 0 { precondition(snapshot.remaining.isEmpty) }
            else { precondition(snapshot.remaining == [website: left, series: left]) }
            if !stages.advance(snapshot.remaining).isEmpty { triggers.append(left) }
        }
        precondition(triggers == [1800, 900, 300, 60])
        // A short window must not announce itself as soon as it opens.
        for minutes in [1, 2, 3, 5, 7, 15, 30] {
            var brief = rules
            brief.days = [1]
            brief.start = String(format: "00:%02d", 30 - minutes)
            var seen = WarningStages()
            var fired = [Int]()
            for left in (0...(minutes * 60 + 1)).reversed() {
                let time = close.addingTimeInterval(-Double(left))
                let targets = WarningTargets(rules: brief, now: time, running: [:], used: [:], usage: nil)
                if !seen.advance(targets.remaining).isEmpty { fired.append(left) }
            }
            precondition(fired == [1800, 900, 300].filter { $0 < minutes * 60 } + [60])
        }
        var wake = WarningStages()
        for (left, fire) in [(1500,false),(700,false),(301,false),(299,true),(301,false),(300,false),(40,true)] {
            precondition(!wake.advance([website: left]).isEmpty == fire)
        }
        var resume = WarningStages()
        _ = resume.visible([series: 901], names: [:], now: close.addingTimeInterval(-600))
        precondition(resume.visible([series: 900], names: [:], now: close).isEmpty)
        var late = WarningStages()
        precondition(late.visible([series: 27], names: [:], now: close).first?.seconds == 27)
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
