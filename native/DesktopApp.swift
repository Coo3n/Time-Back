import AppKit
import WebKit
import Foundation

@MainActor
final class AppWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
final class DesktopWebView: WKWebView {
    func isDragPoint(_ point: CGPoint) -> Bool {
        let fromTop = isFlipped ? point.y : bounds.height - point.y
        return (0..<32).contains(fromTop) && point.x > 65 && point.x < bounds.width - 98
    }
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if isDragPoint(point) { window?.performDrag(with: event) }
        else { super.mouseDown(with: event) }
    }
}

@MainActor
final class DesktopDelegate: NSObject, NSApplicationDelegate, WKScriptMessageHandler, WKNavigationDelegate {
    let focus = Focus()
    var window: AppWindow!
    var web: DesktopWebView!
    var catalogs = [String: [FoundGame]]()
    let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FocusWindow")
    let siteSets: [String: [String]] = ["video": ["youtube.com", "tiktok.com", "twitch.tv"],
        "cinema": ["kinopoisk.ru", "ivi.ru", "okko.tv", "wink.ru", "more.tv", "start.ru", "premier.one", "kion.ru", "amediateka.ru", "netflix.com"],
        "shorts": ["tiktok.com", "youtube.com", "instagram.com"],
        "social": ["instagram.com", "reddit.com", "x.com", "vk.com"],
        "news": ["reddit.com", "x.com", "dzen.ru", "pikabu.ru"],
        "shopping": ["ozon.ru", "wildberries.ru", "avito.ru", "aliexpress.com", "aliexpress.ru"], "all": ["*"]]

