import AppKit
import CoreGraphics

/// Access is independent of VPN protection. Only the matching rule leaves this process.
final class BrowserActivity {
    static let names = [
        "com.google.Chrome": "chrome", "com.google.Chrome.beta": "chrome",
        "com.google.Chrome.canary": "chrome", "com.apple.Safari": "safari",
        "com.apple.SafariTechnologyPreview": "safari", "com.microsoft.edgemac": "edge",
        "ru.yandex.desktop.yandex-browser": "yandex", "org.mozilla.firefox": "firefox",
        "com.brave.Browser": "brave", "org.chromium.Chromium": "chromium",
        "com.vivaldi.Vivaldi": "vivaldi", "com.operasoftware.Opera": "opera"
    ]
    struct Request {
        let pid: pid_t
        let window: Int
        let generation: Int
        func matches(pid: pid_t?, window: Int?, generation: Int) -> Bool {
            self.pid == pid && self.window == window && self.generation == generation
        }
    }
    private var generation = 0
    private var inflight = Set<pid_t>()
    struct Access {
        private(set) var status = [String:String]()
        private var deniedUntil = [String:Date]()

        mutating func record(_ result: String, browser: String, current: Bool, now: Date) {
            // Consent can take several sample periods. A delayed denial is still
            // meaningful for this browser, but must never restore the old tab.
            guard result == "denied" || current && result != "inactive" else { return }
            status[browser] = result
            deniedUntil[browser] = result == "denied" ? now.addingTimeInterval(30) : nil
        }

        func shouldRequest(_ browser: String, at now: Date) -> Bool {
            (deniedUntil[browser] ?? .distantPast) <= now
        }
    }
    private var access = Access()
    // The agent must ask for its own macOS permission. Never read a tab during setup.
    static func takeSafariRequest(in folder: URL, now: Date) -> Bool {
        let url = folder.appendingPathComponent("request-safari-access")
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let date = attrs[.modificationDate] as? Date,
              date <= now,
              unlink(url.path) == 0 else { return false }
        return now.timeIntervalSince(date) < 15
    }

