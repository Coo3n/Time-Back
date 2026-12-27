import AppKit
import SwiftUI
import UniformTypeIdentifiers
import Combine
import Carbon
import ServiceManagement

@MainActor
final class Focus: ObservableObject {
    @Published var rules = Rules()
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
    private let service = SMAppService.agent(plistName: "local.timeback.agent.plist")
    #if DEBUG_PREVIEW
    let preview = true
    #else
    let preview = false
    #endif
    private var timer: AnyCancellable?
    private let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("FocusWindow", isDirectory: true)
    private var file: URL { folder.appendingPathComponent("native-rules.json") }
    private let boot = Bundle.main.bundleIdentifier == "local.focuswindow.preview"
        ? "preview-session" : Focus.bootSession()
    var locked: Bool { boot != nil && rules.enabled && rules.lockedBoot == boot }
    var emergencyAvailable: Bool { rules.emergencyDay != dayKey(now) && !rules.paused(at: now) }

    nonisolated static func bootSession() -> String? {
        var size = 0
        if sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1 {
            var bytes = [CChar](repeating: 0, count: size)
            if sysctlbyname("kern.bootsessionuuid", &bytes, &size, nil, 0) == 0 {
                return String(cString: bytes)
            }
        }
        var bootTime = timeval()
        size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &bootTime, &size, nil, 0) == 0 else { return nil }
        return "boot-\(bootTime.tv_sec)-\(bootTime.tv_usec)"
    }

    private func dayKey(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    init() {
        if preview {
            rules.domains = ["youtube.com", "reddit.com"]
            rules.apps = ["com.example.game"]
            names = ["com.example.game": "Демо-игра"]
            return
        }
        let previous = folder.appendingPathComponent("rules.json")
        if let data = (try? Data(contentsOf: file)) ?? (try? Data(contentsOf: previous)),
           let saved = try? JSONDecoder().decode(Rules.self, from: data) {
            rules = saved
            if let lockedBoot = rules.lockedBoot, lockedBoot != boot {
                rules.enabled = false
                rules.lockedBoot = nil
                rules.pauseUntil = nil
            }
            // Reading legacy rules should not rewrite them or alter their modification time.
            if saved != rules { save(rules) }
            else { tick() }
        }
        names = UserDefaults.standard.dictionary(forKey: "appNames") as? [String: String] ?? [:]
        paths = UserDefaults.standard.dictionary(forKey: "appPaths") as? [String: String] ?? [:]
        startBackground()
        timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.tick() }
    }

    func update(_ next: Rules) {
        guard !locked || rules.permitsAdditions(next) else {
            message = "Нельзя изменить закреплённое правило. Если сайт уже в него входит, добавь его отдельно после перезагрузки."
            return
        }
        save(next)
    }

    func lock() {
        guard !locked, let boot else { message = "Не удалось определить текущий сеанс macOS."; return }
        guard backgroundReady && ((rules.domains.isEmpty && rules.series != true) || proxyReady) else {
            message = "Проверь фоновую службу перед закреплением."
            return
        }
        guard !rules.apps.isEmpty || !rules.domains.isEmpty || rules.series == true else {
            message = "Добавь хотя бы один сайт или приложение."
            return
        }
        var next = rules
        next.enabled = true
        next.lockedBoot = boot
        save(next)
    }

    func emergency() {
        now = Date()
        guard locked, emergencyAvailable else { return }
        var next = rules
        next.emergencyDay = dayKey(now)
        next.pauseUntil = now.addingTimeInterval(15 * 60).timeIntervalSince1970
        save(next)
    }

    private func save(_ next: Rules) {
        guard next.common.valid, next.schedules?.values.allSatisfy({ $0.valid }) != false else { message = "Проверь время и дни интервалов."; return }
        if !preview {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try JSONEncoder().encode(next).write(to: file, options: .atomic)
            } catch { message = "Не удалось сохранить правила: \(error.localizedDescription)"; return }
        }
        rules = next
        message = ""
        tick()
    }

    func tick() {
        now = Date()
        guard !preview else { return }
        if let data = try? Data(contentsOf: file), let current = try? JSONDecoder().decode(Rules.self, from: data) {
            if current != rules { rules = current }
        }
        let statusFile = folder.appendingPathComponent("agent-status.json")
        if let data = try? Data(contentsOf: statusFile),
           let status = try? JSONDecoder().decode(AgentStatus.self, from: data),
           now.timeIntervalSince1970 - status.updated < 7 {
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
            backgroundMessage = registrationError ?? (service.status == .requiresApproval
                ? "Разреши фоновую работу в настройках macOS"
                : "Фоновая служба недоступна")
        }
    }

    private var registering = false
    func startBackground(force: Bool = false) {
        guard !preview, !registering else { return }
        registering = true
        Task { @MainActor in
            defer { registering = false }
            do {
                let legacy = SMAppService.agent(plistName: "local.focuswindow.agent.plist")
                if legacy.status == .enabled || legacy.status == .requiresApproval { try? await legacy.unregister() }
                let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
                let registrationStarted = Date()
                var changedRegistration = false
                if service.status == .enabled && (force || UserDefaults.standard.string(forKey: "agentBuild") != build || !backgroundReady) {
                    try await service.unregister()
                    changedRegistration = true
                }
                if service.status == .notRegistered || service.status == .notFound {
                    try service.register()
                    changedRegistration = true
                }
                if service.status == .enabled && changedRegistration {
                    // launchd can accept registration but reject the first launch
                    // while refreshing the updated helper's launch constraint.
                    // Trust a new heartbeat, not the registration status alone.
                    for attempt in 0..<3 {
                        for _ in 0..<8 {
                            try await Task.sleep(nanoseconds: 1_000_000_000)
                            tick()
                            if let data = try? Data(contentsOf: folder.appendingPathComponent("agent-status.json")),
                               let status = try? JSONDecoder().decode(AgentStatus.self, from: data),
                               status.updated >= registrationStarted.timeIntervalSince1970,
                               Date().timeIntervalSince1970 - status.updated < 5 {
                                UserDefaults.standard.set(build, forKey: "agentBuild")
                                registrationError = nil
                                return
                            }
                        }
                        if attempt < 2 && service.status == .enabled {
                            try await service.unregister()
                            try service.register()
                        }
                    }
                    registrationError = "Служба не запустилась. Повтори запуск в настройках Time Back."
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
