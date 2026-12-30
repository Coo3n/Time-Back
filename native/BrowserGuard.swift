import AppKit
import Carbon

/// No URLs are written to disk. This policy is used even when a browser ignores the system proxy.
struct SiteSnapshot: Equatable {
    private struct Restriction: Equatable {
        let window: AccessWindow
        let exhausted: Bool

        // Check only possible openings: midnight, the start of an access slot
        // or the end of a legacy block. Recheck the union for overlaps.
        func nextOpening(after now: Date) -> Date? {
            let calendar = Calendar.autoupdatingCurrent
            let today = calendar.startOfDay(for: now)
            var clocks = Set(["00:00"])
            if window.scheduleEnabled != false {
                for slot in window.slots {
                    clocks.insert(window.scheduleMode == .block ? slot.end : slot.start)
                }
            }
            let times = clocks.sorted().compactMap { clock -> (Int, Int)? in
                guard let h = Int(clock.prefix(2)), let m = Int(clock.suffix(2)),
                      (0...23).contains(h), (0...59).contains(m) else { return nil }
                return (h, m)
            }
            for offset in (exhausted ? 1 : 0)...7 {
                guard let day = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
                for (hour, minute) in times {
                    if let date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day),
                       date > now, window.allows(date) { return date }
                }
            }
            return nil
        }
    }

    private let domains: [String]
    private let restrictions: [String: Restriction]
    private let media: [String: Restriction]
    let categoryKeys: Set<String>
    private let now: Date

    init(rules: Rules, used: [String: Double], now: Date, checkDomains: Bool = true) {
        var result = [String: Restriction]()
        self.now = now
        domains = checkDomains ? rules.domains : []
        var blockedMedia = [String: Restriction]()
        for key in rules.categoryKeys {
            let seconds = used[key] ?? 0
            guard rules.closed(at: now, target: key, usedSeconds: seconds) else { continue }
            let window = rules.window(for: key)
            let limit = window.limitMinutes ?? 0
            blockedMedia[key] = Restriction(window: window, exhausted: limit > 0 && seconds >= Double(limit * 60))
        }
        media = blockedMedia
        categoryKeys = Set(media.keys)
        for domain in domains {
            let key = "domain:" + domain
            let seconds = used[key] ?? 0
            guard rules.closed(at: now, target: key, usedSeconds: seconds) else { continue }
            let name = domain.hasPrefix("*.") ? String(domain.dropFirst(2)) : domain
            let window = rules.window(for: key)
            let limit = window.limitMinutes ?? 0
            result[name] = Restriction(window: window, exhausted: limit > 0 && seconds >= Double(limit * 60))
        }
        restrictions = result
    }

    // An in-flight browser sweep remains valid across ticks with the same policy.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.domains == rhs.domains && lhs.restrictions == rhs.restrictions && lhs.media == rhs.media
    }

    var checksSeries: Bool { media[Rules.seriesKey] != nil }
    var checksMovies: Bool { media[Rules.moviesKey] != nil }
    var needsTitle: Bool { checksSeries || checksMovies }
    var enforcesDomains: Bool { !restrictions.isEmpty }
    var required: Bool { !media.isEmpty || enforcesDomains }

    private func restriction(for address: String, title: String?, domainsOnly: Bool = false) -> Restriction? {
        guard let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let raw = url.host() else { return nil }
        let host = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if host == "127.0.0.1", url.port == 8876, url.path == "/_timeback/blocked" { return nil }
        if let domain = SiteRules.match(host, domains: domains), let rule = restrictions[domain] { return rule }
        guard !domainsOnly, !media.isEmpty,
              let category = SeriesDetector.category(address: address, title: title, checking: categoryKeys) else { return nil }
        return media[category]
    }

    func blocks(_ address: String, title: String? = nil, domainsOnly: Bool = false) -> Bool {
        restriction(for: address, title: title, domainsOnly: domainsOnly) != nil
    }

    func replacement(for address: String, title: String? = nil, domainsOnly: Bool = false) -> String? {
        guard let restriction = restriction(for: address, title: title, domainsOnly: domainsOnly) else { return nil }
        return page(for: restriction)
    }

    func mediaPage(for key: String) -> String? { media[key].map(page) }

    private func page(for restriction: Restriction) -> String {
        // Never put a tab URL, domain, title, or usage counter in browser history.
        let page = "http://127.0.0.1:8876/_timeback/blocked"
        guard let next = restriction.nextOpening(after: now) else { return page }
        let reason = restriction.exhausted ? "limit" : "schedule"
        return page + "?reason=" + reason + "&at=" + String(Int(next.timeIntervalSince1970))
    }
}

