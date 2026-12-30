import Foundation

/// Check the URL and title first. Safari may supply selected metadata as a fallback.
/// Use overlapping playback and episode signals, ignoring searches and query strings.
enum SeriesDetector {
    private struct Signal {
        let expression: NSRegularExpression
        init(_ pattern: String) {
            expression = try! NSRegularExpression(pattern: pattern)
        }
        func inText(_ s: String) -> Bool {
            expression.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
        }
    }

    private static let search = Signal(#"(?:^|/)(?:search|results|poisk|поиск|reviews?|news|wiki|articles?|forum|blog|docs?|guide|course|trailers?)(?:/|$)"#)
    private static let about = Signal(#"\b(?:обзор\w*|отзыв\w*|рецензи\w*|анонс\w*|трейлер\w*|тизер\w*|новости|фанфик\w*|википедия|обсуждени\w*|разбор\w*|реакци\w*|пересказ\w*|обучени\w*|вебинар\w*|документаци\w*|видеокурс\w*|apple watch|xbox series|online course|where to watch|поиск|результаты поиска|когда выйдет|дат\w* выхода|график выхода|расписание|описание серий|краткое содержание|чем закончился|где смотреть|как смотреть|подкаст\w*|урок\w*|лекци\w*|прохождение|reviews?|trailers?|teasers?|recap|explained|reaction|podcast|tutorial|release date|search results|wikipedia|fandom|imdb|wiki)\b"#)
    private static let season = Signal(#"\b(?:сезон(?:ы|ов|а)?|seasons?|sezon)\b"#)
    private static let series = Signal(#"\b(?:сериал(?:ы|а|у|ов|ам|ами|е|ом|ах)?|мультсериал\w*|дорам\w*|serial[yis]?|tv series|tv show|tv shows|tvseries|ситком\w*)\b"#)
    private static let episode = Signal(#"\b(?:сери[яиюй]|эпизод\w*|episodes?|seriya|seria|epizod)\b"#)
    private static let numbered = Signal(#"\b(?:\d{1,4} *(?:(?:я|ю|й|го) *)?(?:сери[яиюй]|эпизод\w*|episode|seriya|seria)|(?:сери[яиюй]|эпизод|episodes?|seriya|seria) *\d{1,4})\b"#)
    private static let seasonNumber = Signal(#"\b(?:\d{1,3}(?:st|nd|rd|th| *й| *го)? *(?:сезон\w*|sezon|season)|(?:сезон|sezon|season) *\d{1,3})\b"#)
    private static let itemPath = Signal(#"/(?:catalog(?:ue)?/item|anime|аниме)/[^/]+"#)
    private static let anime = Signal(#"\b(?:аниме|anime)\b"#)
    private static let tvNumber = Signal(#"\b(?:тв|tv) *\d{1,2}\b"#)
    private static let code = Signal(#"\bs\d{1,3} *e\d{1,4}\b"#)
    private static let watch = Signal(#"\b(?:смотреть|смотри|онлайн|online|watch|stream(?:ing)?|smotret|плеер|player)\b"#)
    private static let quality = Signal(#"\b(?:бесплатно|подряд|все серии|в хорошем качестве|озвучк\w*|дубляж\w*|hd|fullhd|1080p?|720p?|free|full episodes?)\b"#)
    private static let episodePath = Signal(#"/(?:episodes?|watch|serials?|serialy|series|tvshows?|seasons?|сериалы|сериал|сезон|серия)(?:/|[-_.])"#)

    static func matches(address: String, title: String?) -> Bool {
        guard address.utf8.count <= 16_384, let url = URL(string: address),
              ["http","https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host()?.lowercased(), !host.isEmpty else { return false }
        let route = url.fragment.flatMap { value -> String? in
            guard value.hasPrefix("/") || value.hasPrefix("!/") else { return nil }
            return String(value.prefix(512).prefix(while: { $0 != "?" }))
        }
        let path = (String(url.path.prefix(768)) + (route ?? "")).lowercased()
        if host == "127.0.0.1" && url.port == 8876 && path == "/_timeback/blocked" { return false }
        let labels = host.split(separator: ".")
        if labels.contains(where: { ["google","bing","duckduckgo","wikipedia","imdb","github","reddit","coursera","stepik","udemy"].contains($0) })
            || search.inText(path) { return false }
        // Smotrim mixes news, films and series. Only its dedicated section
        // is unambiguous without a title. Numeric brand/video IDs are shared.
        if host == "smotrim.ru" || host.hasSuffix(".smotrim.ru") {
            if path.isEmpty || path == "/" { return false }
            if path == "/serials" || path.hasPrefix("/serials/") { return true }
        }
        let heading = String((title ?? "").prefix(480)).lowercased()
        let text = (heading + " " + path).replacingOccurrences(of: #"[-_.+/]+"#, with: " ", options: .regularExpression)
        guard !about.inText(text) else { return false }
        // Generic video routes (e.g. /watch) do not imply an episode by themselves.
        let playback = watch.inText(heading) || (path != "/watch" && watch.inText(path))
        let catalogue = series.inText(text)
        let hasEpisode = numbered.inText(text)
        let hasSeason = seasonNumber.inText(text)
        // Some anime players expose no episode number in the title. A detail
        // route and a numbered season in its slug survive a change of mirror.
        if itemPath.inText(path) && (hasSeason || hasEpisode) { return true }
        if playback && anime.inText(text) && tvNumber.inText(text) { return true }
        if hasEpisode && hasSeason { return true }
        if code.inText(text) && (playback || episodePath.inText(path) || quality.inText(text)) { return true }
        if playback && (catalogue || hasEpisode || hasSeason || episode.inText(text)) { return true }
        if quality.inText(text) && (hasSeason || hasEpisode || catalogue || (season.inText(text) && episode.inText(text))) { return true }
        return episodePath.inText(path) && (hasEpisode || hasSeason || (catalogue && episode.inText(text)))
    }

    // A category belongs to a page, never to the entire video host. Ignore
    // search parameters so links in messages and search results remain usable.
    static func shortVideo(address: String) -> Bool {
        guard address.utf8.count <= 16_384, let url = URL(string: address),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host()?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) else { return false }
        func on(_ domain: String) -> Bool { host == domain || host.hasSuffix("." + domain) }
        let path = url.path.lowercased()
        if on("youtube.com") { return path == "/shorts" || path.hasPrefix("/shorts/") }
        if on("instagram.com") { return reels.inText(path) }
        if on("vk.com") || on("vk.ru") || on("vkvideo.ru") { return clips.inText(path) }
        return ["www.tiktok.com", "m.tiktok.com", "tiktok.com"].contains(host) &&
            (path.isEmpty || tikTok.inText(path))
    }

    private static let reels = Signal(#"^/(?:[^/]+/)?reels?(?:/|$)"#)
    private static let clips = Signal(#"^/(?:clips(?:-?\d+)?|clip-?\d+_\d+)(?:/|$)"#)
    private static let tikTok = Signal(#"^/(?:(?:foryou|following|explore|friends)/?|@[^/]+/video/\d+/?)?$"#)
    private static let filmRoute = Signal(#"/(?:movies?|films?|filmy|kino|фильмы?|мультфильмы?)/[^/ ]+"#)
    private static let film = Signal(#"\b(?:(?:мульт|кино|теле)?фильм[ауе]?|полнометражн\w*|movie|film)\b"#)
    private static let preview = Signal(#"\b(?:отрывок|фрагмент|клип|тизер|в кинотеатрах|билеты?|teaser|preview|clip|tickets|подборк\w*|рейтинг фильмов|список фильмов|фильмы и сериалы|что посмотреть)\b"#)
    private static let fullLength = Signal(#"\b(?:полностью|целиком|полная версия|в хорошем качестве|озвучк\w*|дубляж\w*|full (?:movie|film)|1080p?|720p?|hd)\b"#)

    static func category(address: String, title: String?, checking keys: Set<String>) -> String? {
        if keys.contains(Rules.shortsKey), shortVideo(address: address) { return Rules.shortsKey }
        guard keys.contains(Rules.seriesKey) || keys.contains(Rules.moviesKey) else { return nil }
        if matches(address: address, title: title) { return keys.contains(Rules.seriesKey) ? Rules.seriesKey : nil }
        guard keys.contains(Rules.moviesKey), address.utf8.count <= 16_384, let title,
              let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host()?.lowercased(), host.contains("."),
              !host.split(separator: ".").contains(where: { excludedHost.contains(String($0)) }) else { return nil }
        let path = String(url.path.prefix(768)).lowercased()
        let heading = String(title.prefix(480)).lowercased()
        let text = heading + " " + path
        guard !privatePath.inText(path), !search.inText(path),
              !about.inText(text), !preview.inText(text), !unrelated.inText(heading),
              !series.inText(text), !seasonNumber.inText(text), !numbered.inText(text), !code.inText(text),
              streaming.inText(heading), (film.inText(heading) || filmRoute.inText(path)),
              fullLength.inText(heading) || (filmRoute.inText(path) && film.inText(heading))
        else { return nil }
        return Rules.moviesKey
    }

    private static let mediaPath = Signal(#"^/(?:[a-z]{2}/)?(?:watch|video|player|brand|catalog(?:ue)?/item|anime|аниме|serials?|serialy|series|tvshows?|episodes?|seasons?|сериалы?)/[^/]+"#)
    private static let excludedHost: Set<String> = [
        "localhost", "local", "lan", "intranet", "internal", "home", "corp", "onion", "arpa", "private",
        "google", "bing", "yandex", "ya", "duckduckgo", "youtube", "youtu", "vk", "vkvideo", "ok",
        "instagram", "facebook", "tiktok", "twitter", "reddit", "telegram", "whatsapp", "discord",
        "wikipedia", "github", "gitlab", "imdb", "coursera", "stepik", "udemy", "mail", "drive",
        "auth", "account", "accounts", "login", "admin", "cloud", "bank", "news", "shop", "store",
        "amazon", "market", "ebay", "ozon", "wildberries", "aliexpress", "avito"
    ]
    private static let privatePath = Signal(#"(?:^|[/._-])(?:private|account|profile|settings|login|signup|admin|auth|payment|orders?|cart|checkout|inbox|messages?|shop|store|search|news|articles?|reviews?|trailers?)(?:[/._-]|$)"#)
    private static let unrelated = Signal(#"\b(?:вести|новост\w*|интервью|прямой эфир|магазин\w*|купить|цен[аыу]|руб\w*|корзин\w*|личный кабинет|авторизаци\w*|sign in|login|shop|price|news|checkout)\b"#)

    /// Only ambiguous public media detail pages may request a local Safari source read.
    static func needsMetadata(address: String, title: String?, movies: Bool = false) -> Bool {
        guard address.utf8.count <= 4096, let url = URL(string: address),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.user == nil, url.password == nil, url.port == nil,
              let host = url.host()?.lowercased(), host.contains("."), !host.contains(":"),
              host.last?.isLetter == true, host != "x.com", !host.hasSuffix(".x.com"), host != "t.me",
              !host.split(separator: ".").contains(where: { excludedHost.contains(String($0)) })
        else { return false }
        let path = url.path.lowercased()
        guard mediaPath.inText(path) || (movies && filmRoute.inText(path)), !privatePath.inText(path), !search.inText(path),
              url.fragment == nil, !path.contains(".."),
              url.query == nil || URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.allSatisfy({
                  let key = $0.name.lowercased()
                  return key.hasPrefix("utm_") || ["from", "ref", "lang", "episode", "season", "series", "play", "t"].contains(key)
              }) == true else { return false }
        let heading = String((title ?? "").prefix(480)).lowercased()
        return !unrelated.inText(heading) && !about.inText(heading + " " + path) &&
            !matches(address: address, title: title)
    }

    private struct Metadata {
        var types = Set<String>()
        var text = [String]()
        mutating func add(_ value: Any?) {
            if let value = value as? String, text.count < 16 { text.append(String(value.prefix(900)).lowercased()) }
        }

        // Do not follow links or inspect reviews, recommendations or unrelated list entries.
        mutating func visit(_ node: Any, depth: Int = 0) {
            guard depth <= 4 else { return }
            if let array = node as? [Any] {
                for item in array.prefix(40) { visit(item, depth: depth + 1) }
            } else if let item = node as? [String: Any] {
                let raw = item["@type"] as? [String] ?? [item["@type"] as? String ?? ""]
                let names = raw.compactMap { $0.split(separator: "/").last?.lowercased() }
                types.formUnion(names)
                if !Set(names).isDisjoint(with: ["webpage", "videoobject", "movie", "tvseries", "tvseason", "tvepisode"]) {
                    add(item["name"])
                    add(item["description"])
                }
                for key in ["@graph", "mainEntity", "partOfSeries", "partOfSeason", "video"] {
                    if let child = item[key] { visit(child, depth: depth + 1) }
                }
            }
        }
    }

    private static let show = Signal(#"\b(?:сериал[ауе]?|мультсериал[ауе]?|дорам[ауые]|tv series|tv show|все серии|all episodes)\b"#)
    private static let streaming = Signal(#"\b(?:смотрите|смотреть|онлайн|online|watch|stream(?:ing)?|smotret|плеер|player)\b"#)

    static func matchesMetadata(address: String, title: String?, head: String) -> Bool {
        metadataCategory(address: address, title: title, head: head, movies: false) == Rules.seriesKey
    }

    static func metadataCategory(address: String, title: String?, head: String, movies: Bool) -> String? {
        guard needsMetadata(address: address, title: title, movies: movies), !head.isEmpty, head.utf8.count <= 384 * 1024 else { return nil }
        let prefix = head.prefix(96 * 1024)
        let end = prefix.range(of: #"</head\b|<body\b"#, options: [.regularExpression, .caseInsensitive])?.lowerBound ?? prefix.endIndex
        let fragment = String(prefix[..<end])
        // HTML parsing only. No WebView, external entities, script evaluation or resource loads.
        guard fragment.range(of: "<!ENTITY", options: .caseInsensitive) == nil,
              let document = try? XMLDocument(xmlString: fragment, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever]),
              let nodes = try? document.nodes(forXPath: "/html/head/meta|/html/head/script") else { return nil }
        var data = Metadata()
        for case let tag as XMLElement in nodes.prefix(160) {
            func attr(_ name: String) -> String? { tag.attribute(forName: name)?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }
            if tag.name == "script" {
                guard attr("type")?.lowercased() == "application/ld+json", let value = tag.stringValue,
                      let json = try? JSONSerialization.jsonObject(with: Data(value.utf8)) else { continue }
                data.visit(json)
            } else if let value = attr("content"), !value.isEmpty {
                switch (attr("property") ?? attr("name") ?? attr("itemprop"))?.lowercased() {
                case "og:type": data.types.insert(value.lowercased())
                case "video:series": data.types.insert("tvseries")
                case "description", "og:description", "og:title", "twitter:description", "twitter:title": data.add(value)
                default: break
                }
            }
        }
        guard data.types.isDisjoint(with: ["article", "newsarticle", "blogposting", "review", "course", "product",
                                             "itemlist", "collectionpage", "searchresultspage", "howto", "learningresource"]),
              !data.text.contains(where: { about.inText($0) || unrelated.inText($0) }) else { return nil }
        if !data.types.isDisjoint(with: ["video.tv_show", "video.episode", "tvseries", "tvseason", "tvepisode"]) { return Rules.seriesKey }
        let heading = String((title ?? "").prefix(480)).lowercased()
        guard streaming.inText(heading) || data.text.contains(where: streaming.inText) else { return nil }
        if data.text.contains(where: { show.inText($0) || numbered.inText($0) || seasonNumber.inText($0) || code.inText($0) }) {
            return Rules.seriesKey
        }
        let text = ([heading] + data.text).joined(separator: " ")
        guard movies, !preview.inText(text), !series.inText(text),
              data.types.contains("movie") || film.inText(text) &&
                (data.types.contains("video.movie") || fullLength.inText(text)) else { return nil }
        return Rules.moviesKey
    }
}
