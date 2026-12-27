import AppKit
import Carbon

// Send the same Apple events as the agent to a local fixture. No browser windows involved.
private typealias Desc = NSAppleEventDescriptor
private final class Fixture: NSObject {
    let addresses = ["https://unknown.example/a", "https://another.test/watch/x", "https://news.test/index"]
    let titles = ["Драма 3 сезон 1 серия смотреть онлайн", "Show, Season 1 Episode 5", "Обзор сериала 1 сезон 2 серия"]
    var writes = 0
    var checks = 0
    @objc func handle(_ event: Desc, reply: Desc) {
        func data(_ object: Desc) -> Desc { object.forKeyword(AEKeyword(keyAEKeyData))! }
        let spec = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))!
        let property = data(spec).typeCodeValue
        let container = spec.forKeyword(AEKeyword(keyAEContainer))!
        let code = BrowserEvents.code
        let all = Desc.list()
        func answer(_ result: Desc) { reply.setParam(result, forKeyword: AEKeyword(keyDirectObject)) }
        if property == code("ID  ") {
            all.insert(Desc(int32: 42), at: 1)
            return answer(all)
        }
        if property == code("pvis") || property == code("pmnd") { return answer(Desc(boolean: property == code("pvis"))) }
        let tab = data(container)
        let isTitle = property == code("pnam")
        let samples = isTitle ? titles : addresses
        if tab.descriptorType == typeAbsoluteOrdinal {
            for (i,s) in samples.enumerated() { all.insert(Desc(string:s),at:i+1) }
            return answer(all)
        }
        if tab.typeCodeValue == code("acTa") || tab.typeCodeValue == code("cTab") {
            return answer(Desc(string:samples[0]))
        }
        let index = Int(tab.int32Value) - 1
        if event.eventID == kAESetData {
            precondition(index == 0 && !isTitle)
            precondition(event.paramDescriptor(forKeyword: AEKeyword(keyAEData))?.stringValue == "http://127.0.0.1:8876/_timeback/blocked")
            writes += 1
        } else {
            // The second tab acquired a new document before enforcement.
            if index == 1 && !isTitle { checks += 1 }
            answer(Desc(string:index == 1 && !isTitle ? "https://unrelated.test" : samples[index]))
        }
    }
}

@main struct SeriesVerification {
    static func main() {
        let cases: [(String,String,Bool)] = [
            ("#/season-2/episode-7","Воспроизведение",true),
            ("watch?v=123","Что посмотреть из сериалов",false),
            ("index","Зимний сезон бесплатно",false),
            ("video","Серия вебинаров онлайн",false),
            ("watch/xyz", "Драма — сериал 2024 смотреть онлайн бесплатно", true),
            ("app", "Новый сериал (2026) все серии подряд", true),
            ("video", "Название 2 сезон 3 серия", true),
            ("tv/watch/123", "Mystery S02E03", true),
            ("tv/season-3/episode-21", "Example", true),
            ("serialy/drama", "Посмотреть драму онлайн в HD", true),
            ("serialy/drama", "Смотреть онлайн", true),
            ("", "Watch Show Season 2 Episode 7", true),
            ("", "Дорама смотреть онлайн бесплатно", true),
            ("", "Сериализация в Swift — смотреть онлайн", false),
            ("", "Сериал, который я советую друзьям", false),
            ("", "Трейлер сериала 2 сезон 3 серия смотреть онлайн", false),
            ("", "Breaking Bad S02E03 recap", false),
            ("", "Как смотреть сериалы онлайн", false),
            ("search?q=serial", "Сериал смотреть онлайн", false),
            ("", "Друзья — дата выхода 2 серии 6 сезона", false),
            ("article", "Обзор сериала, 1 сезон 4 серия", false),
            ("docs/series", "Time series and object serialization", false),
            ("app?query=season-5-episode-1", "Поиск", false),
            ("player/42", "Видео онлайн в HD", false),
            ("index", "Концерт смотреть онлайн бесплатно", false)
        ]
        for (path,title,expected) in cases {
            let input = "https://unknown.example/" + path
            precondition(SeriesDetector.matches(address:input,title:title) == expected, title)
        }
        let moment = Date()
        var rules = Rules(enabled:true,days:[],domains:["example.org"],series:true)
        let blocked = SiteSnapshot(rules:rules,used:[:],now:moment,checkDomains:false)
        let site = "https://example.org/a", episode = "Название 1 сезон 2 серия"
        precondition(!blocked.enforcesDomains && blocked.checksSeries && !blocked.blocks(site))
        precondition(blocked.blocks(site,title:episode))
        precondition(!blocked.blocks("http://127.0.0.1:8876/_timeback/blocked",title:episode))
        rules.pauseUntil = moment.timeIntervalSince1970+5
        precondition(!SiteSnapshot(rules:rules,used:[:],now:moment).required)
        rules.pauseUntil = nil
        rules.schedules = [Rules.seriesKey:AccessWindow(start:"10:00",end:"11:00",days:[1],scheduleEnabled:false,limitMinutes:5)]
        let opened = SiteSnapshot(rules:rules,used:[Rules.seriesKey:299],now:moment)
        precondition(!opened.checksSeries && opened.blocks(site,title:episode))
        let limited = SiteSnapshot(rules:rules,used:[Rules.seriesKey:300],now:moment)
        precondition(limited.replacement(for:"https://fresh.test",title:episode)?.contains("reason=limit") == true)
        rules.series = nil
        precondition(!SiteSnapshot(rules:rules,used:[Rules.seriesKey:300],now:moment).checksSeries)
        print("PASS: episode detection and exclusions, pause, quota, precedence, no wildcard or forced VPN")
        NSApplication.shared.setActivationPolicy(.prohibited)
        let fixture = Fixture()
        for event in [kAEGetData,kAESetData] {
            NSAppleEventManager.shared().setEventHandler(fixture,andSelector:#selector(Fixture.handle(_:reply:)),
                                                         forEventClass:kAECoreSuite,andEventID:event)
        }
        DispatchQueue.global().async {
            do {
                for safari in [true,false] {
                    let events = BrowserEvents(pid:getpid(), safari:safari)
                    let selected = try events.selectedPage(checkSeries:true)
                    precondition(selected?.isSeries == true)
                    var attempts=0
                    try events.enforce(blocked,stillActive:{true},previous:blocked,onAttempt:{attempts += 1})
                    precondition(attempts==1)
                }
                DispatchQueue.main.async {
                    precondition(fixture.writes == 2 && fixture.checks == 2)
                    print("PASS: Safari and Chrome event fixtures, redirected visible episode, moved and unrelated tabs intact")
                    exit(0)
                }
            } catch { print(error); exit(1) }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(8))
        exit(1)
    }
}