    func requestSafariAccess() {
        guard !Self.locked, let app = NSRunningApplication.runningApplications(withBundleIdentifier:"com.apple.Safari").first else { return }
        let pid = app.processIdentifier
        guard inflight.insert(pid).inserted else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let result: String
            do {
                try BrowserEvents(pid: pid, safari: true).authorize()
                result = "allowed"
            } catch BrowserEvents.Issue.denied { result = "denied" }
              catch { result = "unavailable" }
            DispatchQueue.main.async {
                self.inflight.remove(pid)
                self.access.record(result, browser: "safari", current: true, now: Date())
            }
        }
    }
    private var last: (pid: pid_t, window: Int, date: Date, key: String?, domains: [String], category: String?)?

    static func target(_ address: String, _ domains: [String]) -> String? {
        guard let url = URL(string: address), ["http","https"].contains(url.scheme?.lowercased() ?? ""),
              let raw = url.host(), !raw.isEmpty else { return nil }
        let host = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if host == "127.0.0.1", url.port == 8876, url.path == "/_timeback/blocked" { return nil }
        return SiteRules.match(host, domains: domains).map { "domain:" + $0 }
    }

    static func windowID(pid: pid_t, windows: [[String:Any]]) -> Int? {
        for info in windows {
            guard info[kCGWindowOwnerPID as String] as? Int == Int(pid),
                  info[kCGWindowLayer as String] as? Int == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = info[kCGWindowBounds as String] as? [String:Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  rect.width > 1, rect.height > 1 else { continue }
            return info[kCGWindowNumber as String] as? Int
        }
        return nil
    }
    private static func window(_ app: NSRunningApplication?) -> Int? {
        guard let app, !app.isHidden, !app.isTerminated,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],
                                                        kCGNullWindowID) as? [[String:Any]] else { return nil }
        return windowID(pid: app.processIdentifier, windows: windows)
    }
    private static var locked: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String:Any]
        return session?["CGSSessionScreenIsLocked"] as? Bool == true || session?["kCGSessionOnConsoleKey"] as? Bool == false
    }

    // Called on the main queue. A reply is useful only for the same sample, process and visible window.
    func sample(_ rules: Rules?, now: Date, publish: @escaping ([String:Any]) -> Void) {
        generation += 1
        let front = NSWorkspace.shared.frontmostApplication
        let id = front?.bundleIdentifier ?? ""
        let browser = Self.names[id]
        let locked = Self.locked
        let enabled = rules?.enabled == true
        let tracked = enabled && rules?.apps.contains(id) == true && (rules?.window(for:"app:" + id).limitMinutes ?? 0) > 0
        let domains = rules?.domains ?? []
        let budgets = Set((rules?.categoryKeys ?? []).filter { (rules?.window(for: $0).limitMinutes ?? 0) > 0 })
        let needsTab = enabled && browser != nil && (!budgets.isEmpty || domains.contains { domain in
            (rules?.window(for: "domain:" + domain).limitMinutes ?? 0) > 0
        })
        let window = !locked && (tracked || needsTab) ? Self.window(front) : nil
        var data: [String:Any] = ["updated": now.timeIntervalSince1970, "locked": locked,
            "app": tracked ? id : "", "visible": window != nil, "tabStatus":"inactive", "tabAccess":access.status]
        data["browser"] = browser
        guard let front, let browser, needsTab, let window else {
            last = nil
            publish(data)
            return
        }
        guard BrowserGuard.browsers.contains(id) else {
            last = nil
            data["tabStatus"] = "unavailable"
            publish(data)
            return
        }
        let pid = front.processIdentifier
        let token = Request(pid:pid, window:window, generation:generation)
        if let last, last.pid == pid, last.window == window, last.domains == domains,
           (0..<2).contains(now.timeIntervalSince(last.date)) {
            data["tabStatus"] = "ok"
            data["tabTarget"] = last.key
            if let category = last.category, budgets.contains(category) { data[String(category.dropFirst("category:".count)) + "Active"] = true }
            data["tabUpdated"] = last.date.timeIntervalSince1970
        } else {
            last = nil
            data["tabStatus"] = access.status[browser] == "denied" ? "denied" : "checking"
        }
        publish(data)
        guard access.shouldRequest(browser, at: now), inflight.insert(pid).inserted else { return }
        let initial = data
        DispatchQueue.global(qos: .utility).async {
            let events = BrowserEvents(pid:pid, safari:browser == "safari")
            let status: String
            let key: String?
            let category: String?
            do {
                try events.authorize()
                let page = try events.selectedMedia(checking: budgets)
                let address = page?.address
                category = page?.category
                key = address.flatMap { Self.target($0, domains) }.flatMap { target in
                    (rules?.window(for:target).limitMinutes ?? 0) > 0 ? target : nil
                }
                status = address == nil ? "inactive" : "ok"
            } catch BrowserEvents.Issue.gone { status = "inactive"; key = nil; category = nil }
              catch BrowserEvents.Issue.denied { status = "denied"; key = nil; category = nil }
              catch { status = "unavailable"; key = nil; category = nil }
            DispatchQueue.main.async {
                self.inflight.remove(pid)
                let current = NSWorkspace.shared.frontmostApplication
                let valid = token.matches(pid: current?.processIdentifier, window: Self.window(current), generation: self.generation)
                    && !Self.locked && (0..<1.5).contains(Date().timeIntervalSince(now))
                self.access.record(status, browser: browser, current: valid, now: Date())
                guard valid else { return }
                self.last = status == "ok" ? (pid, window, now, key, domains, category) : nil
                var result = initial
                result["tabAccess"] = self.access.status
                result["tabStatus"] = status
                result["tabUpdated"] = now.timeIntervalSince1970
                result["tabTarget"] = key
                for key in budgets {
                    result[String(key.dropFirst("category:".count)) + "Active"] = category == key
                }
                publish(result)
            }
        }
    }
}
