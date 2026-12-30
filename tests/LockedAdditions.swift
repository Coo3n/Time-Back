import Foundation

// Use only Focus's in-memory preview. Never start or modify the user's service.
@main struct LockedAdditions {
    @MainActor static func main() async throws {
        #if DEBUG_PREVIEW
        let cold = Focus()
        cold.rules.enabled = false
        cold.lock()
        precondition(!cold.locked, "offline agent: no lock")
        cold.backgroundReady = true
        cold.lock()
        precondition(!cold.locked, "offline site worker: no lock")
        cold.proxyReady = true
        cold.lock()
        precondition(cold.rules.enabled && cold.locked)
        let focus = Focus()
        focus.backgroundReady = true
        focus.proxyReady = true
        focus.rules.limitMinutes = 11
        focus.rules.enabled = true
        precondition(focus.addDomain("https://example.com/video"))
        precondition(focus.rules.enabled)
        focus.lock()
        precondition(focus.locked)
        let before = focus.rules
        precondition(focus.addDomain("new.example.org"), "locked site addition")
        precondition(focus.rules.window(for: "domain:new.example.org").limitMinutes == 11)
        var appended = focus.rules
        appended.apps.append("sample.game")
        focus.update(appended)
        precondition(focus.rules == appended && focus.locked)
        precondition(!focus.addDomain("www.example.com"))
        precondition(!focus.addDomain("youtu.be"))
        precondition(!focus.addDomain("googleapis.com"))
        for mutation: (inout Rules) -> Void in [
            { $0.domains.removeFirst() }, { $0.apps.removeFirst() }, { $0.limitMinutes = 60 },
            { $0.lockedBoot = nil }, { $0.enabled = false }, { $0.pauseUntil = 9999999999 },
            { $0.schedules = ["app:sample.game":before.common] }
        ] {
            var changed = appended
            changed.apps.append("extra")
            mutation(&changed)
            focus.update(changed)
            precondition(focus.rules == appended)
        }
        precondition(focus.addDomain("*"))
        precondition(!focus.addDomain("excluded.test"))
        focus.emergency()
        let until = focus.rules.pauseUntil
        let expiry = Date(timeIntervalSince1970:until!)
        precondition(abs(expiry.timeIntervalSince(focus.now)-900)<1)
        precondition(!focus.rules.closed(at:expiry.addingTimeInterval(-1),target:"domain:example.com",usedSeconds:880))
        precondition(focus.rules.closed(at:expiry,target:"domain:example.com",usedSeconds:880))
        var recovered = try JSONDecoder().decode(Rules.self, from: JSONEncoder().encode(focus.rules))
        precondition(!recovered.releaseAfterRestart(session: nil), "An unavailable identifier is not a reboot")
        precondition(!recovered.releaseAfterRestart(session: focus.rules.lockedBoot), "Restarting the UI or agent must preserve the lock")
        precondition(recovered == focus.rules)
        precondition(!recovered.releaseAfterRestart(session: "next-boot") && recovered == focus.rules)
        recovered.persistentLock = nil // a user who chose the old "until reboot" promise
        var expected = recovered
        precondition(recovered.releaseAfterRestart(session: "next-boot"))
        expected.enabled = false
        expected.lockedBoot = nil
        expected.pauseUntil = nil
        precondition(recovered == expected, "Reboot releases the lock and pause, preserving all rules and the emergency date")
        recovered.enabled = true
        precondition(!recovered.releaseAfterRestart(session: "another-boot") && recovered.enabled)
        focus.emergency()
        precondition(focus.rules.pauseUntil == until)
        var after = focus.rules
        after.pauseUntil = nil
        focus.rules = after
        precondition(!focus.emergencyAvailable)
        focus.emergency()
        precondition(focus.rules.pauseUntil == nil)
        focus.rules.pauseUntil = until
        var duringPause = focus.rules
        duringPause.apps.append("another.app")
        focus.update(duringPause)
        precondition(until != nil && focus.rules == duringPause && focus.locked)
        print("PASS: additions in enabled, locked and paused mode; existing limits and lock preserved")
        try checkDeadlines()
        #if TEST_DESKTOP_BRIDGE
        try await checkBridge()
        #endif
        #else
        fatalError("Run with -D DEBUG_PREVIEW")
        #endif
    }

