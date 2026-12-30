import AppKit
import SwiftUI
import UniformTypeIdentifiers
import Combine
import Carbon
import ServiceManagement

@MainActor
final class Focus: ObservableObject {
    @Published var rules = Rules() {
        didSet { resourceKeys = nil }
    }
    // A snapshot can produce one icon request per resource. Keep membership
    // checks constant-time without retaining keys after a rules change.
    private var resourceKeys: Set<String>?
    func hasResource(_ key: String) -> Bool {
        if let resourceKeys { return resourceKeys.contains(key) }
        var keys = Set(rules.apps.map { "app:" + $0 })
        keys.formUnion(rules.domains.lazy.map { "domain:" + $0 })
        resourceKeys = keys
        return keys.contains(key)
    }
    @Published var names = [String: String]()
    @Published var paths = [String: String]()
    @Published var now = Date()
    @Published var message = ""
    @Published var proxyReady = false
    @Published var backgroundReady = false
    var browserStatus: [String: String]?
    var countdowns = [String: Int]()
    @Published var backgroundMessage = "Запуск службы…"
    private var registrationError: String?
    private var runningBuild: String?
    private var lastHeartbeat: TimeInterval = 0
    private var waitingSince = Date.distantPast
    var backgroundStarting: Bool {
        registering && (!backgroundReady || !proxyReady) && service.status != .requiresApproval && registrationError == nil
    }
    private static let agentPlist = "local.timeback.agent.plist"
    private var service = SMAppService.agent(plistName: Focus.agentPlist)
    #if DEBUG_PREVIEW
    let preview = true
    private let boot: String? = "preview-session"
    #else
    let preview = false
    private let boot = Rules.bootSession
    #endif
    private var timer: AnyCancellable?
    private let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("FocusWindow", isDirectory: true)
    private var file: URL { folder.appendingPathComponent("native-rules.json") }
    var locked: Bool { rules.locked }
    var emergencyAvailable: Bool { locked && rules.canPause(at: now) }