// Only retain a temporary fingerprint and a decision. A negative result gets a
// second chance after lazy loading. Never use a cached positive to redirect.
private final class MetadataSample {
    static let shared = MetadataSample()
    private let lock = NSLock()
    private var last: (id: Int, result: String, expiry: TimeInterval)?

    func check(id: Int, forBlocking: Bool, read: () -> String?) -> String {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        let cached = last
        lock.unlock()
        if let cached, cached.id == id, now < cached.expiry, !forBlocking || cached.result.isEmpty {
            return cached.result
        }
        let result = read()
        lock.lock()
        last = (id, result ?? "", now + (result == nil ? 30 : 8))
        lock.unlock()
        return result ?? ""
    }
}

/// Use the browser's published scripting dictionary, addressed by PID. No script or page content is executed.
struct BrowserEvents {
    typealias Descriptor = NSAppleEventDescriptor
    let target: Descriptor
    private let pid: pid_t
    private let isForeground: () -> Bool
    let safari: Bool
    enum Issue: Error { case invalid, denied, gone }
    static func code(_ text: String) -> UInt32 { text.utf8.reduce(0) { ($0 << 8) | UInt32($1) } }
    init(pid: pid_t, safari: Bool, isForeground: (() -> Bool)? = nil) {
        self.isForeground = isForeground ?? { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }
        self.target = Descriptor(processIdentifier: pid)
        self.safari = safari
        self.pid = pid
    }

