import Foundation

@main struct SlotVerification {
    static func main() throws {
        func date(_ day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
            Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 12, day: day,
                hour: hour, minute: minute, second: second))!
        }
        let key = "app:com.hnc.Discord"
        var r = Rules(enabled: true, start: "09:00", end: "12:00", days: [0],
                      domains: ["youtube.com", "discord.com", "studio.youtube.com"], apps: ["com.hnc.Discord"])
        precondition(!r.closed(at: date(21,9,0))) // Original access semantics.
        r.scheduleMode = .block
        r.extraSlots = [.init(start: "13:00", end: "17:00", days: [0]), .init(start:"23:00", end:"02:00", days:[6])]
        let saved = try JSONEncoder().encode(r)
        let decoded = try JSONDecoder().decode(Rules.self, from: saved)
        precondition(decoded == r && r.common.valid)
        for (d,h,m,blocked) in [(20,22,59,false),(20,23,0,true),(21,1,59,true),(21,2,0,false),
                                (21,9,0,true),(21,12,0,false),(21,13,0,true),(21,17,0,false),(22,13,0,false)] {
            precondition(r.closed(at: date(d,h,m), target: key) == blocked)
        }
        let before = date(21,12,55)
        precondition(r.secondsToClose(key, at: before, used: 0, active: false) == 300)
        precondition(r.secondsToClose(key, at: date(21,12,54,59), used: 0, active: true) == nil)
        precondition(r.secondsToClose(key, at: date(21,12,59,17), used: 0, active: false) == 43)
        var stages = WarningStages()
        for (left, fire) in [(300,true),(299,false),(61,false),(60,true),(50,false),(10,true),(9,false)] {
            precondition(!stages.advance([key:left]).isEmpty == fire)
        }
        _ = stages.advance([:])
        precondition(stages.advance([key:48]) == [key])
        r.limitMinutes = 10
        precondition(r.secondsToClose(key, at: before, used: 550, active: true) == 50)
        precondition(r.secondsToClose(key, at: before, used: 550, active: false) == 300)
        r.schedules = ["domain:studio.youtube.com": AccessWindow(start:"13:00",end:"16:00",days:[0])]
        let policy = SiteSnapshot(rules: r, used: [:], now: date(21,13,0))
        for name in ["www.youtube.com", "youtu.be", "discord.com", "cdn.discordapp.com", "r.test.googlevideo.com"] {
            precondition(policy.blocks("https://" + name + "/watch?v=1"))
        }
        for name in ["notyoutube.com", "youtube.com.other.org", "studio.youtube.com", "discord.com.other.org"] {
            precondition(!policy.blocks("https://" + name))
        }
        r.pauseUntil = date(21,13,4).timeIntervalSince1970
        precondition(!SiteSnapshot(rules: r, used: [:], now: date(21,13,0)).required)
        precondition(r.secondsToClose(key, at: date(21,13,3,33), used: 0, active: false) == 27)
        r.pauseUntil = nil
        r.scheduleMode = .allow
        r.extraSlots = [.init(start:"11:59", end:"12:10", days:[0])]
        precondition(r.secondsToClose(key, at: date(21,11,59), used: 0, active: false) == nil)
        r.extraSlots = [.init(start:"12:00", end:"12:00", days:[1])]
        precondition(!r.common.valid)
        print("PASS: time slots, legacy settings, schedule boundaries, warnings, browser domains and pauses")
    }
}
