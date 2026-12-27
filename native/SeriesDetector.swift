import Foundation

/// Browser automation supplies a title and an address, never page contents.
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
    private static let numbered = Signal(#"\b(?:\d{1,4} *(?:сери[яиюй]|эпизод\w*|episode|seriya|seria)|(?:сери[яиюй]|эпизод|episodes?|seriya|seria) *\d{1,4})\b"#)
    private static let seasonNumber = Signal(#"\b(?:\d{1,3} *(?:сезон\w*|sezon|season)|(?:сезон|sezon|season) *\d{1,3})\b"#)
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
        let heading = String((title ?? "").prefix(480)).lowercased()
        let text = (heading + " " + path).replacingOccurrences(of: #"[-_.+/]+"#, with: " ", options: .regularExpression)
        guard !about.inText(text) else { return false }
        // Generic video routes (e.g. /watch) do not imply an episode by themselves.
        let playback = watch.inText(heading) || (path != "/watch" && watch.inText(path))
        let catalogue = series.inText(text)
        let hasEpisode = numbered.inText(text)
        let hasSeason = seasonNumber.inText(text)
        if hasEpisode && hasSeason { return true }
        if code.inText(text) && (playback || episodePath.inText(path) || quality.inText(text)) { return true }
        if playback && (catalogue || hasEpisode || hasSeason || episode.inText(text)) { return true }
        if quality.inText(text) && (hasSeason || hasEpisode || catalogue || (season.inText(text) && episode.inText(text))) { return true }
        return episodePath.inText(path) && (hasEpisode || hasSeason || (catalogue && episode.inText(text)))
    }
}