    init() {
        if preview {
            rules.domains = ["youtube.com", "reddit.com"]
            rules.apps = ["com.example.game"]
            names = ["com.example.game": "Демо-игра"]
            return
        }
        let previous = folder.appendingPathComponent("rules.json")
        if let saved = Rules.read(from: file, now: now, session: boot, legacy: previous) {
            rules = saved
            tick()
        }
        names = UserDefaults.standard.dictionary(forKey: "appNames") as? [String: String] ?? [:]
        paths = UserDefaults.standard.dictionary(forKey: "appPaths") as? [String: String] ?? [:]
        startBackground()
        timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.tick() }
    }

    func update(_ next: Rules) {
        guard !locked || rules.permitsAdditions(next) else {
            message = "Этот ресурс уже входит в закреплённое правило."
            return
        }
        save(next)
    }

    func setVPNGuard(_ enabled: Bool) -> Bool {
        guard !locked || enabled else {
            message = "Отключить проверку вкладок можно после снятия замка."
            return false
        }
        var next = rules
        next.vpnGuard = enabled
        save(next)
        return message.isEmpty
    }

    func lock(persistExisting: Bool = false) {
        guard locked == persistExisting, rules.persistentLock != true else {
            message = "Состояние замка изменилось."
            return
        }
        guard let boot else { message = "Не удалось определить текущий сеанс macOS."; return }
        guard rules.pendingChanges?.isEmpty != false else {
            message = "Отмени отложенные изменения или дождись их применения."
            return
        }
        guard backgroundReady && ((rules.domains.isEmpty && rules.categoryKeys.isEmpty) || proxyReady) else {
            message = "Проверь фоновую службу перед закреплением."
            return
        }
        guard rules.hasTargets else {
            message = "Добавь хотя бы один сайт или приложение."
            return
        }
        var next = rules
        next.enabled = true
        next.lockedBoot = boot
        next.persistentLock = true
        save(next)
    }

    func edit(_ kind: PendingChange.Kind, key: String, window: AccessWindow? = nil) -> Bool {
        var next = rules
        guard next.request(kind, key: key, window: window, now: Date()) else {
            message = kind == .unlock ? "Проверь состояние закрепления." : "Проверь правило, время и лимит."
            return false
        }
        save(next)
        return message.isEmpty
    }

    func cancelChange(_ key: String) -> Bool {
        var next = rules
        guard next.cancelChange(key) else {
            message = "Отложенное изменение не найдено."
            return false
        }
        save(next)
        return message.isEmpty
    }

    func emergency() {
        now = Date()
        guard locked, emergencyAvailable else { return }
        var next = rules
        next.emergencyDay = Rules.dayKey(now)
        next.lastPauseAt = now.timeIntervalSince1970
        next.pauseUntil = now.addingTimeInterval(15 * 60).timeIntervalSince1970
        save(next)
    }

    private func save(_ next: Rules) {
        guard next.common.valid, next.schedules?.values.allSatisfy({ $0.valid }) != false else { message = "Проверь время и дни интервалов."; return }
        if !preview {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try next.write(to: file, replacing: rules)
            } catch { message = "Не удалось сохранить правила: \(error.localizedDescription)"; return }
        }
        rules = next
        message = ""
        tick()
    }

    func tick() {
        now = Date()
        guard !preview else { return }
        if let current = Rules.read(from: file, now: now, session: boot) {
            if current != rules { rules = current }
        }
        let statusFile = folder.appendingPathComponent("agent-status.json")
        if let data = try? Data(contentsOf: statusFile),
           let status = try? JSONDecoder().decode(AgentStatus.self, from: data),
           (0..<7).contains(now.timeIntervalSince1970 - status.updated),
           status.updated >= waitingSince.timeIntervalSince1970 {
            runningBuild = status.build
            lastHeartbeat = status.updated
            backgroundReady = true
            browserStatus = status.browserStatus
            countdowns = status.countdowns ?? [:]
            proxyReady = status.proxyRunning
            backgroundMessage = status.error ?? "Работает в фоне"
        } else {
            backgroundReady = false
            browserStatus = nil
            countdowns = [:]
            proxyReady = false
            runningBuild = nil
            backgroundMessage = service.status == .requiresApproval
                ? "Разреши фоновую работу в настройках macOS"
                : registrationError ?? (registering ? "Запуск службы…" : "Фоновая служба недоступна")
        }
    }

    private var registering = false
    private func refreshAgentRegistration() async throws {
        try await service.unregister()
        // Let launchd retire the old executable before registering its replacement.
        try await Task.sleep(nanoseconds: 1_000_000_000)
        service = SMAppService.agent(plistName: Self.agentPlist)
    }

    func startBackground(force: Bool = false) {
        guard !preview, !registering else { return }
        registering = true
        registrationError = nil
        Task { @MainActor in
            defer {
                registering = false
                tick()
                if backgroundReady && proxyReady {
                    Task { await NetworkService.resumeIfRequested(hasDomains: rules.enabled && !rules.domains.isEmpty) }
                }
            }
            do {
                let legacy = SMAppService.agent(plistName: "local.focuswindow.agent.plist")
                if legacy.status == .enabled || legacy.status == .requiresApproval { try? await legacy.unregister() }
                let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
                let previousBuild = UserDefaults.standard.string(forKey: "agentBuild")
                if !force && service.status == .enabled {
                    // Keep a healthy older helper running while macOS updates the
                    // registered bundle's signature. On wake allow a fresh sample.
                    let updating = backgroundReady && (runningBuild ?? previousBuild) != build
                    for _ in 0..<(updating ? 32 : 3) {
                        if backgroundReady && (runningBuild ?? previousBuild) == build { return }
                        if updating && !backgroundReady { break }
                        try await Task.sleep(nanoseconds: 1_000_000_000)
                        tick()
                    }
                    service = SMAppService.agent(plistName: Self.agentPlist)
                    if backgroundReady && runningBuild == build { return }
                }
                var changedRegistration = false
                if service.status == .enabled {
                    try await refreshAgentRegistration()
                    changedRegistration = true
                }
                if service.status == .notRegistered || service.status == .notFound {
                    waitingSince = Date()
                    try service.register()
                    changedRegistration = true
                }
                if service.status == .enabled && changedRegistration {
                    // launchd can accept registration but reject the first launch
                    // while refreshing the updated helper's launch constraint.
                    // Trust a new heartbeat, not the registration status alone.
                    // Repeated launches while macOS still has the old signature
                    // cached can produce several identical crash reports.
                    for (attempt, seconds) in [30, 10].enumerated() {
                        for _ in 0..<seconds {
                            try await Task.sleep(nanoseconds: 1_000_000_000)
                            tick()
                            if service.status == .requiresApproval { return }
                            if backgroundReady && runningBuild == build && proxyReady &&
                               Date().timeIntervalSince1970 - lastHeartbeat < 5 {
                                UserDefaults.standard.set(build, forKey: "agentBuild")
                                registrationError = nil
                                return
                            }
                        }
                        if attempt == 0 {
                            if service.status == .enabled { try await refreshAgentRegistration() }
                            waitingSince = Date()
                            if service.status == .notRegistered || service.status == .notFound {
                                try service.register()
                            }
                        }
                    }
                    registrationError = "Перезапусти службу в настройках Time Back."
                    tick()
                    return
                }
                registrationError = nil
                if service.status == .requiresApproval {
                    backgroundMessage = "Разреши фоновую работу в настройках macOS"
                }
            } catch {
                registrationError = "Служба: " + error.localizedDescription
                backgroundMessage = registrationError!
            }
        }
    }

    func normalizedDomain(_ value: String) -> String? {
        var input = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if input == "*" { return input }
        if input.hasPrefix("*.") { input = String(input.dropFirst(2)) }
        let candidate = input.contains("://") ? input : "https://" + input
        guard let url = URL(string: candidate), ["https", "http"].contains(url.scheme ?? ""),
              url.port == nil, url.user == nil, url.password == nil,
              let raw = url.host(), !raw.isEmpty else { message = "Введи адрес сайта, например youtube.com."; return nil }
        let host = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let pattern = #"^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$"#
        guard host.count <= 253, host.range(of: pattern, options: .regularExpression) != nil else {
            message = "Введи домен, например youtube.com."
            return nil
        }
        return host
    }

    func addDomain(_ value: String) -> Bool {
        guard let host = normalizedDomain(value) else { return false }
        var next = rules
        if !next.domains.contains(host) { next.domains.append(host) }
        update(next)
        return rules.domains.contains(host)
    }

    typealias AppChoice = (id: String, name: String, path: String)

    func pickApps() -> [AppChoice]? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        panel.prompt = locked ? "Настроить" : "Добавить"
        guard panel.runModal() == .OK else { return nil }
        tick()
        var seen = Set(rules.apps.map { $0.lowercased() })
        return panel.urls.compactMap { url in
            guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier,
                  id != Bundle.main.bundleIdentifier, seen.insert(id.lowercased()).inserted else { return nil }
            let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                ?? url.deletingPathExtension().lastPathComponent
            return (id, name, url.path)
        }
    }

    func rememberApps(_ added: [AppChoice]) {
        guard !added.isEmpty else { return }
        for item in added {
            paths[item.id] = item.path
            names[item.id] = item.name
        }
        if !preview {
            UserDefaults.standard.set(names, forKey: "appNames")
            UserDefaults.standard.set(paths, forKey: "appPaths")
        }
    }
}