    func authorize() throws {
        let status = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, true)
        if status == errAEEventNotPermitted || status == errAEEventWouldRequireUserConsent { throw Issue.denied }
        if status != noErr { throw Issue.invalid }
    }

    func object(_ kind: String, _ form: String, _ which: Descriptor, _ container: Descriptor = .null()) throws -> Descriptor {
        let descriptor = Descriptor.record()
        descriptor.setDescriptor(Descriptor(typeCode: Self.code(kind)), forKeyword: AEKeyword(keyAEDesiredClass))
        descriptor.setDescriptor(Descriptor(enumCode: Self.code(form)), forKeyword: AEKeyword(keyAEKeyForm))
        descriptor.setDescriptor(which, forKeyword: AEKeyword(keyAEKeyData))
        descriptor.setDescriptor(container, forKeyword: AEKeyword(keyAEContainer))
        guard let value = descriptor.coerce(toDescriptorType: typeObjectSpecifier) else { throw Issue.invalid }
        return value
    }

    func request(_ spec: Descriptor, replacement: String? = nil) throws -> Descriptor {
        let event = Descriptor(eventClass: kAECoreSuite, eventID: replacement == nil ? kAEGetData : kAESetData,
                               targetDescriptor: target, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(spec, forKeyword: AEKeyword(keyDirectObject))
        if let replacement { event.setParam(Descriptor(string: replacement), forKeyword: AEKeyword(keyAEData)) }
        let reply: Descriptor
        do {
            reply = try event.sendEvent(options: [.waitForReply, .neverInteract], timeout: 1)
        } catch let error as NSError where error.code == errAENoSuchObject || error.code == errAEIllegalIndex {
            throw Issue.gone
        }
        if let error = reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber))?.int32Value, error != 0 {
            if error == errAENoSuchObject || error == errAEIllegalIndex { throw Issue.gone }
            throw Issue.invalid
        }
        if replacement != nil { return .null() }
        guard let result = reply.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)) else { throw Issue.invalid }
        return result
    }

    func urls(_ window: Descriptor, _ tabs: Descriptor) throws -> Descriptor {
        let tab = try object(safari ? "bTab" : "CrTb", "indx", tabs, window)
        return try object("prop", "prop", Descriptor(typeCode: Self.code(safari ? "pURL" : "URL ")), tab)
    }

    func titles(_ window: Descriptor, _ tabs: Descriptor) throws -> Descriptor {
        let tab = try object(safari ? "bTab" : "CrTb", "indx", tabs, window)
        return try object("prop", "prop", Descriptor(typeCode: Self.code("pnam")), tab)
    }

    func selectedTab() throws -> String? { try selectedPage(checkSeries: false)?.address }

    private func property(_ name: String, of container: Descriptor) throws -> Descriptor {
        try object("prop", "prop", Descriptor(typeCode: Self.code(name)), container)
    }

    // Safari exposes the loaded source as a tab property. No second HTTP request,
    // injected JavaScript or access to the source of background tabs.
    private func metadataMatch(_ tab: Descriptor, address: String, title: String?, movies: Bool, forBlocking: Bool) -> String {
        guard safari, SeriesDetector.needsMetadata(address: address, title: title, movies: movies) else { return "" }
        var fingerprint = Hasher()
        fingerprint.combine(pid)
        fingerprint.combine(address)
        fingerprint.combine(title)
        fingerprint.combine(movies)
        guard isForeground() else { return "" }
        return MetadataSample.shared.check(id: fingerprint.finalize(), forBlocking: forBlocking) {
            guard let source = try? request(property("conT", of: tab)),
                  AEGetDescDataSize(source.aeDesc) <= 4 * 1024 * 1024,
                  let html = source.stringValue, !html.isEmpty else { return nil }
            let prefix = html.prefix(96 * 1024)
            let end = prefix.range(of: "</head>", options: .caseInsensitive)?.upperBound ?? prefix.endIndex
            return SeriesDetector.metadataCategory(address: address, title: title, head: String(prefix[..<end]), movies: movies) ?? ""
        }
    }

    func selectedPage(checkSeries: Bool, forBlocking: Bool = false) throws -> (address: String, isSeries: Bool)? {
        try selectedMedia(checking: checkSeries ? [Rules.seriesKey] : [], forBlocking: forBlocking).map {
            ($0.address, $0.category == Rules.seriesKey)
        }
    }

    func selectedMedia(checking keys: Set<String>, forBlocking: Bool = false) throws -> (address: String, category: String?)? {
        let window = try object("cwin", "indx", Descriptor(int32: 1))
        guard try !request(property("pmnd", of: window)).booleanValue,
              try request(property("pvis", of: window)).booleanValue else { return nil }
        let selected = try property(safari ? "cTab" : "acTa", of: window)
        let location = try property(safari ? "pURL" : "URL ", of: selected)
        guard let address = try request(location).stringValue else { return nil }
        if keys.isEmpty { return (address, nil) }
        let movies = keys.contains(Rules.moviesKey)
        let needsTitle = movies || keys.contains(Rules.seriesKey)
        let title = needsTitle ? try? request(property("pnam", of: selected)).stringValue : nil
        guard try request(location).stringValue == address else { return nil }
        if let key = SeriesDetector.category(address: address, title: title, checking: keys) { return (address, key) }
        guard needsTitle else { return (address, nil) }
        let key = metadataMatch(selected, address: address, title: title, movies: movies, forBlocking: forBlocking)
        guard keys.contains(key) else { return (address, nil) }
        guard try request(location).stringValue == address,
              (try? request(property("pnam", of: selected)).stringValue) == title else { return nil }
        return (address, key)
    }

    // One URL read on an allowed page. Only a blocked match needs another
    // check of visibility and the selected URL before replacing it.
    func enforceSelectedDomain(_ policy: SiteSnapshot, stillActive: () -> Bool, previous: SiteSnapshot?,
                               onAttempt: () -> Void) throws {
        guard policy.enforcesDomains, stillActive() else { return }
        let window = try object("cwin", "indx", Descriptor(int32: 1))
        let tab = try property(safari ? "cTab" : "acTa", of: window)
        let location = try property(safari ? "pURL" : "URL ", of: tab)
        guard let address = try request(location).stringValue,
              let destination = policy.replacement(for: address, domainsOnly: true),
              try selectedTab() == address, stillActive() else { return }
        _ = try request(location, replacement: destination)
        if previous?.blocks(address, domainsOnly: true) == true { onAttempt() }
    }

    func enforce(_ policy: SiteSnapshot, stillActive: () -> Bool, previous: SiteSnapshot? = nil,
                 onAttempt: (() -> Void)? = nil) throws {
        if let onAttempt {
            // Some Chromium derivatives expose only indexed tabs. The normal
            // sweep is still required if the active-tab accessor fails.
            try? enforceSelectedDomain(policy, stillActive: stillActive, previous: previous, onAttempt: onAttempt)
        }
        guard stillActive() else { return }
        var ordinal = Self.code("all ")
        guard let all = Descriptor(descriptorType: typeAbsoluteOrdinal, bytes: &ordinal, length: 4) else { throw Issue.invalid }
        let windows = try object("cwin", "indx", all)
        let ids = try request(object("prop", "prop", Descriptor(typeCode: Self.code("ID  ")), windows))
        guard ids.descriptorType == typeAEList else { throw Issue.invalid }
        var checkMetadata = false
        for n in 0..<ids.numberOfItems {
            guard stillActive() else { return }
            guard let id = ids.atIndex(n+1) else { throw Issue.invalid }
            let window = try object("cwin", "ID  ", id)
            let values: Descriptor
            do { values = try request(urls(window, all)) }
            catch Issue.gone { continue }
            guard values.descriptorType == typeAEList else { throw Issue.invalid }
            // Titles are only requested while a category rule is blocking.
            let titlesList = policy.needsTitle ? try? request(titles(window, all)) : nil
            let paired = titlesList?.descriptorType == typeAEList && titlesList?.numberOfItems == values.numberOfItems
            var selected: String?
            var checked = false
            for index in 0..<values.numberOfItems {
                let title = paired ? titlesList?.atIndex(index+1)?.stringValue : nil
                guard let url = values.atIndex(index+1)?.stringValue else { continue }
                guard let destination = policy.replacement(for: url, title: title) else {
                    if !checkMetadata, safari, n == 0, onAttempt != nil, policy.needsTitle,
                       SeriesDetector.needsMetadata(address: url, title: title, movies: policy.checksMovies) { checkMetadata = true }
                    continue
                }
                // Only count an already-blocked destination in the visible selected tab.
                // A sweep triggered by a newly active schedule is not an attempted visit.
                if n == 0, !checked, onAttempt != nil, previous?.blocks(url, title: title) == true {
                    checked = true
                    selected = try? selectedTab()
                }
                // A tab can move between the bulk read and navigation. Recheck it first.
                let position = Descriptor(int32: Int32(index + 1))
                let location = try urls(window, position)
                if policy.needsTitle && title != nil {
                    let currentTitle = try? request(titles(window, position)).stringValue
                    guard policy.replacement(for: url, title: currentTitle) == destination else { continue }
                }
                do {
                    guard try request(location).stringValue == url, stillActive() else { continue }
                    _ = try request(location, replacement: destination)
                } catch Issue.gone { continue }
                if selected == url, previous?.blocks(url, title: title) == true {
                    onAttempt?()
                    selected = nil
                }
            }
        }
        // Keep optional metadata work behind domain checks. A failed source
        // read must never put the whole browser into a failed state.
        if checkMetadata, let onAttempt, stillActive(), isForeground(),
           let page = try? selectedMedia(checking: policy.categoryKeys, forBlocking: true), let key = page.category,
           let destination = policy.mediaPage(for: key), (try? selectedTab()) == page.address, stillActive(), isForeground() {
            let front = try object("cwin", "indx", Descriptor(int32: 1))
            let location = try property("pURL", of: property("cTab", of: front))
            _ = try request(location, replacement: destination)
            if previous?.categoryKeys.contains(key) == true { onAttempt() }
        }
    }
}

