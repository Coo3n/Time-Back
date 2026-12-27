import Foundation
import AppKit
import Darwin
import CoreGraphics

NSApplication.shared.setActivationPolicy(.accessory)
let closingWarning = ClosingWarning()
let browserGuard = BrowserGuard()
let browserActivity = BrowserActivity()
let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("FocusWindow", isDirectory: true)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let attemptTracker = AttemptTracker(folder: folder)
browserGuard.onAttempt = { attemptTracker.site(at: $0) }
let rulesFile = folder.appendingPathComponent("native-rules.json")
let statusFile = folder.appendingPathComponent("agent-status.json")
var executableSize: UInt32 = 4096
var executablePath = [CChar](repeating: 0, count: Int(executableSize))
if _NSGetExecutablePath(&executablePath, &executableSize) != 0 {
    executablePath = [CChar](repeating: 0, count: Int(executableSize))
    _NSGetExecutablePath(&executablePath, &executableSize)
}
let source = URL(fileURLWithPath: String(cString: executablePath)).resolvingSymlinksInPath().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("Resources/shared/worker.py")
let safariAppGroup = (Bundle.main.object(forInfoDictionaryKey: "TimeBackAppGroup") as? String)?
    .trimmingCharacters(in: .whitespacesAndNewlines)
let safariConfigured = safariAppGroup?.isEmpty == false
let safariBridge = safariConfigured ? SafariGroupBridge(group: safariAppGroup!, workerFolder: folder) : nil
var proxy: Process?
var proxyAttempt = Date.distantPast
var attempts = [pid_t: Date]()
var previous: Rules?
var latestError: String?

func tick() {
    let now = Date()
    let usageData = try? Data(contentsOf: folder.appendingPathComponent("usage-state.json"))
    let usage = usageData.flatMap { try? JSONDecoder().decode(UsageState.self, from: $0) }
    let used = usage?.secondsForDay(now) ?? [:]
    var countdowns = [String: Int](), names = [String: String]()
    let running = NSWorkspace.shared.runningApplications
    var currentRules: Rules?
    var blockedPIDs = Set<pid_t>()
    if let data = try? Data(contentsOf: rulesFile), var rules = try? JSONDecoder().decode(Rules.self, from: data) {
        // A restart releases strict mode without losing the schedule.
        var bootTime = timeval()
        var size = MemoryLayout<timeval>.size
        if sysctlbyname("kern.boottime", &bootTime, &size, nil, 0) == 0,
           let last = try? FileManager.default.attributesOfItem(atPath: rulesFile.path)[.modificationDate] as? Date,
           rules.lockedBoot != nil, last.timeIntervalSince1970 < Double(bootTime.tv_sec) {
            rules.lockedBoot = nil
            rules.enabled = false
            rules.pauseUntil = nil
            try? JSONEncoder().encode(rules).write(to: rulesFile, options: .atomic)
        }
        if previous != rules { attempts.removeAll(); previous = rules }
        currentRules = rules
        let pids = Set(running.map { $0.processIdentifier })
        attempts = attempts.filter { pids.contains($0.key) }
        latestError = nil
        for app in running {
            guard let id = app.bundleIdentifier, rules.apps.contains(id), id != "local.focuswindow.mac",
                  app.activationPolicy == .regular || id == "com.hnc.Discord" else { continue }
            let key = "app:" + id
            if !rules.closed(at: now, target: key, usedSeconds: used[key] ?? 0) {
                attempts[app.processIdentifier] = nil
                if let left = rules.secondsToClose(key, at: now, used: used[key] ?? 0, active: usage?.active?.contains(key) == true) {
                    countdowns[key] = left
                    names[key] = app.localizedName ?? id
                }
                continue
            }
            blockedPIDs.insert(app.processIdentifier)
            if let last = attempts[app.processIdentifier], now.timeIntervalSince(last) < 30 {
                if id == "com.hnc.Discord", now.timeIntervalSince(last) >= 5 {
                    attempts[app.processIdentifier] = now
                    if !app.forceTerminate() { latestError = "Не удалось закрыть Discord." }
                } else if now.timeIntervalSince(last) > 3 {
                    latestError = (app.localizedName ?? id) + " ожидает закрытия или сохранения."
                }
                continue
            }
            attempts[app.processIdentifier] = now
            if !app.terminate() { latestError = "Не удалось закрыть " + (app.localizedName ?? id) + "." }
        }
    }
    let monitored = currentRules.map { $0.enabled && !$0.paused(at: now) } ?? false
    let visibleApps = running.filter { $0.activationPolicy == .regular || $0.bundleIdentifier == "com.hnc.Discord" }
    attemptTracker.sample(now: now, enabled: monitored, running: Set(visibleApps.map(\.processIdentifier)), blocked: blockedPIDs)
    if BrowserActivity.takeSafariRequest(in: folder, now: now) { browserActivity.requestSafariAccess() }
    browserActivity.sample(currentRules, now: now) { activity in
        if let data = try? JSONSerialization.data(withJSONObject: activity) {
            try? data.write(to: folder.appendingPathComponent("activity.json"), options: .atomic)
        }
    }
    closingWarning.update(countdowns, names: names, now: now)
    if proxy?.isRunning != true, now.timeIntervalSince(proxyAttempt) > 10 {
        proxyAttempt = now
        if let python = try? BundledPython.executable(in: source.deletingLastPathComponent().deletingLastPathComponent()) {
            let process = Process()
            process.executableURL = python
            process.environment = BundledPython.environment()
            process.arguments = ["-I", "-B", source.path, "--proxy-port", "8876",
                                 "--state", rulesFile.path, "--parent", String(getpid())]
            process.standardOutput = FileHandle.nullDevice
            let log = folder.appendingPathComponent("proxy-error.log")
            FileManager.default.createFile(atPath: log.path, contents: nil)
            process.standardError = try? FileHandle(forWritingTo: log)
            do { try process.run(); proxy = process }
            catch { latestError = error.localizedDescription }
        } else { latestError = "Компонент Time Back повреждён. Установи приложение заново." }
    }
    if proxy?.isRunning != true && latestError == nil {
        latestError = "Не удалось запустить блокировку сайтов. Перезапусти службу в настройках."
    }
    if let usage, now.timeIntervalSince1970 - usage.updated < 5 {
        if latestError == nil { latestError = usage.error }
    } else if latestError == nil { latestError = "Счётчик времени запускается" }
    if safariConfigured {
        if let safariBridge {
            let snapshot = SafariAgentSnapshot.make(rules: currentRules, usage: usage, workerRunning: proxy?.isRunning == true, now: now)
            do { try safariBridge.tick(targets: snapshot.targets, healthy: snapshot.healthy, now: now.timeIntervalSince1970) }
            catch { if latestError == nil { latestError = "Нет связи с расширением Safari. Проверь подключение расширения." } }
        } else if latestError == nil {
            latestError = "Safari: общий контейнер недоступен. Проверь подпись приложения и расширения."
        }
    }
    let browserStatus = browserGuard.update(rules: currentRules, used: used, now: now, apps: running)
    let status = AgentStatus(updated: now.timeIntervalSince1970, proxyRunning: proxy?.isRunning == true && usage?.proxyReady(at: Date()) == true, error: latestError, browserStatus: browserStatus, countdowns: countdowns)
    try? JSONEncoder().encode(status).write(to: statusFile, options: .atomic)
}

tick()
let timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in tick() }
NSApplication.shared.run()
