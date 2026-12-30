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
    static func verifyMetadata() {
        let media = "https://player.example/watch/123"
        let tv = #"<meta content="video.tv_show" property="og:type">"#
        for url in [media, "https://smotrim.ru/brand/234", "https://smotrim.ru/video/345",
                    "https://old.yummyani.me/catalog/item/sakura", "https://mirror.example/anime/456?season=2"] {
            precondition(SeriesDetector.needsMetadata(address: url, title: "Сакура"), url)
            precondition(SeriesDetector.matchesMetadata(address: url, title: "Сакура", head: tv), url)
        }
        for url in ["https://smotrim.ru/", "https://smotrim.ru/news/123", "https://smotrim.ru/serials",
                    "https://shop.example/brand/123", "https://ozon.ru/catalog/item/123", "https://vk.com/video/123",
                    "https://user:pass@user.example/video/1", "https://youtube.com/watch/1",
                    "https://localhost/watch/123", "https://intranet.local/video/123", "http://192.168.1.1/video/1",
                    "http://[::1]/video/123", "http://127.0.0.1:8876/watch/1", "file:///watch/123", "https://example.org/",
                    media + "/private", media + "?token=123", media + "#id", "https://account.example/video/1",
                    "https://old.yummyani.me/catalog/item/sakura-2nd-season-2026-01-02"] {
            precondition(!SeriesDetector.needsMetadata(address: url, title: nil), url)
            precondition(!SeriesDetector.matchesMetadata(address: url, title: nil, head: tv), url)
        }
        for title in ["Купить билет", "Личный кабинет", "Новости", "Обзор сериала", "Трейлер", "Сериал смотреть онлайн"] {
            precondition(!SeriesDetector.needsMetadata(address: media, title: title), title)
        }
        let movieHead = #"<script type="application/ld+json">{"@type":"Movie","description":"Смотреть фильм Океан онлайн полностью"}</script>"#
        precondition(SeriesDetector.metadataCategory(address: media, title: "Океан", head: movieHead, movies: true) == Rules.moviesKey)
        precondition(SeriesDetector.metadataCategory(address: media, title: "Трейлер", head: movieHead, movies: true) == nil)
        precondition(SeriesDetector.metadataCategory(address: media, title: "Океан", head: tv + movieHead, movies: true) == Rules.seriesKey)
        precondition(!SeriesDetector.matchesMetadata(address: media, title: "Океан", head: movieHead))
        let positives = [
            #"<html><head><META PROPERTY='OG:TYPE' CONTENT='VIDEO.EPISODE'></head></html>"#,
            #"<meta property="video:series" content="https://player.example/series/123">"#,
            #"<meta name="description" content="Смотрите сериал &#171;Сакура&#187; прямо сейчас">"#,
            #"<meta name=twitter:title content="Сакура, 7 серия"><meta property='og:description' content='Смотреть онлайн'>"#,
            #"<script type="application/ld+json">{"@type":"WebPage","mainEntity":{"@type":["VideoObject","TVSeries"]}}</script>"#,
            #"<script type="application/ld+json">{"@graph":[{"@type":"https://schema.org/TVEpisode"}]}</script>"#,
            #"<script type="application/ld+json">[{"@type":"VideoObject","description":"Смотреть 1 сезон онлайн"}]</script>"#
        ]
        for head in positives {
            precondition(SeriesDetector.matchesMetadata(address: media, title: "Сакура", head: head), head)
        }
        let negatives = [
            #"<meta name=description content='Смотреть фильмы и сериалы онлайн бесплатно'>"#,
            #"<meta property='og:type' content='video.movie'><meta name='description' content='Смотреть аниме в HD'>"#,
            #"<meta property='og:title' content='Обзор 3 сезона'>"# + tv,
            #"<meta property='og:type' content='article'>"# + tv,
            #"<script type='application/ld+json'>{"@type":"Movie","relatedLink":{"@type":"TVEpisode"}}</script>"#,
            #"<script type='application/ld+json'>{"@type":"NewsArticle","mainEntity":{"@type":"TVSeries"}}</script>"#,
            #"<script type='application/ld+json'>{bad json}</script>"#,
            "<script>let x = '\(tv)'</script>", "<!--\(tv)-->", "<head></head><body>\(tv)</body>",
            "<!ENTITY foo 'placeholder'>" + tv, String(repeating: " ", count: 96 * 1024) + tv
        ]
        for (index, head) in negatives.enumerated() {
            precondition(!SeriesDetector.matchesMetadata(address: media, title: "Сакура", head: head), "negative \(index)")
        }
        print("PASS: public media gate, OG, Twitter, JSON-LD, SEO, articles, films and unrelated page exclusions")
    }

    static func main() {
        verifyMetadata()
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
            ("index", "Концерт смотреть онлайн бесплатно", false),
            ("catalog/item/sakura-2nd-season-2026-01-02", "", true),
            ("catalog/item/sakura-1st-season", "Сакура", true),
            ("catalog/item/bleach-3rd-season", "Блич", true),
            ("catalog/item/show-12th-season", "Show", true),
            ("watch/102", "Сакура, 2-й сезон", true),
            ("catalog/item/show", "Аниме «Путь» — 3-я серия", true),
            ("anime/103", "Сакура [ТВ-2] смотреть онлайн", true),
            ("anime/104", "Аниме «Путь» — 2 сезон", true),
            ("catalog/item/sakura-2nd-season", "Трейлер аниме Сакура", false),
            ("news/sakura-2nd-season", "Аниме — 2 сезон смотреть онлайн", false),
            ("catalog/item/show", "Полнометражное аниме — смотреть онлайн бесплатно", false),
            ("catalog/item/winter", "Скидки на зимний сезон", false),
            ("catalog/item/tv-2", "ТВ-2 смотреть онлайн", false),
            ("catalog", "Каталог аниме онлайн", false),
            ("search?q=anime-2nd-season", "Аниме второй сезон онлайн", false)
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
        let anime = "https://old.yummyani.me/catalog/item/sakura-2nd-season-2026-01-02"
        precondition(blocked.blocks(anime, title: "Сакура 2 — смотреть аниме онлайн бесплатно на YummyAnime | Ями Аниме"))
        precondition(blocked.blocks(anime)) // Title may arrive after the initial URL.
        let mixed = "https://smotrim.ru/"
        precondition(!blocked.blocks(mixed, title: "СМОТРИМ ГЛАВНОЕ, ВЕСТИ, ФИЛЬМЫ, СЕРИАЛЫ, ШОУ И ЭФИР РОССИЙСКИХ КАНАЛОВ"))
        precondition(!blocked.blocks(mixed, title: "Новости, фильмы и сериалы онлайн"))
        precondition(blocked.blocks(mixed + "serials"))
        precondition(blocked.blocks(mixed + "serials/", title: "Смотреть сериалы онлайн, бесплатные многосерийные фильмы в хорошем качестве"))
        precondition(blocked.blocks(mixed + "brand/123", title: "Сериал Ночной город (2026) — смотреть онлайн в хорошем качестве на «СМОТРИМ»"))
        precondition(blocked.blocks(mixed + "video/456", title: "Сериал Ночной город 1 сезон 1 серия - смотреть онлайн в хорошем качестве на «СМОТРИМ»"))
        precondition(!blocked.blocks(mixed + "brand/123", title: "Фильм Тихий океан (2027) — смотреть онлайн бесплатно в хорошем качестве на «СМОТРИМ»"))
        precondition(!blocked.blocks(mixed + "video/456", title: "Вести — смотреть онлайн"))
        precondition(!blocked.blocks(mixed + "news/123", title: "Сериал Ночной город — смотреть онлайн"))
        precondition(blocked.blocks(mixed + "serials/2026"))
        precondition(!blocked.blocks("https://notsmotrim.ru/serials"))
        precondition(!blocked.blocks("http://127.0.0.1:8876/_timeback/blocked",title:episode))
        rules.pauseUntil = moment.timeIntervalSince1970+5
        precondition(!SiteSnapshot(rules:rules,used:[:],now:moment).required)
        rules.pauseUntil = nil
        rules.schedules = [Rules.seriesKey:AccessWindow(start:"10:00",end:"11:00",days:[1],scheduleEnabled:false,limitMinutes:5)]
        let opened = SiteSnapshot(rules:rules,used:[Rules.seriesKey:299],now:moment)
        precondition(!opened.checksSeries && opened.blocks(site,title:episode))
        precondition(!opened.blocks(anime))
        let limited = SiteSnapshot(rules:rules,used:[Rules.seriesKey:300],now:moment)
        precondition(limited.replacement(for:"https://fresh.test",title:episode)?.contains("reason=limit") == true)
        rules.series = nil
        precondition(!SiteSnapshot(rules:rules,used:[Rules.seriesKey:300],now:moment).checksSeries)
        let filmTitle = "Фильм Тихий океан (2027) — смотреть онлайн в хорошем качестве"
        let movieRules = Rules(enabled: true, days: [], movies: true, shorts: true)
        let movies = SiteSnapshot(rules: movieRules, used: [:], now: moment)
        precondition(movies.blocks(mixed + "brand/123", title: filmTitle))
        precondition(!movies.blocks(mixed + "brand/123", title: "Трейлер " + filmTitle))
        precondition(!movies.blocks(mixed + "serials/news", title: "Новости"))
        precondition(!blocked.blocks(mixed + "serials/news", title: "Новости"))
        precondition(!movies.blocks("https://mirror.test/movie/2", title: episode))
        precondition(!movies.blocks("https://mirror.test/news/2", title: filmTitle))
        precondition(!movies.blocks("https://youtube.com/watch?v=shorts", title: filmTitle))
        precondition(!movies.blocks("https://youtube.com.evil.test/shorts/42"))
        for path in ["youtube.com/shorts/123","m.youtube.com/shorts","instagram.com/reels/42",
                     "instagram.com/user/reel/45","vk.com/clip-12_34","vk.ru/clips","vkvideo.ru/clips-11",
                     "www.tiktok.com/","tiktok.com/@author/video/123","tiktok.com/foryou"] {
            precondition(movies.blocks("https://" + path), path)
            precondition(!blocked.blocks("https://" + path), path)
        }
        var timed = movieRules
        timed.schedules = [Rules.moviesKey: AccessWindow(start:"10:00",end:"11:00",days:[1],scheduleEnabled:false,limitMinutes:1)]
        let before = SiteSnapshot(rules: timed, used:[Rules.moviesKey:59], now:moment)
        precondition(!before.blocks(mixed + "brand/123", title: filmTitle))
        precondition(before.blocks("https://youtube.com/shorts/abc"))
        let after = SiteSnapshot(rules: timed, used:[Rules.moviesKey:60], now:moment)
        precondition(after.replacement(for: mixed + "brand/123", title: filmTitle)?.contains("reason=limit") == true)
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