    static func checkDeadlines() throws {
        let now = Calendar.current.date(bySettingHour: 23, minute: 45, second: 0, of: Date())!
        let day = now.addingTimeInterval(86400)
        let key = "domain:youtube.com"
        var rules = Rules(enabled: true, start: "23:00", end: "02:00", days: [6],
                          domains: ["youtube.com"], limitMinutes: 30, series: true,
                          lockedBoot: "first", emergencyDay: Rules.dayKey(now),
                          pauseUntil: now.timeIntervalSince1970 + 900, persistentLock: true)
        precondition(!rules.canPause(at: now.addingTimeInterval(1800)), "legacy pause cannot repeat at midnight")
        rules.lastPauseAt = now.timeIntervalSince1970
        precondition(!rules.canPause(at: day.addingTimeInterval(-1)) && rules.canPause(at: day))
        var strict = AccessWindow(start: "00:20", end: "01:40", days: [0], limitMinutes: 20,
                                  extraSlots: [TimeSlot(start: "23:10", end: "23:59", days: [6])])
        precondition(strict.isNoLooser(than: rules.common, for: key), "Sunday wrap")
        var shifted = strict
        shifted.end = "02:01"
        precondition(!shifted.isNoLooser(than: rules.common, for: key))
        shifted = strict
        shifted.days = [1]
        precondition(!shifted.isNoLooser(than: rules.common, for: key), "same duration moved to another day")
        var exclusions = rules.common
        exclusions.scheduleMode = .block
        precondition(!shifted.isNoLooser(than: exclusions, for: key), "second slot intersects a legacy exclusion")
        shifted.extraSlots = []
        precondition(shifted.isNoLooser(than: exclusions, for: key))
        precondition(rules.request(.save, key: key, window: strict, now: now))
        precondition(rules.pendingChanges == nil && rules.window(for: key) == strict)
        var relaxed = strict
        relaxed.backgroundAudio = false
        precondition(rules.request(.save, key: key, window: relaxed, now: now))
        precondition(rules.pendingChanges?[key]?.kind == .save && rules.window(for: key) == strict)
        precondition(rules.request(.reset, key: key, now: now.addingTimeInterval(30)))
        precondition(rules.pendingChanges?[key]?.at == day.timeIntervalSince1970 + 30)
        strict.limitMinutes = 10
        precondition(rules.request(.save, key: key, window: strict, now: now.addingTimeInterval(35)))
        precondition(rules.pendingChanges == nil && rules.window(for: key) == strict)
        precondition(rules.request(.remove, key: Rules.seriesKey, now: now))
        precondition(rules.request(.unlock, key: "unlock", now: now.addingTimeInterval(30)))
        precondition(rules.request(.reset, key: key, now: now.addingTimeInterval(45)))
        precondition(rules.pendingChanges?.count == 3)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("test.json")
        try rules.write(to: file, replacing: Rules())
        precondition(Rules.read(from: file, now: day.addingTimeInterval(-1), session: "second") == rules)
        let removed = Rules.read(from: file, now: day, session: "second")!
        precondition(removed.series == nil && removed.locked && removed.lastPauseAt == rules.lastPauseAt)
        var stale = rules
        stale.apps.append("sample.game")
        do {
            try stale.write(to: file, replacing: rules)
            preconditionFailure("Stale writes must not restore a removed target")
        } catch { precondition((error as NSError).domain == "TimeBack") }
        let unlocked = Rules.read(from: file, now: day.addingTimeInterval(30), session: "second")!
        precondition(unlocked.enabled && !unlocked.locked && unlocked.pendingChanges?[key]?.kind == .reset)
        let done = Rules.read(from: file, now: day.addingTimeInterval(45), session: "second")!
        precondition(done.window(for: key) == done.common && done.pendingChanges == nil)
        let control = folder.appendingPathComponent("network-enabled.json")
        for automatic in [false, true] {
            let batch = folder.appendingPathComponent("case-\(automatic).json")
            var removal = rules
            precondition(removal.request(.remove, key: key, now: now))
            try removal.write(to: batch, replacing: Rules())
            try JSONEncoder().encode(["enabled": true, "automatic": automatic]).write(to: control)
            let result = Rules.read(from: batch, now: day, session: "second")!
            precondition(result.domains.isEmpty && !result.locked)
            let flags = try JSONDecoder().decode([String: Bool].self, from: Data(contentsOf: control))
            precondition(flags["enabled"] == !automatic)
        }
        print("PASS: weekly coverage, audio, rolling pauses, independent edits, reboot, deadlines and concurrent writes")
    }

