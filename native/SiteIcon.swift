import Foundation

actor SiteIconCache {
    static let shared = SiteIconCache()
    private var memory = [String: Data]()
    private var missed = Set<String>()
    func data(for host: String) async -> Data? {
        guard host != "*", host.range(of: #"^[a-z0-9.-]+$"#, options: .regularExpression) != nil else { return nil }
        if let data = memory[host] { return data }
        if missed.contains(host) { return nil }
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("local.focuswindow.mac/site-icons", isDirectory: true)
        let file = folder.appendingPathComponent(host + ".image")
        if let data = try? Data(contentsOf: file) { memory[host] = data; return data }
        guard let url = URL(string: "https://" + host + "/favicon.ico") else { return nil }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 6
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200, data.count <= 512 * 1024,
                  !data.isEmpty else { missed.insert(host); return nil }
            memory[host] = data
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
            return data
        } catch { missed.insert(host); return nil }
    }
}
