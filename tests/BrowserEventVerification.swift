import AppKit
import Carbon

// Send real Apple events to a local synthetic receiver. Never read the user's browser windows.
typealias Desc = NSAppleEventDescriptor
final class Fixture: NSObject {
    var redirects = 0
    var reads = 0
    var selectedReads = 0
    var selectedRedirects = 0
    var scans = 0
    @objc func handle(_ event: Desc, reply: Desc) {
        func data(_ object: Desc) -> Desc { object.forKeyword(AEKeyword(keyAEKeyData))! }
        let spec = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))!
        let property = data(spec).typeCodeValue
        let container = spec.forKeyword(AEKeyword(keyAEContainer))!
        let result = Desc.list()
        let code = BrowserEvents.code
        if property == code("pmnd") || property == code("pvis") {
            reply.setParam(Desc(boolean: property == code("pvis")), forKeyword: AEKeyword(keyDirectObject))
            return
        }
        if property == code("ID  ") {
            precondition(data(container).descriptorType == typeAbsoluteOrdinal)
            scans += 1
            precondition(selectedRedirects == scans, "Foreground must be handled before enumeration")
            result.insert(Desc(int32: 41), at: 1)
            result.insert(Desc(int32: 42), at: 2)
        } else {
            let tab = data(container)
            let window = container.forKeyword(AEKeyword(keyAEContainer))!
            precondition([BrowserEvents.code("pURL"), BrowserEvents.code("URL ")].contains(property))
            if tab.typeCodeValue == code("acTa") || tab.typeCodeValue == code("cTab") {
                precondition(data(window).int32Value == 1)
                if event.eventID == kAESetData {
                    precondition(event.paramDescriptor(forKeyword: AEKeyword(keyAEData))?.stringValue == "http://127.0.0.1:8876/_timeback/blocked")
                    selectedRedirects += 1
                    return
                }
                selectedReads += 1
                // Every second enforcement attempt races a navigation to an allowed page.
                let url = selectedReads.isMultiple(of: 4) ? "https://allowed.test/" : "https://youtu.be/watch"
                reply.setParam(Desc(string: url), forKeyword: AEKeyword(keyDirectObject))
                return
            }
            if data(window).int32Value == 41 {
                reply.setParam(Desc(int32: Int32(errAENoSuchObject)), forKeyword: AEKeyword(keyErrorNumber))
                return
            }
            precondition(data(window).int32Value == 42)
            if event.eventID == kAESetData {
                precondition(tab.int32Value == 2)
                precondition(event.paramDescriptor(forKeyword: AEKeyword(keyAEData))?.stringValue == "http://127.0.0.1:8876/_timeback/blocked")
                redirects += 1
                return
            }
            if tab.descriptorType == typeAbsoluteOrdinal {
                for (i, url) in ["https://youtu.be/", "https://youtube.com/", "https://discord.com/", "https://allowed.test/"].enumerated() {
                    result.insert(Desc(string: url), at: i+1)
                }
            } else {
                reads += 1
                if tab.int32Value == 1 {
                    reply.setParam(Desc(int32: Int32(errAEIllegalIndex)), forKeyword: AEKeyword(keyErrorNumber))
                    return
                }
                // Third tab changed after initial check, so it must not be overwritten.
                reply.setParam(Desc(string: tab.int32Value == 2 ? "https://youtube.com/" : "https://example.org/"),
                               forKeyword: AEKeyword(keyDirectObject))
                return
            }
        }
        reply.setParam(result, forKeyword: AEKeyword(keyDirectObject))
    }
}

@main struct BrowserEventVerification {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let fixture = Fixture()
        for event in [kAEGetData, kAESetData] {
            NSAppleEventManager.shared().setEventHandler(fixture, andSelector: #selector(Fixture.handle(_:reply:)),
                                                        forEventClass: kAECoreSuite, andEventID: event)
        }
        let now = Date()
        var rules = Rules(enabled: true, days: [], domains: ["youtube.com","discord.com"], lockedBoot: "current")
        precondition(BrowserGuard.policy(rules: rules, used: [:], now: now) == nil)
        rules.vpnGuard = false
        precondition(BrowserGuard.policy(rules: rules, used: [:], now: now) == nil)
        rules.vpnGuard = true
        rules.pauseUntil = now.timeIntervalSince1970 + 1
        precondition(BrowserGuard.policy(rules: rules, used: [:], now: now) == nil)
        let snapshot = BrowserGuard.policy(rules: rules, used: [:], now: now.addingTimeInterval(1))!
        rules.scheduleEnabled = false
        rules.limitMinutes = 1
        precondition(BrowserGuard.policy(rules: rules, used: [:], now: now.addingTimeInterval(2)) == nil)
        let exhausted = BrowserGuard.policy(rules: rules, used: ["domain:youtube.com": 60], now: now.addingTimeInterval(2))
        precondition(exhausted?.blocks("https://youtu.be/") == true && exhausted?.blocks("https://discord.com/") == false)
        DispatchQueue.global().async {
            do {
                for safari in [false,true] {
                    let events = BrowserEvents(pid: getpid(), safari: safari)
                    var attempts = 0
                    try events.enforce(snapshot, stillActive: { true }, previous: snapshot, onAttempt: { attempts += 1 })
                    try events.enforceSelectedDomain(snapshot, stillActive: { true }, previous: snapshot) { attempts += 1 }
                    try events.enforceSelectedDomain(snapshot, stillActive: { false }, previous: snapshot) { attempts += 1 }
                    precondition(attempts == 1)
                }
                DispatchQueue.main.async {
                    precondition(fixture.redirects == 2 && fixture.reads == 6)
                    precondition(fixture.selectedRedirects == 2 && fixture.selectedReads == 8 && fixture.scans == 2)
                    print("PASS: Safari and Chromium foreground first, closed windows and tabs, moved tabs, pause, lock and quota")
                    exit(0)
                }
            } catch { print("Apple event test error", error); exit(1) }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(8))
        exit(1)
    }
}