    #if TEST_DESKTOP_BRIDGE && DEBUG_PREVIEW
    // Compile with the desktop sources listed in native/build.sh and both
    // -D DEBUG_PREVIEW -D TEST_DESKTOP_BRIDGE. No NSApplication or live service.
    @MainActor static func checkBridge() async throws {
        let bridge = DesktopDelegate()
        let model = bridge.focus
        precondition(model.preview)
        // These synthetic subdomains use the built-in cinema icon exclusion.
        // No service, live window, network request or user settings are needed.
        let initial = model.rules
        model.rules.domains = (0..<2_000).map { "sample-\($0).ivi.ru" }
        model.now = .distantPast
        for domain in model.rules.domains {
            let key = "domain:" + domain
            precondition(bridge.known(key))
            let result = try await bridge.perform("icon", ["key":key])
            precondition(result.isEmpty)
        }
        precondition(model.now == .distantPast, "Icon bursts must not re-read rules and agent status")
        model.rules = initial
        precondition(!bridge.known("domain:sample-0.ivi.ru") && bridge.known("domain:youtube.com"))
        precondition(bridge.known("app:com.example.game"))
        model.rules.apps.removeAll()
        precondition(!bridge.known("app:com.example.game"))
        model.rules = initial
        print("PASS: 2,000 local icon requests reuse one current resource index and skip polling")
        model.backgroundReady = true
        model.proxyReady = true
        let key = "domain:youtube.com"
        let rule: [String: Any] = ["start": "22:30", "end": "01:15", "days": [0,5],
                                   "scheduleMode": "allow", "limitMinutes": 25, "extraSlots": []]
        var old = rule
        old["limitMinutes"] = 10
        var empty = rule
        empty["scheduleEnabled"] = false
        empty["limitMinutes"] = 0
        var multiple = rule
        multiple["extraSlots"] = [["start": "03:30", "end": "04:00", "days": [0]]]
        var inverted = rule
        inverted["scheduleMode"] = "block"
        @MainActor func reject(_ action: String, _ payload: [String: Any] = [:]) async {
            let before = model.rules, names = model.names, paths = model.paths
            do {
                _ = try await bridge.perform(action, payload)
                preconditionFailure("Accepted " + action)
            } catch {
                precondition(model.rules == before && model.names == names && model.paths == paths)
            }
        }
        @MainActor func prepare(_ action: String, _ payload: [String: Any], _ keys: [String]) async throws -> String {
            let before = model.rules, names = model.names, paths = model.paths
            let response = try await bridge.perform(action, payload)
            let draft = response["draft"] as! [String: Any]
            precondition((draft["keys"] as! [String]) == keys)
            precondition(model.rules == before && model.names == names && model.paths == paths)
            return draft["id"] as! String
        }
        @MainActor func delayed(_ action: String, _ key: String, _ window: [String: Any]? = nil) async throws {
            let before = model.rules, now = Date().timeIntervalSince1970
            var payload: [String: Any] = ["key":key]
            payload["window"] = window
            _ = try await bridge.perform(action, payload)
            let pending = model.rules.pendingChanges![key]!
            precondition(pending.at >= now + 86400)
            precondition(action == "unlock" ? pending.kind == .unlock : action == pending.kind.rawValue + "Target")
            var expected = before
            expected.pendingChanges = [key:pending]
            precondition(model.rules == expected)
            _ = try await bridge.perform("cancelChange", ["key":key])
            precondition(model.rules == before)
            await reject("cancelChange", ["key":key])
        }
        await reject("persistLock")
        model.rules.enabled = true
        model.rules.lockedBoot = "preview-session"
        model.rules.lastPauseAt = Date().timeIntervalSince1970 - 2000
        model.rules.pauseUntil = model.rules.lastPauseAt! + 900
        var expectedUpgrade = model.rules
        expectedUpgrade.persistentLock = true
        await reject("lock")
        _ = try await bridge.perform("persistLock", [:])
        precondition(model.rules == expectedUpgrade && !model.emergencyAvailable)
        await reject("persistLock")
        model.rules = initial
        // Explicit state is idempotent and legacy schedules survive a timer edit.
        for value in [true, true, false, false] {
            _ = try await bridge.perform("toggle", ["enabled": value])
            precondition(model.rules.enabled == value)
        }
        _ = try await bridge.perform("saveTarget", ["key": "common", "window": multiple])
        precondition(model.rules.common.slots.count == 2)
        _ = try await bridge.perform("saveTarget", ["key": key, "window": multiple])
        precondition(model.rules.window(for: key).slots.count == 2)
        var malformed = multiple
        malformed["extraSlots"] = [["start": "12:00", "end": "12:00", "days": [0]]]
        await reject("saveTarget", ["key": "common", "window": malformed])
        var tooMany = rule
        tooMany["extraSlots"] = (0..<8).map { ["start": "0\($0):00", "end": "0\($0):30", "days": [1]] as [String: Any] }
        await reject("saveTarget", ["key": "common", "window": tooMany])
        _ = try await bridge.perform("saveTarget", ["key": "common", "window": rule])
        await reject("saveTarget", ["key": "common", "window": inverted])
        model.rules.scheduleMode = .block
        model.rules.start = "22:30"; model.rules.end = "01:15"; model.rules.days = [0,5]
        _ = try await bridge.perform("saveTarget", ["key": "common", "window": inverted])
        precondition(model.rules.scheduleMode == .block && model.rules.limitMinutes == 25)
        _ = try await bridge.perform("saveTarget", ["key": "common", "window": rule])
        _ = try await bridge.perform("saveTarget", ["key": key, "window": old])
        _ = try await bridge.perform("lock", [:])
        precondition(model.locked)
        _ = try await bridge.perform("vpnGuard", ["enabled": true])
        precondition(model.rules.vpnGuard == true && model.locked)
        let before = model.rules
        await reject("toggle", ["enabled": false])
        try await delayed("unlock", "unlock")
        try await delayed("resetTarget", key)
        try await delayed("removeTarget", key)
        try await delayed("saveTarget", key, rule)
        try await delayed("saveTarget", "common", multiple)
        try await delayed("saveTarget", key, multiple)
        await reject("removeTarget", ["key": "common"])
        await reject("saveTarget", ["key": key, "window": malformed])
        await reject("vpnGuard", ["enabled": false])
        await reject("disconnectSites")
        for host in ["YOUTUBE.com.", "*.youtube.com", "https://music.youtube.com/watch",
                     "youtu.be", "r.googlevideo.com", "googleapis.com"] {
            await reject("addSite", ["value": host])
        }

        let stale = try await prepare("addSite", ["value": "a.test"], ["domain:a.test"])
        let newKey = "domain:b.test"
        let id = try await prepare("addSite", ["value": "https://B.test/x"], [newKey])
        await reject("commitAddition", ["id": stale, "windows": [:]])
        for bad in [key, "common", "domain:a.test", "app:com.example.game"] {
            await reject("commitAddition", ["id": id, "windows": [bad: rule]])
        }
        for bad in [empty, malformed, tooMany, inverted] {
            await reject("commitAddition", ["id": id, "windows": [newKey: bad]])
        }
        let commit: [String: Any] = ["id": id, "windows": [newKey: old]]
        _ = try await bridge.perform("commitAddition", commit)
        var expected = before
        expected.domains.append("b.test")
        expected.schedules?[newKey] = before.schedules?[key]
        precondition(model.rules == expected && model.locked)
        await reject("commitAddition", commit)
        await reject("addSite", ["value": "b.test"])
        try await delayed("saveTarget", newKey, rule)

        let batch: [String: Any] = ["kind": "video", "ids": ["youtube.com", "tiktok.com", "twitch.tv", "twitch.tv"]]
        let video = try await prepare("addPreset", batch, ["domain:tiktok.com", "domain:twitch.tv"])
        await reject("commitAddition", ["id": video, "windows": [key: rule]])
        _ = try await bridge.perform("commitAddition", ["id": video, "windows": ["domain:twitch.tv": multiple]])
        precondition(model.rules.schedules?["domain:tiktok.com"] == nil)
        precondition(model.rules.window(for: "domain:twitch.tv").limitMinutes == 25)
        precondition(model.rules.window(for: "domain:twitch.tv").slots.count == 2)
        _ = try await bridge.perform("saveTarget", ["key": "domain:twitch.tv", "window": old])
        precondition(model.rules.window(for: "domain:twitch.tv").limitMinutes == 10 && model.rules.pendingChanges == nil)
        precondition(model.rules.window(for: key) == before.window(for: key))

        let app = FoundGame(id: "sample.game", name: "Game", path: "/demo.app")
        bridge.catalogs["games"] = [app]
        let choice: [String: Any] = ["kind": "games", "ids": [app.id]]
        let game = try await prepare("addPreset", choice, ["app:sample.game"])
        _ = try await bridge.perform("commitAddition", ["id": game, "windows": ["app:sample.game": old]])
        precondition(model.names[app.id] == app.name && model.paths[app.id] == app.path)
        precondition(model.rules.window(for: "app:sample.game").limitMinutes == 10)
        await reject("addPreset", choice)
        let paused = try await prepare("addSite", ["value": "last.test"], ["domain:last.test"])
        _ = try await bridge.perform("emergency", [:])
        try await delayed("saveTarget", key, rule)
        _ = try await bridge.perform("saveTarget", ["key": "common", "window": old])
        precondition(model.rules.common.limitMinutes == 10 && model.rules.pendingChanges == nil)
        await reject("commitAddition", ["id": paused, "windows": [:]])
        let all = try await prepare("addSite", ["value": "*"], ["domain:*"])
        _ = try await bridge.perform("commitAddition", ["id": all, "windows": [:]])
        await reject("addSite", ["value": "new.test"])

        model.rules = Rules(enabled: true, apps: ["sample.game"], scheduleEnabled: false,
                            limitMinutes: 0, lockedBoot: before.lockedBoot)
        let noCommon = try await prepare("addSite", ["value": "no.test"], ["domain:no.test"])
        await reject("commitAddition", ["id": noCommon, "windows": [:]])
        _ = try await bridge.perform("commitAddition", ["id": noCommon, "windows": ["domain:no.test": old]])
        precondition(model.rules.schedules?["domain:no.test"]?.limitMinutes == 10 && model.locked)
        let series = Rules.seriesKey
        let draftID = try await prepare("addSeries", [:], [series])
        await reject("commitAddition", ["id":draftID, "windows":[:]])
        await reject("commitAddition", ["id":draftID, "windows":[series:old, "domain:no.test":rule]])
        _ = try await bridge.perform("commitAddition", ["id":draftID,"windows":[series:old]])
        precondition(model.rules.series == true && model.rules.window(for:series).limitMinutes == 10)
        try await delayed("saveTarget", series, rule)
        try await delayed("removeTarget", series)
        try await delayed("resetTarget", series)
        await reject("addSeries")
        for (action, key) in [("addMovies", Rules.moviesKey), ("addShorts", Rules.shortsKey)] {
            let id = try await prepare(action, [:], [key])
            _ = try await bridge.perform("commitAddition", ["id":id, "windows":[key:old]])
            precondition(model.rules.categoryKeys.contains(key) && model.rules.window(for: key).limitMinutes == 10)
            await reject(action)
            try await delayed("removeTarget", key)
        }
        model.rules = Rules()
        _ = try await bridge.perform("addSeries", [:])
        precondition(model.rules.domains.isEmpty && model.rules.series == true)
        _ = try await bridge.perform("saveTarget", ["key":series, "window":rule])
        precondition(model.rules.window(for:series).limitMinutes == 25)
        _ = try await bridge.perform("resetTarget", ["key":series])
        precondition(model.rules.window(for:series)==model.rules.common)
        _ = try await bridge.perform("removeTarget", ["key":series])
        precondition(model.rules.series != true && model.rules.schedules?[series] == nil)
        await reject("saveTarget", ["key":series, "window":rule])
        _ = try await bridge.perform("addSeries", [:])
        _ = try await bridge.perform("lock", [:])
        precondition(model.locked)
        _ = try await bridge.perform("removeTarget", ["key":series])
        _ = try await bridge.perform("unlock", [:])
        model.rules.applyDueChanges(at: Date().addingTimeInterval(86401))
        precondition(model.rules.enabled && !model.locked && !model.rules.hasTargets && model.rules.pendingChanges == nil)
        model.rules = before
        _ = try await bridge.perform("unlock", [:])
        let deadline = model.rules.pendingChanges!["unlock"]!.at
        precondition(model.rules.request(.remove, key: key, now: Date(timeIntervalSince1970: deadline - 86000)))
        model.rules.applyDueChanges(at: Date(timeIntervalSince1970: deadline))
        await reject("lock")
        _ = try await bridge.perform("cancelChange", ["key":key])
        _ = try await bridge.perform("lock", [:])
        precondition(model.locked)
        print("PASS: category isolation, cancellable changes and relock after unlock")
        print("PASS: DesktopDelegate.perform toggle, legacy hours, atomic additions, stale drafts, aliases, presets")
    }
    #endif
}
