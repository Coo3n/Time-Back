import Foundation

@main struct BlockedPageVerification {
    static func main() {
        let page = "http://127.0.0.1:8876/_timeback/blocked"
        let secret = "https://youtu.be/private?q=secret"
        func date(_ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
            Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
        }
        var rules = Rules(enabled: true, start: "18:15", end: "03:30", days: [0,1,2,3,4], domains: ["youtube.com"])
        func check(_ date: Date, _ opening: Date?, exhausted: Bool = false) {
            let snapshot = SiteSnapshot(rules: rules, used: ["domain:youtube.com": exhausted ? 900 : 0], now: date)
            let destination = snapshot.replacement(for: secret)
            let reason = exhausted ? "limit" : "schedule"
            let expected = opening.map { page + "?reason=" + reason + "&at=" + String(Int($0.timeIntervalSince1970)) }
            precondition(destination == expected)
            precondition(!snapshot.blocks(expected ?? page))
            precondition(!snapshot.blocks("https://notyoutube.com/"))
        }
        check(date(25, 16), date(25, 18, 15))
        check(date(26, 2), nil)
        check(date(26, 3, 30), date(28, 18, 15))
        rules.limitMinutes = 15
        check(date(25, 23), date(26), exhausted: true)
        check(date(26, 2), date(28, 18, 15), exhausted: true)
        rules.scheduleMode = .block
        rules.extraSlots = [.init(start: "03:00", end: "09:15", days: [5])]
        check(date(25, 23), date(26, 9, 15))
        rules.scheduleEnabled = false
        check(date(25, 23), date(26), exhausted: true)
        print("PASS: private local redirect, schedule, overnight, weekly rollover and daily limits")
    }
}