final class BrowserGuard {
    static let browsers: Set<String> = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.google.Chrome", "com.google.Chrome.beta",
        "com.google.Chrome.canary", "com.microsoft.edgemac", "ru.yandex.desktop.yandex-browser",
        "com.brave.Browser", "org.chromium.Chromium", "com.vivaldi.Vivaldi", "com.operasoftware.Opera"
    ]
    static let unsupported: Set<String> = [
        "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.torproject.torbrowser",
        "company.thebrowser.Browser", "app.zen-browser.zen", "com.duckduckgo.macos.browser"
    ]
    private var inflight = Set<pid_t>()
    private var results = [pid_t: String]()
    private var started = [pid_t: Date]()
    private var checkingSelection = false
    private let lock = NSLock()
    var onAttempt: ((Date) -> Void)?
    private var current: SiteSnapshot?
    private func matches(_ policy: SiteSnapshot) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return current == policy
    }

    static func policy(rules: Rules?, used: [String: Double], now: Date) -> SiteSnapshot? {
        guard let rules, rules.enabled, !rules.paused(at: now),
              rules.vpnGuard == true || !rules.categoryKeys.isEmpty else { return nil }
        let snapshot = SiteSnapshot(rules: rules, used: used, now: now, checkDomains: rules.vpnGuard == true)
        return snapshot.required ? snapshot : nil
    }

    private func attempted(in app: NSRunningApplication, policy: SiteSnapshot) {
        let date = Date()
        DispatchQueue.main.async {
            if app.isActive && !app.isHidden && self.matches(policy) { self.onAttempt?(date) }
        }
    }

    // Between the agent's regular ticks, read only the foreground URL. No
    // prompts, tab enumeration or queued checks when the browser is busy.
    private func scheduleSelectionChecks(_ app: NSRunningApplication, safari: Bool, policy: SiteSnapshot,
                                         previous: SiteSnapshot?, now: Date) {
        let pid = app.processIdentifier
        for delay in [0.33, 0.66] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, !self.checkingSelection, !self.inflight.contains(pid),
                      self.results[pid] == "ok", self.matches(policy),
                      app.isActive, !app.isHidden, !app.isTerminated else { return }
                self.checkingSelection = true
                DispatchQueue.global(qos: .userInitiated).async {
                    defer { DispatchQueue.main.async { self.checkingSelection = false } }
                    let events = BrowserEvents(pid: pid, safari: safari)
                    try? events.enforceSelectedDomain(policy, stillActive: {
                        self.matches(policy) && (0..<1).contains(Date().timeIntervalSince(now))
                    }, previous: previous) { self.attempted(in: app, policy: policy) }
                }
            }
        }
    }

    // Called from the agent main loop. Consent and Apple event waits never stall app enforcement.
    func update(rules: Rules?, used: [String: Double], now: Date, apps: [NSRunningApplication]) -> [String: String] {
        let policy = Self.policy(rules: rules, used: used, now: now)
        lock.lock(); let previous = current; current = policy; lock.unlock()
        guard let policy else { results.removeAll(); started.removeAll(); return [:] }
        let pids = Set(apps.map(\.processIdentifier))
        results = results.filter { pids.contains($0.key) }
        started = started.filter { pids.contains($0.key) }
        var status = [String: String]()
        for app in apps where app.activationPolicy == .regular {
            guard let id = app.bundleIdentifier, Self.browsers.contains(id) || Self.unsupported.contains(id) else { continue }
            let pid = app.processIdentifier
            let name = app.localizedName ?? id
            if Self.unsupported.contains(id) { results[pid] = "unsupported" }
            if Self.browsers.contains(id), !inflight.contains(pid) {
                inflight.insert(pid)
                started[pid] = now
                let visible = app.isActive && !app.isHidden
                let safari = id.hasPrefix("com.apple.Safari")
                if visible && policy.enforcesDomains {
                    scheduleSelectionChecks(app, safari: safari, policy: policy, previous: previous, now: now)
                }
                DispatchQueue.global(qos: visible ? .userInitiated : .utility).async { [weak self] in
                    guard let self else { return }
                    let events = BrowserEvents(pid: pid, safari: safari)
                    let result: String
                    do {
                        try events.authorize()
                        let attempted = { self.attempted(in: app, policy: policy) }
                        try events.enforce(policy, stillActive: { self.matches(policy) },
                                           previous: previous, onAttempt: visible ? attempted : nil)
                        result = "ok"
                    } catch BrowserEvents.Issue.gone { result = "ok" }
                      catch BrowserEvents.Issue.denied { result = "denied" }
                      catch { result = "failed" }
                    DispatchQueue.main.async {
                        self.inflight.remove(pid)
                        if self.matches(policy) { self.results[pid] = result }
                    }
                }
            }
            let timedOut = now.timeIntervalSince(started[pid] ?? now) > 3
            let result = timedOut ? "waiting" : results[pid] ?? "checking"
            // Only after the user explicitly enables strict browser protection.
            if policy.enforcesDomains, !["ok", "checking"].contains(result), !app.isHidden {
                if !app.hide() { status[name] = "unprotected"; continue }
            }
            status[name] = result
        }
        return status
    }
}