    func applicationDidFinishLaunching(_ notification: Notification) {
        let appMenu = NSMenu()
        let rootItem = NSMenuItem(); appMenu.addItem(rootItem)
        let menu = NSMenu(); rootItem.submenu = menu
        menu.addItem(withTitle: "О Time Back", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Завершить Time Back", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let editItem = NSMenuItem(title: "Правка", action: nil, keyEquivalent: ""); appMenu.addItem(editItem)
        let edit = NSMenu(title: "Правка"); editItem.submenu = edit
        for (title, action, key) in [("Вырезать", "cut:", "x"), ("Скопировать", "copy:", "c"), ("Вставить", "paste:", "v"), ("Выделить всё", "selectAll:", "a")] {
            edit.addItem(withTitle: title, action: Selector(action), keyEquivalent: key)
        }
        NSApp.mainMenu = appMenu
        window = AppWindow(contentRect: NSRect(x: 0, y: 0, width: 390, height: 566), styleMask: [.borderless, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Time Back"
        window.isOpaque = false; window.backgroundColor = .clear; window.hasShadow = true
        window.isReleasedWhenClosed = false
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(self, name: "timeback")
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        web = DesktopWebView(frame: window.contentView!.bounds, configuration: config)
        web.appearance = NSAppearance(named: .darkAqua)
        web.underPageBackgroundColor = .clear
        web.autoresizingMask = [.width, .height]
        web.navigationDelegate = self
        web.setValue(false, forKey: "drawsBackground")
        web.wantsLayer = true
        web.layer?.cornerRadius = 24
        web.layer?.masksToBounds = true
        window.contentView = web
        window.invalidateShadow()
        let root = Bundle.main.resourceURL!.appendingPathComponent("desktop")
        web.loadFileURL(root.appendingPathComponent("index.html"), allowingReadAccessTo: root)
        window.collectionBehavior.insert(.moveToActiveSpace)
        window.center()
        showMainWindow(NSApp)
    }

    private func showMainWindow(_ application: NSApplication) {
        guard let window else { return }
        if application.isHidden { application.unhide(nil) }
        if window.isMiniaturized { window.deminiaturize(nil) }
        if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(window.frame) }) {
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
        application.activate()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow(sender)
        return false
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard AttemptLog.hasPendingWrites else { return .terminateNow }
        Task {
            _ = await AttemptLog.finishBeforeExit()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url, url.isFileURL,
              url.path == Bundle.main.resourceURL!.appendingPathComponent("desktop/index.html").path else {
            decisionHandler(.cancel); return
        }
        decisionHandler(.allow)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, message.webView === web,
              let body = message.body as? [String: Any], let id = body["id"] as? Int,
              let action = body["action"] as? String else { return }
        let payload = body["payload"] as? [String: Any] ?? [:]
        Task {
            do { reply(id, try await perform(action, payload)) }
            catch { reply(id, ["error": error.localizedDescription]) }
        }
    }
    func reply(_ id: Int, _ value: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: value), let json = String(data: data, encoding: .utf8) else { return }
        web.evaluateJavaScript("window.nativeResponse(\(id),\(json))", completionHandler: nil)
    }
    func fail(_ message: String) -> NSError { NSError(domain: "TimeBack", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    func guardEditable() throws {
        focus.tick()
        if focus.locked { throw fail("Правила закреплены до перезагрузки") }
    }
    func known(_ key: String) -> Bool {
        key == "common" || (key == Rules.seriesKey && focus.rules.series == true) || focus.hasResource(key)
    }
    func apply(_ next: Rules) throws {
        focus.update(next)
        if focus.rules != next { throw fail(focus.message.isEmpty ? "Не удалось сохранить правила" : focus.message) }
    }
    // Only the native picker, validated domain or catalog can specify new
    // targets. WebKit supplies only their settings and an opaque one-use ID.
    private struct Addition {
        let id = UUID().uuidString
        let base: Rules
        let proposed: Rules
        let apps: [Focus.AppChoice]

        var keys: [String] {
            proposed.apps.dropFirst(base.apps.count).map { "app:" + $0 } +
            proposed.domains.dropFirst(base.domains.count).map { "domain:" + $0 } +
            (base.series != true && proposed.series == true ? [Rules.seriesKey] : [])
        }
    }
    private var pending: Addition?

    private func prepare(_ next: Rules, apps: [Focus.AppChoice] = []) throws -> [String: Any] {
        let draft = Addition(base: focus.rules, proposed: next, apps: apps)
        guard !draft.keys.isEmpty else { throw fail("Всё выбранное уже есть в списке") }
        // A new series rule may receive its only restriction at commit time.
        // Its proposed state comes from addSeries, not from WebKit.
        guard draft.keys == [Rules.seriesKey] || focus.rules.permitsAdditions(next) else { throw fail("Сайт уже входит в закреплённое правило") }
        pending = draft
        var names = [String: String]()
        if draft.keys.contains(Rules.seriesKey) { names[Rules.seriesKey] = "Сериалы" }
        for app in apps { names["app:" + app.id] = app.name }
        return ["draft": ["id": draft.id, "keys": draft.keys, "names": names] as [String: Any]]
    }

    private func commitAddition(_ payload: [String: Any]) throws {
        guard let draft = pending, draft.id == payload["id"] as? String,
              focus.locked, draft.base == focus.rules else {
            throw fail("Список изменился. Добавь ресурс заново.")
        }
        guard let values = payload["windows"] as? [String: Any],
              Set(values.keys).isSubset(of: draft.keys),
              let windows = try? JSONDecoder().decode([String: AccessWindow].self,
                  from: JSONSerialization.data(withJSONObject: values)),
              windows.values.allSatisfy({ $0.canReplace(draft.base.common) }) else {
            throw fail("Проверь время, дни и лимит")
        }
        var next = draft.proposed
        for key in draft.keys {
            guard (windows[key] ?? next.common).hasRestriction else {
                throw fail("Выбери часы доступа или дневной лимит")
            }
            if let personal = windows[key] {
                if next.schedules == nil { next.schedules = [:] }
                next.schedules?[key] = personal
            }
        }
        try apply(next)
        pending = nil
        focus.rememberApps(draft.apps)
    }

    func perform(_ action: String, _ payload: [String: Any]) async throws -> [String: Any] {
        // The icon list comes from the current rules snapshot. Reading and
        // decoding every rules/status file once per row stalls large lists.
        if action != "icon" { focus.tick() }
        let needsFilter = focus.rules.enabled && !focus.rules.domains.isEmpty
        switch action {
        case "attemptStats":
            do { return ["days": try await AttemptLog(folder: folder).days()] }
            catch { throw fail("Не удалось прочитать статистику") }
        case "state":
            var systemSites = await Task.detached { SystemProxy.status() }.value
            let network = NetworkService.status()
            // A tunnel interface alone says nothing about a failure to
            // register the service, an idle filter, or pending consent.
            if !NetworkUpgrade.canAssessTunnel(network) { systemSites["tunnelOverride"] = false }
            systemSites["network"] = network
            systemSites["browserStatus"] = focus.browserStatus
            systemSites["countdowns"] = focus.countdowns
            systemSites["canDisconnect"] = (systemSites["canDisconnect"] as? Bool == true) || (network["requested"] as? Bool == true)
            let ruleData = try JSONEncoder().encode(focus.rules)
            let rules = try JSONSerialization.jsonObject(with: ruleData)
            var usage: [String: Any] = [:]
            if let data = try? Data(contentsOf: folder.appendingPathComponent("usage-state.json")), let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { usage = parsed }
            return ["rules": rules, "names": focus.names, "usage": usage, "locked": focus.locked,
                "emergencyAvailable": focus.emergencyAvailable, "backgroundReady": focus.backgroundReady,
                "backgroundStarting": focus.backgroundStarting,
                "backgroundMessage": focus.backgroundMessage, "proxyReady": focus.proxyReady, "platform": "mac", "systemSites": systemSites]
        case "connectSites":
            guard focus.backgroundReady && focus.proxyReady else { throw fail("Сначала запусти фоновую службу в настройках") }
            return try await NetworkService.enable()
        case "disconnectSites":
            try guardEditable()
            let networkBefore=NetworkService.status()
            let needsAcknowledgement=(networkBefore["registered"] as? Bool == true) || (networkBefore["running"] as? Bool == true)
            let requestedAt=Date().timeIntervalSince1970
            try NetworkService.setEnabled(false)
            if needsAcknowledgement {
                for _ in 0..<12 {
                    if NetworkControl.restored(NetworkService.status(),since:requestedAt){break}
                    try await Task.sleep(nanoseconds:500_000_000)
                }
                guard NetworkControl.restored(NetworkService.status(),since:requestedAt) else {throw fail("Служба не подтвердила восстановление сети. Проверь её разрешение в macOS и повтори.")}
            }
            if !SystemProxy.records().isEmpty {return try await Task.detached { try SystemProxy.change(enable:false) }.value}
            return ["ok":true,"remaining":0]
        case "approveNetwork":
            NetworkService.openApproval()
            return ["ok":true]
        case "vpnGuard":
            try guardEditable()
            guard let enabled = payload["enabled"] as? Bool else { throw fail("Проверь настройку защиты") }
            var next = focus.rules
            next.vpnGuard = enabled
            try apply(next)
        case "requestSafariAccess":
            guard focus.backgroundReady else { throw fail("Сначала запусти фоновую службу.") }
            guard !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").isEmpty
                else { throw fail("Открой Safari и повтори запрос.") }
            try Data().write(to: folder.appendingPathComponent("request-safari-access"), options: .atomic)
            return ["ok":true]
        case "automationSettings":
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
                NSWorkspace.shared.open(url)
            }
        case "toggle":
            try guardEditable()
            var next = focus.rules
            next.enabled = payload["enabled"] as? Bool ?? !next.enabled
            if next != focus.rules {
                try apply(next)
                if !next.enabled { AttemptLog(folder: folder).record(.off) }
            }
        case "lock":
            focus.lock(); if !focus.locked { throw fail(focus.message) }
        case "emergency":
            guard focus.emergencyAvailable && focus.locked else { throw fail("Пауза сегодня уже использована") }
            focus.emergency()
            guard focus.rules.paused(at: focus.now) else { throw fail("Не удалось включить паузу") }
            AttemptLog(folder: folder).record(.pause)
        case "saveTarget":
            try guardEditable()
            guard let key = payload["key"] as? String, known(key), let value = payload["window"] as? [String: Any] else { throw fail("Некорректное правило") }
            let window = try JSONDecoder().decode(AccessWindow.self, from: JSONSerialization.data(withJSONObject: value))
            guard window.canReplace(focus.rules.window(for: key)) else { throw fail("Проверь время, дни и лимит") }
            var next = focus.rules
            if key == "common" {
                next.start = window.start; next.end = window.end; next.days = window.days
                next.scheduleEnabled = window.scheduleEnabled; next.limitMinutes = window.limitMinutes
                next.backgroundAudio = window.backgroundAudio
                next.scheduleMode = window.scheduleMode; next.extraSlots = window.extraSlots
            } else {
                if next.schedules == nil { next.schedules = [:] }; next.schedules?[key] = window
            }
            try apply(next)
        case "resetTarget":
            try guardEditable(); guard let key = payload["key"] as? String, known(key), key != "common" else { throw fail("Неизвестный элемент") }
            var next = focus.rules; next.schedules?[key] = nil; try apply(next)
        case "removeTarget":
            try guardEditable(); guard let key = payload["key"] as? String, known(key), key != "common" else { throw fail("Неизвестный элемент") }
            var next = focus.rules
            if key == Rules.seriesKey { next.series = nil }
            else if key.hasPrefix("app:") { next.apps.removeAll { $0 == String(key.dropFirst(4)) } }
            else { next.domains.removeAll { $0 == String(key.dropFirst(7)) } }
            next.schedules?[key] = nil; try apply(next)
        case "addSeries":
            pending = nil
            guard focus.rules.series != true else { throw fail("Сериалы уже в списке") }
            var next = focus.rules
            next.series = true
            if focus.locked { return try prepare(next) }
            try apply(next)
        case "addSite":
            pending = nil
            guard let value = payload["value"] as? String, value.count <= 2048 else { throw fail("Некорректный домен") }
            guard let host = focus.normalizedDomain(value) else { throw fail(focus.message) }
            var next = focus.rules
            guard !next.domains.contains(host) else { throw fail("Этот сайт уже в списке") }
            next.domains.append(host)
            if focus.locked { return try prepare(next) }
            try apply(next)
        case "pickApps":
            pending = nil
            guard let apps = focus.pickApps() else { return [:] }
            var next = focus.rules
            next.apps += apps.map { $0.id }
            if focus.locked { return try prepare(next, apps: apps) }
            try apply(next)
            focus.rememberApps(apps)
        case "catalog":
            guard let kind = payload["kind"] as? String else { throw fail("Неизвестный набор") }
            if kind == "games" {
                let games = await Task.detached { GameCatalog.discover() }.value
                catalogs[kind] = games
                let existing = Set(focus.rules.apps.map { $0.lowercased() })
                let choices = games.filter { !focus.locked || !existing.contains($0.id.lowercased()) }
                return ["items": choices.map { ["id": $0.id, "name": $0.name] }]
            }
            guard let domains = siteSets[kind] else { throw fail("Неизвестный набор") }
            let choices = domains.filter {
                if focus.locked { return focus.rules.canAppendDomain($0) }
                return kind != "cinema" || SiteRules.match($0, domains: focus.rules.domains) == nil
            }
            return ["items": choices.map { ["id": $0, "name": $0 == "*" ? "Все сайты (*)" : $0] }]
        case "addPreset":
            pending = nil
            if focus.locked && payload["always"] as? Bool == true { throw fail("Правила закреплены до перезагрузки") }
            guard let kind = payload["kind"] as? String, let ids = payload["ids"] as? [String], ids.count <= 1000 else { throw fail("Некорректный набор") }
            if kind == "cinema" && payload["always"] as? Bool == true { throw fail("Для набора действуют общие правила") }
            var next = focus.rules
            var apps: [Focus.AppChoice] = []
            for id in ids {
                if kind == "games" {
                    guard let item = catalogs[kind]?.first(where: { $0.id == id }) else { throw fail("Игра не найдена в наборе") }
                    if !next.apps.contains(where: { $0.lowercased() == id.lowercased() }) {
                        next.apps.append(id)
                        apps.append((item.id, item.name, item.path))
                    }
                } else {
                    guard siteSets[kind]?.contains(id) == true else { throw fail("Сайт не найден в наборе") }
                    // A broader rule may have appeared since the catalog was opened.
                    if focus.locked && !next.canAppendDomain(id) { continue }
                    if kind == "cinema", SiteRules.match(id, domains: next.domains) != nil { continue }
                    if !next.domains.contains(id) { next.domains.append(id) }
                }
                if payload["always"] as? Bool == true {
                    if next.schedules == nil { next.schedules = [:] }
                    next.schedules?[(kind == "games" ? "app:" : "domain:") + id] = AccessWindow(start: "00:00", end: "23:59", days: [])
                }
            }
            if focus.locked { return try prepare(next, apps: apps) }
            if next == focus.rules { break }
            try apply(next)
            focus.rememberApps(apps)
        case "commitAddition":
            try commitAddition(payload)
        case "icon":
            guard let key = payload["key"] as? String, key != Rules.seriesKey, known(key) else { return [:] }
            var icon: NSImage?
            if key.hasPrefix("app:") {
                let id = String(key.dropFirst(4))
                if let path = focus.paths[id] ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.path { icon = NSWorkspace.shared.icon(forFile: path) }
            } else {
                let host = String(key.dropFirst(7))
                guard SiteRules.match(host.lowercased(), domains: siteSets["cinema"] ?? []) == nil else { return [:] }
                if let data = await SiteIconCache.shared.data(for: host) { icon = NSImage(data: data) }
            }
            if let icon {
                let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 56, pixelsHigh: 56, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                icon.draw(in: NSRect(x: 0, y: 0, width: 56, height: 56))
                NSGraphicsContext.restoreGraphicsState()
                guard let png = rep.representation(using: .png, properties: [:]) else { return [:] }
                return ["data": "data:image/png;base64," + png.base64EncodedString()]
            }
            return [:]
        case "browserSetup":
            let python = try BundledPython.executable(in: Bundle.main.resourceURL!)
            let script = Bundle.main.resourceURL!.appendingPathComponent("browser/install_browser.py").path
            // Installer disk/process work must not block AppKit's event loop.
            let status = try await Task.detached(priority: .userInitiated) {
                let process = Process(); process.executableURL = python
                process.environment = BundledPython.environment()
                process.arguments = ["-I", "-B", script]
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                try process.run(); process.waitUntilExit()
                return process.terminationStatus
            }.value
            guard status == 0 else { throw fail("Не удалось подключить локальный мост браузера") }
            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.resourceURL!.appendingPathComponent("browser/extension/manifest.json")])
            return ["message": "В Chrome: Расширения → Режим разработчика → Загрузить распакованное. Выбери папку extension."]
        case "restartService": focus.startBackground(force: true)
        case "minimize": window.miniaturize(nil)
        case "close": window.orderOut(nil)
        default: throw fail("Неизвестная команда")
        }
        if focus.preview { return ["ok": true] }
        let needsFilterNow = focus.rules.enabled && !focus.rules.domains.isEmpty
        if needsFilterNow && !needsFilter && !NetworkService.requested() {
            do {
                let result = try await NetworkService.enable(automatic: true)
                if result["requiresApproval"] as? Bool == true {
                    return ["notice": "Разреши сетевую службу в настройках macOS"]
                }
            } catch {
                return ["notice": "Сетевой фильтр не запустился. Проверь настройки сайтов."]
            }
        } else if needsFilter && !needsFilterNow && NetworkService.automatic {
            try NetworkService.setEnabled(false)
        }
        return ["ok": true]
    }
}

#if !TEST_DESKTOP_BRIDGE
@main
struct DesktopApplication {
    @MainActor static func main() {
        let application = NSApplication.shared
        let delegate = DesktopDelegate()
        application.setActivationPolicy(.regular)
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}
#endif
