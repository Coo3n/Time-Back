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
        precondition(r.secondsToClose(key, at: date(21,12,29,57), used: 0, active: true) == nil)
        precondition(r.secondsToClose(key, at: date(21,12,30), used: 0, active: false) == 1800)
        precondition(r.secondsToClose(key, at: date(21,12,45), used: 0, active: true) == 900)
        precondition(r.secondsToClose(key, at: date(21,12,59,17), used: 0, active: false) == 43)
        var stages = WarningStages()
        for (left, fire) in [(1801,false),(1800,true),(1799,false),(901,false),(900,true),(899,false),
                             (301,false),(300,true),(299,false),(61,false),(60,true),(50,false),(10,false),(1,false)] {
            precondition(!stages.advance([key:left]).isEmpty == fire)
        }
        _ = stages.advance([:])
        precondition(stages.advance([key:48]) == [key])
        let site = "domain:youtube.com"
        let names = [key:"Discord", site:"youtube.com", Rules.seriesKey:"Сериалы"]
        var presentation = WarningStages()
        for seconds in stride(from: 1802, through: 1, by: -1) {
            let time = date(21,13,0).addingTimeInterval(-Double(seconds))
            var left = [site:seconds, Rules.seriesKey:seconds]
            if seconds <= 46 { left[key] = seconds + 255 }
            let groups = presentation.visible(left, names: names, now: time)
            let preview = [1800,900,300].contains { $0 - seconds >= 0 && $0 - seconds < 10 }
            if seconds <= 60 || preview {
                precondition(groups.first?.title == "Сайты и сериалы" && groups.first?.seconds == seconds)
                if seconds == 60 { precondition(groups.first?.subtitle == "До блокировки 01:00") }
                if seconds == 1 { precondition(groups.first?.subtitle == "До блокировки 00:01") }
                if (36...45).contains(seconds) {
                    precondition(groups.count == 2 && groups.last?.title == "Discord" && groups.last?.seconds == seconds + 255)
                } else { precondition(groups.count == 1) }
            } else { precondition(groups.isEmpty) }
        }
        precondition(presentation.visible([:], names: names, now: date(21,13,0)).isEmpty)
        let combined = presentation.visible([key:60, site:60], names: names, now: date(21,13,1))
        precondition(combined.count == 1 && combined.first?.title == "Сайты и приложения")
        let nearest = presentation.visible([key:59, site:20], names: names, now: date(21,13,2))
        precondition(nearest.first?.title == "youtube.com" && nearest.first?.seconds == 20)
        // Distinct times each get a row, whether they are timers or previews.
        let deadlines = [key:20, site:20, Rules.seriesKey:40, "app:B":60,
                         "domain:C":300, "domain:D":900, "app:E":1800]
        var simultaneous = WarningStages()
        for elapsed in -1...60 {
            let left = deadlines.mapValues { $0 - elapsed }.filter { $0.value > 0 }
            let groups = simultaneous.visible(left, names:names, now:before.addingTimeInterval(Double(elapsed)))
            let timers = [20,40,60].map { $0 - elapsed }.filter { (1...60).contains($0) }
            let early = (0..<10).contains(elapsed) ? [300,900,1800].map { $0 - elapsed } : []
            precondition(groups.map { $0.seconds } == timers + early)
            if elapsed == 0 { precondition(groups.first?.title == "Сайты и приложения") }
            if elapsed == 20 { precondition(groups.first?.title == "Сериалы") }
        }
        let crowded = (1...8).map { WarningStages.Group(keys:[key], names:names, seconds:$0) }
        for (height, count) in [(720,6),(434,6),(433,5),(298,4),(94,1),(58,1),(57,0)] {
            let stack = WarningStack(crowded, workHeight:CGFloat(height))
            precondition(stack.visible.count == count && stack.more == crowded.count - count)
            precondition(stack.visible.map { $0.seconds } == Array(1..<(count+1)))
            precondition(2 * stack.inset + CGFloat(count * 68 - 10) <= CGFloat(height))
        }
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
        precondition(r.secondsToClose(key, at: date(21,11,59), used: 0, active: false) == 660)
        let night = Rules(enabled: true, start: "18:00", end: "00:30", days: [0])
        precondition(night.secondsToClose(site, at: date(22,0,0), used: 0, active: false) == 1800)
        precondition(night.secondsToClose(site, at: date(22,0,30), used: 0, active: true) == nil)
        var budget = night
        budget.limitMinutes = 5
        precondition(budget.secondsToClose(site, at: date(21,23,59), used: 260, active: true) == 40)
        precondition(budget.secondsToClose(site, at: date(21,23,59), used: 240, active: true) == 360)
        budget.pauseUntil = date(22,0,1).timeIntervalSince1970
        precondition(budget.secondsToClose(site, at: date(21,23,59), used: 300, active: false) == nil)
        r.extraSlots = [.init(start:"12:00", end:"12:00", days:[1])]
        precondition(!r.common.valid)
        print("PASS: time slots, legacy settings, schedule boundaries, warnings, browser domains and pauses")
    }
}
