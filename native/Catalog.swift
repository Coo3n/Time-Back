import Foundation

struct FoundGame: Identifiable, Sendable {
    let id: String
    let name: String
    let path: String
}

enum GameCatalog {
    static func discover() -> [FoundGame] {
        let fm = FileManager.default
        let steam = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Steam")
        var roots: [(URL, Bool)] = [
            (URL(fileURLWithPath: "/Applications"), false),
            (URL(fileURLWithPath: "/System/Applications"), false),
            (fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications"), false),
            (steam.appendingPathComponent("steamapps/common"), true)
        ]
        if let text = try? String(contentsOf: steam.appendingPathComponent("steamapps/libraryfolders.vdf"), encoding: .utf8),
           let pattern = try? NSRegularExpression(pattern: #""path"\s+"([^"]+)""#) {
            let ns = text as NSString
            for match in pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let path = ns.substring(with: match.range(at: 1)).replacingOccurrences(of: #"\\"#, with: #"\"#)
                roots.append((URL(fileURLWithPath: path).appendingPathComponent("steamapps/common"), true))
            }
        }
        var games = [String: FoundGame]()
        for (root, fromSteam) in roots {
            guard let entries = fm.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in entries where url.pathExtension == "app" {
                entries.skipDescendants()
                guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier,
                      id != "local.focuswindow.mac" else { continue }
                let category = bundle.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String ?? ""
                guard fromSteam || category == "public.app-category.games" || category.hasSuffix("-games") else { continue }
                let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                    ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String ?? url.deletingPathExtension().lastPathComponent
                games[id] = FoundGame(id: id, name: name, path: url.path)
            }
        }
        return games.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
